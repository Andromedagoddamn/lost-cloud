import Combine
import Foundation

/// A library, search, or artist-page track. Durations are in seconds.
struct Track: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var duration: Double?
    var downloaded: Bool
    /// Either an absolute URL or a path relative to the selected server.
    var artworkURL: String?
    var permalinkURL: String?
    var availability: String?
    var addedAt: String?
    var downloadedAt: String?
    var likedAt: String?
    /// Unix timestamp in seconds, when supplied by the server.
    var releasedAt: Int?
    var likesPosition: Int?
    var localOnly: Bool?
    var liked: Bool?
    var inLibrary: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, duration, downloaded, availability, liked
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
        case addedAt = "added_at"
        case downloadedAt = "downloaded_at"
        case likedAt = "liked_at"
        case releasedAt = "released_at"
        case likesPosition = "likes_position"
        case localOnly = "local_only"
        case inLibrary = "in_library"
    }

    init(
        id: String, title: String, artist: String, duration: Double? = nil,
        downloaded: Bool = false, artworkURL: String? = nil, permalinkURL: String? = nil,
        availability: String? = nil, addedAt: String? = nil, downloadedAt: String? = nil,
        likedAt: String? = nil, releasedAt: Int? = nil, likesPosition: Int? = nil,
        localOnly: Bool? = nil, liked: Bool? = nil, inLibrary: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.downloaded = downloaded
        self.artworkURL = artworkURL
        self.permalinkURL = permalinkURL
        self.availability = availability
        self.addedAt = addedAt
        self.downloadedAt = downloadedAt
        self.likedAt = likedAt
        self.releasedAt = releasedAt
        self.likesPosition = likesPosition
        self.localOnly = localOnly
        self.liked = liked
        self.inLibrary = inLibrary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let stringID = try? container.decode(String.self, forKey: .id) {
            id = stringID
        } else if let integerID = try? container.decode(Int64.self, forKey: .id) {
            id = String(integerID)
        } else {
            id = String(try container.decode(UInt64.self, forKey: .id))
        }
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        downloaded = try container.decodeIfPresent(Bool.self, forKey: .downloaded) ?? false
        artworkURL = try container.decodeIfPresent(String.self, forKey: .artworkURL)
        permalinkURL = try container.decodeIfPresent(String.self, forKey: .permalinkURL)
        availability = try container.decodeIfPresent(String.self, forKey: .availability)
        addedAt = try container.decodeIfPresent(String.self, forKey: .addedAt)
        downloadedAt = try container.decodeIfPresent(String.self, forKey: .downloadedAt)
        likedAt = try container.decodeIfPresent(String.self, forKey: .likedAt)
        releasedAt = try container.decodeIfPresent(Int.self, forKey: .releasedAt)
        likesPosition = try container.decodeIfPresent(Int.self, forKey: .likesPosition)
        liked = try container.decodeIfPresent(Bool.self, forKey: .liked)
        inLibrary = try container.decodeIfPresent(Bool.self, forKey: .inLibrary)

        // SQLite emits this column as 0/1; other clients may encode it as a Boolean.
        if !container.contains(.localOnly) {
            localOnly = nil
        } else if try container.decodeNil(forKey: .localOnly) {
            localOnly = nil
        } else if let value = try? container.decode(Bool.self, forKey: .localOnly) {
            localOnly = value
        } else {
            let value = try container.decode(Int.self, forKey: .localOnly)
            guard value == 0 || value == 1 else {
                throw DecodingError.dataCorruptedError(
                    forKey: .localOnly, in: container, debugDescription: "Expected 0 or 1"
                )
            }
            localOnly = value == 1
        }
    }
}

