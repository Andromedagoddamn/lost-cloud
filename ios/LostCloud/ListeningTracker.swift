import Combine
import Foundation

/// Stores completed listening intervals until the corresponding server accepts them.
@MainActor
final class ListeningTracker: ObservableObject {
    private struct Event: Codable, Sendable {
        let eventID: String
        let trackID: String
        let startedAt: String
        let seconds: Int
        let server: String
        enum CodingKeys: String, CodingKey { case eventID = "event_id", trackID = "track_id", startedAt = "started_at", seconds, server }
    }
    private struct Payload: Encodable {
        let event_id: String
        let track_id: String
        let started_at: String
        let seconds: Int
    }
    private struct Ack: Decodable { let event_id: String }
    private struct Interval {
        let id: String
        let trackID: String
        let startedAt: String
        let server: String
        var seconds: Double = 0
        var lastPosition: Double?
        var lastWall: TimeInterval?
    }
    private let library: LibraryStore
    private var subscriptions = Set<AnyCancellable>()
    private var interval: Interval?
    private var pending: [Event]
    private var flushTask: Task<Void, Never>?
    private let key = "lostcloud.native.listeningEvents"
    private let isoFormatter = ISO8601DateFormatter()
    private let diskQueue = DispatchQueue(label: "LostCloud.listening.disk", qos: .utility)

    init(player: PlayerStore, library: LibraryStore) {
        self.library = library
        if let data = UserDefaults.standard.data(forKey: key), let events = try? JSONDecoder().decode([Event].self, from: data) { pending = events }
        else { pending = [] }
        player.$current.combineLatest(player.$isPlaying)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track, playing in
                Task { @MainActor in self?.stateChanged(track: track, playing: playing) }
            }.store(in: &subscriptions)
        player.clock.$elapsed.receive(on: DispatchQueue.main)
            .sink { [weak self] position in
                Task { @MainActor in self?.tick(position) }
            }.store(in: &subscriptions)
        library.$status.compactMap { $0 }
            .sink { [weak self] _ in
                Task { @MainActor in await self?.flush() }
            }.store(in: &subscriptions)
        Task { await flush() }
    }

    private func stateChanged(track: Track?, playing: Bool) {
        guard playing, let track = track else { finish(); return }
        if interval?.trackID != track.id || interval?.server != library.serverURL.absoluteString {
            finish()
            interval = Interval(id: UUID().uuidString, trackID: track.id, startedAt: isoFormatter.string(from: Date()), server: library.serverURL.absoluteString)
        }
    }
    private func tick(_ position: Double) {
        guard var current = interval, position.isFinite else { return }
        let wall = ProcessInfo.processInfo.systemUptime
        if let lastWall = current.lastWall, let lastPosition = current.lastPosition {
            let elapsed = wall - lastWall, media = position - lastPosition
            if elapsed > 0 && elapsed < 10 && media >= 0 && media <= elapsed * 1.5 {
                current.seconds += min(elapsed, media)
            }
        }
        current.lastWall = wall
        current.lastPosition = position
        interval = current
    }
    private func finish() {
        if let current = interval, current.seconds >= 1 {
            pending.append(Event(eventID: current.id, trackID: current.trackID, startedAt: current.startedAt, seconds: Int(current.seconds), server: current.server))
            persist()
        }
        interval = nil
        Task { await flush() }
    }
    private func persist() {
        let snapshot = pending
        let storageKey = key
        diskQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: storageKey)
            }
        }
    }
    /// Share a single retry pass with pull-to-refresh, so statistics can wait
    /// for the server to acknowledge completed offline intervals.
    func flush() async {
        if let flushTask {
            await flushTask.value
            return
        }
        guard !pending.isEmpty else { return }
        let task = Task { @MainActor in
            defer { flushTask = nil }
            var deferred = Set<String>()
            while let event = pending.first(where: {
                $0.server == library.serverURL.absoluteString && !deferred.contains($0.eventID)
            }) {
                do {
                    let payload = Payload(event_id: event.eventID, track_id: event.trackID,
                                          started_at: event.startedAt, seconds: event.seconds)
                    let ack: Ack = try await library.request("/api/listening/events", method: "POST",
                                                             body: try JSONEncoder().encode(payload))
                    guard ack.event_id == event.eventID else { break }
                    pending.removeAll { $0.eventID == event.eventID }
                    persist()
                } catch let NativeAPIError.server(status, _) where status == 409 || status == 422 {
                    // A rejected event (e.g. clock skew) must not block other tracks.
                    // Keep it for a later pass instead of losing listening history.
                    deferred.insert(event.eventID)
                } catch {
                    if event.server == library.serverURL.absoluteString { break }
                }
            }
        }
        flushTask = task
        await task.value
    }
}
