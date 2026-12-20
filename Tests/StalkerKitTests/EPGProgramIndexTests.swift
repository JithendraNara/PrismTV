import Foundation
import StalkerKit
import Testing

@Suite("EPGProgramIndex & Track Override Persistence")
struct EPGProgramIndexTests {
    @Test
    func binarySearchMatchesLinearScanAcrossLargeScheduleAndBoundaries() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        // 500 half-hour broadcasts sorted ascending
        let programs: [StalkerEPGProgram] = (0..<500).map { idx in
            StalkerEPGProgram(
                id: "p-\(idx)",
                channelID: "ch-1",
                title: "Show \(idx)",
                startTime: base.addingTimeInterval(Double(idx) * 1800),
                endTime: base.addingTimeInterval(Double(idx + 1) * 1800)
            )
        }

        // Empty array
        #expect(EPGProgramIndex.currentProgram(in: [], at: base) == nil)
        #expect(EPGProgramIndex.upcomingPrograms(in: [], at: base, limit: 5).isEmpty)

        // Before first program
        #expect(EPGProgramIndex.currentProgram(in: programs, at: base.addingTimeInterval(-10)) == nil)

        // After last program
        #expect(EPGProgramIndex.currentProgram(in: programs, at: base.addingTimeInterval(500 * 1800 + 1)) == nil)
        #expect(EPGProgramIndex.upcomingPrograms(in: programs, at: base.addingTimeInterval(500 * 1800 + 1), limit: 5).isEmpty)

        // Exact boundary and mid-program checks across the whole schedule
        for idx in [0, 1, 7, 15, 128, 249, 498, 499] {
            let start = base.addingTimeInterval(Double(idx) * 1800)
            let mid = start.addingTimeInterval(900)
            #expect(EPGProgramIndex.currentProgram(in: programs, at: start)?.id == "p-\(idx)")
            #expect(EPGProgramIndex.currentProgram(in: programs, at: mid)?.id == "p-\(idx)")

            let upcoming = EPGProgramIndex.upcomingPrograms(in: programs, at: mid, limit: 4)
            let expected = Array(programs.filter { $0.endTime > mid }.prefix(4))
            #expect(upcoming.map(\.id) == expected.map(\.id))
        }
    }

    @Test
    func handlesOverlappingLongBroadcastsInOrder() {
        let base = Date(timeIntervalSince1970: 1_760_000_000)
        var programs: [StalkerEPGProgram] = (0..<20).map { idx in
            StalkerEPGProgram(
                id: "p-\(idx)",
                channelID: "ch-2",
                title: "Slot \(idx)",
                startTime: base.addingTimeInterval(Double(idx) * 1800),
                endTime: base.addingTimeInterval(Double(idx + 1) * 1800)
            )
        }
        // Long marathon broadcast starting at slot 10 covering 3 hours
        programs[10] = StalkerEPGProgram(
            id: "marathon",
            channelID: "ch-2",
            title: "Test Match Live",
            startTime: base.addingTimeInterval(10 * 1800),
            endTime: base.addingTimeInterval(16 * 1800)
        )
        // Slot 11 ends quickly, leaving only marathon live at 11.75 * 1800
        programs[11] = StalkerEPGProgram(
            id: "short-bump",
            channelID: "ch-2",
            title: "Halftime Update",
            startTime: base.addingTimeInterval(11 * 1800),
            endTime: base.addingTimeInterval(11 * 1800 + 300)
        )
        let probe = base.addingTimeInterval(11 * 1800 + 900)
        #expect(EPGProgramIndex.currentProgram(in: programs, at: probe)?.id == "marathon")
    }

    @Test
    func channelPlaybackOverrideDecodesLegacyJSONAndRoundTripsSubtitleMemory() throws {
        // Legacy JSON missing preferredSubtitleLang
        let legacyJSON = """
        {"preferredServerIndex":2,"preferredAudioLang":"ta","aspectModeRaw":"fill"}
        """
        let decodedLegacy = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.preferredServerIndex == 2)
        #expect(decodedLegacy.preferredAudioLang == "ta")
        #expect(decodedLegacy.preferredSubtitleLang == nil)
        #expect(decodedLegacy.aspectModeRaw == "fill")

        // Round-trip with both audio and subtitle memory (including "off")
        let updated = ChannelPlaybackOverride(
            preferredServerIndex: 1,
            preferredAudioLang: "te",
            preferredSubtitleLang: "en"
        )
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: encoded)
        #expect(roundTripped == updated)

        let subOff = ChannelPlaybackOverride(preferredSubtitleLang: "off")
        let encodedOff = try JSONEncoder().encode(subOff)
        let decodedOff = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: encodedOff)
        #expect(decodedOff.preferredSubtitleLang == "off")
    }
}
