import Foundation

public enum TimeFormatting {
    public static func playbackTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public static func shortClock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    public static func timeRange(_ start: Date, _ end: Date) -> String {
        "\(shortClock(start)) - \(shortClock(end))"
    }
}

public enum TelemetryFormatting {
    public static func speed(_ rate: Double) -> String {
        let formatted = rate.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
        return "\(formatted)x"
    }

    public static func signedMilliseconds(_ ms: Int) -> String {
        guard ms != 0 else { return "0 ms" }
        let formatted = ms.formatted(.number.sign(strategy: .always()).grouping(.never))
        return "\(formatted) ms"
    }

    public static func signedSeconds(_ seconds: Double, decimals: Int = 2) -> String {
        let formatted = seconds.formatted(
            .number.sign(strategy: .always(includingZero: true)).precision(.fractionLength(decimals)).grouping(.never)
        )
        return "\(formatted)s"
    }

    public static func seconds(_ value: Double, decimals: Int = 1) -> String {
        let formatted = value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
        return "\(formatted)s"
    }

    public static func decimal(_ value: Double, decimals: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
    }

    public static func mbps(_ value: Double, decimals: Int = 2) -> String {
        let formatted = value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
        return "\(formatted) Mbps"
    }

    public static func fps(_ value: Double, decimals: Int = 0) -> String {
        let formatted = value.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
        return "\(formatted) fps"
    }

    public static func fpsCaps(_ value: Double) -> String {
        let formatted = value.rounded().formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(formatted) FPS"
    }

    public static func decibels(_ db: Double) -> String {
        let formatted = db.formatted(
            .number.sign(strategy: .always(includingZero: true)).precision(.fractionLength(0)).grouping(.never)
        )
        return "\(formatted) dB"
    }

    public static func ratio(_ value: Double) -> String {
        let formatted = value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
        return "\(formatted):1"
    }
}
