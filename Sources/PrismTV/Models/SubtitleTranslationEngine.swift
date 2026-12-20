import Foundation
import NaturalLanguage
import Observation
import PrismTVCore
import StalkerKit
import Translation

enum SubtitleTranslationStatus: Equatable, Sendable {
    case off
    case checking
    case waitingForCues
    case ready(sourceName: String, targetName: String)
    case needsDownload(sourceCode: String, sourceName: String, targetCode: String, targetName: String)
    case downloading(sourceName: String, targetName: String)
    case translating(sourceName: String, targetName: String)
    case sameLanguage(languageName: String)
    case unsupported(String)

    var label: String {
        switch self {
        case .off:
            return "Off"
        case .checking:
            return "Checking on-device models…"
        case .waitingForCues:
            return "Waiting for subtitle text to detect language…"
        case .ready(let source, let target):
            return "On-Device Ready · \(source) → \(target)"
        case .needsDownload(_, let source, _, let target):
            return "Download \(source) → \(target) pack"
        case .downloading(let source, let target):
            return "Preparing \(source) → \(target) pack…"
        case .translating(let source, let target):
            return "Translating · \(source) → \(target)"
        case .sameLanguage(let language):
            return "Source & target are both \(language)"
        case .unsupported(let message):
            return message
        }
    }

    var shortBadge: String {
        switch self {
        case .off: return "Off"
        case .checking: return "Checking"
        case .waitingForCues: return "Listening"
        case .ready: return "On-Device"
        case .needsDownload: return "Download"
        case .downloading: return "Downloading"
        case .translating: return "Live AI"
        case .sameLanguage: return "Same Lang"
        case .unsupported: return "Unavailable"
        }
    }

    var isReadyOrTranslating: Bool {
        switch self {
        case .ready, .translating: return true
        default: return false
        }
    }

    var isNeedsDownload: Bool {
        if case .needsDownload = self { return true }
        return false
    }
}

/// Owns non-Sendable `TranslationSession` strictly inside a single nonisolated detached task loop
/// driven by an `AsyncStream`, guaranteeing zero Swift 6 actor-boundary crossings and full session reuse.
private final class SubtitleTranslationWorker: Sendable {
    private enum Command: Sendable {
        case translate(
            texts: [String],
            sourceCode: String,
            targetCode: String,
            preferLowLatency: Bool,
            continuation: CheckedContinuation<[String: String], any Error>
        )
        case reset
    }

    private let continuation: AsyncStream<Command>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: Command.self)
        self.continuation = continuation

        Task.detached(priority: .userInitiated) {
            var session: TranslationSession?
            var sessionKey = ""

            func ensureSession(
                sourceCode: String,
                targetCode: String,
                preferLowLatency: Bool
            ) -> TranslationSession {
                let desiredKey = "\(sourceCode)->\(targetCode)|\(preferLowLatency)"
                if let existing = session, sessionKey == desiredKey {
                    return existing
                }
                session?.cancel()
                let source = Locale.Language(identifier: sourceCode)
                let target = Locale.Language(identifier: targetCode)
                let created: TranslationSession
                if #available(macOS 26.4, *) {
                    let strategy: TranslationSession.Strategy = preferLowLatency ? .lowLatency : .highFidelity
                    created = TranslationSession(
                        installedSource: source,
                        target: target,
                        preferredStrategy: strategy
                    )
                } else {
                    created = TranslationSession(installedSource: source, target: target)
                }
                session = created
                sessionKey = desiredKey
                return created
            }

            for await command in stream {
                switch command {
                case .reset:
                    session?.cancel()
                    session = nil
                    sessionKey = ""

                case .translate(let texts, let sourceCode, let targetCode, let preferLowLatency, let reply):
                    guard !texts.isEmpty else {
                        reply.resume(returning: [:])
                        continue
                    }
                    let activeSession = ensureSession(
                        sourceCode: sourceCode,
                        targetCode: targetCode,
                        preferLowLatency: preferLowLatency
                    )
                    do {
                        if texts.count == 1, let single = texts.first {
                            let response = try await activeSession.translate(single)
                            reply.resume(returning: [single: response.targetText])
                        } else {
                            let requests = texts.enumerated().map { index, text in
                                TranslationSession.Request(sourceText: text, clientIdentifier: "\(index)")
                            }
                            var output: [String: String] = [:]
                            output.reserveCapacity(texts.count)
                            for try await response in activeSession.translate(batch: requests) {
                                if let idStr = response.clientIdentifier,
                                   let idx = Int(idStr),
                                   texts.indices.contains(idx) {
                                    output[texts[idx]] = response.targetText
                                } else {
                                    output[response.sourceText] = response.targetText
                                }
                            }
                            reply.resume(returning: output)
                        }
                    } catch {
                        reply.resume(throwing: error)
                    }
                }
            }
            session?.cancel()
        }
    }

    deinit {
        continuation.finish()
    }

    nonisolated func supportedLanguageIdentifiers() async -> [String] {
        let availability = LanguageAvailability()
        let languages = await availability.supportedLanguages
        return languages.map(\.minimalIdentifier)
    }

    nonisolated func checkAvailability(
        sourceCode: String,
        targetCode: String,
        preferLowLatency: Bool
    ) async -> LanguageAvailability.Status {
        let source = Locale.Language(identifier: sourceCode)
        let target = Locale.Language(identifier: targetCode)
        if #available(macOS 26.4, *) {
            let strategy: TranslationSession.Strategy = preferLowLatency ? .lowLatency : .highFidelity
            let availability = LanguageAvailability(preferredStrategy: strategy)
            return await availability.status(from: source, to: target)
        } else {
            let availability = LanguageAvailability()
            return await availability.status(from: source, to: target)
        }
    }

    nonisolated func translateBatch(
        texts: [String],
        sourceCode: String,
        targetCode: String,
        preferLowLatency: Bool
    ) async throws -> [String: String] {
        guard !texts.isEmpty else { return [:] }
        return try await withCheckedThrowingContinuation { reply in
            continuation.yield(
                .translate(
                    texts: texts,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    preferLowLatency: preferLowLatency,
                    continuation: reply
                )
            )
        }
    }

    nonisolated func reset() {
        continuation.yield(.reset)
    }
}

