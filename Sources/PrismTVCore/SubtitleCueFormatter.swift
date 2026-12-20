import Foundation
import Synchronization

public struct FormattedSubtitleSpan: Equatable, Hashable, Sendable {
    public let text: String
    public let isBold: Bool
    public let isItalic: Bool
    public let isUnderlined: Bool

    public init(text: String, isBold: Bool = false, isItalic: Bool = false, isUnderlined: Bool = false) {
        self.text = text
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
    }
}

public enum SubtitleVerticalAlignment: Equatable, Hashable, Sendable {
    case bottom
    case top
}

public struct ParsedSubtitleCue: Equatable, Hashable, Sendable {
    public let spans: [FormattedSubtitleSpan]
    public let plainText: String
    public let alignment: SubtitleVerticalAlignment

    public init(spans: [FormattedSubtitleSpan], plainText: String, alignment: SubtitleVerticalAlignment) {
        self.spans = spans
        self.plainText = plainText
        self.alignment = alignment
    }

    public var isEmpty: Bool {
        plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Broadcast-grade subtitle cue formatter handling ASS/SSA overrides, HTML inline styling,
/// top-alignment (`\an7`/`\an8`/`\an9`), and optional SDH hearing-impaired annotation cleaning.
public enum SubtitleCueFormatter {
    private static let topAlignmentRegex = try! NSRegularExpression(pattern: #"\\an[789]\b"#, options: [])
    private static let assOverrideRegex = try! NSRegularExpression(pattern: #"\{[^}]*\}"#, options: [])
    private static let htmlBreakRegex = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])
    private static let sdhBracketRegex = try! NSRegularExpression(pattern: #"\[[^\]]*\]"#, options: [])
    private static let sdhParenRegex = try! NSRegularExpression(pattern: #"\([^)]*\)"#, options: [])
    private static let speakerPrefixRegex = try! NSRegularExpression(
        pattern: #"^(\s*(?:[-–—]\s*)?)([A-Z][A-Z0-9 .'\-]{1,22}):\s+"#,
        options: []
    )
    private static let htmlTokenRegex = try! NSRegularExpression(pattern: #"<(/?)([a-zA-Z0-9]+)(?:\s+[^>]*)?>"#, options: [])

    public static func parse(
        _ raw: String,
        stripSDH: Bool = false,
        honorTopAlignment: Bool = true
    ) -> ParsedSubtitleCue {
        guard !raw.isEmpty else {
            return ParsedSubtitleCue(spans: [], plainText: "", alignment: .bottom)
        }

        // Normalize CRLF and ASS hard/soft newline escapes (\N, \n, \h)
        var working = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: "\u{00A0}")

        // Detect ASS top alignment tags ({\an7}, {\an8}, {\an9}) before stripping override blocks.
        let nsWorking = working as NSString
        let hasTopAlignment = honorTopAlignment
            && topAlignmentRegex.firstMatch(in: working, range: NSRange(location: 0, length: nsWorking.length)) != nil
        let alignment: SubtitleVerticalAlignment = hasTopAlignment ? .top : .bottom

        // Strip ASS override blocks `{...}`
        working = assOverrideRegex.stringByReplacingMatches(
            in: working,
            range: NSRange(location: 0, length: (working as NSString).length),
            withTemplate: ""
        )

        // Convert <br> / <br/> to newlines
        working = htmlBreakRegex.stringByReplacingMatches(
            in: working,
            range: NSRange(location: 0, length: (working as NSString).length),
            withTemplate: "\n"
        )

        // Decode common HTML entities
        working = working
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        if stripSDH {
            working = cleanSDH(working)
        }

        // Parse inline HTML styling tags (<b>, <i>, <u>) and strip unsupported tags (<font>, etc.)
        let spans = parseStyledSpans(working)
        let plainText = collapseWhitespacePerLine(spans.map(\.text).joined())
        if plainText.isEmpty {
            return ParsedSubtitleCue(spans: [], plainText: "", alignment: alignment)
        }

        let trimmedSpans = trimLeadingAndTrailingWhitespace(spans)
        return ParsedSubtitleCue(spans: trimmedSpans, plainText: plainText, alignment: alignment)
    }

    public static func normalizedCacheKey(source: String, target: String, text: String) -> String {
        let normalizedSource = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedText = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
        return "\(normalizedSource)->\(normalizedTarget)|\(normalizedText)"
    }

    private static func cleanSDH(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var keptLines: [String] = []
        keptLines.reserveCapacity(lines.count)

        for rawLine in lines {
            var line = rawLine

            // Drop pure music-note lines (e.g., "♪ Dramatic music plays ♪" or "♫ ...")
            let strippedForMusic = line
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if strippedForMusic.hasPrefix("♪") || strippedForMusic.hasPrefix("♫") || strippedForMusic.hasSuffix("♪") || strippedForMusic.hasSuffix("♫") {
                continue
            }

            // Strip [bracketed cues] and (parenthetical cues)
            line = sdhBracketRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: (line as NSString).length),
                withTemplate: ""
            )
            line = sdhParenRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: (line as NSString).length),
                withTemplate: ""
            )

            // Strip UPPERCASE SPEAKER: prefix while preserving optional leading dialogue dash
            line = speakerPrefixRegex.stringByReplacingMatches(
                in: line,
                range: NSRange(location: 0, length: (line as NSString).length),
                withTemplate: "$1"
            )

            // Collapse repeated horizontal spaces
            let cleaned = line
                .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)

            // Drop dangling dash-only lines left behind after stripping "[sighs]"
            let withoutTags = cleaned
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if withoutTags.isEmpty || withoutTags == "-" || withoutTags == "–" || withoutTags == "—" {
                continue
            }
            keptLines.append(cleaned)
        }