struct ServerStatus: Codable {
    var connected: Bool
    var canLike: Bool
    var likesRevision: String?
    var profileURL: String
    var syncRunning: Bool
    var activeRunID: Int?
    var totalTracks: Int
    var downloadedTracks: Int
    var lastSync: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case connected, error
        case canLike = "can_like"
        case likesRevision = "likes_revision"
        case profileURL = "profile_url"
        case syncRunning = "sync_running"
        case activeRunID = "active_run_id"
        case totalTracks = "total_tracks"
        case downloadedTracks = "downloaded_tracks"
        case lastSync = "last_sync"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        canLike = try container.decodeIfPresent(Bool.self, forKey: .canLike) ?? false
        likesRevision = try container.decodeIfPresent(String.self, forKey: .likesRevision)
        profileURL = try container.decodeIfPresent(String.self, forKey: .profileURL) ?? ""
        syncRunning = try container.decodeIfPresent(Bool.self, forKey: .syncRunning) ?? false
        activeRunID = try container.decodeIfPresent(Int.self, forKey: .activeRunID)
        totalTracks = try container.decodeIfPresent(Int.self, forKey: .totalTracks) ?? 0
        downloadedTracks = try container.decodeIfPresent(Int.self, forKey: .downloadedTracks) ?? 0
        lastSync = try container.decodeIfPresent(String.self, forKey: .lastSync)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }
}

enum NativeAPIError: LocalizedError {
    case invalidServerURL
    case invalidRequestURL
    case invalidTrackID
    case invalidResponse
    case invalidJSON
    case incompleteCatalog
    case server(statusCode: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Укажите адрес сервера HTTP или HTTPS без пути, учётных данных и параметров."
        case .invalidRequestURL:
            return "Некорректный адрес запроса к серверу."
        case .invalidTrackID:
            return "Некорректный идентификатор трека."
        case .invalidResponse:
            return "Сервер вернул некорректный ответ."
        case .invalidJSON:
            return "Не удалось прочитать ответ сервера."
        case .incompleteCatalog:
            return "Сервер вернул неполную коллекцию. Попробуйте обновить её ещё раз."
        case let .server(statusCode, message):
            if let message = message, !message.isEmpty {
                return "\(message) (HTTP \(statusCode))"
            }
            return "Ошибка сервера (HTTP \(statusCode))."
        }
    }
}

private func nativeSameOrigin(_ first: URL, _ second: URL) -> Bool {
    guard let a = URLComponents(url: first, resolvingAgainstBaseURL: false),
          let b = URLComponents(url: second, resolvingAgainstBaseURL: false),
          let scheme = a.scheme?.lowercased(), ["http", "https"].contains(scheme),
          scheme == b.scheme?.lowercased(),
          let host = a.host?.lowercased(), !host.isEmpty, host == b.host?.lowercased(),
          a.user == nil, a.password == nil, b.user == nil, b.password == nil else {
        return false
    }
    let defaultPort = scheme == "https" ? 443 : 80
    return (a.port ?? defaultPort) == (b.port ?? defaultPort)
}

