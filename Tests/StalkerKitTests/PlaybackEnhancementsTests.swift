import Foundation
import StalkerKit
import Testing

struct PlaybackEnhancementsTests {
    @Test func secretExtractorScrubsURLAndXtreamCredentialsWithoutRouteWords() {
        let shortURL = URL(string: "http://example.com:8080/alice99/secretPass/12345.ts")!
        let shortSecrets = EngineLogSecretExtractor.secrets(for: shortURL, headers: [:])
        #expect(shortSecrets.contains("alice99"))
        #expect(shortSecrets.contains("secretPass"))
        #expect(!shortSecrets.contains("12345"))

        let longURL = URL(string: "http://example.com:8080/live/bobUser/hunter2/9876.m3u8")!
        let longSecrets = EngineLogSecretExtractor.secrets(for: longURL, headers: [
            "Authorization": "Bearer jwtTokenValue123",
            "Cookie": "sid=abc123def",
            "X-Custom": "token=\"quotedSecret9\"",
            "User-Agent": "PrismTV/1.0",
        ])
        #expect(longSecrets.contains("bobUser"))
        #expect(longSecrets.contains("hunter2"))
        #expect(!longSecrets.contains("live"))
        #expect(longSecrets.contains("jwtTokenValue123"))
        #expect(longSecrets.contains("sid=abc123def"))
        #expect(longSecrets.contains("quotedSecret9"))
        #expect(!longSecrets.contains("PrismTV/1.0"))

        let routeURL = URL(string: "http://example.com/hls/stream/1234.m3u8")!
        #expect(EngineLogSecretExtractor.secrets(for: routeURL, headers: [:]).isEmpty)

        // Too-short values (< 4 bytes) must never be registered.
        let shortCredURL = URL(string: "http://ab:cd@example.com/x.m3u8")!
        #expect(EngineLogSecretExtractor.secrets(for: shortCredURL, headers: [:]).isEmpty)
    }

    @Test func trackCarryOverPreservesAudioSubtitlesForcedAndExplicitOff() {
        let audioTracks = [
            CarriedTrackDescriptor(language: "eng", label: "Stereo"),
            CarriedTrackDescriptor(language: "eng", label: "5.1 Surround"),
            CarriedTrackDescriptor(language: "tel", label: "Telugu"),
        ]
        var carry = TrackCarryOver(
            audio: CarriedTrackDescriptor(language: "ENG", label: "5.1 Surround"),
            subtitle: .track(CarriedTrackDescriptor(language: "eng", label: "Forced"), isForced: true)
        )
        #expect(carry.resolveAudio(in: audioTracks) == 1)

        // Falls back to language when label differs on next episode/retune.
        carry.audio = CarriedTrackDescriptor(language: "eng", label: "Atmos")
        #expect(carry.resolveAudio(in: audioTracks) == 0)

        let subTracks = [
            (descriptor: CarriedTrackDescriptor(language: "eng", label: "Full"), isForced: false),
            (descriptor: CarriedTrackDescriptor(language: "eng", label: "Forced"), isForced: true),
            (descriptor: CarriedTrackDescriptor(language: "spa", label: "Spanish"), isForced: false),
        ]
        #expect(carry.resolveSubtitle(in: subTracks) == .select(1))

        carry.subtitle = .off
        #expect(carry.resolveSubtitle(in: subTracks) == .off)

        carry.subtitle = .track(CarriedTrackDescriptor(language: "jpn", label: "Japanese"), isForced: false)
        #expect(carry.resolveSubtitle(in: subTracks) == .keep)
    }

    @Test func prismPreferencesLegacyJSONDecodesNewEngineTunablesAndRoundTrips() throws {
        let legacyJSON = Data(#"{"appearance":"dark","liveDVRWindowSeconds":300}"#.utf8)
        let decoded = try JSONDecoder().decode(PrismPreferences.self, from: legacyJSON)
        #expect(decoded.appearance == .dark)
        #expect(decoded.liveDVRWindowSeconds == 300)
        #expect(decoded.untaggedVideoColor == .standard)
        #expect(decoded.dolbyVisionMode == .automatic)
        #expect(decoded.audioBridgePreference == .surroundCompat)
        #expect(decoded.streamProbeProfile == .auto)
        #expect(decoded.vodForwardBufferSegments == 0)

        var updated = decoded
        updated.untaggedVideoColor = .hlg
        updated.dolbyVisionMode = .baseLayerOnlyForProfile7
        updated.audioBridgePreference = .lossless
        updated.streamProbeProfile = .fast
        updated.vodForwardBufferSegments = 40

        let data = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(PrismPreferences.self, from: data)
        #expect(roundTripped.untaggedVideoColor == .hlg)
        #expect(roundTripped.dolbyVisionMode == .baseLayerOnlyForProfile7)
        #expect(roundTripped.audioBridgePreference == .lossless)
        #expect(roundTripped.streamProbeProfile == .fast)
        #expect(roundTripped.vodForwardBufferSegments == 40)
    }
}
