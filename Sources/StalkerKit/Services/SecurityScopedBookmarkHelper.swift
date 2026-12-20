import Foundation

/// Cross-platform helper for persisting and resolving macOS security-scoped bookmarks
/// while falling back gracefully on non-sandboxed or non-macOS builds.
public enum SecurityScopedBookmarkHelper {
    public static func createBookmark(for url: URL) -> Data? {
        #if os(macOS)
        if let scoped = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return scoped
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        return nil
        #endif
    }

    public static func resolveBookmark(_ data: Data) -> (url: URL, refreshedData: Data?)? {
        #if os(macOS)
        var isStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            let refreshed = isStale ? createBookmark(for: url) : nil
            return (url, refreshed)
        }
        isStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            let refreshed = isStale ? createBookmark(for: url) : nil
            return (url, refreshed)
        }
        return nil
        #else
        return nil
        #endif
    }

    public static func withScopedAccess<T>(
        bookmarkData: Data?,
        fallbackPathOrURL: String,
        onRefreshedBookmark: ((Data) -> Void)? = nil,
        _ body: (URL) throws -> T
    ) throws -> T {
        if let bookmarkData, let resolved = resolveBookmark(bookmarkData) {
            if let refreshed = resolved.refreshedData {
                onRefreshedBookmark?(refreshed)
            }
            #if os(macOS)
            let started = resolved.url.startAccessingSecurityScopedResource()
            defer {
                if started {
                    resolved.url.stopAccessingSecurityScopedResource()
                }
            }
            #endif
            return try body(resolved.url)
        }

        let trimmed = fallbackPathOrURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackURL: URL
        if trimmed.lowercased().hasPrefix("file://"), let parsed = URL(string: trimmed) {
            fallbackURL = parsed
        } else {
            let expanded = (trimmed as NSString).expandingTildeInPath
            fallbackURL = URL(filePath: expanded)
        }
        return try body(fallbackURL)
    }
}
