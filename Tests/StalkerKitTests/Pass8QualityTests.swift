import Foundation
import Testing
@testable import StalkerKit

@Suite
struct Pass8QualityTests {
    private func channel(_ id: String, _ number: Int, _ name: String, category: String = "1") -> StalkerChannel {
        StalkerChannel(id: id, number: number, name: name, cmd: "ffrt http://x/\(id)", categoryID: category)
    }

    // MARK: - Truthful quality badges

    @Test
    func qualityBadgePrefersMeasuredDimensionsAndFlagsOverstatedNames() {
        let ss = channel("2530", 2530, "STAR SPORTS 1 4K ENGLISH")

        // Name only: shows the claim but marked unverified.
        let unverified = ChannelQualityBadge.resolve(channel: ss, health: nil)
        #expect(unverified == ChannelQualityBadge(label: "4K", isVerified: false))
        #expect(unverified?.helpText.contains("not measured") == true)

        // Probe says 1080p: measured label wins and the 4K claim is flagged.
        let probed = ChannelHealthRecord(channelID: "2530", status: .healthy, width: 1920, height: 1080)
        let measured = ChannelQualityBadge.resolve(channel: ss, health: probed)
        #expect(measured?.label == "1080p")
        #expect(measured?.isVerified == true)
        #expect(measured?.overstatedClaim == "4K")
        #expect(measured?.helpText == "Provider labels this 4K, measured 1080p")

        // Live decoder beats a stale probe.
        let live = ChannelQualityBadge.resolve(channel: ss, health: probed, liveDecodedHeight: 2160)
        #expect(live == ChannelQualityBadge(label: "4K", isVerified: true, overstatedClaim: nil))

        // Honest names are not flagged; plain names with no claim show nothing.
        let hd = channel("9", 9, "CP24 HD")
        let hdProbe = ChannelHealthRecord(channelID: "9", status: .healthy, width: 1280, height: 720)
        #expect(ChannelQualityBadge.resolve(channel: hd, health: hdProbe)?.overstatedClaim == nil)
        #expect(ChannelQualityBadge.resolve(channel: channel("3", 3, "APTN"), health: nil) == nil)
    }

    // MARK: - Health freshness

    @Test
    func healthVerdictsExpireWhileDimensionsPersist() {
        let now = Date()
        let recentOffline = ChannelHealthRecord(channelID: "a", status: .offline, checkedAt: now.addingTimeInterval(-3600))
        #expect(recentOffline.freshened(at: now).status == .offline)
        #expect(recentOffline.isStatusStale(at: now) == false)

        let oldOffline = ChannelHealthRecord(channelID: "a", status: .offline, checkedAt: now.addingTimeInterval(-4 * 3600))
        #expect(oldOffline.freshened(at: now).status == .unverified)
        #expect(oldOffline.isStatusStale(at: now))

        let dayOldHealthy = ChannelHealthRecord(
            channelID: "b", status: .healthy, width: 1920, height: 1080,
            checkedAt: now.addingTimeInterval(-2 * 86400)
        )
        let fresh = dayOldHealthy.freshened(at: now)
        #expect(fresh.status == .unverified)
        #expect(fresh.height == 1080)

        let monthOld = ChannelHealthRecord(
            channelID: "c", status: .healthy, width: 3840, height: 2160,
            checkedAt: now.addingTimeInterval(-31 * 86400)
        )
        #expect(monthOld.freshened(at: now).height == nil)
        #expect(monthOld.freshened(at: now).resolutionLabel == nil)
    }

    // MARK: - EPG auto-match & manual mapping

    @Test
    func epgDonorResolverMatchesQualityVariantsAndLanguageSiblings() {
        let channels = [
            channel("1", 2530, "STAR SPORTS 1 4K ENGLISH"),
            channel("2", 2531, "STAR SPORTS 1 4K HINDI"),
            channel("3", 2532, "STAR SPORTS 2 4K"),
            channel("4", 2534, "STAR SPORTS 2 HINDI"),
            channel("5", 2536, "SKY SPORTS CRICKET 4K UK"),
            channel("6", 2537, "SKY SPORTS CRICKET HD"),
            channel("6b", 2538, "SKY SPORTS CRICKET FHD"),
            channel("7", 2545, "WILLOW TV CA"),
            channel("8", 2535, "STAR SPORTS 1 TELEGU HD"),
        ]
        let withEPG: Set<String> = ["1", "3", "6"]
        let donors = EPGDonorResolver.buildDonorMap(channels: channels, channelsWithEPG: withEPG)

        #expect(donors["2"] == "1")   // same channel, other language
        #expect(donors["4"] == "3")   // "2 HINDI" -> "2"
        // Region-tagged feeds ("UK") can carry different programming: never guessed, left for manual link.
        #expect(donors["5"] == nil)
        #expect(donors["8"] == "1")   // provider misspelling "TELEGU" still treated as a language
        #expect(donors["6b"] == "6")  // FHD variant -> HD variant (same family)
        #expect(donors["7"] == nil)   // no sibling: left for manual linking
        #expect(donors["1"] == nil && donors["3"] == nil)
    }

