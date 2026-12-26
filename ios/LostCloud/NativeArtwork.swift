import SwiftUI
import UIKit
import ImageIO
import CryptoKit

/// Keep recent images strongly referenced until memory pressure. Active views
/// also own their image, independently of either cache.
private final class ArtworkMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: (image: UIImage, cost: Int, stamp: UInt64)] = [:]
    private var bytes = 0
    private var tick: UInt64 = 0
    private var warning: NSObjectProtocol?

    init() {
        warning = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: nil) { [weak self] _ in self?.trim(to: 16 << 20) }
    }
    deinit { if let warning { NotificationCenter.default.removeObserver(warning) } }

    func image(_ key: String) -> UIImage? {
        lock.lock(); defer { lock.unlock() }
        tick &+= 1
        entries[key]?.stamp = tick
        return entries[key]?.image
    }

    func insert(_ image: UIImage, key: String) {
        guard let cg = image.cgImage else { return }
        let cost = cg.bytesPerRow * cg.height
        lock.lock()
        tick &+= 1
        bytes -= entries[key]?.cost ?? 0
        entries[key] = (image, cost, tick)
        bytes += cost
        lock.unlock()
        trim(to: 96 << 20)
    }

    private func trim(to limit: Int) {
        lock.lock(); defer { lock.unlock() }
        guard bytes > limit else { return }
        for (key, entry) in entries.sorted(by: { $0.value.stamp < $1.value.stamp }) {
            entries.removeValue(forKey: key)
            bytes -= entry.cost
            if bytes <= limit * 9 / 10 { break }
        }
    }
}

