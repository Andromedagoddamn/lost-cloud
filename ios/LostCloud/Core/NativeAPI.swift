import Combine
import Foundation

struct ServerStatus: Decodable, Equatable {
    var soundcloudAuth: String?
    var soundcloudSource: String?
    var soundcloudConfigured: Bool?
    var soundcloudUsername: String?
    var profileURL: String
    var syncRunning: Bool
    var activeRunID: Int?

    enum CodingKeys: String, CodingKey {
        case soundcloudAuth = "soundcloud_auth"
        case soundcloudSource = "soundcloud_auth_source"
        case soundcloudConfigured = "soundcloud_configured"
        case soundcloudUsername = "soundcloud_username"
        case profileURL = "profile_url"
        case syncRunning = "sync_running"
        case activeRunID = "active_run_id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        soundcloudAuth = try container.decodeIfPresent(String.self, forKey: .soundcloudAuth)
        soundcloudSource = try container.decodeIfPresent(String.self, forKey: .soundcloudSource)
        soundcloudConfigured = try container.decodeIfPresent(Bool.self, forKey: .soundcloudConfigured)
        soundcloudUsername = try container.decodeIfPresent(String.self, forKey: .soundcloudUsername)
        profileURL = try container.decodeIfPresent(String.self, forKey: .profileURL) ?? ""
        syncRunning = try container.decodeIfPresent(Bool.self, forKey: .syncRunning) ?? false
        activeRunID = try container.decodeIfPresent(Int.self, forKey: .activeRunID)
    }
}

final class NativeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let origin: URL

    init(origin: URL) {
        self.origin = origin
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let destination = request.url, APIQueryBuilder.sameOrigin(origin, destination) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum ArchiveState: Equatable {
    case idle, saving, saved, failed
}

/// Isolated observable for recently played tracks so recording a listen never
/// invalidates 1,500-row Library or Statistics views.
@MainActor
final class RecentTracksStore: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    private var storageKey = ""
    private let persistQueue = DispatchQueue(label: "LostCloud.recent.disk", qos: .utility)

    func load(for server: URL) {
        storageKey = "lostcloud.recent." + server.absoluteString
        let data = UserDefaults.standard.data(forKey: storageKey) ?? Data()
        tracks = (try? JSONDecoder().decode([Track].self, from: data)) ?? []
    }

    func record(_ track: Track) {
        guard tracks.first?.id != track.id else { return }
        tracks = [track] + Array(tracks.filter { $0.id != track.id }.prefix(9))
        persist()
    }

    func remove(_ track: Track) {
        tracks.removeAll { $0.id == track.id }
        persist()
    }

    private func persist() {
        let snapshot = tracks
        let key = storageKey
        persistQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }
}

/// Isolated observable for per-track archive save states so saving a discovery
/// track does not re-render unrelated screens.
@MainActor
final class ArchiveStateStore: ObservableObject {
    @Published private(set) var states: [String: ArchiveState] = [:]

    func set(_ state: ArchiveState, for trackID: String) {
        if states[trackID] != state {
            states[trackID] = state
        }
    }

