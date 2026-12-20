import AppKit
import ImageIO
import SwiftUI

private struct SendableImage: @unchecked Sendable {
    let image: NSImage
    let cost: Int
}

/// Off-main-actor bounded concurrent image fetcher with cooperative cancellation
/// and request coalescing so rapid scrolling never chokes the main thread or network.
private actor ImageFetchPipeline {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct InFlightEntry {
        let taskID: UUID
        let task: Task<SendableImage?, Never>
        var waiterIDs: Set<UUID>
    }

    private let maxConcurrentFetches = 8
    private var activeFetches = 0
    private var waiters: [Waiter] = []
    private var inFlight: [String: InFlightEntry] = [:]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?
            .appending(path: "PrismTVImageCache", directoryHint: .isDirectory)
        config.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 180 * 1024 * 1024,
            directory: cacheDir
        )
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 10
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    func fetch(
        url: URL,
        maxPixelSize: Int,
        cacheKey: String,
        cache: ImageMemoryCache
    ) async -> SendableImage? {
        guard !Task.isCancelled else { return nil }

        let waiterID = UUID()
        let task: Task<SendableImage?, Never>

        if var existing = inFlight[cacheKey] {
            existing.waiterIDs.insert(waiterID)
            inFlight[cacheKey] = existing
            task = existing.task
        } else {
            let taskID = UUID()
            let sessionRef = session
            let newTask = Task.detached(priority: .utility) { () -> SendableImage? in
                let acquired = await self.acquireSlot()
                guard acquired else { return nil }

                var result: SendableImage? = nil
                if !Task.isCancelled {
                    result = await Self.downloadAndDecode(
                        url: url,
                        maxPixelSize: maxPixelSize,
                        session: sessionRef
                    )
                }

                await self.releaseSlot()

                if let result {
                    cache.store(result.image, cost: result.cost, forKey: cacheKey)
                }
                await self.finishInFlight(key: cacheKey, taskID: taskID)
                return result
            }
            inFlight[cacheKey] = InFlightEntry(
                taskID: taskID,
                task: newTask,
                waiterIDs: [waiterID]
            )
            task = newTask
        }

        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task {
                await self.cancelInFlightWaiter(key: cacheKey, waiterID: waiterID)
            }
        }

        removeInFlightWaiter(key: cacheKey, waiterID: waiterID)
        return result
    }

    private func cancelInFlightWaiter(key: String, waiterID: UUID) {
        guard var entry = inFlight[key] else { return }
        entry.waiterIDs.remove(waiterID)
        if entry.waiterIDs.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private func removeInFlightWaiter(key: String, waiterID: UUID) {
        guard var entry = inFlight[key] else { return }
        entry.waiterIDs.remove(waiterID)
        if entry.waiterIDs.isEmpty {
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func finishInFlight(key: String, taskID: UUID) {
        if inFlight[key]?.taskID == taskID {
            inFlight.removeValue(forKey: key)
        }
    }

    private func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeFetches < maxConcurrentFetches {
            activeFetches += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeFetches < maxConcurrentFetches {
                    activeFetches += 1
                    continuation.resume(returning: true)
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelSlotWaiter(id: waiterID)
            }
        }
    }

    private func cancelSlotWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeFetches = max(0, activeFetches - 1)
    }

    private static func downloadAndDecode(
        url: URL,
        maxPixelSize: Int,
        session: URLSession
    ) async -> SendableImage? {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              !Task.isCancelled,
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return nil
        }
        return decodeDownsampledImage(data: data, maxPixelSize: maxPixelSize)
    }

    private static func decodeDownsampledImage(data: Data, maxPixelSize: Int) -> SendableImage? {
        let cfData = data as CFData
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        if let source = CGImageSourceCreateWithData(cfData, sourceOptions as CFDictionary) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let cost = max(1, cgImage.bytesPerRow * cgImage.height)
                return SendableImage(image: nsImage, cost: cost)
            }
        }
        if let fallback = NSImage(data: data) {
            return SendableImage(image: fallback, cost: data.count)
        }
        return nil
    }
}

/// Thread-safe in-memory image cache backed by `NSCache` (lock-free synchronous reads)
/// and an off-main-actor bounded concurrent `ImageFetchPipeline`.
final class ImageMemoryCache: @unchecked Sendable {
    static let shared = ImageMemoryCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1200
        c.totalCostLimit = 128 * 1024 * 1024
        return c
    }()

    private let pipeline = ImageFetchPipeline()

    private func cacheKey(urlString: String, maxPixelSize: Int) -> String {
        "\(urlString)|\(maxPixelSize)"
    }

    func store(_ image: NSImage, cost: Int, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    func image(for url: URL, maxPixelSize: Int = 256) -> NSImage? {
        cache.object(forKey: cacheKey(urlString: url.absoluteString, maxPixelSize: maxPixelSize) as NSString)
    }

    func image(for urlString: String?, maxPixelSize: Int = 256) -> NSImage? {
        guard let urlString, !urlString.isEmpty else { return nil }
        return cache.object(forKey: cacheKey(urlString: urlString, maxPixelSize: maxPixelSize) as NSString)
    }

    func cachedImage(for urlString: String?, maxPixelSize: Int = 256) -> NSImage? {
        image(for: urlString, maxPixelSize: maxPixelSize)
    }

    func fetch(url: URL, maxPixelSize: Int = 256) async -> NSImage? {
        let key = cacheKey(urlString: url.absoluteString, maxPixelSize: maxPixelSize)
        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }
        return await pipeline.fetch(
            url: url,
            maxPixelSize: maxPixelSize,
            cacheKey: key,
            cache: self
        )?.image
    }
}

struct CachedArtworkView: View {
    let urlString: String?
    let fallbackText: String
    let fallbackSymbol: String
    var contentMode: ContentMode = .fit
    var maxPixelSize: Int = 256

    @State private var loadedImage: NSImage?
    @State private var loadedKey: String?

    var body: some View {
        let taskKey = "\(urlString ?? "")|\(maxPixelSize)"
        let syncCached = ImageMemoryCache.shared.image(for: urlString, maxPixelSize: maxPixelSize)
        let displayImage = syncCached ?? (loadedKey == taskKey ? loadedImage : nil)

        Group {
            if let displayImage {
                Image(nsImage: displayImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder
            }
        }
        .task(id: taskKey) {
            guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else {
                return
            }
            // Memory cache hit already rendered synchronously in `body` — skip state mutation.
            if ImageMemoryCache.shared.image(for: urlString, maxPixelSize: maxPixelSize) != nil {
                return
            }
            let fetched = await ImageMemoryCache.shared.fetch(url: url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled, let fetched else { return }
            loadedImage = fetched
            loadedKey = taskKey
        }
    }

    private var placeholder: some View {
        let initials = fallbackText
            .split(separator: " ")
            .prefix(2)
            .compactMap(\.first)
            .map { String($0).uppercased() }
            .joined()

        return ZStack {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.22),
                    Color.secondary.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if initials.isEmpty {
                Image(systemName: fallbackSymbol)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            } else {
                Text(initials)
                    .font(.system(.callout, design: .rounded, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}