private actor ArtworkDisk {
    static let shared = ArtworkDisk()
    nonisolated private static let cacheRoot: URL = {
        var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LostCloudCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }()
    private let root: URL
    private var writes = 0

    init() {
        root = Self.cacheRoot
    }

    nonisolated private static func fileURL(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheRoot.appendingPathComponent(hash)
    }

    /// Fast synchronous disk lookup for cold-launch thumbnails already stored locally.
    nonisolated static func readSync(_ url: URL) -> Data? {
        if url.isFileURL {
            return try? Data(contentsOf: url)
        }
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        let path = fileURL(for: url)
        guard FileManager.default.fileExists(atPath: path.path),
              let bytes = try? Data(contentsOf: path),
              valid(bytes) else { return nil }
        return bytes
    }

    private func file(_ url: URL) -> URL {
        Self.fileURL(for: url)
    }

    func read(_ url: URL) -> Data? {
        let path = file(url)
        guard let bytes = try? Data(contentsOf: path) else { return nil }
        // A broken disk entry must not block a fresh download forever.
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
        try? bytes.write(to: file(url), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        writes += 1
        guard writes == 1 || writes % 32 == 0 else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else { return }
        let files = urls.map { ($0, try? $0.resourceValues(forKeys: keys)) }
        var total = files.reduce(0) { $0 + ($1.1?.fileSize ?? 0) }
        guard total > 512 << 20 else { return }
        for (url, values) in files.sorted(by: {
            ($0.1?.contentModificationDate ?? .distantPast) < ($1.1?.contentModificationDate ?? .distantPast)
        }) {
            try? FileManager.default.removeItem(at: url)
            total -= values?.fileSize ?? 0
            if total <= 448 << 20 { break }
        }
    }
}

private actor ArtworkPipeline {
    static let shared = ArtworkPipeline()

    private struct Variant: Hashable {
        let url: URL
        let pixels: Int
    }

    private struct Flight {
        let task: Task<UIImage?, Never>
        var users: Set<UUID>
    }

    nonisolated private static let images = ArtworkMemory()
    nonisolated private static let launchedAt = ProcessInfo.processInfo.systemUptime

    nonisolated private static func key(for url: URL, pixels: Int) -> String {
        "\(pixels):\(url.absoluteString)"
    }

    nonisolated static func cached(for url: URL, pixels: Int) -> UIImage? {
        images.image(key(for: url, pixels: pixels)) ??
            (pixels < 1024 ? images.image(key(for: url, pixels: 1024)) : nil)
    }

    /// Returns an exact-resolution cached image or falls back to an already-decoded
    /// 192 px thumbnail in RAM so expanding artwork never flashes a placeholder.
    nonisolated static func cachedBestAvailable(for url: URL, pixels: Int) -> UIImage? {
        cached(for: url, pixels: pixels) ?? (pixels > 192 ? images.image(key(for: url, pixels: 192)) : nil)
    }

    /// Synchronous RAM + disk-cache hit for small thumbnails during cold launch so visible covers
    /// appear on frame 1 without flashing orange placeholders, without ever blocking rapid swipes later.
    nonisolated static func cachedOrDiskThumbnail(for url: URL, pixels: Int) -> UIImage? {
        if let hit = cachedBestAvailable(for: url, pixels: pixels) { return hit }
        guard pixels <= 192,
              ProcessInfo.processInfo.systemUptime - launchedAt < 2.0,
              let bytes = ArtworkDisk.readSync(url),
              let decoded = decode(bytes, pixels: pixels) else { return nil }
        images.insert(decoded, key: key(for: url, pixels: pixels))
        return decoded
    }
    private var flights: [Variant: Flight] = [:]

    func image(for url: URL, pixels: Int, priority: TaskPriority = .userInitiated) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let image = Self.cached(for: url, pixels: pixels) { return image }
        let variant = Variant(url: url, pixels: pixels)
        let user = UUID()
        let task: Task<UIImage?, Never>
        if var flight = flights[variant] {
            flight.users.insert(user)
            flights[variant] = flight
            task = flight.task
        } else {
            task = Task.detached(priority: priority) {
                guard let bytes = await ArtworkDataPipeline.shared.data(for: url, priority: priority), !Task.isCancelled,
                      let image = Self.decode(bytes, pixels: pixels) else { return nil }
                return image
            }
            flights[variant] = Flight(task: task, users: [user])
        }
        return await withTaskCancellationHandler(operation: {
            let image = await task.value
            let cancelled = Task.isCancelled
            finish(variant: variant, user: user, image: image, cancelled: cancelled)
            return cancelled ? nil : image
        }, onCancel: {
            Task { await self.finish(variant: variant, user: user, image: nil, cancelled: true) }
        })
    }

    private func finish(variant: Variant, user: UUID, image: UIImage?, cancelled: Bool) {
        guard var flight = flights[variant], flight.users.remove(user) != nil else { return }
        if !cancelled, let image = image {
            Self.images.insert(image, key: Self.key(for: variant.url, pixels: variant.pixels))
        }
        if flight.users.isEmpty {
            if cancelled { flight.task.cancel() }
            flights.removeValue(forKey: variant)
        } else {
            flights[variant] = flight
        }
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

// Different output sizes share one download. Cancellation only stops the request
// after every interested image variant has gone away.
private actor ArtworkDataPipeline {
    static let shared = ArtworkDataPipeline()
    private struct Flight {
        let task: Task<Data?, Never>
        var users: Set<UUID>
    }
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()
    private var flights: [URL: Flight] = [:]

    func data(for url: URL, priority: TaskPriority = .userInitiated) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let user = UUID()
        let task: Task<Data?, Never>
        if var flight = flights[url] {
            flight.users.insert(user)
            flights[url] = flight
            task = flight.task
        } else {
            let session = self.session
            task = Task.detached(priority: priority) { await Self.load(url, session: session) }
            flights[url] = Flight(task: task, users: [user])
        }
        return await withTaskCancellationHandler(operation: {
            let result = await task.value
            let cancelled = Task.isCancelled
            finish(url: url, user: user, cancelled: cancelled)
            return cancelled ? nil : result
        }, onCancel: {
            Task { await self.finish(url: url, user: user, cancelled: true) }
        })
    }

    private func finish(url: URL, user: UUID, cancelled: Bool) {
        guard var flight = flights[url], flight.users.remove(user) != nil else { return }
        if flight.users.isEmpty {
            if cancelled { flight.task.cancel() }
            flights.removeValue(forKey: url)
        } else { flights[url] = flight }
    }

    private static func load(_ url: URL, session: URLSession) async -> Data? {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url), !Task.isCancelled else { return nil }
            return data
        }
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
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
                // Retry only transient responses; never cache a failure.
                guard response.statusCode == 408 || response.statusCode == 429 ||
                        (500...599).contains(response.statusCode) else { return nil }
            } catch {
                guard !Task.isCancelled else { return nil }
                let code = (error as? URLError)?.code
                guard code == .timedOut || code == .networkConnectionLost ||
                        code == .cannotConnectToHost || code == .dnsLookupFailed else { return nil }
            }
            if attempt < 2 {
                do { try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 500_000_000) }
                catch { return nil }
            }
        }
        return nil
    }

}

private struct ArtworkRequest: Hashable {
    let identity: String
    let local: URL?
    let remote: URL?
    let pixels: Int

    func sameSource(as other: ArtworkRequest) -> Bool {
        identity == other.identity && local == other.local && remote == other.remote
    }
}

private struct ArtworkImage<Placeholder: View>: View {
    let request: ArtworkRequest
    let placeholder: Placeholder
    @State private var displayed: (request: ArtworkRequest, image: UIImage)?