    func reset() {
        if !states.isEmpty { states = [:] }
    }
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
    @Published private(set) var catalogRevision: UInt64 = 0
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
            archiveStore.reset()
            recentStore.load(for: serverURL)
            tracks = []
            snapshotETag = nil
            loadCachedCatalog()
            status = nil
            errorMessage = nil
            isLoading = false
            UserDefaults.standard.set(serverURL.absoluteString, forKey: Self.addressKey)
        }
    }

    let recentStore = RecentTracksStore()
    let archiveStore = ArchiveStateStore()
    weak var feedback: AppFeedback?

    private var tracksByID: [String: Track] = [:]
    private var cacheLoadTask: Task<Void, Never>?
    private let cacheWriter = CatalogCacheWriter()
    private var serverGeneration: UInt64 = 0
    private var latestRefresh: UInt64 = 0
    private var activeOperations = 0
    private var snapshotETag: String?
    private var startingSync = false

    private func rebuildTrackIndex() {
        catalogRevision &+= 1
        tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func track(withID id: String) -> Track? { tracksByID[id] }
    var recentTracks: [Track] { recentStore.tracks }

    func recordRecent(_ track: Track) {
        recentStore.record(track)
    }

    func removeRecentTrack(_ track: Track) {
        recentStore.remove(track)
    }

    func archiveState(_ track: Track) -> ArchiveState {
        if let state = archiveStore.states[track.id] { return state }
        return tracksByID[track.id] != nil || track.inLibrary == true ? .saved : .idle
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.addressKey)
        let preset = Bundle.main.object(forInfoDictionaryKey: "LostCloudServer") as? String
        serverURL = saved.flatMap(Self.parseServer) ?? preset.flatMap(Self.parseServer) ?? Self.defaultServer
        recentStore.load(for: serverURL)
        let cached = Self.readCache(for: serverURL)
        if !cached.tracks.isEmpty {
            tracks = cached.tracks
            if tracksByID.isEmpty { rebuildTrackIndex() }
            snapshotETag = cached.etag
        }
    }

    /// Changes and saves the server without starting a network request.
    func setServer(_ address: String) throws {
        guard let parsed = Self.parseServer(address) else { throw NativeAPIError.invalidServerURL }
        serverURL = parsed
        UserDefaults.standard.set(parsed.absoluteString, forKey: Self.addressKey)
    }

    /// Resolves server-relative media paths and preserves absolute URLs.
    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: serverURL)?.absoluteURL ?? serverURL
    }

    /// Executes a same-origin HTTP request against the active server.
    private func rawRequest(
        _ path: String,
        method: String = "GET",
        body: Data? = nil,
        extraHeaders: [String: String] = [:],
        session: URLSession? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let origin = serverURL
        guard let destination = URL(string: path, relativeTo: origin)?.absoluteURL,
              APIQueryBuilder.sameOrigin(origin, destination) else {
            throw NativeAPIError.invalidRequestURL
        }
        var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        if path.hasPrefix("/api/soundcloud/") && method == "POST" {
            request.setValue("1", forHTTPHeaderField: "X-LostCloud")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let chosenSession = session ?? (path == "/api/soundcloud/library" ? Self.privateLibrarySession : URLSession.shared)
        let (data, response) = try await chosenSession.data(
            for: request, delegate: NativeRedirectDelegate(origin: origin)
        )
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw NativeAPIError.invalidResponse }
        return (data, http)
    }

    private static func serverError(statusCode: Int, data: Data) -> NativeAPIError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = (object?["detail"] as? String) ?? (object?["error"] as? String)
        return .server(statusCode: statusCode, message: message)
    }

    /// Requests JSON from the selected server. Binary media should use `url`.
    func request<T: Decodable>(
        _ path: String, method: String = "GET", body: Data? = nil
    ) async throws -> T {
        let (data, http) = try await rawRequest(path, method: method, body: body)
        guard (200...299).contains(http.statusCode) else {
            throw Self.serverError(statusCode: http.statusCode, data: data)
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

    /// Refreshes status and the complete library concurrently, preserving the last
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

        async let statusOutcome: Result<ServerStatus, Error> = {
            do { return .success(try await self.request("/api/status")) }
            catch { return .failure(error) }
        }()
        async let libraryOutcome: Result<(tracks: [Track], etag: String?)?, Error> = {
            do { return .success(try await self.loadLibrary(generation: generation, refreshID: refreshID)) }
            catch { return .failure(error) }
        }()

        let (statusResult, libraryResult) = await (statusOutcome, libraryOutcome)
        guard isCurrentRefresh(generation, refreshID), !Task.isCancelled else { return false }

        switch statusResult {
        case .success(let next):
            if status != next { status = next }
        case .failure(let error):
            if !isCancellationError(error) {
                failures.append("Статус: \(error.localizedDescription)")
            }
        }

        switch libraryResult {
        case .success(let fetched):
            if let fetched {
                tracks = fetched.tracks
                snapshotETag = fetched.etag
                let origin = serverURL
                let writer = cacheWriter
                let etag = fetched.etag
                Task {
                    await writer.write(fetched.tracks, etag: etag, for: origin, generation: generation, revision: refreshID)
                }
            }
        case .failure(let error):
            if !isCancellationError(error) {
                failures.append("Коллекция: \(error.localizedDescription)")
            }
        }

        guard isCurrentRefresh(generation, refreshID), !Task.isCancelled else { return false }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return failures.isEmpty
    }

    /// Starts a server-side sync; the server completes it asynchronously.
    func sync() async {
        guard !startingSync, status?.syncRunning != true else { return }
        let generation = serverGeneration
        startingSync = true
        defer { if generation == serverGeneration { startingSync = false } }
        await mutate(path: "/api/sync", method: "POST")
    }

    /// Deletes tracks sequentially and refreshes once, even if partially cancelled.
    func deleteBatch(_ tracks: [Track]) async -> [Track] {
        let generation = serverGeneration
        guard !tracks.isEmpty else { return [] }
        guard !startingSync, status?.syncRunning != true else {
            errorMessage = "Дождитесь завершения синхронизации перед удалением."
            return tracks
        }
        beginOperation()
        defer { endOperation(generation: generation) }

        var failed: [Track] = []
        var deletedAny = false
        var lastFailure: String?
        var cancelledAt: Int?

        for (index, track) in tracks.enumerated() {
            guard generation == serverGeneration else { return [] }
            if Task.isCancelled {
                cancelledAt = index
                break
            }
            do {
                let id = try encodedID(track)
                let _: EmptyAPIResponse = try await request("/api/tracks/" + id, method: "DELETE")
                guard generation == serverGeneration else { return [] }
                archiveStore.set(.idle, for: track.id)
                deletedAny = true
            } catch {
                if isCancellationError(error) {
                    cancelledAt = index
                    break
                }
                failed.append(track)
                lastFailure = error.localizedDescription
            }
        }

        guard generation == serverGeneration else { return [] }
        if let cancelledAt {
            if deletedAny {
                Task { @MainActor [weak self] in
                    guard let self, self.serverGeneration == generation else { return }
                    await self.refresh()
                }
            }
            return failed + Array(tracks[cancelledAt...])
        }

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
        archiveStore.set(.saving, for: track.id)
        do {
            let id = try encodedID(track)
            let _: EmptyAPIResponse = try await request("/api/library/tracks/" + id, method: "PUT")
        } catch {
            guard generation == serverGeneration else { return }
            if isCancellationError(error) {
                archiveStore.set(.idle, for: track.id)
                return
            }
            archiveStore.set(.failed, for: track.id)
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
        archiveStore.set(.saved, for: track.id)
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

    // MARK: - Catalog Disk Cache

    private struct CatalogPage: Decodable {
        let items: [Track]
        let total: Int
    }

    private struct CachedCatalog: Codable, Sendable {
        let server: String
        let tracks: [Track]
    }

    nonisolated private static var binaryCacheURL: URL {
        CacheStorage.applicationSupportDirectory(excludeFromBackup: true)
            .appendingPathComponent("lostcloud-catalog.bin")
    }

    nonisolated private static var legacyCacheURL: URL {
        CacheStorage.applicationSupportDirectory(excludeFromBackup: true)
            .appendingPathComponent("lostcloud-catalog.json")
    }

    nonisolated private static func readCache(for server: URL) -> (tracks: [Track], etag: String?) {
        let serverStr = server.absoluteString
        if let data = try? Data(contentsOf: binaryCacheURL),
           let decoded = BinaryCatalog.decode(data), decoded.server == serverStr {
            return (decoded.tracks, decoded.etag)
        }
        // One-time transparent migration from legacy JSON cache.
        if let data = try? Data(contentsOf: legacyCacheURL),
           let cache = try? JSONDecoder().decode(CachedCatalog.self, from: data),
           cache.server == serverStr {
            writeCache(cache.tracks, etag: nil, for: server)
            try? FileManager.default.removeItem(at: legacyCacheURL)
            return (cache.tracks, nil)
        }
        return ([], nil)
    }

    nonisolated fileprivate static func writeCache(_ tracks: [Track], etag: String?, for server: URL) {
        let data = BinaryCatalog.encode(server: server.absoluteString, etag: etag, tracks: tracks)
        var destination = binaryCacheURL
        try? CacheStorage.writeProtectedAtomic(data, to: destination)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? destination.setResourceValues(values)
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

    // MARK: - Snapshot & Paginated Loading

    /// Fetches the library snapshot with conditional ETag (`If-None-Match`).
    /// Returns `nil` on HTTP 304 Not Modified so the client skips JSON decode,
    /// disk rewrite, and UI re-sort completely.
    private func loadLibrary(generation: UInt64, refreshID: UInt64) async throws -> (tracks: [Track], etag: String?)? {
        var headers: [String: String] = [:]
        if let etag = snapshotETag, !tracks.isEmpty {
            headers["If-None-Match"] = etag
        }
        let (data, http) = try await rawRequest("/api/tracks/snapshot", extraHeaders: headers)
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
            throw Self.serverError(statusCode: http.statusCode, data: data)
        }

        // Legacy paginated fallback for older servers without /api/tracks/snapshot.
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
        guard let encoded = APIQueryBuilder.encodePathSegment(track.id) else {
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
            let _: EmptyAPIResponse = try await request(path, method: method)
            guard generation == serverGeneration else { return }
            await refresh()
        } catch {
            guard generation == serverGeneration, !isCancellationError(error) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func beginOperation() {
        activeOperations += 1
        if !isLoading { isLoading = true }
    }

    private func endOperation(generation: UInt64) {
        guard generation == serverGeneration else { return }
        activeOperations = max(0, activeOperations - 1)
        let loading = activeOperations > 0
        if isLoading != loading { isLoading = loading }
    }

    private func isCurrentRefresh(_ generation: UInt64, _ refreshID: UInt64) -> Bool {
        generation == serverGeneration && refreshID == latestRefresh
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

/// Resolves SoundCloud's track station, then registers its tracks through the
/// server's search API so audio and artwork endpoints can serve them.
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
        components.queryItems = [
            URLQueryItem(name: "client_id", value: "QhVEWrrJKvW4uSU5u5EoI0FTXYUGzy5k"),
            URLQueryItem(name: "limit", value: "30")
        ]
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
        guard let url = URL(string: path, relativeTo: server)?.absoluteURL,
              APIQueryBuilder.sameOrigin(server, url) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (body, response) = try? await URLSession.shared.data(for: request, delegate: NativeRedirectDelegate(origin: server)),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let result = try? JSONDecoder().decode(SearchPage.self, from: body) else { return nil }
        return result.items.first { $0.id == String(candidate.id) }
    }
}

/// Serializes catalog writes off the main thread and ignores stale generations/revisions.
private actor CatalogCacheWriter {
    private var latestGeneration: UInt64 = 0
    private var latestRevision: UInt64 = 0

    func write(_ tracks: [Track], etag: String?, for server: URL, generation: UInt64, revision: UInt64) {
        if generation < latestGeneration { return }
        if generation == latestGeneration && revision < latestRevision { return }
        latestGeneration = generation
        latestRevision = revision
        LibraryStore.writeCache(tracks, etag: etag, for: server)
    }
}
