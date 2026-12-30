import Foundation
import ImageIO
import UIKit

/// Persistent 512 MiB disk cache for verified artwork originals.
actor ArtworkDisk {
    static let shared = ArtworkDisk()

    nonisolated private static let cacheRoot: URL = CacheStorage.applicationSupportDirectory(
        subpath: "LostCloudCovers",
        excludeFromBackup: true
    )

    private let root: URL
    private var writes = 0

    init() {
        root = Self.cacheRoot
    }

    nonisolated private static func fileURL(for url: URL) -> URL {
        cacheRoot.appendingPathComponent(CacheStorage.sha256Hex(url.absoluteString))
    }

    /// Fast synchronous disk lookup for cold-launch thumbnails already stored locally.
    nonisolated static func readSync(_ url: URL) -> Data? {
        if url.isFileURL {
            return try? Data(contentsOf: url)
        }
        guard APIQueryBuilder.isHTTPURL(url) else { return nil }
        let path = fileURL(for: url)
        guard FileManager.default.fileExists(atPath: path.path),
              let bytes = try? Data(contentsOf: path),
              valid(bytes) else { return nil }
        return bytes
    }

    func read(_ url: URL) -> Data? {
        let path = Self.fileURL(for: url)
        guard let bytes = try? Data(contentsOf: path) else { return nil }
        guard Self.valid(bytes) else {
            try? FileManager.default.removeItem(at: path)
            return nil
        }
        return bytes
    }

    static func valid(_ bytes: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0 && CGImageSourceGetStatus(source) == .statusComplete
    }

    func save(_ bytes: Data, for url: URL) {
        guard bytes.count <= 8_000_000 else { return }
        try? CacheStorage.writeProtectedAtomic(bytes, to: Self.fileURL(for: url))
        writes += 1
        guard writes == 1 || writes % 32 == 0 else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }
        let files = urls.map { ($0, try? $0.resourceValues(forKeys: keys)) }
        var total = files.reduce(0) { $0 + ($1.1?.fileSize ?? 0) }
        guard total > 512 << 20 else { return }
        for (fileURL, values) in files.sorted(by: {
            ($0.1?.contentModificationDate ?? .distantPast) < ($1.1?.contentModificationDate ?? .distantPast)
        }) {
            try? FileManager.default.removeItem(at: fileURL)
            total -= values?.fileSize ?? 0
            if total <= 448 << 20 { break }
        }
    }
}

/// Decoded image memory + deduplicated thumbnail decode pipeline.
final class ArtworkPipeline: @unchecked Sendable {
    static let shared = ArtworkPipeline()

    private struct Variant: Hashable, Sendable {
        let url: URL
        let pixels: Int
    }

    private static let images = MemoryLRU<String, UIImage>(maxCost: 96 << 20)
    private static let launchedAt = ProcessInfo.processInfo.systemUptime

    private let flights = SingleFlight<Variant, UIImage>()
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { _ in
            Self.images.trim(toCost: 16 << 20)
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    private static func key(for url: URL, pixels: Int) -> String {
        "\(pixels):\(url.absoluteString)"
    }

    private static func store(_ image: UIImage, url: URL, pixels: Int) {
        guard let cg = image.cgImage else { return }
        let cost = cg.bytesPerRow * cg.height
        images.set(image, for: key(for: url, pixels: pixels), cost: cost)
    }

    static func cached(for url: URL, pixels: Int) -> UIImage? {
        if let exact = images.get(key(for: url, pixels: pixels)) { return exact }
        if pixels < 384, let medium = images.get(key(for: url, pixels: 384)) { return medium }
        if pixels < 1024, let large = images.get(key(for: url, pixels: 1024)) { return large }
        return nil
    }

    /// Returns an exact-resolution cached image or falls back to an already-decoded
    /// smaller thumbnail (384 px or 192 px) in RAM so expanding artwork never flashes a placeholder.
    static func cachedBestAvailable(for url: URL, pixels: Int) -> UIImage? {
        if let hit = cached(for: url, pixels: pixels) { return hit }
        if pixels > 384, let medium = images.get(key(for: url, pixels: 384)) { return medium }
        if pixels > 192, let small = images.get(key(for: url, pixels: 192)) { return small }
        return nil
    }

    /// Synchronous RAM + disk-cache hit for small thumbnails during cold launch so visible covers
    /// appear on frame 1 without flashing orange placeholders, without blocking rapid swipes later.
    static func cachedOrDiskThumbnail(for url: URL, pixels: Int) -> UIImage? {
        if let hit = cachedBestAvailable(for: url, pixels: pixels) { return hit }
        guard pixels <= 192,
              ProcessInfo.processInfo.systemUptime - launchedAt < 2.0,
              let bytes = ArtworkDisk.readSync(url),
              let decoded = decode(bytes, pixels: pixels) else { return nil }
        store(decoded, url: url, pixels: pixels)
        return decoded
    }

    func image(for url: URL, pixels: Int, priority: TaskPriority = .userInitiated) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let image = Self.cached(for: url, pixels: pixels) { return image }
        let variant = Variant(url: url, pixels: pixels)
        return await flights.run(
            for: variant,
            priority: priority,
            onComplete: { key, decoded in
                Self.store(decoded, url: key.url, pixels: key.pixels)
            },
            work: {
                guard let bytes = await ArtworkDataPipeline.shared.data(for: url, priority: priority),
                      !Task.isCancelled else { return nil }
                return Self.decode(bytes, pixels: pixels)
            }
        )
    }

