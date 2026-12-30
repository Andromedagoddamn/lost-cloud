import Combine
import Foundation
import UIKit

/// Stores completed listening intervals until the corresponding server accepts them.
@MainActor
final class ListeningTracker: ObservableObject {
    private struct Event: Codable, Sendable {
        let eventID: String
        let trackID: String
        let startedAt: String
        let seconds: Int
        let server: String
        var rejections: Int?

        enum CodingKeys: String, CodingKey {
            case eventID = "event_id"
            case trackID = "track_id"
            case startedAt = "started_at"
            case seconds, server, rejections
        }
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

    private static let maxPendingEvents = 2_000
    private static let maxConflictRetries = 3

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
        if let data = UserDefaults.standard.data(forKey: key),
           let events = try? JSONDecoder().decode([Event].self, from: data) {
            pending = Array(events.suffix(Self.maxPendingEvents))
        } else {
            pending = []
        }

        // All source publishers emit on @MainActor; avoid redundant dispatch hops and per-tick Tasks.
        player.$current.combineLatest(player.$isPlaying)
            .sink { [weak self] track, playing in
                self?.stateChanged(track: track, playing: playing)
            }.store(in: &subscriptions)

        player.clock.$elapsed
            .sink { [weak self] position in
                self?.tick(position)
            }.store(in: &subscriptions)

        library.$status.compactMap { $0 }
            .sink { [weak self] _ in
                guard let self, !self.pending.isEmpty else { return }
                Task { @MainActor in await self.flush() }
            }.store(in: &subscriptions)

        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.checkpointCurrentInterval() }
            .store(in: &subscriptions)

        NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)
            .sink { [weak self] _ in self?.checkpointCurrentInterval() }
            .store(in: &subscriptions)

        Task { await flush() }
    }

    private func stateChanged(track: Track?, playing: Bool) {
        guard playing, let track else {
            finish()
            return
        }
        let activeServer = library.serverURL.absoluteString
        if interval?.trackID != track.id || interval?.server != activeServer {
            finish()
            interval = Interval(
                id: UUID().uuidString,
                trackID: track.id,
                startedAt: isoFormatter.string(from: Date()),
                server: activeServer
            )
        }
    }

    private func tick(_ position: Double) {
        guard var current = interval, position.isFinite else { return }
        let wall = ProcessInfo.processInfo.systemUptime
        if let lastWall = current.lastWall, let lastPosition = current.lastPosition {
            let elapsed = wall - lastWall
            let media = position - lastPosition
            if elapsed > 0 && elapsed < 10 && media >= 0 && media <= elapsed * 1.5 {
                current.seconds += min(elapsed, media)
            }
        }
        current.lastWall = wall
        current.lastPosition = position
        interval = current
    }

    /// Commits accumulated seconds before suspension without interrupting an active play session.
    private func checkpointCurrentInterval() {
        guard let current = interval, current.seconds >= 1 else { return }
        enqueue(current)
        interval = Interval(
            id: UUID().uuidString,
            trackID: current.trackID,
            startedAt: isoFormatter.string(from: Date()),
            server: current.server,
            seconds: 0,
            lastPosition: current.lastPosition,
            lastWall: ProcessInfo.processInfo.systemUptime
        )
        Task { await flush() }
    }

    private func finish() {
        if let current = interval, current.seconds >= 1 {
            enqueue(current)
        }
        interval = nil
        if !pending.isEmpty {
            Task { await flush() }
        }
    }

    private func enqueue(_ current: Interval) {
        pending.append(Event(
            eventID: current.id,
            trackID: current.trackID,
            startedAt: current.startedAt,
            seconds: Int(current.seconds),
            server: current.server,
            rejections: nil
        ))
        if pending.count > Self.maxPendingEvents {
            pending.removeFirst(pending.count - Self.maxPendingEvents)
        }
        persist()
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

    /// Shares a single retry pass with pull-to-refresh so statistics can wait
    /// for acknowledged offline intervals while remaining cancellable by callers.
    func flush() async {
        guard !pending.isEmpty else { return }
        let task: Task<Void, Never>
        if let existing = flushTask {
            task = existing
        } else {
            let created = Task { @MainActor in
                defer { flushTask = nil }
                var deferred = Set<String>()
                while let index = pending.firstIndex(where: {
                    $0.server == library.serverURL.absoluteString && !deferred.contains($0.eventID)
                }) {
                    let event = pending[index]
                    do {
                        let payload = Payload(
                            event_id: event.eventID,
                            track_id: event.trackID,
                            started_at: event.startedAt,
                            seconds: event.seconds
                        )
                        let ack: Ack = try await library.request(
                            "/api/listening/events",
                            method: "POST",
                            body: try JSONEncoder().encode(payload)
                        )
                        guard ack.event_id == event.eventID else { break }
                        pending.removeAll { $0.eventID == event.eventID }
                        persist()
                    } catch let NativeAPIError.server(status, _) where status == 422 {
                        // Permanently malformed payload: drop to avoid infinite re-POST storms.
                        pending.removeAll { $0.eventID == event.eventID }
                        persist()
                    } catch let NativeAPIError.server(status, _) where status == 409 {
                        // Bound retries on conflict (e.g. clock skew) instead of leaking forever.
                        let nextCount = (event.rejections ?? 0) + 1
                        if nextCount >= Self.maxConflictRetries {
                            pending.removeAll { $0.eventID == event.eventID }
                        } else if let currentIdx = pending.firstIndex(where: { $0.eventID == event.eventID }) {
                            pending[currentIdx].rejections = nextCount
                            deferred.insert(event.eventID)
                        }
                        persist()
                    } catch {
                        if event.server == library.serverURL.absoluteString { break }
                    }
                }
            }
            flushTask = created
            task = created
        }

        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            // Do not cancel the shared flush for other callers; just let this caller return promptly if needed.
        }
    }
}
