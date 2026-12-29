import Combine
import Foundation

struct ServerStatus: Codable {
    var connected: Bool
    var soundcloudAuth: String?
    var soundcloudSource: String?
    var soundcloudConfigured: Bool?
    var soundcloudUsername: String?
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
        case soundcloudAuth = "soundcloud_auth"
        case soundcloudSource = "soundcloud_auth_source"
        case soundcloudConfigured = "soundcloud_configured"
        case soundcloudUsername = "soundcloud_username"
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
        soundcloudAuth = try container.decodeIfPresent(String.self, forKey: .soundcloudAuth)
        soundcloudSource = try container.decodeIfPresent(String.self, forKey: .soundcloudSource)
        soundcloudConfigured = try container.decodeIfPresent(Bool.self, forKey: .soundcloudConfigured)
        soundcloudUsername = try container.decodeIfPresent(String.self, forKey: .soundcloudUsername)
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

enum ArchiveState: Equatable {
    case idle, saving, saved, failed
}

@MainActor
final class LibraryStore: ObservableObject {
    private static let privateLibrarySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()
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
    weak var feedback: AppFeedback?
    @Published private var archiveStates: [String: ArchiveState] = [:]
    @Published private(set) var recentTracks: [Track] = []
    private var recentKey: String { "lostcloud.recent." + serverURL.absoluteString }

    private func loadRecentTracks() {
        let data = UserDefaults.standard.data(forKey: recentKey) ?? Data()
        recentTracks = (try? JSONDecoder().decode([Track].self, from: data)) ?? []
    }

    private func persistRecentTracks() {
        UserDefaults.standard.set(try? JSONEncoder().encode(recentTracks), forKey: recentKey)
    }

    func recordRecent(_ track: Track) {
        guard recentTracks.first?.id != track.id else { return }
        recentTracks = [track] + Array(recentTracks.filter { $0.id != track.id }.prefix(9))
        persistRecentTracks()
    }

    func clearRecentTracks() {
        recentTracks = []
        UserDefaults.standard.removeObject(forKey: recentKey)
    }

    func removeRecentTrack(_ track: Track) {
        recentTracks.removeAll { $0.id == track.id }
        persistRecentTracks()
    }

    func archiveState(_ track: Track) -> ArchiveState {
        if let state = archiveStates[track.id] { return state }
        return tracksByID[track.id] != nil || track.inLibrary == true ? .saved : .idle
    }

