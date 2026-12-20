import StalkerKit
import SwiftUI

extension ChannelHealthStatus {
    /// Status dot color. `.unverified` (expired probe) renders neutral gray instead of red/green.
    var indicatorColor: Color {
        switch self {
        case .healthy: return .green
        case .degraded: return .orange
        case .offline: return .red
        case .unverified: return Color.white.opacity(0.32)
        }
    }

    var indicatorHelp: String {
        switch self {
        case .healthy: return "Stream verified working"
        case .degraded: return "Stream slow or some mirrors failing"
        case .offline: return "Stream offline at last check"
        case .unverified: return "Last check is old, status unknown"
        }
    }
}

/// Unified quality pill: measured badges are tinted (gold for 4K, cyan otherwise);
/// name-only claims render as a neutral outline so a "4K" label never looks verified.
struct QualityBadgePill: View {
    let badge: ChannelQualityBadge
    var fontSize: CGFloat = 8.5
    var isActive: Bool = false
    var dimmed: Bool = false

    private var colors: (fg: Color, bg: Color, stroke: Color) {
        if isActive {
            return (.white, Color.accentColor, .clear)
        }
        guard badge.isVerified else {
            return (Color.white.opacity(0.62), .clear, Color.white.opacity(0.28))
        }
        if badge.isUHD {
            return (Color(red: 1.0, green: 0.84, blue: 0.38), Color.orange.opacity(0.22), .clear)
        }
        return (Color.cyan, Color.cyan.opacity(0.18), .clear)
    }

    var body: some View {
        let c = colors
        HStack(spacing: 2) {
            Text(badge.label)
            if badge.overstatedClaim != nil {
                Image(systemName: "exclamationmark")
                    .font(.system(size: fontSize - 1.5, weight: .heavy))
            }
        }
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .lineLimit(1)
        .foregroundStyle(dimmed ? Color.white.opacity(0.38) : c.fg)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background { Capsule().fill(c.bg) }
        .overlay { Capsule().strokeBorder(c.stroke, lineWidth: 0.75) }
        .fixedSize(horizontal: true, vertical: false)
        .help(badge.helpText)
    }
}
