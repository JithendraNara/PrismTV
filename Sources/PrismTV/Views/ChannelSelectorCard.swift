import StalkerKit
import SwiftUI

struct ChannelSelectorCard: View {
    let number: Int
    let name: String
    let logoURL: String?
    let badge: ChannelQualityBadge?
    let health: ChannelHealthRecord?
    let serverCount: Int
    let supportsCatchup: Bool
    let nowTitle: String?
    let nowProgress: Double?
    let isPlaying: Bool
    let isFavorite: Bool
    let variants: [ChannelVariant]
    let activeChannelID: String?
    let onSelectVariant: (StalkerChannel) -> Void
    let onPlay: () -> Void
    let onToggleFavorite: () -> Void
    var onPlayWorkingSibling: (() -> Void)? = nil

    @State private var isHovered: Bool = false

    private var healthColor: Color {
        health?.status.indicatorColor ?? .clear
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack(alignment: .topTrailing) {
                CachedArtworkView(
                    urlString: logoURL,
                    fallbackText: name,
                    fallbackSymbol: "tv",
                    maxPixelSize: 96
                )
                .frame(width: 44, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .background {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.065))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isPlaying ? Color.cyan.opacity(0.62) : Color.white.opacity(0.09),
                            lineWidth: isPlaying ? 1.0 : 0.65
                        )
                }

                if health != nil {
                    Circle()
                        .fill(healthColor)
                        .frame(width: 7, height: 7)
                        .overlay {
                            Circle().strokeBorder(Color(red: 0.06, green: 0.07, blue: 0.09), lineWidth: 1.2)
                        }
                        .offset(x: 2, y: -2)
                }
            }
            .fixedSize()

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 6) {
                    if isPlaying {
                        Circle()
                            .fill(Color.cyan)
                            .frame(width: 6, height: 6)
                    }

                    Text(name)
                        .font(.system(size: 13.5, weight: isPlaying ? .bold : .semibold))
                        .foregroundStyle(
                            health?.status == .offline
                                ? Color.white.opacity(0.45)
                                : (isPlaying ? Color.white : Color.white.opacity(0.92))
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)

                    Spacer(minLength: 4)

                    Button(
                        isFavorite ? "Remove Favorite" : "Favorite",
                        systemImage: isFavorite ? "star.fill" : "star"
                    ) {
                        onToggleFavorite()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(isFavorite ? .yellow : .white.opacity(0.48))
                    .opacity((isFavorite || isPlaying) ? 1.0 : (isHovered ? 0.65 : 0.0))
                    .allowsHitTesting(isFavorite || isPlaying || isHovered)
                }

                HStack(spacing: 5) {
                    Text("#\(number)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.42))
                        .fixedSize(horizontal: true, vertical: false)

                    if !variants.isEmpty {
                        ForEach(variants.prefix(4)) { variant in
                            let isThisActive = activeChannelID == variant.channel.id
                            let isOffline = variant.healthStatus == .offline
                            Button {
                                onSelectVariant(variant.channel)
                            } label: {
                                QualityBadgePill(
                                    badge: ChannelQualityBadge(label: variant.badgeLabel, isVerified: variant.isMeasured),
                                    isActive: isThisActive,
                                    dimmed: isOffline
                                )
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                            .help("\(variant.channel.name) (#\(variant.channel.number))\(variant.isMeasured ? "" : " · quality per name, not measured")")
                        }
                    } else if let badge {
                        QualityBadgePill(badge: badge)
                    }

                    if let health {
                        if health.status == .offline {
                            Text("Offline")
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.red)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background { Capsule().fill(Color.red.opacity(0.16)) }
                                .fixedSize(horizontal: true, vertical: false)

                            if let onPlayWorkingSibling {
                                Button {
                                    onPlayWorkingSibling()
                                } label: {
                                    Text("Try Sibling")
                                        .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                        .foregroundStyle(.cyan)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background { Capsule().fill(Color.cyan.opacity(0.16)) }
                                }
                                .buttonStyle(.plain)
                                .fixedSize(horizontal: true, vertical: false)
                                .help("Switch to a working sibling feed for this channel")
                            }
                        } else if let ms = health.latencyMs, ms > 0 {
                            Text("\(ms)ms")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(health.status == .degraded ? .orange : .white.opacity(0.46))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    if serverCount > 1 {
                        Text("\(serverCount) srv")
                            .font(.system(size: 8.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.54))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background { Capsule().fill(Color.white.opacity(0.07)) }
                            .fixedSize(horizontal: true, vertical: false)
                            .help("\(serverCount) stream server mirrors available")
                    }

                    if supportsCatchup {
                        Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.48))
                            .help("Catch-Up Archive Supported")
                    }

                    Spacer(minLength: 0)

                    if isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.cyan)
                    }
                }

                if let nowTitle, !nowTitle.isEmpty {
                    Text(nowTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isPlaying ? .white.opacity(0.76) : .white.opacity(0.54))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let nowProgress {
                        let frac = min(max(nowProgress, 0), 1)
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(isPlaying ? Color.cyan : Color.accentColor.opacity(0.85))
                                .scaleEffect(x: max(0.02, frac), y: 1, anchor: .leading)
                        }
                        .frame(height: 2.5)
                        .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(cardFill)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: isPlaying ? 1.0 : 0.65)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onPlay)
    }

    private var cardFill: Color {
        if isPlaying {
            return Color.accentColor.opacity(0.24)
        }
        if isHovered {
            return Color.white.opacity(0.06)
        }
        return Color.white.opacity(0.025)
    }

    private var cardBorder: Color {
        if isPlaying { return Color.cyan.opacity(0.52) }
        if isHovered { return Color.white.opacity(0.12) }
        return Color.white.opacity(0.05)
    }
}