/// On-device Apple `Translation.framework` live & VOD subtitle translator with automatic language detection,
/// bounded LRU caching, dual-bilingual support, and macOS system language pack download flow.
@MainActor
@Observable
final class SubtitleTranslationEngine {
    private(set) var status: SubtitleTranslationStatus = .off
    private(set) var detectedSourceCode: String?
    private(set) var resolvedSourceCode: String?
    private(set) var resolvedTargetCode: String = "en"
    private(set) var supportedLanguageCodes: [String] = []
    private(set) var translatedTexts: [String: String] = [:]
    private(set) var cachedCount: Int = 0
    var downloadConfiguration: TranslationSession.Configuration?

    private let worker = SubtitleTranslationWorker()
    private let cache = SubtitleTranslationCache(capacity: 1200)
    private var inFlightTexts: Set<String> = []
    private var availabilityTask: Task<Void, Never>?
    private var activeBatchTask: Task<Void, Never>?
    private var supportedLanguagesLoaded = false
    private var lastConfigSignature: String = ""
    private var pendingPreferences: SubtitleTranslationPreferences?
    private var pendingTrackLanguage: String?
    private var pendingSampleTexts: [String] = []
    private var pendingIsLive: Bool = true

    func refreshSupportedLanguages() {
        guard !supportedLanguagesLoaded else { return }
        supportedLanguagesLoaded = true
        Task { [weak self] in
            guard let self else { return }
            let codes = await self.worker.supportedLanguageIdentifiers()
            self.supportedLanguageCodes = codes
        }
    }

