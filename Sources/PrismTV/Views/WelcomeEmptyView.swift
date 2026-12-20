import SwiftUI

struct WelcomeEmptyView: View {
    let onAddPortal: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.14),
                    Color.clear,
                    Color.indigo.opacity(0.10),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            GlassEffectContainer(spacing: 20) {
                VStack(spacing: 22) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor, Color.indigo],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 78, height: 78)
                            .shadow(color: Color.accentColor.opacity(0.35), radius: 18, y: 8)

                        Image(systemName: "play.tv.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.white)
                    }

                    VStack(spacing: 8) {
                        Text("Welcome to PrismTV")
                            .font(.largeTitle.weight(.bold))
                        Text("Native macOS IPTV player for Stalker & Ministra portals.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        featureRow(
                            icon: "network",
                            title: "Automatic Endpoint Discovery",
                            detail: "Paste /c/, /stalker_portal/c/, or /portal.php URLs with your MAG MAC address."
                        )
                        featureRow(
                            icon: "sparkles.tv",
                            title: "Hardware-Accelerated Live TV & DVR",
                            detail: "Plays MPEG-TS, HLS, MKV, HDR, Atmos, and subtitles with live pause & rewind."
                        )
                        featureRow(
                            icon: "calendar.day.timeline.left",
                            title: "Full EPG Guide, Movies & Series",
                            detail: "Browse schedules, on-demand catalogs, seasons, favorites, and resume history."
                        )
                    }
                    .padding(18)
                    .background(
                        Color.primary.opacity(0.05),
                        in: ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true)
                    )
                    .overlay {
                        ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                            .clipShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true))
                    }
                    .frame(maxWidth: 480)

                    Button("Add Stalker Portal", systemImage: "plus.circle.fill", action: onAddPortal)
                        .controlSize(.large)
                        .prismGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)

                    Text("PrismTV is a player only and includes no channels or streams. Bring your own Stalker portal URL and MAC address.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                .padding(36)
                .prismGlassCard(cornerRadius: 28)
                .containerShape(.rect(cornerRadius: 28, style: .continuous))
                .padding(32)
            }
        }
    }

    private func featureRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
