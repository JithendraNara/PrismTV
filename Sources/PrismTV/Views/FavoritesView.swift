import StalkerKit
import SwiftUI

struct FavoritesView: View {
    let app: AppModel

    @State private var filterKind: StalkerContentKind?

    private var visibleFavorites: [FavoriteItem] {
        app.favorites.filter { fav in
            guard fav.portalID == app.activePortalID else { return false }
            if let filterKind, fav.kind != filterKind { return false }
            let q = app.debouncedSearchText
            if !q.isEmpty {
                let displayTitle = fav.channel.map { app.displayName(for: $0) } ?? fav.title
                if !displayTitle.localizedCaseInsensitiveContains(q)
                    && !fav.title.localizedCaseInsensitiveContains(q) {
                    return false
                }
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    filterPill(title: "All", active: filterKind == nil) {
                        filterKind = nil
                    }
                    ForEach(StalkerContentKind.allCases, id: \.self) { kind in
                        filterPill(title: kind.displayName, active: filterKind == kind) {
                            filterKind = kind
                        }
                    }
                }

                Spacer()

                Text("\(visibleFavorites.count) saved")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(Color(red: 0.06, green: 0.07, blue: 0.11))

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)

            if visibleFavorites.isEmpty {
                ContentUnavailableView(
                    "No Favorites Yet",
                    systemImage: "star",
                    description: Text("Star channels, movies, or series to pin them here for 1-click access.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 14, alignment: .top)],
                        spacing: 14
                    ) {
                        ForEach(visibleFavorites) { fav in
                            favoriteCard(fav)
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

    private func filterPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? .white : .white.opacity(0.70))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(active ? Color.accentColor : Color.white.opacity(0.08), in: .capsule)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func favoriteCard(_ fav: FavoriteItem) -> some View {
        if let ch = fav.channel {
            let liveTitle = app.displayName(for: ch)
            let program = app.currentProgram(for: ch.id)
            let health = app.healthRecord(for: ch.id)
            let badge = app.qualityBadge(for: ch)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    CachedArtworkView(
                        urlString: ch.logo ?? fav.artworkURL,
                        fallbackText: liveTitle,
                        fallbackSymbol: ch.isRadio ? "radio" : "tv"
                    )
                    .frame(width: 56, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(liveTitle)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text("#\(ch.number)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.5))
                            if let badge {
                                QualityBadgePill(badge: badge, fontSize: 9)
                            }
                            if let ms = health?.latencyMs {
                                Text("\(ms)ms")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    Button("Remove", systemImage: "star.fill") {
                        app.removeFavorite(key: fav.itemKey)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.yellow)
                    .help("Remove from Favorites")
                }

                if let program {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(program.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.82))
                            .lineLimit(1)
                        ProgressView(value: program.progress())
                            .tint(.cyan)
                    }
                    .frame(height: 28, alignment: .center)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(ch.isRadio ? "Live Radio Station" : "Live Broadcast")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                        Capsule()
                            .fill(Color.white.opacity(0.09))
                            .frame(height: 3)
                    }
                    .frame(height: 28, alignment: .center)
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button {
                        openFavorite(fav)
                    } label: {
                        Label("Watch", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    if !ch.isRadio {
                        Button {
                            app.assignToMultiView(channel: ch, slotIndex: nil, switchToSection: true)
                        } label: {
                            Label("Multi", systemImage: "rectangle.split.2x2")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Open in Multi-View")
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 142, maxHeight: .infinity, alignment: .top)
            .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                openFavorite(fav)
            }
        } else {
            let progress = fav.vodItem.flatMap { app.savedProgress(kind: $0.sourceKind, itemID: $0.id) }
            HStack(spacing: 12) {
                CachedArtworkView(
                    urlString: fav.artworkURL,
                    fallbackText: fav.title,
                    fallbackSymbol: icon(for: fav.kind),
                    contentMode: .fill
                )
                .frame(width: 58, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(fav.kind.displayName.uppercased())
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.16), in: .capsule)
                        if let sub = fav.subtitle?.nilIfBlank {
                            Text(sub)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }

                    Text(fav.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if let progress, progress.progressFraction > 0.02 && !progress.isCompleted {
                        ProgressView(value: progress.progressFraction)
                            .tint(Color.accentColor)
                    }

                    Spacer(minLength: 0)
                }

                Spacer(minLength: 4)

                Button("Remove", systemImage: "heart.fill") {
                    app.removeFavorite(key: fav.itemKey)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.pink)
                .help("Remove from Favorites")
            }
            .padding(12)
            .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                openFavorite(fav)
            }
        }
    }

    private func openFavorite(_ fav: FavoriteItem) {
        if let ch = fav.channel {
            app.selectedSection = ch.isRadio ? .radio : .liveTV
            app.playChannel(ch)
        } else if let vod = fav.vodItem {
            app.selectedVODForDetail = vod
        }
    }

    private func icon(for kind: StalkerContentKind) -> String {
        switch kind {
        case .liveTV: return "tv"
        case .movies: return "film"
        case .series: return "play.square.stack"
        case .radio: return "radio"
        }
    }
}