    func configure(
        preferences: SubtitleTranslationPreferences,
        trackLanguage: String?,
        sampleTexts: [String],
        isLive: Bool,
        forceRecheck: Bool = false
    ) {
        pendingPreferences = preferences
        pendingTrackLanguage = trackLanguage
        pendingSampleTexts = sampleTexts
        pendingIsLive = isLive

        guard preferences.isEnabled else {
            availabilityTask?.cancel()
            activeBatchTask?.cancel()
            inFlightTexts.removeAll()
            translatedTexts.removeAll()
            lastConfigSignature = ""
            resolvedSourceCode = nil
            status = .off
            worker.reset()
            return
        }

        let targetCode = Self.canonicalLanguageCode(from: preferences.targetLanguageCode) ?? "en"
        resolvedTargetCode = targetCode

        let sourceCode = resolveSourceLanguageCode(
            preference: preferences.sourceLanguageCode,
            trackLanguage: trackLanguage,
            sampleTexts: sampleTexts
        )

        guard let sourceCode else {
            resolvedSourceCode = nil
            translatedTexts.removeAll()
            lastConfigSignature = ""
            status = .waitingForCues
            return
        }

        let sourceBase = Self.baseLanguageCode(sourceCode)
        let targetBase = Self.baseLanguageCode(targetCode)
        if sourceBase == targetBase {
            resolvedSourceCode = sourceCode
            translatedTexts.removeAll()
            lastConfigSignature = "same|\(sourceCode)->\(targetCode)"
            status = .sameLanguage(languageName: SubtitleTranslationPreferences.displayName(for: targetCode))
            return
        }

        let preferLowLatency = Self.shouldPreferLowLatency(mode: preferences.latencyMode, isLive: isLive)
        let signature = "\(sourceCode)->\(targetCode)|\(preferLowLatency)"
        if !forceRecheck && signature == lastConfigSignature {
            if status.isReadyOrTranslating && !sampleTexts.isEmpty {
                translateCuesIfNeeded(
                    texts: sampleTexts,
                    preferences: preferences,
                    trackLanguage: trackLanguage,
                    isLive: isLive
                )
            }
            return
        }

        lastConfigSignature = signature
        resolvedSourceCode = sourceCode
        translatedTexts.removeAll()
        inFlightTexts.removeAll()
        availabilityTask?.cancel()
        activeBatchTask?.cancel()
        status = .checking

        let sourceName = SubtitleTranslationPreferences.displayName(for: sourceCode)
        let targetName = SubtitleTranslationPreferences.displayName(for: targetCode)

        availabilityTask = Task { [weak self] in
            guard let self else { return }
            let availability = await self.worker.checkAvailability(
                sourceCode: sourceCode,
                targetCode: targetCode,
                preferLowLatency: preferLowLatency
            )
            guard !Task.isCancelled, self.lastConfigSignature == signature else { return }

            switch availability {
            case .installed:
                self.status = .ready(sourceName: sourceName, targetName: targetName)
                self.hydrateFromCache(texts: sampleTexts, sourceCode: sourceCode, targetCode: targetCode)
                if !sampleTexts.isEmpty {
                    self.translateCuesIfNeeded(
                        texts: sampleTexts,
                        preferences: preferences,
                        trackLanguage: trackLanguage,
                        isLive: isLive
                    )
                }
            case .supported:
                self.status = .needsDownload(
                    sourceCode: sourceCode,
                    sourceName: sourceName,
                    targetCode: targetCode,
                    targetName: targetName
                )
            case .unsupported:
                self.status = .unsupported("On-device model unavailable for \(sourceName) → \(targetName).")
            @unknown default:
                self.status = .unsupported("Translation status unavailable for \(sourceName) → \(targetName).")
            }
        }
    }

    func requestLanguagePackDownload(preferences: SubtitleTranslationPreferences, isLive: Bool) {
        let sourceCode: String
        let targetCode: String

        if case .needsDownload(let src, _, let dst, _) = status {
            sourceCode = src
            targetCode = dst
        } else {
            guard let resolved = resolvedSourceCode ?? Self.canonicalLanguageCode(from: preferences.sourceLanguageCode) else {
                status = .waitingForCues
                return
            }
            sourceCode = resolved
            targetCode = Self.canonicalLanguageCode(from: preferences.targetLanguageCode) ?? "en"
        }

        let sourceName = SubtitleTranslationPreferences.displayName(for: sourceCode)
        let targetName = SubtitleTranslationPreferences.displayName(for: targetCode)
        status = .downloading(sourceName: sourceName, targetName: targetName)

        let sourceLang = Locale.Language(identifier: sourceCode)
        let targetLang = Locale.Language(identifier: targetCode)
        let preferLowLatency = Self.shouldPreferLowLatency(mode: preferences.latencyMode, isLive: isLive)

        var config: TranslationSession.Configuration
        if #available(macOS 26.4, *) {
            config = TranslationSession.Configuration(
                source: sourceLang,
                target: targetLang,
                preferredStrategy: preferLowLatency ? .lowLatency : .highFidelity
            )
        } else {
            config = TranslationSession.Configuration(source: sourceLang, target: targetLang)
        }

