import StalkerKit
import SwiftUI

/// Isolated 1 Hz Liquid Glass stream-info chip row (`1080p`, `50 fps`, `H.264`, `HDR10`,
/// `6.2 Mbps`, `4K+`). Samples telemetry inside its own `.task` loop only while mounted and
/// updates `@State` solely when the rendered chip strings change, so open menus never flicker.
struct StreamInfoChipRow: View {
    let player: PlayerController

    @State private var chips: [String] = []

    var body: some View {
        Group {
            if chips.isEmpty {
                // Keep a mounted leaf so `.task` still fires and populates chips once ready.
                Color.clear.frame(width: 0, height: 0)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { _, chip in
                        Text(chip)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chips.joined(separator: ", "))
            }
        }
        .task(id: player.currentItem?.itemID) {
            await sampleLoop()
        }
    }

    private func sampleLoop() async {
        var smoother = BitrateSmoother()
        while !Task.isCancelled {
            let next = buildChips(smoother: &smoother)
            if next != chips {
                chips = next
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func buildChips(smoother: inout BitrateSmoother) -> [String] {
        var items: [String] = []

        if player.sourceVideoHeight > 0 {
            let h = player.sourceVideoHeight
            if h >= 2000 {
                items.append("4K")
            } else if h >= 1400 {
                items.append("1440p")
            } else if h >= 1000 {
                items.append("1080p")
            } else if h >= 700 {
                items.append("720p")
            } else {
                items.append("\(h)p")
            }
        }

        if let fps = player.sourceFrameRate, fps.isFinite, fps > 1 {
            let rounded = (fps - fps.rounded()).magnitude < 0.05
                ? String(format: "%.0f fps", fps.rounded())
                : String(format: "%.2f fps", fps)
            items.append(rounded)
        }

        if let codec = formattedCodec(player.sourceVideoCodec) {
            items.append(codec)
        }

        if let hdr = player.videoFormatBadge {
            items.append(hdr)
        }

        if let rawMbps = player.liveTelemetry?.instantBitrateMbps
            ?? player.liveTelemetry?.averageBitrateMbps
            ?? player.liveTelemetry?.networkThroughputMbps,
           rawMbps.isFinite, rawMbps > 0 {
            let smoothed = smoother.update(rawMbps * 1_000_000.0)
            if let text = BitrateSmoother.format(smoothed) {
                items.append(text)
            }
        } else if player.sourceVideoBitrate > 0 {
            let smoothed = smoother.update(Double(player.sourceVideoBitrate))
            if let text = BitrateSmoother.format(smoothed) {
                items.append(text)
            }
        } else {
            smoother.reset()
        }

        if player.isUpscaleActive {
            items.append("4K+")
        }

        return items
    }

    private func formattedCodec(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("hevc") || trimmed.contains("h265") || trimmed.contains("h.265") { return "HEVC" }
        if trimmed.contains("h264") || trimmed.contains("h.264") || trimmed.contains("avc") { return "H.264" }
        if trimmed.contains("av1") || trimmed.contains("av01") { return "AV1" }
        if trimmed.contains("vp9") { return "VP9" }
        if trimmed.contains("mpeg2") { return "MPEG-2" }
        return trimmed.uppercased()
    }
}
