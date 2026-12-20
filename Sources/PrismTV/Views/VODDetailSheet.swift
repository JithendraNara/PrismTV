import AppKit
import PrismTVCore
import StalkerKit
import SwiftUI

struct VODDetailSheet: View {
    let app: AppModel
    let item: StalkerVODItem

    @Environment(\.dismiss) private var dismiss

    @State private var detailedItem: StalkerVODItem?
    @State private var tmdbMeta: TMDBMetadata?
    @State private var seasons: [StalkerSeason] = []
    @State private var selectedSeasonID: String = ""
    @State private var episodes: [StalkerEpisode] = []
    @State private var movieFiles: [StalkerMediaFile] = []
    @State private var selectedMovieFileID: String?
    @State private var isLoadingSeasons: Bool = false
    @State private var isLoadingEpisodes: Bool = false
    @State private var loadError: String?
    @State private var isPrewarmed: Bool = false
    @State private var showOnlineSubtitleSheet: Bool = false

    private var displayItem: StalkerVODItem {
        detailedItem ?? item
    }

    private var effectiveBackdropURL: String? {
        tmdbMeta?.backdropURL ?? displayItem.backdropURL ?? effectivePosterURL
    }

    private var effectivePosterURL: String? {
        displayItem.posterURL?.nilIfBlank ?? tmdbMeta?.posterURL
    }

    private var effectiveOverview: String {
        displayItem.description.nilIfBlank ?? tmdbMeta?.overview ?? ""
    }

    private var effectiveYear: String? {
        displayItem.year?.nilIfBlank ?? tmdbMeta?.year
    }

    private var effectiveRating: String? {
        displayItem.effectiveRating?.nilIfBlank ?? StalkerVODItem.formatRating(tmdbMeta?.rating)
    }

    private var effectiveGenres: String? {
        displayItem.genres?.nilIfBlank ?? tmdbMeta?.genres
    }

    private var effectiveDirector: String? {
        displayItem.director?.nilIfBlank ?? tmdbMeta?.director
    }

    private var effectiveCast: String? {
        displayItem.actors?.nilIfBlank ?? tmdbMeta?.cast
    }

    private var metadataSourceBadge: String? {
        guard let meta = tmdbMeta else { return nil }
        return meta.tmdbID == 0 ? "IMDb" : "TMDB"
    }

    private var inferredQualityBadges: [String] {
        let combined = "\(displayItem.name) \(selectedMovieFile?.name ?? "")".uppercased()
        var tags: [String] = []
        if combined.contains("4K") || combined.contains("UHD") || combined.contains("2160") {
            tags.append("4K UHD")
        }
        if combined.contains("DOLBY VISION") || combined.contains("HDR") {
            tags.append("HDR")
        }
        if combined.contains("HEVC") || combined.contains("H265") || combined.contains("X265") {
            tags.append("HEVC")
        }
        return tags
    }

    private var trailerURL: URL? {
        tmdbMeta?.trailerURL.flatMap { URL(string: $0) }
    }

    private var selectedMovieFile: StalkerMediaFile? {
        if let id = selectedMovieFileID, let match = movieFiles.first(where: { $0.id == id }) {
            return match
        }
        return movieFiles.first
    }

    private var savedMovieProgress: WatchProgress? {
        app.savedProgress(kind: item.sourceKind, itemID: item.id)
    }

    private var smartResumeEpisode: (episode: StalkerEpisode, progress: WatchProgress?)? {
        guard !episodes.isEmpty else { return nil }
        let withProgress: [(StalkerEpisode, WatchProgress)] = episodes.compactMap { ep in
            guard let p = app.savedProgress(kind: .series, itemID: ep.id),
                  p.positionSeconds > 10 else { return nil }
            return (ep, p)
        }
        if let latestUnfinished = withProgress
            .filter({ !$0.1.isCompleted })
            .max(by: { $0.1.updatedAt < $1.1.updatedAt }) {
            return (latestUnfinished.0, latestUnfinished.1)
        }
        if let latestCompleted = withProgress
            .max(by: { $0.1.updatedAt < $1.1.updatedAt }),
           let idx = episodes.firstIndex(where: { $0.id == latestCompleted.0.id }),
           idx + 1 < episodes.count,
           let next = episodes[(idx + 1)...].first(where: { !app.isEpisodeKnownUnavailable($0) }) {
            return (next, nil)
        }
        return (episodes.first(where: { !app.isEpisodeKnownUnavailable($0) }) ?? episodes[0], nil)
    }

    private var unavailableEpisodeCount: Int {
        episodes.reduce(0) { $0 + (app.isEpisodeKnownUnavailable($1) ? 1 : 0) }
    }