        if downloadConfiguration == config {
            downloadConfiguration?.invalidate()
        } else {
            downloadConfiguration = config
        }
    }

    /// Builds a nonisolated `.translationTask` action closure so SwiftUI's `@MainActor` `View.body`
    /// never isolates the non-`Sendable` `TranslationSession` before calling `prepareTranslation()`.
    nonisolated static func makeDownloadAction(
        for engine: SubtitleTranslationEngine
    ) -> (_ session: TranslationSession) async -> Void {
        { session in
            do {
                try await session.prepareTranslation()
                await engine.completeDownloadPreparation(succeeded: true, errorDescription: nil)
            } catch {
                let message = error.localizedDescription
                await engine.completeDownloadPreparation(succeeded: false, errorDescription: message)
            }
        }
    }

    /// Invoked from SwiftUI `.translationTask(downloadConfiguration)` after `session.prepareTranslation()` finishes.
    func completeDownloadPreparation(succeeded: Bool, errorDescription: String?) {
        downloadConfiguration = nil
        if succeeded {
            if let prefs = pendingPreferences {
                configure(
                    preferences: prefs,
                    trackLanguage: pendingTrackLanguage,
                    sampleTexts: pendingSampleTexts,
                    isLive: pendingIsLive,
                    forceRecheck: true
                )
            }
        } else {
            let fallback = errorDescription?.isEmpty == false
                ? errorDescription!
                : "Language pack download was not completed."
            status = .unsupported(fallback)
        }
    }

    func translateCuesIfNeeded(
        texts: [String],
        preferences: SubtitleTranslationPreferences,
        trackLanguage: String?,
        isLive: Bool
    ) {
        guard preferences.isEnabled else { return }

        let cleanedTexts = Self.uniqueNonEmptyTexts(texts)
        guard !cleanedTexts.isEmpty else { return }

        if resolvedSourceCode == nil || status == .waitingForCues || status == .off {
            configure(
                preferences: preferences,
                trackLanguage: trackLanguage,
                sampleTexts: cleanedTexts,
                isLive: isLive
            )
            return
        }

        guard status.isReadyOrTranslating, let sourceCode = resolvedSourceCode else { return }
        let targetCode = resolvedTargetCode

        // Hydrate cache hits immediately without hitting the Translation worker.
        hydrateFromCache(texts: cleanedTexts, sourceCode: sourceCode, targetCode: targetCode)

        let pending = cleanedTexts.filter { text in
            translatedTexts[text] == nil && !inFlightTexts.contains(text)
        }
        guard !pending.isEmpty else { return }

        let cappedBatch = Array(pending.prefix(40))
        for item in cappedBatch {
            inFlightTexts.insert(item)
        }

        let preferLowLatency = Self.shouldPreferLowLatency(mode: preferences.latencyMode, isLive: isLive)
        let sourceName = SubtitleTranslationPreferences.displayName(for: sourceCode)
        let targetName = SubtitleTranslationPreferences.displayName(for: targetCode)
        let activeSignature = lastConfigSignature
        status = .translating(sourceName: sourceName, targetName: targetName)

        activeBatchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                for item in cappedBatch {
                    self.inFlightTexts.remove(item)
                }
            }
            do {
                let batchResults = try await self.worker.translateBatch(
                    texts: cappedBatch,
                    sourceCode: sourceCode,
                    targetCode: targetCode,
                    preferLowLatency: preferLowLatency
                )
                guard !Task.isCancelled, self.lastConfigSignature == activeSignature else { return }

                for (sourceText, translated) in batchResults {
                    let key = SubtitleCueFormatter.normalizedCacheKey(
                        source: sourceCode,
                        target: targetCode,
                        text: sourceText
                    )
                    self.cache.store(translated, forKey: key)
                    self.translatedTexts[sourceText] = translated
                }
                self.cachedCount = self.cache.count
                if self.inFlightTexts.isEmpty {
                    self.status = .ready(sourceName: sourceName, targetName: targetName)
                }
            } catch {
                guard !Task.isCancelled, self.lastConfigSignature == activeSignature else { return }
                if TranslationError.notInstalled ~= error {
                    self.status = .needsDownload(
                        sourceCode: sourceCode,
                        sourceName: sourceName,
                        targetCode: targetCode,
                        targetName: targetName
                    )
                } else if TranslationError.unsupportedLanguagePairing ~= error
                    || TranslationError.unsupportedSourceLanguage ~= error
                    || TranslationError.unsupportedTargetLanguage ~= error {
                    self.status = .unsupported("On-device model unsupported for \(sourceName) → \(targetName).")
                } else {
                    self.status = .ready(sourceName: sourceName, targetName: targetName)
                }
            }
        }
    }

    func clearCache() {
        cache.clear()
        translatedTexts.removeAll()
        cachedCount = 0
    }

    func resetForNewItem() {
        availabilityTask?.cancel()
        activeBatchTask?.cancel()
        inFlightTexts.removeAll()
        translatedTexts.removeAll()
        detectedSourceCode = nil
        resolvedSourceCode = nil
        lastConfigSignature = ""
        downloadConfiguration = nil
        if pendingPreferences?.isEnabled == true {
            status = .waitingForCues
        } else {
            status = .off
        }
        worker.reset()
    }

    func resolveSourceLanguageCode(
        preference: String,
        trackLanguage: String?,
        sampleTexts: [String]
    ) -> String? {
        if preference.caseInsensitiveCompare("auto") != .orderedSame,
           let explicit = Self.canonicalLanguageCode(from: preference) {
            return explicit
        }

        if let trackLang = trackLanguage,
           let normalizedTrack = Self.canonicalLanguageCode(from: trackLang) {
            detectedSourceCode = normalizedTrack
            return normalizedTrack
        }

        let sample = sampleTexts
            .prefix(8)
            .map { SubtitleCueFormatter.parse($0, stripSDH: true, honorTopAlignment: false).plainText }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard sample.count >= 6 else {
            return detectedSourceCode
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        if let dominant = recognizer.dominantLanguage, dominant != .undetermined {
            let hypotheses = recognizer.languageHypotheses(withMaximum: 1)
            let confidence = hypotheses[dominant] ?? 0
            if confidence >= 0.45 || sample.count >= 16 {
                let code = Self.canonicalLanguageCode(from: dominant.rawValue) ?? dominant.rawValue
                detectedSourceCode = code
                return code
            }
        }
        return detectedSourceCode
    }

    private func hydrateFromCache(texts: [String], sourceCode: String, targetCode: String) {
        for text in texts {
            guard translatedTexts[text] == nil else { continue }
            let key = SubtitleCueFormatter.normalizedCacheKey(
                source: sourceCode,
                target: targetCode,
                text: text
            )
            if let hit = cache.lookup(forKey: key) {
                translatedTexts[text] = hit
            }
        }
        cachedCount = cache.count
    }

    private static func shouldPreferLowLatency(
        mode: SubtitleTranslationPreferences.LatencyMode,
        isLive: Bool
    ) -> Bool {
        switch mode {
        case .auto: return isLive
        case .lowLatency: return true
        case .highFidelity: return false
        }
    }

    private static func uniqueNonEmptyTexts(_ texts: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(texts.count)
        for raw in texts {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    private static func baseLanguageCode(_ code: String) -> String {
        code.lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .split(separator: "-")
            .first
            .map(String.init) ?? code.lowercased()
    }

    /// Normalizes ISO 639-1, ISO 639-2/B, ISO 639-2/T, and locale tags into canonical BCP-47 identifiers.
    static func canonicalLanguageCode(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard !trimmed.isEmpty,
              trimmed != "und",
              trimmed != "unk",
              trimmed != "unknown",
              trimmed != "auto",
              trimmed != "zxx",
              trimmed != "mul" else {
            return nil
        }

        if trimmed.hasPrefix("zh-hans") || trimmed == "zh-cn" || trimmed == "zh-sg" {
            return "zh-Hans"
        }
        if trimmed.hasPrefix("zh-hant") || trimmed == "zh-tw" || trimmed == "zh-hk" {
            return "zh-Hant"
        }

        let iso639Map: [String: String] = [
            "eng": "en", "spa": "es", "hin": "hi", "tel": "te", "tam": "ta",
            "fra": "fr", "fre": "fr", "deu": "de", "ger": "de", "jpn": "ja",
            "kor": "ko", "ara": "ar", "por": "pt", "ita": "it", "zho": "zh-Hans",
            "chi": "zh-Hans", "rus": "ru", "tur": "tr", "nld": "nl", "dut": "nl",
            "pol": "pl", "vie": "vi", "ind": "id", "ukr": "uk", "tha": "th",
            "swe": "sv", "nor": "nb", "dan": "da", "fin": "fi", "ell": "el",
            "gre": "el", "heb": "he", "ces": "cs", "cze": "cs", "ron": "ro",
            "rum": "ro", "hun": "hu", "mal": "ml", "kan": "kn", "ben": "bn",
            "mar": "mr", "urd": "ur", "pan": "pa", "guj": "gu",
        ]
        if let mapped = iso639Map[trimmed] {
            return mapped
        }
        if let base = trimmed.split(separator: "-").first.map(String.init),
           let mappedBase = iso639Map[base] {
            return mappedBase
        }
        if trimmed.count == 2 || trimmed.contains("-") {
            return trimmed
        }
        return nil
    }
}