private final class NativeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let origin: URL

    init(origin: URL) {
        self.origin = origin
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destination = request.url, nativeSameOrigin(origin, destination) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    private static let addressKey = "lostcloud.serverAddress"
    private static let defaultServer = URL(string: "http://127.0.0.1:8765/")!

    @Published var tracks: [Track] = [] {
        didSet { rebuildTrackIndex() }
    }
    private var tracksByID: [String: Track] = [:]

    private var catalogRevision: UInt64 = 0
    private var cacheLoadTask: Task<Void, Never>?
    private let cacheWriter = CatalogCacheWriter()

    private func rebuildTrackIndex() {
        catalogRevision &+= 1
        tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func track(withID id: String) -> Track? { tracksByID[id] }
    @Published var status: ServerStatus?
    @Published var errorMessage: String?
    @Published var isLoading = false
    @Published var serverURL: URL {
        didSet {
            guard serverURL != oldValue else { return }
            serverGeneration &+= 1
            latestRefresh &+= 1
            activeOperations = 0
            tracks = []
            snapshotETag = nil
            loadCachedCatalog()
            status = nil
            errorMessage = nil
            isLoading = false
            UserDefaults.standard.set(serverURL.absoluteString, forKey: Self.addressKey)
        }
    }

    private var serverGeneration: UInt64 = 0
    private var latestRefresh: UInt64 = 0
    private var activeOperations = 0
    private var snapshotETag: String?

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.addressKey)
        let preset = Bundle.main.object(forInfoDictionaryKey: "LostCloudServer") as? String
        serverURL = saved.flatMap(Self.parseServer) ?? preset.flatMap(Self.parseServer) ?? Self.defaultServer
        let cached = Self.readCache(for: serverURL)
        if !cached.tracks.isEmpty {
            tracks = cached.tracks
            snapshotETag = cached.etag
        }
    }

    /// Changes and saves the server without starting a network request.
    func setServer(_ address: String) throws {
        guard let parsed = Self.parseServer(address) else { throw NativeAPIError.invalidServerURL }
        serverURL = parsed
        // Also persist an unchanged default or an equivalent normalized address.
        UserDefaults.standard.set(parsed.absoluteString, forKey: Self.addressKey)
    }

    /// Resolves server-relative media paths and preserves absolute artwork URLs.
    /// An invalid reference falls back to the server root; `request` rejects it instead.
    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: serverURL)?.absoluteURL ?? serverURL
    }

    /// Requests JSON from the selected server. Supply a Decodable response type with
    /// its own CodingKeys for snake_case API fields. Binary media should use `url`.
    func request<T: Decodable>(
        _ path: String, method: String = "GET", body: Data? = nil
    ) async throws -> T {
        let origin = serverURL
        guard let destination = URL(string: path, relativeTo: origin)?.absoluteURL,
              nativeSameOrigin(origin, destination) else {
            throw NativeAPIError.invalidRequestURL
        }
        var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(
            for: request, delegate: NativeRedirectDelegate(origin: origin)
        )
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw NativeAPIError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = (object?["detail"] as? String) ?? (object?["error"] as? String)
            throw NativeAPIError.server(statusCode: http.statusCode, message: message)
        }
        do {
            return try await Task.detached(priority: .userInitiated) {
                try JSONDecoder().decode(T.self, from: data)
            }.value
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NativeAPIError.invalidJSON
        }
    }

    /// Refreshes status and the complete library independently, preserving the last
    /// successful value for either part if the corresponding request fails.
    func refresh() async {
        let generation = serverGeneration
        latestRefresh &+= 1
        let refreshID = latestRefresh
        beginOperation()
        defer { endOperation(generation: generation) }
        errorMessage = nil
        var failures: [String] = []

        do {
            let next: ServerStatus = try await request("/api/status")
            guard isCurrentRefresh(generation, refreshID) else { return }
            status = next
        } catch {
            guard isCurrentRefresh(generation, refreshID), !isCancellation(error) else { return }
            failures.append("Статус: \(error.localizedDescription)")
        }

        do {
            if let fetched = try await loadLibrary(generation: generation, refreshID: refreshID) {
                guard isCurrentRefresh(generation, refreshID) else { return }
                tracks = fetched.tracks
                snapshotETag = fetched.etag
                let origin = serverURL
                let writer = cacheWriter
                let etag = fetched.etag
                Task { await writer.write(fetched.tracks, etag: etag, for: origin, revision: refreshID) }
            }
        } catch {
            guard isCurrentRefresh(generation, refreshID), !isCancellation(error) else { return }
            failures.append("Коллекция: \(error.localizedDescription)")
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    /// Starts a server-side sync; the server completes it asynchronously.
    func sync() async {
        await mutate(path: "/api/sync", method: "POST")
    }

    func delete(_ track: Track) async {
        await mutateTrack(track, prefix: "/api/tracks/", method: "DELETE")
    }

    /// Saves an already indexed search/artist track to the server library.
    func save(_ track: Track) async {
        await mutateTrack(track, prefix: "/api/library/tracks/", method: "PUT")
    }

    private struct CatalogPage: Decodable {
        let items: [Track]
        let total: Int
    }

    private struct CachedCatalog: Codable, Sendable {
        let server: String
        let tracks: [Track]
    }

    nonisolated private static var binaryCacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("lostcloud-catalog.bin")
    }

    nonisolated private static var legacyCacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("lostcloud-catalog.json")
    }

    nonisolated private static func readCache(for server: URL) -> (tracks: [Track], etag: String?) {
        let serverStr = server.absoluteString
        if let url = binaryCacheURL, let data = try? Data(contentsOf: url),
           let decoded = BinaryCatalog.decode(data), decoded.server == serverStr {
            return (decoded.tracks, decoded.etag)
        }
        // One-time transparent migration from legacy JSON cache.
        if let url = legacyCacheURL, let data = try? Data(contentsOf: url),
           let cache = try? JSONDecoder().decode(CachedCatalog.self, from: data),
           cache.server == serverStr {
            return (cache.tracks, nil)
        }
        return ([], nil)
    }

    nonisolated fileprivate static func writeCache(_ tracks: [Track], etag: String?, for server: URL) {
        guard let url = binaryCacheURL else { return }
        let data = BinaryCatalog.encode(server: server.absoluteString, etag: etag, tracks: tracks)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func loadCachedCatalog() {
        cacheLoadTask?.cancel()
        let origin = serverURL
        let generation = serverGeneration
        let revision = catalogRevision
        cacheLoadTask = Task {
            let cached = await Task.detached(priority: .userInitiated) {
                Self.readCache(for: origin)
            }.value
            guard !Task.isCancelled, serverGeneration == generation,
                  catalogRevision == revision, !cached.tracks.isEmpty else { return }
            tracks = cached.tracks
            snapshotETag = cached.etag
        }
    }

    private struct Acknowledgement: Decodable {}

    /// Fetches the library snapshot with conditional ETag (`If-None-Match`).
    /// Returns `nil` on HTTP 304 Not Modified so the client skips JSON decode,
    /// disk rewrite, and UI re-sort completely.
    private func loadLibrary(generation: UInt64, refreshID: UInt64) async throws -> (tracks: [Track], etag: String?)? {
        let origin = serverURL
        if let destination = URL(string: "/api/tracks/snapshot", relativeTo: origin)?.absoluteURL,
           nativeSameOrigin(origin, destination) {
            var req = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let etag = snapshotETag, !tracks.isEmpty {
                req.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            let (data, response) = try await URLSession.shared.data(
                for: req, delegate: NativeRedirectDelegate(origin: origin)
            )
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw NativeAPIError.invalidResponse }
            if http.statusCode == 304 && !tracks.isEmpty {
                return nil
            }
            if (200...299).contains(http.statusCode) {
                let etag = http.value(forHTTPHeaderField: "ETag")
                do {
                    let snapshot = try await Task.detached(priority: .userInitiated) {
                        try JSONDecoder().decode(CatalogPage.self, from: data)
                    }.value
                    return (snapshot.items, etag)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw NativeAPIError.invalidJSON
                }
            }
            if http.statusCode != 404 {
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let message = (object?["detail"] as? String) ?? (object?["error"] as? String)
                throw NativeAPIError.server(statusCode: http.statusCode, message: message)
            }
        }

        var items: [Track] = []
        var offset = 0
        let limit = 200
        while true {
            try Task.checkCancellation()
            guard isCurrentRefresh(generation, refreshID) else { throw CancellationError() }
            let page: CatalogPage = try await request("/api/tracks?offset=\(offset)&limit=\(limit)")
            guard isCurrentRefresh(generation, refreshID) else { throw CancellationError() }
            guard page.total >= 0 else { throw NativeAPIError.invalidResponse }
            items.append(contentsOf: page.items)
            offset += page.items.count
            if offset >= page.total { return (items, nil) }
            guard !page.items.isEmpty else { throw NativeAPIError.incompleteCatalog }
        }
    }

    private func mutateTrack(_ track: Track, prefix: String, method: String) async {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !track.id.isEmpty, track.id != ".", track.id != "..",
              let encoded = track.id.addingPercentEncoding(withAllowedCharacters: allowed) else {
            errorMessage = NativeAPIError.invalidTrackID.localizedDescription
            return
        }
        await mutate(path: prefix + encoded, method: method)
    }

    private func mutate(path: String, method: String) async {
        let generation = serverGeneration
        beginOperation()
        defer { endOperation(generation: generation) }
        errorMessage = nil
        do {
            let _: Acknowledgement = try await request(path, method: method)
            guard generation == serverGeneration else { return }
            await refresh()
        } catch {
            guard generation == serverGeneration, !isCancellation(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func beginOperation() {
        activeOperations += 1
        isLoading = true
    }

    private func endOperation(generation: UInt64) {
        guard generation == serverGeneration else { return }
        activeOperations -= 1
        isLoading = activeOperations > 0
    }

    private func isCurrentRefresh(_ generation: UInt64, _ refreshID: UInt64) -> Bool {
        generation == serverGeneration && refreshID == latestRefresh
    }

    private func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func parseServer(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        parts.scheme = scheme
        parts.path = "/"
        return parts.url
    }
}

/// Resolve SoundCloud's track station, then register its tracks through the
/// server's existing search API so that its audio and artwork endpoints can serve them.
enum TrackStation {
    private struct Response: Decodable {
        let collection: [Candidate]
    }
    private struct Candidate: Decodable, Sendable {
        struct User: Decodable, Sendable { let username: String? }
        let id: Int64
        let title: String?
        let user: User?
    }
    private struct SearchPage: Decodable { let items: [Track] }
    enum StationError: LocalizedError {
        case unsupported, unavailable, noTracks
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Для этого трека нет идентификатора SoundCloud."
            case .unavailable: return "Не удалось получить станцию SoundCloud. Проверьте подключение и повторите попытку."
            case .noTracks: return "Не удалось найти доступные треки этой станции на сервере."
            }
        }
    }

    static func tracks(for seed: Track, server: URL) async throws -> [Track] {
        guard !seed.id.isEmpty, seed.id.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw StationError.unsupported }
        var components = URLComponents(string: "https://api-v2.soundcloud.com/stations/soundcloud:track-stations:\(seed.id)/tracks")!
        components.queryItems = [URLQueryItem(name: "client_id", value: "QhVEWrrJKvW4uSU5u5EoI0FTXYUGzy5k"), URLQueryItem(name: "limit", value: "30")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
        let data: Data
        do {
            let (body, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw StationError.unavailable }
            data = body
        } catch is CancellationError { throw CancellationError() }
        catch { throw StationError.unavailable }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw StationError.unavailable }
        var seen: Set<String> = [seed.id]
        let candidates = Array(response.collection.filter { item in
            let id = String(item.id)
            return item.id > 0 && !(item.title ?? "").isEmpty && seen.insert(id).inserted
        }.prefix(20))
        guard !candidates.isEmpty else { throw StationError.noTracks }
        let found = await withTaskGroup(of: (Int, Track?).self, returning: [Track].self) { group in
            var next = 0
            func add(_ index: Int) {
                let item = candidates[index]
                group.addTask { (index, await resolve(item, server: server)) }
            }
            while next < min(4, candidates.count) { add(next); next += 1 }
            var results: [(Int, Track)] = []
            while let (index, track) = await group.next() {
                if let track { results.append((index, track)) }
                if !Task.isCancelled && next < candidates.count { add(next); next += 1 }
            }
            return results.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        try Task.checkCancellation()
        guard !found.isEmpty else { throw StationError.noTracks }
        return [seed] + found
    }

    private static func resolve(_ candidate: Candidate, server: URL) async -> Track? {
        guard let endpoint = URL(string: "/api/search/tracks", relativeTo: server)?.absoluteURL,
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        let query = String(((candidate.user?.username ?? "") + " " + (candidate.title ?? "")).prefix(200))
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "30")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        guard let (body, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let result = try? JSONDecoder().decode(SearchPage.self, from: body) else { return nil }
        return result.items.first { $0.id == String(candidate.id) }
    }
}

/// Compact versioned binary format (`LCB1`) for near-instant cold-launch catalog loading.
/// Interns `"available"` and `"/api/artwork/<id>"` via flag bits and verifies integrity with FNV-1a 64.
enum BinaryCatalog {
    private static let magic: UInt32 = 0x3242434C // "LCB2" (includes FNV-1a checksum + string interning)
    private static let availAvailable = "available"
    private static let artworkPrefix = "/api/artwork/"

    @inline(__always)
    private static func fnv1a64(_ ptr: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        var i = 0
        while i < count {
            h ^= UInt64(ptr[i])
            h &*= 1099511628211
            i &+= 1
        }
        return h
    }

    static func encode(server: String, etag: String?, tracks: [Track]) -> Data {
        var out = Data()
        out.reserveCapacity(tracks.count * 320 + 64)

        @inline(__always) func putU32(_ v: UInt32) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putU64(_ v: UInt64) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putI64(_ v: Int64) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putStr(_ s: String) {
            var copy = s
            copy.withUTF8 { buf in
                var len = UInt32(buf.count)
                while len >= 0x80 { out.append(UInt8((len & 0x7F) | 0x80)); len >>= 7 }
                out.append(UInt8(len))
                if let p = buf.baseAddress, buf.count > 0 { out.append(p, count: buf.count) }
            }
        }

        putU32(magic)
        putStr(server)
        putStr(etag ?? "")
        putU32(UInt32(tracks.count))
        for t in tracks {
            var flags: UInt32 = 0
            if t.downloaded { flags |= 1 << 0 }
            if t.duration != nil { flags |= 1 << 1 }
            let isLocalArtwork = t.artworkURL == (artworkPrefix + t.id)
            if isLocalArtwork {
                flags |= 1 << 16
            } else if t.artworkURL != nil {
                flags |= 1 << 2
            }
            if t.permalinkURL != nil { flags |= 1 << 3 }
            let isAvail = t.availability == availAvailable
            if isAvail {
                flags |= 1 << 17
            } else if t.availability != nil {
                flags |= 1 << 4
            }
            if t.addedAt != nil { flags |= 1 << 5 }
            if t.downloadedAt != nil { flags |= 1 << 6 }
            if t.likedAt != nil { flags |= 1 << 7 }
            if t.releasedAt != nil { flags |= 1 << 8 }
            if t.likesPosition != nil { flags |= 1 << 9 }
            if let lo = t.localOnly { flags |= 1 << 10; if lo { flags |= 1 << 11 } }
            if let lk = t.liked { flags |= 1 << 12; if lk { flags |= 1 << 13 } }
            if let il = t.inLibrary { flags |= 1 << 14; if il { flags |= 1 << 15 } }
            putU32(flags)
            putStr(t.id)
            putStr(t.title)
            putStr(t.artist)
            if let v = t.duration { putI64(Int64(bitPattern: v.bitPattern)) }
            if !isLocalArtwork, let v = t.artworkURL { putStr(v) }
            if let v = t.permalinkURL { putStr(v) }
            if !isAvail, let v = t.availability { putStr(v) }
            if let v = t.addedAt { putStr(v) }
            if let v = t.downloadedAt { putStr(v) }
            if let v = t.likedAt { putStr(v) }
            if let v = t.releasedAt { putI64(Int64(v)) }
            if let v = t.likesPosition { putI64(Int64(v)) }
        }
        let checksum = out.withUnsafeBytes { raw -> UInt64 in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return fnv1a64(base, count: raw.count)
        }
        putU64(checksum)
        return out
    }

    static func decode(_ data: Data) -> (server: String, etag: String?, tracks: [Track])? {
        data.withUnsafeBytes { raw in
            guard raw.count >= 16, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let payloadCount = raw.count - 8
            var expectedChecksum: UInt64 = 0
            memcpy(&expectedChecksum, base.advanced(by: payloadCount), 8)
            guard UInt64(littleEndian: expectedChecksum) == fnv1a64(base, count: payloadCount) else { return nil }

            var pos = 0
            @inline(__always) func getU32() -> UInt32? {
                guard pos &+ 4 <= payloadCount else { return nil }
                var v: UInt32 = 0; memcpy(&v, base.advanced(by: pos), 4); pos &+= 4; return UInt32(littleEndian: v)
            }
            @inline(__always) func getI64() -> Int64? {
                guard pos &+ 8 <= payloadCount else { return nil }
                var v: Int64 = 0; memcpy(&v, base.advanced(by: pos), 8); pos &+= 8; return Int64(littleEndian: v)
            }
            @inline(__always) func getStr() -> String? {
                var len = 0, shift = 0
                while pos < payloadCount {
                    let b = base[pos]; pos &+= 1
                    len |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift &+= 7
                    if shift > 28 { return nil }
                }
                guard pos &+ len <= payloadCount else { return nil }
                let s = String(decoding: UnsafeBufferPointer(start: base.advanced(by: pos), count: len), as: UTF8.self)
                pos &+= len
                return s
            }

            guard getU32() == magic, let server = getStr(), let etagRaw = getStr(), let count = getU32() else { return nil }
            var tracks: [Track] = []
            tracks.reserveCapacity(Int(count))
            for _ in 0..<Int(count) {
                guard let flags = getU32(), let id = getStr(), let title = getStr(), let artist = getStr() else { return nil }
                let downloaded = (flags & (1 << 0)) != 0
                let duration: Double? = (flags & (1 << 1)) != 0 ? getI64().map { Double(bitPattern: UInt64(bitPattern: $0)) } : nil
                let artworkURL: String? = (flags & (1 << 16)) != 0 ? (artworkPrefix + id) : ((flags & (1 << 2)) != 0 ? getStr() : nil)
                let permalinkURL: String? = (flags & (1 << 3)) != 0 ? getStr() : nil
                let availability: String? = (flags & (1 << 17)) != 0 ? availAvailable : ((flags & (1 << 4)) != 0 ? getStr() : nil)
                let addedAt: String? = (flags & (1 << 5)) != 0 ? getStr() : nil
                let downloadedAt: String? = (flags & (1 << 6)) != 0 ? getStr() : nil
                let likedAt: String? = (flags & (1 << 7)) != 0 ? getStr() : nil
                let releasedAt: Int? = (flags & (1 << 8)) != 0 ? getI64().map { Int($0) } : nil
                let likesPosition: Int? = (flags & (1 << 9)) != 0 ? getI64().map { Int($0) } : nil
                let localOnly: Bool? = (flags & (1 << 10)) != 0 ? ((flags & (1 << 11)) != 0) : nil
                let liked: Bool? = (flags & (1 << 12)) != 0 ? ((flags & (1 << 13)) != 0) : nil
                let inLibrary: Bool? = (flags & (1 << 14)) != 0 ? ((flags & (1 << 15)) != 0) : nil
                tracks.append(Track(
                    id: id, title: title, artist: artist, duration: duration, downloaded: downloaded,
                    artworkURL: artworkURL, permalinkURL: permalinkURL, availability: availability,
                    addedAt: addedAt, downloadedAt: downloadedAt, likedAt: likedAt,
                    releasedAt: releasedAt, likesPosition: likesPosition,
                    localOnly: localOnly, liked: liked, inLibrary: inLibrary
                ))
            }
            return (server, etagRaw.isEmpty ? nil : etagRaw, tracks)
        }
    }
}

/// Serializes catalog writes away from the main thread and ignores stale completions.
private actor CatalogCacheWriter {
    private var latestRevision: UInt64 = 0
    func write(_ tracks: [Track], etag: String?, for server: URL, revision: UInt64) {
        guard revision >= latestRevision else { return }
        latestRevision = revision
        LibraryStore.writeCache(tracks, etag: etag, for: server)
    }
}
