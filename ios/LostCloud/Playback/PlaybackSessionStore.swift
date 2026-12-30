import Foundation
import UIKit

/// Only the single-track checkpoint is decoded synchronously at launch.
@MainActor
final class PlaybackSessionStore {
    @MainActor
    private final class BackgroundTaskToken {
        var id: UIBackgroundTaskIdentifier = .invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    struct SnapshotInput: Sendable {
        let state: PlaybackQueueState<Track>
        let libraryTracks: [Track]
    }

    private let playbackKey = "lostcloud.native.playback"
    private let writerQueue = DispatchQueue(label: "LostCloud.playback.session", qos: .utility)
    private var restoreTask: Task<Void, Never>?
    private var snapshotWorkItem: DispatchWorkItem?
    var hasPendingSnapshot: Bool { snapshotWorkItem != nil }

    deinit {
        restoreTask?.cancel()
    }

    func cancelPending() {
        restoreTask?.cancel()
        restoreTask = nil
        snapshotWorkItem?.cancel()
        snapshotWorkItem = nil
    }

    func checkpointData() -> Data? {
        UserDefaults.standard.data(forKey: playbackKey)
    }

    func loadRestoredSession(
        for server: URL,
        checkpointData: Data?,
        libraryTracks: [Track],
        completion: @escaping @MainActor @Sendable (RestoredQueueSession<Track>) -> Void
    ) {
        restoreTask?.cancel()
        restoreTask = Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled,
                  let data = try? Data(contentsOf: Self.sessionFileURL(for: server)),
                  !Task.isCancelled else { return }
            // Index an immutable catalog snapshot without crossing back to LibraryStore.
            let tracks = Dictionary(libraryTracks.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            guard !Task.isCancelled, let restored = PlaybackQueueState<Track>.restore(
                sessionData: data,
                checkpointData: checkpointData,
                server: server.absoluteString,
                resourceKey: \.id,
                trackLookup: { tracks[$0] }
            ), !Task.isCancelled else { return }
            await completion(restored)
        }
    }

    func persistQueueSnapshot(
        server: URL,
        makeSnapshot: @escaping () -> SnapshotInput?,
        immediate: Bool = false
    ) {
        // A queue mutation supersedes both the launch restore and any delayed write.
        cancelPending()
        let writeBlock: () -> Void = { [weak self] in
            guard let self else { return }
            self.snapshotWorkItem = nil
            guard let input = makeSnapshot() else { return }
            let token = BackgroundTaskToken()
            if immediate {
                token.id = UIApplication.shared.beginBackgroundTask(
                    withName: "LostCloud.SavePlaybackSession"
                ) {
                    Task { @MainActor in token.end() }
                }
            }
            self.writerQueue.async {
                defer {
                    if immediate { Task { @MainActor in token.end() } }
                }
                let libraryIDs = Set(input.libraryTracks.lazy.map(\.id))
                guard let snapshot = input.state.makeSnapshotV3(
                    server: server.absoluteString, resourceKey: \.id, isInLibrary: libraryIDs.contains
                ), let data = try? JSONEncoder().encode(snapshot) else { return }
                try? CacheStorage.writeProtectedAtomic(data, to: Self.sessionFileURL(for: server))
            }
        }

        if immediate {
            writeBlock()
            return
        }

        let item = DispatchWorkItem(block: writeBlock)
        snapshotWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func persistCheckpoint(_ checkpoint: PlaybackCheckpoint<Track>?) {
        guard let checkpoint else { return }
        let key = playbackKey
        writerQueue.async {
            if let data = try? JSONEncoder().encode(checkpoint) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    nonisolated private static func sessionFileURL(for server: URL) -> URL {
        CacheStorage.applicationSupportDirectory(subpath: "LostCloudPlayback", excludeFromBackup: true)
            .appendingPathComponent("session-\(OfflineAudioStore.fileKey(server.absoluteString)).json")
    }
}
