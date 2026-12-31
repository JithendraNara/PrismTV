import Foundation
import StalkerKit
import Testing

struct PlayerPolishTests {
    @Test func mediaSwapperEnforcesCooldownAndReset() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var swapper = PlayerMediaSwapper(cooldown: 0.30)

        #expect(swapper.accept(at: t0) == true)
        #expect(swapper.accept(at: t0.addingTimeInterval(0.10)) == false)
        #expect(swapper.accept(at: t0.addingTimeInterval(0.29)) == false)
        #expect(swapper.accept(at: t0.addingTimeInterval(0.30)) == true)

        swapper.reset()
        #expect(swapper.accept(at: t0.addingTimeInterval(0.31)) == true)
    }

    @Test func liveTimeshiftFormattingStaysCalmAndRespectsTolerance() {
        #expect(LiveTimeshiftFormatting.isAtLiveEdge(behindLiveSeconds: 0.0) == true)
        #expect(LiveTimeshiftFormatting.isAtLiveEdge(behindLiveSeconds: 2.9) == true)
        #expect(LiveTimeshiftFormatting.isAtLiveEdge(behindLiveSeconds: 3.0) == false)

        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 2.5) == nil)
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 45) == "45 sec behind live")
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 45, compact: true) == "-45s")
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 245) == "4 min behind live")
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 245, compact: true) == "-4m")
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 3900) == "1h 5m behind live")
        #expect(LiveTimeshiftFormatting.behindLiveLabel(seconds: 3900, compact: true) == "-1h 5m")
    }

    @Test func bitrateSmootherUsesEMAAndFormatsUnits() {
        var smoother = BitrateSmoother(alpha: 0.35)
        #expect(smoother.update(nil) == nil)
        #expect(smoother.update(4_000_000) == 4_000_000)
        let second = smoother.update(6_000_000)!
        #expect(abs(second - 4_700_000) < 1.0)
        #expect(BitrateSmoother.format(6_420_000) == "6.4 Mbps")
        #expect(BitrateSmoother.format(850_400) == "850 kbps")
        #expect(BitrateSmoother.format(0) == nil)
        smoother.reset()
        #expect(smoother.currentBps == nil)
    }
}
