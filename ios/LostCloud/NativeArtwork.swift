import SwiftUI
import UIKit
import ImageIO

private struct ArtworkBytes {
    let data: Data
    let expires: Date
}

private final class CachedArtwork {
    let image: UIImage
    let expires: Date
    init(_ image: UIImage, expires: Date) { self.image = image; self.expires = expires }
}

private struct DecodedArtwork {
    let image: UIImage
    let expires: Date
}

// One pipeline is shared by track covers and artist avatars. URLCache observes HTTP
// caching headers; the decoded cache is independently bounded by pixel cost.
private actor ArtworkPipeline {
    static let shared = ArtworkPipeline()

    private struct Variant: Hashable {
        let url: URL
        let pixels: Int
    }

    private struct Flight {
        let task: Task<DecodedArtwork?, Never>
        var users: Set<UUID>
    }

    // NSCache is thread-safe, so views can read cached covers synchronously
    // when a track changes while the actor performs the actual I/O.
    nonisolated static let images: NSCache<NSString, CachedArtwork> = {
        let cache = NSCache<NSString, CachedArtwork>()
        cache.totalCostLimit = 80 * 1024 * 1024
        cache.countLimit = 700
        return cache
    }()

    nonisolated private static func key(for url: URL, pixels: Int) -> NSString {
        "\(pixels):\(url.absoluteString)" as NSString
    }

    nonisolated static func cached(for url: URL, pixels: Int) -> UIImage? {
        func fresh(_ size: Int) -> UIImage? {
            guard let item = images.object(forKey: key(for: url, pixels: size)), item.expires > Date() else { return nil }
            return item.image
        }
        return fresh(pixels) ?? (pixels < 1024 ? fresh(1024) : nil)
    }
    private var flights: [Variant: Flight] = [:]

    func image(for url: URL, pixels: Int) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let image = Self.cached(for: url, pixels: pixels) { return image }
        let variant = Variant(url: url, pixels: pixels)
        let user = UUID()
        let task: Task<DecodedArtwork?, Never>
        if var flight = flights[variant] {
            flight.users.insert(user)
            flights[variant] = flight
            task = flight.task
        } else {
            task = Task.detached(priority: .utility) {
                guard let bytes = await ArtworkDataPipeline.shared.data(for: url), !Task.isCancelled,
                      let image = Self.decode(bytes.data, pixels: pixels) else { return nil }
                return DecodedArtwork(image: image, expires: bytes.expires)
            }
            flights[variant] = Flight(task: task, users: [user])
        }
        return await withTaskCancellationHandler(operation: {
            let image = await task.value
            let cancelled = Task.isCancelled
            finish(variant: variant, user: user, image: image, cancelled: cancelled)
            return cancelled ? nil : image?.image
        }, onCancel: {
            Task { await self.finish(variant: variant, user: user, image: nil, cancelled: true) }
        })
    }

    private func finish(variant: Variant, user: UUID, image: DecodedArtwork?, cancelled: Bool) {
        guard var flight = flights[variant], flight.users.remove(user) != nil else { return }
        if !cancelled, let image = image, image.expires > Date(), let cg = image.image.cgImage {
            Self.images.setObject(CachedArtwork(image.image, expires: image.expires), forKey: Self.key(for: variant.url, pixels: variant.pixels), cost: cg.bytesPerRow * cg.height)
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
        let task: Task<ArtworkBytes?, Never>
        var users: Set<UUID>
    }
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024,
                                   diskCapacity: 100 * 1024 * 1024,
                                   diskPath: "LostCloudArtwork")
        config.requestCachePolicy = .useProtocolCachePolicy
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()
    private var flights: [URL: Flight] = [:]

    func data(for url: URL) async -> ArtworkBytes? {
        guard !Task.isCancelled else { return nil }
        let user = UUID()
        let task: Task<ArtworkBytes?, Never>
        if var flight = flights[url] {
            flight.users.insert(user)
            flights[url] = flight
            task = flight.task
        } else {
            let session = self.session
            task = Task.detached(priority: .utility) { await Self.load(url, session: session) }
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

    private static func load(_ url: URL, session: URLSession) async -> ArtworkBytes? {
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url), !Task.isCancelled else { return nil }
            return ArtworkBytes(data: data, expires: .distantFuture)
        }
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        let request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy)
        for attempt in 0..<3 {
            guard !Task.isCancelled else { return nil }
            do {
                let (data, response) = try await session.data(for: request)
                guard let response = response as? HTTPURLResponse else { return nil }
                if (200..<300).contains(response.statusCode) {
                    guard !Task.isCancelled else { return nil }
                    guard CGImageSourceCreateWithData(data as CFData, nil) != nil else { return nil }
                    let directives = (response.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
                    let noCache = directives.contains("no-store") || directives.contains("no-cache")
                    let maxAge = directives.split(separator: ",").compactMap { part -> TimeInterval? in
                        let pieces = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                        guard pieces.count == 2, pieces[0] == "max-age" else { return nil }
                        return TimeInterval(pieces[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
                    }.first
                    let age = TimeInterval(response.value(forHTTPHeaderField: "Age") ?? "0") ?? 0
                    let lifetime = noCache ? 0 : max(0, min(300, (maxAge ?? 60) - age))
                    return ArtworkBytes(data: data, expires: Date().addingTimeInterval(lifetime))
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
            } else if let image = request.local.flatMap({ ArtworkPipeline.cached(for: $0, pixels: request.pixels) }) ?? request.remote.flatMap({ ArtworkPipeline.cached(for: $0, pixels: request.pixels) }) {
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

struct TrackArtwork: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    var size: CGFloat = 56
    var corner: CGFloat = 10

    private var request: ArtworkRequest {
        // A restored player item or an older offline manifest can have stale
        // metadata even after the library has received a newer artwork URL.
        let currentArtwork = library.track(withID: track.id)?.artworkURL ?? track.artworkURL
        let remote: URL? = currentArtwork.flatMap { value in
            guard !value.isEmpty else { return nil }
            if let url = URL(string: value), url.scheme != nil { return url }
            return URL(string: value, relativeTo: library.serverURL)?.absoluteURL
        }
        return ArtworkRequest(identity: track.id, local: player.offlineArtworkURL(for: track), remote: remote, pixels: size <= 72 ? 192 : 1024)
    }

    var body: some View {
        ArtworkImage(request: request, placeholder:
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
                group.addTask(priority: .utility) { _ = await ArtworkPipeline.shared.image(for: url, pixels: 192) }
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
    static func image(local: URL?, remote: URL?) async -> UIImage? {
        if let local, let image = await ArtworkPipeline.shared.image(for: local, pixels: 1024) { return image }
        guard !Task.isCancelled, let remote else { return nil }
        return await ArtworkPipeline.shared.image(for: remote, pixels: 1024)
    }
}
