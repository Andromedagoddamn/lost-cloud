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

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.addressKey)
        let preset = Bundle.main.object(forInfoDictionaryKey: "LostCloudServer") as? String
        serverURL = saved.flatMap(Self.parseServer) ?? preset.flatMap(Self.parseServer) ?? Self.defaultServer
        let cached = Self.readCache(for: serverURL)
        if !cached.isEmpty {
            tracks = cached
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
            let next = try await loadLibrary(generation: generation, refreshID: refreshID)
            guard isCurrentRefresh(generation, refreshID) else { return }
            tracks = next
            let origin = serverURL
            let writer = cacheWriter
            Task { await writer.write(next, for: origin, revision: refreshID) }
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

    nonisolated private static var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("lostcloud-catalog.json")
    }

    nonisolated private static func readCache(for server: URL) -> [Track] {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(CachedCatalog.self, from: data),
              cache.server == server.absoluteString else { return [] }
        return cache.tracks
    }

    nonisolated fileprivate static func writeCache(_ tracks: [Track], for server: URL) {
        guard let url = cacheURL, let data = try? JSONEncoder().encode(CachedCatalog(server: server.absoluteString, tracks: tracks)) else { return }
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
                  catalogRevision == revision, !cached.isEmpty else { return }
            tracks = cached
        }
    }

    private struct Acknowledgement: Decodable {}

    private func loadLibrary(generation: UInt64, refreshID: UInt64) async throws -> [Track] {
        do {
            let snapshot: CatalogPage = try await request("/api/tracks/snapshot")
            return snapshot.items
        } catch NativeAPIError.server(let code, _) where code == 404 {
            // Older servers only expose the paginated endpoint.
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
            if offset >= page.total { return items }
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

/// Serializes catalog writes away from the main thread and ignores stale completions.
private actor CatalogCacheWriter {
    private var latestRevision: UInt64 = 0
    func write(_ tracks: [Track], for server: URL, revision: UInt64) {
        guard revision >= latestRevision else { return }
        latestRevision = revision
        LibraryStore.writeCache(tracks, for: server)
    }
}