    @Published var status: ServerStatus?
    @Published var errorMessage: String?
    @Published var isLoading = false
    @Published var serverURL: URL {
        didSet {
            guard serverURL != oldValue else { return }
            serverGeneration &+= 1
            latestRefresh &+= 1
            startingSync = false
            activeOperations = 0
            archiveStates = [:]
            loadRecentTracks()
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
        loadRecentTracks()
        let cached = Self.readCache(for: serverURL)
        if !cached.tracks.isEmpty {
            tracks = cached.tracks
            // Property observers may not run during initialization.
            if tracksByID.isEmpty { rebuildTrackIndex() }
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
        if path.hasPrefix("/api/soundcloud/") && method == "POST" {
            request.setValue("1", forHTTPHeaderField: "X-LostCloud")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let session = path == "/api/soundcloud/library" ? Self.privateLibrarySession : URLSession.shared
        let (data, response) = try await session.data(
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
    @discardableResult
    func refresh() async -> Bool {
        let generation = serverGeneration
        latestRefresh &+= 1
        let refreshID = latestRefresh
        beginOperation()
        defer { endOperation(generation: generation) }
        errorMessage = nil
        var failures: [String] = []

        do {
            let next: ServerStatus = try await request("/api/status")
            guard isCurrentRefresh(generation, refreshID) else { return false }
            status = next
        } catch {
            guard isCurrentRefresh(generation, refreshID), !isCancellation(error) else { return false }
            failures.append("Статус: \(error.localizedDescription)")
        }

        do {
            if let fetched = try await loadLibrary(generation: generation, refreshID: refreshID) {
                guard isCurrentRefresh(generation, refreshID), !Task.isCancelled else { return false }
                tracks = fetched.tracks
                snapshotETag = fetched.etag
                let origin = serverURL
                let writer = cacheWriter
                let etag = fetched.etag
                Task { await writer.write(fetched.tracks, etag: etag, for: origin, revision: refreshID) }
            }
        } catch {
            guard isCurrentRefresh(generation, refreshID), !isCancellation(error) else { return false }
            failures.append("Коллекция: \(error.localizedDescription)")
        }
        guard isCurrentRefresh(generation, refreshID), !Task.isCancelled else { return false }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return failures.isEmpty
    }

    private var startingSync = false

    /// Starts a server-side sync; the server completes it asynchronously.
    func sync() async {
        guard !startingSync, status?.syncRunning != true else { return }
        let generation = serverGeneration
        startingSync = true
        defer { if generation == serverGeneration { startingSync = false } }
        await mutate(path: "/api/sync", method: "POST")
    }

    func delete(_ track: Track) async {
        _ = await deleteBatch([track])
    }

    // Only refresh once, even when some requests fail. Never retry a deletion implicitly.
    func deleteBatch(_ tracks: [Track]) async -> [Track] {
        let generation = serverGeneration
        guard !tracks.isEmpty else { return [] }
        guard !startingSync, status?.syncRunning != true else {
            errorMessage = "Дождитесь завершения синхронизации перед удалением."
            return tracks
        }
        var failed: [Track] = []
        var lastFailure: String?
        for (index, track) in tracks.enumerated() {
            guard generation == serverGeneration else { return [] }
            guard !Task.isCancelled else { return failed + Array(tracks[index...]) }
            do {
                let id = try encodedID(track)
                let _: Acknowledgement = try await request("/api/tracks/" + id, method: "DELETE")
                guard generation == serverGeneration else { return [] }
                archiveStates[track.id] = ArchiveState.idle
            } catch {
                failed.append(track)
                lastFailure = error.localizedDescription
            }
        }
        guard generation == serverGeneration else { return [] }
        await refresh()
        guard generation == serverGeneration else { return [] }
        if let lastFailure {
            errorMessage = "Не удалось удалить: \(failed.count). \(lastFailure)"
        }
        return failed
    }

    func save(_ track: Track) async {
        let generation = serverGeneration
        let state = archiveState(track)
        guard state != .saving, state != .saved else { return }
        archiveStates[track.id] = .saving
        do {
            let id = try encodedID(track)
            let _: Acknowledgement = try await request("/api/library/tracks/" + id, method: "PUT")
        } catch {
            guard generation == serverGeneration else { return }
            if isCancellation(error) {
                archiveStates[track.id] = .idle
                return
            }
            archiveStates[track.id] = .failed
            errorMessage = error.localizedDescription
            feedback?.show("Не удалось добавить в архив", action: "Повторить") { [weak self] in
                Task { @MainActor in
                    guard let self, self.serverGeneration == generation else { return }
                    await self.save(track)
                }
            }
            return
        }
        guard generation == serverGeneration else { return }
        archiveStates[track.id] = .saved
        feedback?.show("Добавлено в архив")
        let refreshed = await refresh()
        guard generation == serverGeneration else { return }
        if !refreshed {
            feedback?.show("Сохранено. Не удалось обновить медиатеку", action: "Обновить") { [weak self] in
                Task { @MainActor in
                    guard let self, self.serverGeneration == generation else { return }
                    await self.refresh()
                }
            }
        }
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
                        let page = try JSONDecoder().decode(CatalogPage.self, from: data)
                        guard page.items.count == page.total, Set(page.items.map(\.id)).count == page.total else {
                            throw NativeAPIError.incompleteCatalog
                        }
                        return page
                    }.value
                    return (snapshot.items, etag)
                } catch let error as NativeAPIError {
                    throw error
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
            if offset >= page.total {
                guard offset == page.total, Set(items.map(\.id)).count == offset else {
                    throw NativeAPIError.incompleteCatalog
                }
                return (items, nil)
            }
            guard !page.items.isEmpty else { throw NativeAPIError.incompleteCatalog }
        }
    }

    private func encodedID(_ track: Track) throws -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard !track.id.isEmpty, track.id != ".", track.id != "..",
              let encoded = track.id.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw NativeAPIError.invalidTrackID
        }
        return encoded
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
        let query = String(((candidate.user?.username ?? "") + " " + (candidate.title ?? "")).prefix(200))
        let path = TrackSearch.path(term: query, offset: 0, limit: 30)
        guard let url = URL(string: path, relativeTo: server)?.absoluteURL else { return nil }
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
    func write(_ tracks: [Track], etag: String?, for server: URL, revision: UInt64) {
        guard revision >= latestRevision else { return }
        latestRevision = revision
        LibraryStore.writeCache(tracks, etag: etag, for: server)
    }
}