        return keptLines.joined(separator: "\n")
    }

    private static func parseStyledSpans(_ input: String) -> [FormattedSubtitleSpan] {
        let ns = input as NSString
        let matches = htmlTokenRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty {
            let normalized = collapseWhitespacePerLine(input)
            return normalized.isEmpty ? [] : [FormattedSubtitleSpan(text: normalized)]
        }

        var boldDepth = 0
        var italicDepth = 0
        var underlineDepth = 0
        var cursor = 0
        var spans: [FormattedSubtitleSpan] = []

        func appendChunk(_ chunk: String) {
            guard !chunk.isEmpty else { return }
            let span = FormattedSubtitleSpan(
                text: chunk,
                isBold: boldDepth > 0,
                isItalic: italicDepth > 0,
                isUnderlined: underlineDepth > 0
            )
            if let last = spans.last,
               last.isBold == span.isBold,
               last.isItalic == span.isItalic,
               last.isUnderlined == span.isUnderlined {
                spans[spans.count - 1] = FormattedSubtitleSpan(
                    text: last.text + span.text,
                    isBold: last.isBold,
                    isItalic: last.isItalic,
                    isUnderlined: last.isUnderlined
                )
            } else {
                spans.append(span)
            }
        }

        for match in matches {
            let matchRange = match.range
            if matchRange.location > cursor {
                let slice = ns.substring(with: NSRange(location: cursor, length: matchRange.location - cursor))
                appendChunk(slice)
            }
            let isClosing = ns.substring(with: match.range(at: 1)) == "/"
            let tag = ns.substring(with: match.range(at: 2)).lowercased()
            switch tag {
            case "b", "strong":
                boldDepth = isClosing ? max(0, boldDepth - 1) : boldDepth + 1
            case "i", "em":
                italicDepth = isClosing ? max(0, italicDepth - 1) : italicDepth + 1
            case "u":
                underlineDepth = isClosing ? max(0, underlineDepth - 1) : underlineDepth + 1
            default:
                break
            }
            cursor = matchRange.location + matchRange.length
        }

        if cursor < ns.length {
            appendChunk(ns.substring(from: cursor))
        }

        return spans
    }

    private static func collapseWhitespacePerLine(_ text: String) -> String {
        text
            .components(separatedBy: "\n")
            .map { line in
                line
                    .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func trimLeadingAndTrailingWhitespace(_ spans: [FormattedSubtitleSpan]) -> [FormattedSubtitleSpan] {
        var result = spans
        while let first = result.first {
            let trimmed = first.text.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            if trimmed.isEmpty {
                result.removeFirst()
            } else {
                result[0] = FormattedSubtitleSpan(
                    text: String(trimmed),
                    isBold: first.isBold,
                    isItalic: first.isItalic,
                    isUnderlined: first.isUnderlined
                )
                break
            }
        }
        while let last = result.last {
            var s = last.text
            while let ch = s.last, ch == " " || ch == "\t" || ch == "\n" {
                s.removeLast()
            }
            if s.isEmpty {
                result.removeLast()
            } else {
                result[result.count - 1] = FormattedSubtitleSpan(
                    text: s,
                    isBold: last.isBold,
                    isItalic: last.isItalic,
                    isUnderlined: last.isUnderlined
                )
                break
            }
        }
        return result
    }
}

/// Thread-safe bounded LRU cache for translated subtitle cues.
public final class SubtitleTranslationCache: Sendable {
    private struct Storage {
        var values: [String: String] = [:]
        var recencyOrder: [String] = []
    }

    private let capacity: Int
    private let storage = Mutex<Storage>(Storage())

    public init(capacity: Int = 1200) {
        self.capacity = max(16, capacity)
    }

    public nonisolated func lookup(forKey key: String) -> String? {
        storage.withLock { state in
            guard let value = state.values[key] else { return nil }
            if let idx = state.recencyOrder.firstIndex(of: key) {
                state.recencyOrder.remove(at: idx)
            }
            state.recencyOrder.append(key)
            return value
        }
    }

    public nonisolated func store(_ value: String, forKey key: String) {
        storage.withLock { state in
            state.values[key] = value
            if let idx = state.recencyOrder.firstIndex(of: key) {
                state.recencyOrder.remove(at: idx)
            }
            state.recencyOrder.append(key)
            while state.recencyOrder.count > capacity {
                let evicted = state.recencyOrder.removeFirst()
                state.values.removeValue(forKey: evicted)
            }
        }
    }

    public nonisolated func clear() {
        storage.withLock { state in
            state.values.removeAll(keepingCapacity: false)
            state.recencyOrder.removeAll(keepingCapacity: false)
        }
    }

    public nonisolated var count: Int {
        storage.withLock { $0.values.count }
    }
}
