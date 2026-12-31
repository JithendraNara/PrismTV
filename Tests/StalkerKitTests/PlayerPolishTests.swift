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

    @Test func volumeCurveMapsQuadraticAndRoundTrips() {
        #expect(PlayerVolumeCurve.sliderToGain(0) == 0)
        #expect(PlayerVolumeCurve.sliderToGain(1) == 1)
        #expect(abs(PlayerVolumeCurve.sliderToGain(0.5) - 0.25) < 0.0001)
        #expect(abs(PlayerVolumeCurve.gainToSlider(PlayerVolumeCurve.sliderToGain(0.37)) - 0.37) < 0.001)
        #expect(PlayerVolumeCurve.sliderToGain(-0.5) == 0)
        #expect(PlayerVolumeCurve.sliderToGain(1.5) == 1)
    }

    @Test func introOutroPolicyMatchesIntroAndRecapChaptersOnly() {
        let chapters = [
            MediaChapterSpan(startSeconds: 0, endSeconds: 45, title: "Previously On"),
            MediaChapterSpan(startSeconds: 45, endSeconds: 130, title: "Opening Credits"),
            MediaChapterSpan(startSeconds: 130, endSeconds: 900, title: "Chapter 1"),
        ]
        #expect(IntroOutroPolicy.introSkipOffer(currentTime: 10, chapters: chapters) == IntroSkipOffer(targetSeconds: 45, label: "Skip Recap"))
        #expect(IntroOutroPolicy.introSkipOffer(currentTime: 60, chapters: chapters) == IntroSkipOffer(targetSeconds: 130, label: "Skip Intro"))
        #expect(IntroOutroPolicy.introSkipOffer(currentTime: 129, chapters: chapters) == nil)
        #expect(IntroOutroPolicy.introSkipOffer(currentTime: 200, chapters: chapters) == nil)
    }

    @Test func externalPlayerDeepLinksEncodeStreamURL() {
        let url = URL(string: "http://example.com/live/stream.m3u8?a=1&b=2")!
        let iina = ExternalPlayerApp.iina.deepLinkURL(for: url)?.absoluteString ?? ""
        let vlc = ExternalPlayerApp.vlc.deepLinkURL(for: url)?.absoluteString ?? ""
        let infuse = ExternalPlayerApp.infuse.deepLinkURL(for: url)?.absoluteString ?? ""
        #expect(iina.hasPrefix("iina://weblink?url="))
        #expect(vlc.hasPrefix("vlc-x-callback://x-callback-url/stream?url="))
        #expect(infuse.hasPrefix("infuse://x-callback-url/play?url="))
        #expect(iina.contains("%26"))
    }

    @Test func prismPreferencesLegacyJSONDecodesSurfDirectionAndVolume() throws {
        let legacy = Data(#"{"appearance":"dark"}"#.utf8)
        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: legacy)
        #expect(decoded.liveSurfDirection == .channelRocker)
        #expect(decoded.savedPlayerVolume == 1.0)
        #expect(decoded.savedPlayerMuted == false)

        var updated = decoded
        updated.liveSurfDirection = .listOrder
        updated.savedPlayerVolume = 0.65
        updated.savedPlayerMuted = true
        let rt = try JSONDecoder().decode(PrismPreferences.self, from: JSONEncoder().encode(updated))
        #expect(rt.liveSurfDirection == .listOrder)
        #expect(abs(rt.savedPlayerVolume - 0.65) < 0.0001)
        #expect(rt.savedPlayerMuted == true)
    }
}
