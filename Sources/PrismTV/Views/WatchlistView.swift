import PrismTVCore
import StalkerKit
import SwiftUI

struct WatchlistView: View {
    @Bindable var app: AppModel

    private enum ScopeFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case movies = "Movies"
        case series = "Series"
        case unwatched = "Unwatched"
        case watched = "Watched"

        var id: String { rawValue }
    }

    @State private var scope: ScopeFilter = .all

    private var activePortalWatchlist: [WatchlistItem] {
        app.watchlist.filter { entry in
            app.activePortalID == nil || entry.portalID == app.activePortalID
        }
    }

    private var filteredItems: [WatchlistItem] {
        let query = app.debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return activePortalWatchlist.filter { item in
            if !query.isEmpty && !item.title.localizedCaseInsensitiveContains(query) {
                return false
            }
            let watched = app.isWatched(kind: item.kind, itemID: item.itemID)
            switch scope {
            case .all: return true
            case .movies: return item.kind == .movies
            case .series: return item.kind == .series
            case .unwatched: return !watched
            case .watched: return watched
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            if activePortalWatchlist.isEmpty {
                ContentUnavailableView {
                    Label("My List Is Empty", systemImage: "bookmark")
                } description: {
                    Text("Save movies and series from the catalog or detail sheet to track what you want to watch next.")
                } actions: {
                    HStack(spacing: 10) {
                        Button("Browse Movies") {
                            app.selectedSection = .movies
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Browse Series") {
                            app.selectedSection = .series
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredItems.isEmpty {
                ContentUnavailableView {
                    Label("No \(scope.rawValue) Titles", systemImage: "bookmark")
                } description: {
                    Text("Try switching filters or clearing the toolbar search field.")
                } actions: {
                    Button("Show All Saved") {
                        scope = .all
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: 18)],
                        spacing: 22
                    ) {
                        ForEach(filteredItems) { entry in
                            watchlistCard(entry)
                        }
                    }
                    .padding(20)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
        .background(Color(red: 0.04, green: 0.05, blue: 0.08))
        .environment(\.colorScheme, .dark)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(ScopeFilter.allCases) { tab in
                    let active = scope == tab
                    Button {
                        scope = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .white.opacity(0.72))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(active ? Color.accentColor : Color.white.opacity(0.08), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            Text("\(filteredItems.count) saved")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.58))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.06, green: 0.07, blue: 0.11))
    }

    private func watchlistCard(_ entry: WatchlistItem) -> some View {
        let watched = app.isWatched(kind: entry.kind, itemID: entry.itemID)
        let saved = app.savedProgress(kind: entry.kind, itemID: entry.itemID)
        let vod = resolvedVODItem(for: entry)

        return Button {
            app.selectedVODForDetail = vod
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    CachedArtworkView(
                        urlString: entry.posterURL ?? entry.backdropURL,
                        fallbackText: entry.title,
                        fallbackSymbol: entry.kind == .series ? "play.square.stack" : "film",
                        contentMode: .fill,
                        maxPixelSize: 360
                    )
                    .frame(height: 242)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                    }

                    VStack {
                        HStack {
                            Text(entry.kind == .series ? "SERIES" : "MOVIE")
                                .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.75), in: .capsule)
                            Spacer()
                            if watched {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.callout)
                                    .foregroundStyle(.green)
                                    .background(Circle().fill(Color.black.opacity(0.75)))
                            } else if let rating = entry.rating?.nilIfBlank {
                                Label(rating, systemImage: "star.fill")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.yellow)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Color.black.opacity(0.75), in: .capsule)
                            }
                        }
                        .padding(8)

                        Spacer()

                        if let saved, saved.progressFraction > 0.02 && !watched {
                            let frac = max(0.02, min(1, saved.progressFraction))
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.black.opacity(0.55))
                                Capsule().fill(Color.accentColor)
                                    .scaleEffect(x: frac, y: 1, anchor: .leading)
                            }
                            .frame(height: 3)
                            .clipShape(Capsule())
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let year = entry.year?.nilIfBlank {
                        Text(year)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.58))
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open Details", systemImage: "info.circle") {
                app.selectedVODForDetail = vod
            }
            if !vod.actsAsSeries {
                Button("Play Movie", systemImage: "play.fill") {
                    app.playMovie(vod, resumeFrom: saved?.isCompleted == true ? 0 : saved?.positionSeconds)
                }
            }
            Button(
                watched ? "Mark Unwatched" : "Mark Watched",
                systemImage: watched ? "eye.slash" : "checkmark.circle"
            ) {
                app.setWatched(vod: vod, watched: !watched)
            }
            Button("Copy Deep Link", systemImage: "link") {
                let link: PrismDeepLink = entry.kind == .series
                    ? .series(id: entry.itemID, title: entry.title, portalHint: entry.portalID.uuidString)
                    : .movie(id: entry.itemID, title: entry.title, portalHint: entry.portalID.uuidString)
                app.copyDeepLink(link)
            }
            Divider()
            Button("Remove from My List", systemImage: "bookmark.slash", role: .destructive) {
                app.removeWatchlistItem(key: entry.itemKey)
            }
        }
    }

    private func resolvedVODItem(for entry: WatchlistItem) -> StalkerVODItem {
        if let stored = entry.vodItem {
            return stored
        }
        return StalkerVODItem(
            id: entry.itemID,
            name: entry.title,
            posterURL: entry.posterURL,
            backdropURL: entry.backdropURL,
            year: entry.year,
            genres: entry.genres,
            ratingIMDB: entry.rating,
            isSeries: entry.kind == .series,
            sourceKind: entry.kind
        )
    }
}