    private var isCheckingAnyEpisode: Bool {
        episodes.contains { app.isCheckingEpisodeAvailability($0) }
    }

    private var episodeAvailabilityTaskID: String {
        "\(selectedSeasonID)|\(episodes.count)|\(episodes.first?.id ?? "")"
    }

    private var isFavorite: Bool {
        app.isFavorite(kind: item.sourceKind, itemID: item.id)
    }

    private var isInWatchlist: Bool {
        app.isInWatchlist(kind: item.sourceKind, itemID: item.id)
    }

    private var isMovieWatched: Bool {
        app.isWatched(kind: item.sourceKind, itemID: item.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroHeader

                if !effectiveOverview.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Text("Overview")
                                .font(.headline)
                                .foregroundStyle(.white)
                            if let src = metadataSourceBadge {
                                Text(src)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.cyan)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.cyan.opacity(0.16), in: .capsule)
                            }
                        }
                        Text(effectiveOverview)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.76))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)
                }

                if effectiveDirector != nil || effectiveCast != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        if let director = effectiveDirector {
                            HStack(alignment: .top, spacing: 8) {
                                Text("Director")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.52))
                                    .frame(width: 72, alignment: .leading)
                                Text(director)
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.88))
                            }
                        }
                        if let actors = effectiveCast {
                            HStack(alignment: .top, spacing: 8) {
                                Text("Cast")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.52))
                                    .frame(width: 72, alignment: .leading)
                                Text(actors)
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.88))
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    }
                    .padding(.horizontal, 24)
                }

                if item.actsAsSeries {
                    seriesBrowserSection
                        .padding(.horizontal, 24)
                        .task(id: episodeAvailabilityTaskID) {
                            guard !episodes.isEmpty, !isLoadingEpisodes else { return }
                            // Let the sheet settle before opening provider connections.
                            try? await Task.sleep(for: .milliseconds(600))
                            guard !Task.isCancelled else { return }
                            await app.checkEpisodeAvailability(episodes)
                        }
                }
            }
            .padding(.bottom, 28)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Color(red: 0.05, green: 0.06, blue: 0.095))
        .environment(\.colorScheme, .dark)
        .frame(minWidth: 700, idealWidth: 800, minHeight: 560, idealHeight: 700)
        .overlay(alignment: .topTrailing) {
            Button("Close", systemImage: "xmark.circle.fill") {
                dismiss()
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .padding(16)
        }
        .sheet(isPresented: $showOnlineSubtitleSheet) {
            OnlineSubtitleSearchSheet(app: app)
        }
        .task {
            async let detailTask = app.loadVODDetail(for: item)
            async let tmdbTask = app.enrichVODWithTMDB(item)
            if item.actsAsSeries {
                await fetchSeasons()
            } else {
                let files = await app.loadVODFiles(for: item)
                movieFiles = files
                selectedMovieFileID = files.first?.id
            }
            detailedItem = await detailTask
            tmdbMeta = await tmdbTask

            // Pre-buffer opening bytes of direct VOD movies so pressing Play starts instantaneously.
            if !item.actsAsSeries {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                isPrewarmed = await app.prewarmVODMovie(detailedItem ?? item, file: selectedMovieFile)
            }
        }
    }

    private var heroHeader: some View {
        ZStack(alignment: .bottomLeading) {
            CachedArtworkView(
                urlString: effectiveBackdropURL,
                fallbackText: displayItem.name,
                fallbackSymbol: displayItem.actsAsSeries ? "play.square.stack" : "film",
                contentMode: .fill,
                maxPixelSize: 360
            )
            .frame(height: 306)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.42), location: 0.0),
                        .init(color: Color(red: 0.05, green: 0.06, blue: 0.095).opacity(0.80), location: 0.62),
                        .init(color: Color(red: 0.05, green: 0.06, blue: 0.095), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            HStack(alignment: .bottom, spacing: 20) {
                CachedArtworkView(
                    urlString: effectivePosterURL,
                    fallbackText: displayItem.name,
                    fallbackSymbol: "film",
                    contentMode: .fill,
                    maxPixelSize: 300
                )
                .frame(width: 146, height: 218)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(displayItem.name)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    HStack(spacing: 7) {
                        ForEach(inferredQualityBadges, id: \.self) { q in
                            Text(q)
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.cyan)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.20), in: .capsule)
                        }
                        if let year = effectiveYear {
                            metaBadge(year)
                        }
                        if let rating = effectiveRating {
                            metaBadge("★ \(rating)")
                        }
                        if let mins = displayItem.durationMinutes, mins > 0 {
                            metaBadge("\(mins) min")
                        }
                        if let genres = effectiveGenres {
                            metaBadge(genres)
                        }
                        if isPrewarmed {
                            Label("Instant Start", systemImage: "bolt.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.22), in: .capsule)
                        }
                    }

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if !item.actsAsSeries {
                                if let saved = savedMovieProgress, !saved.isCompleted, saved.positionSeconds > 10 {
                                    Button("Resume \(TimeFormatting.playbackTime(saved.positionSeconds))", systemImage: "play.fill") {
                                        dismiss()
                                        app.playMovie(item, file: selectedMovieFile, resumeFrom: saved.positionSeconds)
                                    }
                                    .prismGlassButton(prominent: true)

                                    Button("Start Over", systemImage: "arrow.counterclockwise") {
                                        dismiss()
                                        app.playMovie(item, file: selectedMovieFile, resumeFrom: 0)
                                    }
                                    .prismGlassButton()
                                } else {
                                    Button("Play Movie", systemImage: "play.fill") {
                                        dismiss()
                                        app.playMovie(item, file: selectedMovieFile)
                                    }
                                    .prismGlassButton(prominent: true)
                                }

                                if movieFiles.count > 1 {
                                    Menu {
                                        ForEach(movieFiles) { file in
                                            Button {
                                                selectedMovieFileID = file.id
                                            } label: {
                                                if file.id == selectedMovieFile?.id {
                                                    Label(file.name, systemImage: "checkmark")
                                                } else {
                                                    Text(file.name)
                                                }
                                            }
                                        }
                                    } label: {
                                        Text("\(selectedMovieFile?.name ?? "Version") \(Image(systemName: "chevron.down"))")
                                            .lineLimit(1)
                                    }
                                    .menuStyle(.button)
                                    .buttonStyle(.glass)
                                    .menuIndicator(.hidden)
                                    .foregroundStyle(.white)
                                }
                            } else if let target = smartResumeEpisode {
                                let ep = target.episode
                                let label = target.progress != nil
                                    ? "Resume S\(ep.seasonNumber)E\(ep.episodeNumber)"
                                    : "Play S\(ep.seasonNumber)E\(ep.episodeNumber)"
                                Button(label, systemImage: "play.fill") {
                                    dismiss()
                                    app.playEpisode(
                                        ep,
                                        series: displayItem,
                                        siblings: episodes,
                                        resumeFrom: target.progress?.positionSeconds
                                    )
                                }
                                .prismGlassButton(prominent: true)
                            }

                            Button("Subtitles", systemImage: "globe.americas.fill") {
                                showOnlineSubtitleSheet = true
                            }
                            .prismGlassButton()
                            .help("Search zero-key OpenSubtitles v3 tracks for this title")

                            if let trailer = trailerURL {
                                Button("Trailer", systemImage: "play.rectangle.on.rectangle") {
                                    NSWorkspace.shared.open(trailer)
                                }
                                .prismGlassButton()
                            }

                            Button(
                                isInWatchlist ? "In My List" : "My List",
                                systemImage: isInWatchlist ? "bookmark.fill" : "bookmark"
                            ) {
                                app.toggleWatchlist(vod: displayItem)
                            }
                            .prismGlassButton()

                            if !item.actsAsSeries {
                                Button(
                                    isMovieWatched ? "Watched" : "Mark Watched",
                                    systemImage: isMovieWatched ? "checkmark.circle.fill" : "checkmark.circle"
                                ) {
                                    app.setWatched(vod: displayItem, watched: !isMovieWatched)
                                }
                                .prismGlassButton()
                            }

                            Button(
                                isFavorite ? "Favorited" : "Favorite",
                                systemImage: isFavorite ? "heart.fill" : "heart"
                            ) {
                                app.toggleFavorite(vod: displayItem)
                            }
                            .prismGlassButton()
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
        }
    }

    private func metaBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.15), in: .capsule)
    }

    private var seriesBrowserSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(episodes.isEmpty ? "Episodes" : "Episodes (\(episodes.count))")
                    .font(.headline)
                    .foregroundStyle(.white)
                if !episodes.isEmpty {
                    let watchedCount = app.watchedEpisodeCount(in: episodes)
                    Text("\(watchedCount)/\(episodes.count) watched")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(watchedCount == episodes.count ? .green : .white.opacity(0.72))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (watchedCount == episodes.count ? Color.green.opacity(0.20) : Color.white.opacity(0.10)),
                            in: .capsule
                        )
                    Button(watchedCount == episodes.count ? "Reset Season" : "Mark Season Watched") {
                        app.setSeasonWatched(episodes: episodes, series: displayItem, watched: watchedCount < episodes.count)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if unavailableEpisodeCount > 0 {
                        Text("\(unavailableEpisodeCount) unavailable")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.16), in: .capsule)
                            .help("The provider answered HTTP 404 for every link of these episodes")
                    }

                    Button {
                        let snapshot = episodes
                        Task { await app.checkEpisodeAvailability(snapshot, userInitiated: true) }
                    } label: {
                        if isCheckingAnyEpisode {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Check Links", systemImage: "checkmark.shield")
                                .labelStyle(.iconOnly)
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isCheckingAnyEpisode)
                    .accessibilityLabel("Check Episode Links")
                    .help(isCheckingAnyEpisode ? "Checking episode links..." : "Check which episodes the provider can actually stream")
                }
                Spacer()
                if !seasons.isEmpty {
                    Picker("Season", selection: $selectedSeasonID) {
                        ForEach(seasons) { season in
                            Text(season.name).tag(season.id)
                        }
                    }
                    .frame(width: 200)
                    .onChange(of: selectedSeasonID) { _, newID in
                        guard !isLoadingSeasons,
                              let season = seasons.first(where: { $0.id == newID }) else { return }
                        Task { await fetchEpisodes(for: season) }
                    }
                }
            }

            if let loadError {
                Text(loadError)
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if isLoadingSeasons || isLoadingEpisodes {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Loading episodes...")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(.vertical, 16)
            } else if episodes.isEmpty {
                Text("No episodes reported by the portal for this season.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(episodes) { ep in
                        let epProgress = app.savedProgress(kind: .series, itemID: ep.id)
                        let epWatched = app.isWatched(kind: .series, itemID: ep.id)
                        let availability = app.episodeAvailability(for: ep)
                        let isUnavailable = availability?.status == .unavailable
                        let isChecking = app.isCheckingEpisodeAvailability(ep)
                        HStack(spacing: 8) {
                            Button {
                                dismiss()
                                app.playEpisode(ep, series: displayItem, siblings: episodes)
                            } label: {
                                HStack(spacing: 12) {
                                    Text("E\(ep.episodeNumber)")
                                        .font(.callout.monospacedDigit().weight(.bold))
                                        .foregroundStyle(.cyan)
                                        .frame(width: 40)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ep.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if !ep.description.isEmpty {
                                            Text(ep.description)
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.58))
                                                .lineLimit(2)
                                        }
                                        if let epProgress, epProgress.progressFraction > 0.02 && !epWatched {
                                            ProgressView(value: epProgress.progressFraction)
                                                .controlSize(.mini)
                                                .tint(.accentColor)
                                        }
                                    }

                                    Spacer()

                                    if isChecking {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .help("Checking this episode's link...")
                                    } else if isUnavailable {
                                        Text("Unavailable")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.orange.opacity(0.16), in: .capsule)
                                            .help(availability?.detail ?? "The provider answered HTTP 404 for this episode")
                                    }

                                    if let mins = ep.durationMinutes, mins > 0 {
                                        Text("\(mins)m")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.52))
                                    }

                                    Image(systemName: isUnavailable ? "exclamationmark.circle" : "play.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(isUnavailable ? Color.orange.opacity(0.8) : Color.accentColor)
                                }
                                .opacity(isUnavailable ? 0.55 : 1)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                app.setEpisodeWatched(ep, series: displayItem, watched: !epWatched)
                            } label: {
                                Image(systemName: epWatched ? "checkmark.circle.fill" : "checkmark.circle")
                                    .font(.title3)
                                    .foregroundStyle(epWatched ? .green : .white.opacity(0.4))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(epWatched ? "Mark \(ep.name) Unwatched" : "Mark \(ep.name) Watched")
                            .help(epWatched ? "Mark Unwatched" : "Mark Watched")
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        }
                        .contextMenu {
                            Button("Play Episode", systemImage: "play.fill") {
                                dismiss()
                                app.playEpisode(ep, series: displayItem, siblings: episodes)
                            }
                            Button(
                                epWatched ? "Mark Unwatched" : "Mark Watched",
                                systemImage: epWatched ? "eye.slash" : "checkmark.circle"
                            ) {
                                app.setEpisodeWatched(ep, series: displayItem, watched: !epWatched)
                            }
                        }
                    }
                }
            }
        }
    }

    private func fetchSeasons() async {
        isLoadingSeasons = true
        loadError = nil
        defer { isLoadingSeasons = false }
        do {
            let loaded = try await app.loadSeasons(for: item)
            seasons = loaded
            if let first = loaded.first {
                selectedSeasonID = first.id
                await fetchEpisodes(for: first)
            }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func fetchEpisodes(for season: StalkerSeason) async {
        isLoadingEpisodes = true
        loadError = nil
        defer { isLoadingEpisodes = false }
        do {
            episodes = try await app.loadEpisodes(for: season, item: item)
        } catch {
            loadError = error.localizedDescription
        }
    }
}
