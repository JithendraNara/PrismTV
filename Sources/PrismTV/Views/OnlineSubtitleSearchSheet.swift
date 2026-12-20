import StalkerKit
import SwiftUI

/// Zero-API-key Online Subtitle Search & 1-Click Loader Sheet.
/// Resolves title/year via IMDb public suggestions and loads direct UTF-8 `.srt` tracks
/// from OpenSubtitles v3 directly into `PlayerController`.
struct OnlineSubtitleSearchSheet: View {
    let app: AppModel

    @Environment(\.dismiss) private var dismiss

    @State private var queryText: String = ""
    @State private var yearText: String = ""
    @State private var isSeriesMode: Bool = false
    @State private var seasonNumber: Int = 1
    @State private var episodeNumber: Int = 1
    @State private var selectedLanguageFilter: String = "en"

    @State private var imdbMatches: [IMDbTitleMatch] = []
    @State private var selectedIMDbID: String? = nil
    @State private var subtitleHits: [OnlineSubtitleHit] = []
    @State private var isSearchingTitles: Bool = false
    @State private var isLoadingSubtitles: Bool = false
    @State private var downloadingHitID: String? = nil
    @State private var errorMessage: String? = nil

    private let languageOptions: [(code: String, label: String)] = [
        ("en", "English"),
        ("hi", "Hindi"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("ar", "Arabic"),
        ("te", "Telugu"),
        ("ta", "Tamil"),
        ("de", "German"),
        ("all", "All"),
    ]

    private var filteredHits: [OnlineSubtitleHit] {
        subtitleHits.filter { hit in
            OnlineSubtitleService.matchesLanguageFilter(code: hit.languageCode, filter: selectedLanguageFilter)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "captions.bubble.fill")
                    .font(.title3)
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Online Subtitles")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Zero-key OpenSubtitles v3 & IMDb lookup")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill") {
                    dismiss()
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.75))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider().overlay { Color.white.opacity(0.10) }

            // Search Controls
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                        TextField("Movie or series title...", text: $queryText)
                            .textFieldStyle(.plain)
                            .foregroundStyle(.white)
                            .onSubmit {
                                Task { await performTitleSearch() }
                            }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    }

                    TextField("Year", text: $yearText)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.white)
                        .frame(width: 58)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                        }

                    Picker("Type", selection: $isSeriesMode) {
                        Text("Movie").tag(false)
                        Text("Series").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 126)

                    Button("Search") {
                        Task { await performTitleSearch() }
                    }
                    .prismGlassButton(prominent: true)
                    .disabled(queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearchingTitles)
                }

                if isSeriesMode {
                    HStack(spacing: 14) {
                        Stepper("Season \(seasonNumber)", value: $seasonNumber, in: 1...60)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.86))
                        Stepper("Episode \(episodeNumber)", value: $episodeNumber, in: 1...500)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.86))
                        Spacer()
                        if let imdb = selectedIMDbID {
                            Button("Reload Episode Subs") {
                                Task { await loadSubtitles(for: imdb) }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.cyan)
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Language Filter Chips
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(languageOptions, id: \.code) { lang in
                            let active = selectedLanguageFilter == lang.code
                            Button(lang.label) {
                                selectedLanguageFilter = lang.code
                            }
                            .font(.caption2.weight(active ? .bold : .medium))
                            .foregroundStyle(active ? .black : .white.opacity(0.76))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background {
                                Capsule().fill(active ? Color.cyan : Color.white.opacity(0.08))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)

                // IMDb Match Selector Pills
                if !imdbMatches.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            Text("MATCH:")
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.45))

                            ForEach(imdbMatches) { match in
                                let selected = match.imdbID == selectedIMDbID
                                Button {
                                    selectedIMDbID = match.imdbID
                                    isSeriesMode = match.isSeries
                                    Task { await loadSubtitles(for: match.imdbID) }
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(match.title)
                                            .lineLimit(1)
                                        if let y = match.year {
                                            Text("(\(y))")
                                                .foregroundStyle(selected ? .white.opacity(0.8) : .white.opacity(0.5))
                                        }
                                    }
                                    .font(.caption2.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4.5)
                                    .background {
                                        Capsule().fill(selected ? Color.accentColor.opacity(0.72) : Color.white.opacity(0.07))
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider().overlay { Color.white.opacity(0.10) }

            // Subtitle Results List
            Group {
                if let errorMessage {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if isSearchingTitles || isLoadingSubtitles {
                    VStack(spacing: 10) {
                        ProgressView().tint(.cyan)
                        Text(isSearchingTitles ? "Resolving IMDb title..." : "Fetching subtitles...")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredHits.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "captions.bubble")
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.35))
                        Text(subtitleHits.isEmpty ? "No Subtitles Found Yet" : "No \(OnlineSubtitleService.languageDisplayName(for: selectedLanguageFilter)) Subtitles")
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.85))
                        Text(subtitleHits.isEmpty ? "Try shortening the title or toggling Movie / Series." : "Switch the language chip to All to view \(subtitleHits.count) available tracks.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.52))
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredHits.prefix(40)) { hit in
                                let isDownloading = downloadingHitID == hit.id
                                HStack(spacing: 10) {
                                    Text(hit.languageName)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.cyan)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background { Capsule().fill(Color.cyan.opacity(0.16)) }
                                        .frame(width: 72)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(hit.fileName)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if hit.releaseName != hit.fileName {
                                            Text(hit.releaseName)
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.52))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 6)

                                    Button {
                                        Task { await downloadAndAttach(hit) }
                                    } label: {
                                        if isDownloading {
                                            ProgressView().controlSize(.mini).tint(.white)
                                        } else {
                                            Text("Load")
                                                .font(.caption.weight(.semibold))
                                        }
                                    }
                                    .prismGlassButton(prominent: true)
                                    .controlSize(.small)
                                    .disabled(downloadingHitID != nil)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.white.opacity(0.045))
                                }
                            }
                        }
                        .padding(14)
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                }
            }
        }
        .frame(width: 620, height: 500)
        .background(Color(red: 0.055, green: 0.063, blue: 0.086))
        .environment(\.colorScheme, .dark)
        .task {
            prefillFromActiveMedia()
            if !queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await performTitleSearch()
            }
        }
    }

    private func prefillFromActiveMedia() {
        let prefLang = app.preferences.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !prefLang.isEmpty, languageOptions.contains(where: { $0.code == prefLang }) {
            selectedLanguageFilter = prefLang
        }

        if let item = app.player.currentItem {
            switch item {
            case .movie(let vod):
                queryText = OnlineSubtitleService.cleanMediaQuery(vod.name)
                yearText = vod.year ?? ""
                isSeriesMode = false
            case .episode(let ep, let series):
                queryText = OnlineSubtitleService.cleanMediaQuery(series.name)
                yearText = series.year ?? ""
                isSeriesMode = true
                seasonNumber = max(1, ep.seasonNumber)
                episodeNumber = max(1, ep.episodeNumber)
            case .channel(let ch):
                let prog = app.currentProgram(for: ch.id)?.title
                queryText = OnlineSubtitleService.cleanMediaQuery(prog ?? ch.name)
                isSeriesMode = false
            case .catchup(let prog, _):
                queryText = OnlineSubtitleService.cleanMediaQuery(prog.title)
                isSeriesMode = false
            }
        } else if let vod = app.selectedVODForDetail {
            queryText = OnlineSubtitleService.cleanMediaQuery(vod.name)
            yearText = vod.year ?? ""
            isSeriesMode = vod.actsAsSeries
        }
    }

    private func performTitleSearch() async {
        let q = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        errorMessage = nil
        isSearchingTitles = true
        let matches = await app.onlineSubtitleService.resolveIMDbMatches(
            query: q,
            year: yearText.nilIfBlank,
            preferSeries: isSeriesMode
        )
        isSearchingTitles = false
        imdbMatches = matches
        if let first = matches.first {
            selectedIMDbID = first.imdbID
            await loadSubtitles(for: first.imdbID)
        } else {
            selectedIMDbID = nil
            subtitleHits = []
        }
    }

    private func loadSubtitles(for imdbID: String) async {
        errorMessage = nil
        isLoadingSubtitles = true
        let hits = await app.onlineSubtitleService.searchSubtitles(
            imdbID: imdbID,
            isSeries: isSeriesMode,
            season: isSeriesMode ? seasonNumber : nil,
            episode: isSeriesMode ? episodeNumber : nil,
            preferredLanguage: selectedLanguageFilter == "all" ? "en" : selectedLanguageFilter
        )
        isLoadingSubtitles = false
        subtitleHits = hits
    }

    private func downloadAndAttach(_ hit: OnlineSubtitleHit) async {
        downloadingHitID = hit.id
        errorMessage = nil
        defer { downloadingHitID = nil }
        do {
            let localURL = try await app.onlineSubtitleService.downloadSubtitleFile(hit)
            await app.attachAndPersistExternalSubtitle(from: localURL)
            if app.player.currentItem != nil {
                app.player.flashOSD(
                    symbol: "captions.bubble.fill",
                    title: "Subtitle Loaded (\(hit.languageName))",
                    subtitle: hit.fileName
                )
            }
            dismiss()
        } catch {
            errorMessage = "Could not download subtitle: \(error.localizedDescription)"
        }
    }
}