    private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Different output sizes share one download. Cancellation only stops the request
/// after every interested image variant has gone away.
final class ArtworkDataPipeline: @unchecked Sendable {
    static let shared = ArtworkDataPipeline()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private let flights = SingleFlight<URL, Data>()

    func data(for url: URL, priority: TaskPriority = .userInitiated) async -> Data? {
        let session = self.session
        return await flights.run(for: url, priority: priority) {
            await Self.load(url, session: session)
        }
    }

    private static func load(_ url: URL, session: URLSession) async -> Data? {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url), !Task.isCancelled else { return nil }
            return data
        }
        guard APIQueryBuilder.isHTTPURL(url) else { return nil }
        if let bytes = await ArtworkDisk.shared.read(url) { return bytes }
        let request = URLRequest(url: url)
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return nil }
            do {
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { return nil }
                if (200..<300).contains(response.statusCode) {
                    guard !Task.isCancelled else { return nil }
                    guard ArtworkDisk.valid(data) else { return nil }
                    await ArtworkDisk.shared.save(data, for: url)
                    return data
                }
                guard response.statusCode == 408 || response.statusCode == 429
                        || (500...599).contains(response.statusCode) else { return nil }
            } catch {
                guard !Task.isCancelled else { return nil }
                let code = (error as? URLError)?.code
                guard code == .timedOut || code == .networkConnectionLost
                        || code == .cannotConnectToHost || code == .dnsLookupFailed else { return nil }
            }
            if attempt < 2 {
                do { try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000) }
                catch { return nil }
            }
        }
        return nil
    }
}

/// Warms a small window of covers without downloading the whole library.
enum ArtworkPrefetch {
    @MainActor
    static func warm(_ tracks: [Track], library: LibraryStore, player: PlayerStore) async {
        let urls: [URL] = tracks.compactMap { track in
            if let local = player.offlineArtworkURL(for: track) { return local }
            return ArtworkLoader.remoteURL(for: track, library: library)
        }
        var seen = Set<URL>()
        let unique = urls.filter { seen.insert($0).inserted }
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func add(_ url: URL) {
                group.addTask(priority: .utility) {
                    _ = await ArtworkPipeline.shared.image(for: url, pixels: 192, priority: .utility)
                }
            }
            while next < min(4, unique.count) { add(unique[next]); next += 1 }
            while await group.next() != nil {
                guard !Task.isCancelled else { group.cancelAll(); continue }
                if next < unique.count { add(unique[next]); next += 1 }
            }
        }
    }
}

/// Unified artwork URL resolution and loading facade shared by UI, Now Playing, and palette extraction.
enum ArtworkLoader {
    static func bytes(for url: URL, localOnly: Bool) async -> Data? {
        if localOnly { return await ArtworkDisk.shared.read(url) }
        return await ArtworkDataPipeline.shared.data(for: url)
    }

    @MainActor
    static func remoteURL(for track: Track, library: LibraryStore) -> URL? {
        let raw = library.track(withID: track.id)?.artworkURL ?? track.artworkURL
        return APIQueryBuilder.resolveRemoteURL(raw, relativeTo: library.serverURL)
    }

    @MainActor
    static func urls(for track: Track, library: LibraryStore, player: PlayerStore) -> (local: URL?, remote: URL?) {
        (player.offlineArtworkURL(for: track), remoteURL(for: track, library: library))
    }

    static func cachedImage(local: URL?, remote: URL?, pixels: Int = 192) -> UIImage? {
        if let local, let image = ArtworkPipeline.cached(for: local, pixels: pixels) { return image }
        if let remote, let image = ArtworkPipeline.cached(for: remote, pixels: pixels) { return image }
        return nil
    }

    static func bestCachedImage(local: URL?, remote: URL?, pixels: Int = 192) -> UIImage? {
        if let local, let image = ArtworkPipeline.cachedBestAvailable(for: local, pixels: pixels) { return image }
        if let remote, let image = ArtworkPipeline.cachedBestAvailable(for: remote, pixels: pixels) { return image }
        return nil
    }

    static func image(local: URL?, remote: URL?, pixels: Int = 1024, priority: TaskPriority = .userInitiated) async -> UIImage? {
        if let local, let image = await ArtworkPipeline.shared.image(for: local, pixels: pixels, priority: priority) { return image }
        guard !Task.isCancelled, let remote else { return nil }
        return await ArtworkPipeline.shared.image(for: remote, pixels: pixels, priority: priority)
    }
}
