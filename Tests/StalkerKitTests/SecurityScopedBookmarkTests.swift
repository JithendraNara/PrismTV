import Foundation
import Testing
@testable import StalkerKit

struct SecurityScopedBookmarkTests {
    @Test
    func bookmarkRoundTripsReadAndWriteOnTempFileAndDirectory() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("PrismBookmarkTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let dirBookmark = try #require(SecurityScopedBookmarkHelper.createBookmark(for: tempDir))
        let resolvedDir = try #require(SecurityScopedBookmarkHelper.resolveBookmark(dirBookmark))
        #expect(resolvedDir.url.standardizedFileURL.path == tempDir.standardizedFileURL.path)

        let payload = "bookmark-sync-ok"
        let writtenFile = try SecurityScopedBookmarkHelper.withScopedAccess(
            bookmarkData: dirBookmark,
            fallbackPathOrURL: "/nonexistent/fallback"
        ) { url -> URL in
            let target = url.appendingPathComponent("sync.txt")
            try Data(payload.utf8).write(to: target)
            return target
        }

        let fileBookmark = try #require(SecurityScopedBookmarkHelper.createBookmark(for: writtenFile))
        let readBack = try SecurityScopedBookmarkHelper.withScopedAccess(
            bookmarkData: fileBookmark,
            fallbackPathOrURL: "/nonexistent/fallback.txt"
        ) { url in
            try String(contentsOf: url, encoding: .utf8)
        }
        #expect(readBack == payload)

        // Fallback path works cleanly when bookmarkData is nil
        let fallbackRead = try SecurityScopedBookmarkHelper.withScopedAccess(
            bookmarkData: nil,
            fallbackPathOrURL: writtenFile.path
        ) { url in
            try String(contentsOf: url, encoding: .utf8)
        }
        #expect(fallbackRead == payload)
    }

    @Test
    func legacyPreferencesAndPortalJSONDecodeWithoutBookmarkFields() throws {
        let legacyPrefs = """
        {
          "appearance": "dark",
          "autoConnectLastPortal": true,
          "autoPlayNextEpisode": true,
          "autoRetryAlternateUserAgent": true,
          "enableLoudnessNormalization": false,
          "enableLowResUpscaling": false,
          "liveDVRWindowSeconds": 900,
          "liveJoinSpeed": "fastZap",
          "parentalLockEnabled": false,
          "parentalPIN": "",
          "preferredAudioLanguage": "en",
          "preferredSubtitleLanguage": "",
          "recordingsDirectoryPath": "",
          "skipIntervalSeconds": 10,
          "subtitleSize": "medium",
          "tmdbAPIKey": ""
        }
        """
        let decodedPrefs = try JSONDecoder().decode(PrismPreferences.self, from: Data(legacyPrefs.utf8))
        #expect(decodedPrefs.autoSyncFolderBookmark == nil)

        let sampleBookmark = Data([0x01, 0x02, 0x03, 0x04])
        var updatedPrefs = decodedPrefs
        updatedPrefs.autoSyncFolderBookmark = sampleBookmark
        let redecodedPrefs = try JSONDecoder().decode(PrismPreferences.self, from: JSONEncoder().encode(updatedPrefs))
        #expect(redecodedPrefs.autoSyncFolderBookmark == sampleBookmark)

        let legacyPortal = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "Local M3U",
          "providerKind": "m3u",
          "portalURL": "/tmp/playlist.m3u",
          "createdAt": 0
        }
        """
        let decodedPortal = try JSONDecoder().decode(StalkerPortal.self, from: Data(legacyPortal.utf8))
        #expect(decodedPortal.localFileBookmark == nil)

        var updatedPortal = decodedPortal
        updatedPortal.localFileBookmark = sampleBookmark
        let redecodedPortal = try JSONDecoder().decode(StalkerPortal.self, from: JSONEncoder().encode(updatedPortal))
        #expect(redecodedPortal.localFileBookmark == sampleBookmark)
    }
}
