import Foundation
import StalkerKit
import Testing

struct AetherAbandonedCachesTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("prismtv-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func removesAbandonedAetherEntriesAndPreservesUnrelatedFiles() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let segDir = dir.appendingPathComponent("aether-segments", isDirectory: true)
        try fm.createDirectory(at: segDir, withIntermediateDirectories: true)
        try Data("seg".utf8).write(to: segDir.appendingPathComponent("0.ts"))

        let holdFile = dir.appendingPathComponent("aether-outgoing-hold-1234")
        try Data("frame".utf8).write(to: holdFile)

        let unrelated = dir.appendingPathComponent("keep-me.txt")
        try Data("keep".utf8).write(to: unrelated)

        let moved = await AetherAbandonedCaches.remove(in: dir, isSessionActive: false)
        #expect(moved == 2)
        #expect(!fm.fileExists(atPath: segDir.path))
        #expect(!fm.fileExists(atPath: holdFile.path))
        #expect(fm.fileExists(atPath: unrelated.path))

        let remaining = try fm.contentsOfDirectory(atPath: dir.path)
        #expect(remaining == ["keep-me.txt"])
    }

    @Test func cleansUpInterruptedHoldingDirectories() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let staleHolding = dir.appendingPathComponent("\(AetherAbandonedCaches.holdingPrefix)old-run", isDirectory: true)
        try fm.createDirectory(at: staleHolding, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: staleHolding.appendingPathComponent("leftover"))

        let moved = await AetherAbandonedCaches.remove(in: dir, isSessionActive: false)
        #expect(moved == 0)
        #expect(!fm.fileExists(atPath: staleHolding.path))
    }

    @Test func skipsCleanupWhenSessionIsActive() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let activeFile = dir.appendingPathComponent("aether-segments", isDirectory: true)
        try fm.createDirectory(at: activeFile, withIntermediateDirectories: true)

        let moved = await AetherAbandonedCaches.remove(in: dir, isSessionActive: true)
        #expect(moved == 0)
        #expect(fm.fileExists(atPath: activeFile.path))
    }
}