    var body: some View {
        Group {
            if let displayed = displayed, displayed.request.sameSource(as: request) {
                Image(uiImage: displayed.image).resizable().scaledToFill()
            } else if let image = request.local.flatMap({ ArtworkPipeline.cachedOrDiskThumbnail(for: $0, pixels: request.pixels) }) ?? request.remote.flatMap({ ArtworkPipeline.cachedOrDiskThumbnail(for: $0, pixels: request.pixels) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: request) {
            if let local = request.local, let image = ArtworkPipeline.cached(for: local, pixels: request.pixels) {
                displayed = (request, image)
                return
            }
            if request.local == nil, let remote = request.remote, let image = ArtworkPipeline.cached(for: remote, pixels: request.pixels) {
                displayed = (request, image)
                return
            }
            var image: UIImage?
            if let local = request.local {
                image = await ArtworkPipeline.shared.image(for: local, pixels: request.pixels)
            }
            if image == nil, !Task.isCancelled, let remote = request.remote {
                image = await ArtworkPipeline.shared.image(for: remote, pixels: request.pixels)
            }
            guard !Task.isCancelled, let image = image else { return }
            displayed = (request, image)
        }
    }
}

/// Stateless artwork view driven purely by resolved URLs (no ObservableObject overhead in scrolling lists).
struct DirectTrackArtwork: View, Equatable {
    let trackID: String
    let local: URL?
    let remote: URL?
    var size: CGFloat = 56
    var corner: CGFloat = 10
    var preferredPixels: Int? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trackID == rhs.trackID && lhs.local == rhs.local && lhs.remote == rhs.remote &&
            lhs.size == rhs.size && lhs.corner == rhs.corner && lhs.preferredPixels == rhs.preferredPixels
    }

    var body: some View {
        ArtworkImage(
            request: ArtworkRequest(
                identity: trackID,
                local: local,
                remote: remote,
                pixels: preferredPixels ?? (size <= 72 ? 192 : 1024)
            ),
            placeholder:
                ZStack {
                    LinearGradient(colors: [Color(red: 0.92, green: 0.35, blue: 0.21).opacity(0.65), Color(red: 0.20, green: 0.13, blue: 0.25)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.28, weight: .semibold)).foregroundColor(.white.opacity(0.8))
                }
        )
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct TrackArtwork: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    var size: CGFloat = 56
    var corner: CGFloat = 10
    var preferredPixels: Int? = nil

    var body: some View {
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        DirectTrackArtwork(
            trackID: track.id,
            local: urls.local,
            remote: urls.remote,
            size: size,
            corner: corner,
            preferredPixels: preferredPixels
        )
    }
}

struct ArtistAvatar: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        ArtworkImage(request: ArtworkRequest(identity: url?.absoluteString ?? "", local: url?.isFileURL == true ? url : nil, remote: url?.isFileURL == true ? nil : url, pixels: size <= 72 ? 192 : 1024), placeholder:
            ZStack {
                Color.secondary.opacity(0.15)
                Image(systemName: "person.fill").font(.system(size: size * 0.42)).foregroundColor(.secondary)
            }
        )
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// Warming a small window keeps the visible list responsive without downloading the whole library.
enum ArtworkPrefetch {
    @MainActor
    static func warm(_ tracks: [Track], library: LibraryStore, player: PlayerStore) async {
        let urls: [URL] = tracks.compactMap { track in
            if let local = player.offlineArtworkURL(for: track) { return local }
            guard let value = library.track(withID: track.id)?.artworkURL ?? track.artworkURL,
                  !value.isEmpty else { return nil }
            return URL(string: value, relativeTo: library.serverURL)?.absoluteURL
        }
        var seen = Set<URL>()
        let unique = urls.filter { seen.insert($0).inserted }
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            func add(_ url: URL) {
                group.addTask(priority: .utility) { _ = await ArtworkPipeline.shared.image(for: url, pixels: 192, priority: .utility) }
            }
            while next < min(4, unique.count) { add(unique[next]); next += 1 }
            while await group.next() != nil {
                guard !Task.isCancelled else { group.cancelAll(); continue }
                if next < unique.count { add(unique[next]); next += 1 }
            }
        }
    }
}

/// Artwork for the system Now Playing display shares downloads and decoding with the UI.
enum ArtworkLoader {
    static func bytes(for url: URL, localOnly: Bool) async -> Data? {
        if localOnly { return await ArtworkDisk.shared.read(url) }
        return await ArtworkDataPipeline.shared.data(for: url)
    }

    @MainActor
    static func urls(for track: Track, library: LibraryStore, player: PlayerStore) -> (local: URL?, remote: URL?) {
        let currentArtwork = library.track(withID: track.id)?.artworkURL ?? track.artworkURL
        let remote: URL? = currentArtwork.flatMap { value in
            guard !value.isEmpty else { return nil }
            if let url = URL(string: value), url.scheme != nil { return url }
            return URL(string: value, relativeTo: library.serverURL)?.absoluteURL
        }
        return (player.offlineArtworkURL(for: track), remote)
    }

    static func cachedImage(local: URL?, remote: URL?, pixels: Int = 192) -> UIImage? {
        if let local, let image = ArtworkPipeline.cached(for: local, pixels: pixels) { return image }
        if let remote, let image = ArtworkPipeline.cached(for: remote, pixels: pixels) { return image }
        return nil
    }

    /// Returns any decoded variant already in RAM (preferring the requested size, falling back to 192 px)
    /// so off-main consumers such as ArtworkPalette avoid redundant downloads or decodes.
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