    @Test
    func epgLinkSuggestionsRankRelevantChannelsFirst() {
        let target = channel("w", 2545, "WILLOW TV CA")
        let candidates = [
            channel("a", 10, "CTV TORONTO 4K"),
            channel("b", 2580, "US WILLOW CRICKET HD"),
            channel("c", 2547, "WILLOW EXTRA 4K"),
            channel("d", 40, "CBC NEWS NETWORK"),
        ]
        let ranked = EPGDonorResolver.rankedSuggestions(for: target, candidates: candidates)
        #expect(ranked.count == 2)
        #expect(Set(ranked.map(\.id)) == ["b", "c"])
        #expect(!ranked.contains(where: { $0.id == "a" || $0.id == "d" }))

        // Shared numbers alone never match; distinctive words outrank common ones.
        let series = channel("s4", 2526, "SMART | MALAYALAM SERIES 4")
        let pool = [
            channel("c4", 9464, "CHANNEL 4 4K"),
            channel("cr", 673, "CRAVE 4"),
            channel("dd", 2662, "DD MALAYALAM"),
            channel("kt", 2687, "KTV 4K MALAYALAM"),
            channel("sm", 2700, "SMART | TAMIL MOVIES"),
        ]
        let seriesRanked = EPGDonorResolver.rankedSuggestions(for: series, candidates: pool)
        #expect(!seriesRanked.contains(where: { $0.id == "c4" || $0.id == "cr" }))
        #expect(seriesRanked.first?.id == "dd" || seriesRanked.first?.id == "kt")
    }

    @Test
    func channelOverrideDecodesLegacyJSONAndRoundTripsGuideLink() throws {
        let legacy = #"{"preferredServerIndex":2,"aspectModeRaw":"fill"}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: legacy)
        #expect(decoded.preferredServerIndex == 2)
        #expect(decoded.epgSourceChannelID == nil)

        var linked = decoded
        linked.epgSourceChannelID = "2530"
        let data = try JSONEncoder().encode(linked)
        let back = try JSONDecoder().decode(ChannelPlaybackOverride.self, from: data)
        #expect(back.epgSourceChannelID == "2530")
    }

    // MARK: - Watch history policy

    @Test
    func watchHistoryIgnoresZapsAndProtectsResumePointsFromLiveChurn() {
        #expect(WatchHistoryPolicy.shouldRecordLive(watchedSeconds: 5) == false)
        #expect(WatchHistoryPolicy.shouldRecordLive(watchedSeconds: 45))
        #expect(WatchHistoryPolicy.shouldRecordOnDemand(position: 20, duration: 5400, hasExistingEntry: false) == false)
        #expect(WatchHistoryPolicy.shouldRecordOnDemand(position: 75, duration: 5400, hasExistingEntry: false))
        #expect(WatchHistoryPolicy.shouldRecordOnDemand(position: 20, duration: 5400, hasExistingEntry: true))

        let portal = UUID()
        let movie = WatchProgress(
            itemKey: "m1", portalID: portal, kind: .movies, title: "Movie",
            positionSeconds: 600, durationSeconds: 5400
        )
        var history: [WatchProgress] = [movie]
        for i in 0..<60 {
            let live = WatchProgress(
                itemKey: "live\(i)", portalID: portal, kind: .liveTV, title: "Ch \(i)",
                positionSeconds: 0, durationSeconds: 0
            )
            history = WatchHistoryPolicy.inserting(live, into: history)
        }
        #expect(history.filter(WatchHistoryPolicy.isLiveChannelEntry).count == WatchHistoryPolicy.maxLiveEntries)
        #expect(history.contains(where: { $0.itemKey == "m1" }))
        #expect(history.first?.itemKey == "live59")

        let catchup = WatchProgress(
            itemKey: "cu", portalID: portal, kind: .liveTV, title: "Match",
            positionSeconds: 300, durationSeconds: 3600
        )
        #expect(WatchHistoryPolicy.isLiveChannelEntry(catchup) == false)

        let nearlyDone = WatchProgress(
            itemKey: "m2", portalID: portal, kind: .movies, title: "M2",
            positionSeconds: 4900, durationSeconds: 5400
        )
        #expect(nearlyDone.isCompleted)
    }

    // MARK: - Catalog search ranking

    @Test
    func catalogSearchRanksWordBoundaryMatchesAheadOfIncidentalSubstrings() {
        let catalog = [
            channel("1", 1, "WELCOME TO SMART4K"),
            channel("3", 3, "CP24 4K"),
            channel("2493", 2493, "CRICKET PPV 01"),
            channel("2536", 2536, "SKY SPORTS CRICKET 4K UK"),
            channel("2580", 2580, "US WILLOW CRICKET HD"),
            channel("2999", 2999, "PROCRICKET NEWS"),
            channel("3001", 3001, "SPORTS CENTRAL HD"),
        ]
        let hits = CatalogSearchRanker.rankChannels(
            catalog,
            query: "cricket",
            currentProgramTitleForChannel: { $0 == "3001" ? "Live Cricket Highlight Show" : nil },
            favoriteChannelIDs: ["2580"],
            healthMap: ["2536": ChannelHealthRecord(channelID: "2536", status: .healthy, width: 1920, height: 1080)]
        )

        #expect(!hits.contains(where: { $0.id == "1" || $0.id == "3" }))
        #expect(hits.first?.id == "2493")
        // SKY SPORTS CRICKET & WILLOW CRICKET outrank mid-word substring & EPG-only match
        let topIDs = hits.map(\.id)
        let boundaryIdx = topIDs.firstIndex(of: "2536")!
        let substringIdx = topIDs.firstIndex(of: "2999")!
        let epgOnlyIdx = topIDs.firstIndex(of: "3001")!
        #expect(boundaryIdx < substringIdx)
        #expect(substringIdx < epgOnlyIdx)
    }
}
