import Foundation

/// O(log N) binary-search lookup helpers over `startTime`-sorted EPG program arrays,
/// replacing per-row linear scans across multi-day broadcast schedules.
public enum EPGProgramIndex: Sendable {
    public static func currentProgram(
        in programs: [StalkerEPGProgram],
        at date: Date = Date()
    ) -> StalkerEPGProgram? {
        guard !programs.isEmpty else { return nil }
        if programs.count <= 8 {
            return programs.first(where: { $0.isLive(at: date) })
        }

        // Rightmost index with startTime <= date
        var lo = 0
        var hi = programs.count - 1
        var rightIdx = -1
        while lo <= hi {
            let mid = lo + (hi - lo) / 2
            if programs[mid].startTime <= date {
                rightIdx = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard rightIdx >= 0 else { return nil }

        // Probe slightly backward to preserve first-match order when long broadcasts overlap.
        let scanStart = max(0, rightIdx - 6)
        for i in scanStart...rightIdx {
            if programs[i].isLive(at: date) {
                return programs[i]
            }
        }
        return nil
    }

    public static func upcomingPrograms(
        in programs: [StalkerEPGProgram],
        at date: Date = Date(),
        limit: Int = 5
    ) -> [StalkerEPGProgram] {
        guard limit > 0, !programs.isEmpty else { return [] }
        if programs.count <= 8 {
            return Array(programs.filter { $0.endTime > date }.prefix(limit))
        }

        // First index with startTime > date
        var lo = 0
        var hi = programs.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if programs[mid].startTime <= date {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        // Step back slightly so currently live or overlapping broadcasts are included in order.
        let scanStart = max(0, lo - 6)
        var result: [StalkerEPGProgram] = []
        result.reserveCapacity(min(limit, programs.count - scanStart))
        for i in scanStart..<programs.count {
            if programs[i].endTime > date {
                result.append(programs[i])
                if result.count >= limit {
                    break
                }
            }
        }
        return result
    }

    public static func stickyLeadingInset(
        blockStartX: Double,
        blockWidth: Double,
        scrollOffsetX: Double,
        minVisibleTitleWidth: Double = 96
    ) -> Double {
        let overflow = scrollOffsetX - blockStartX
        guard overflow > 0 else { return 0 }
        return min(max(0, blockWidth - minVisibleTitleWidth), overflow)
    }
}
