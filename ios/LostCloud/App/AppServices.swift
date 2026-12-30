import Combine
import Foundation

/// Non-publishing root service container so `NativeRootView` never invalidates all
/// four tabs on play/pause/skip/auto-cache/sync updates.
@MainActor
final class AppServices: ObservableObject {
    let library: LibraryStore
    let player: PlayerStore
    let listening: ListeningTracker
    let router = LibraryRouter()

    private var subscriptions = Set<AnyCancellable>()
    private var syncPollTask: Task<Void, Never>?

    init() {
        let library = LibraryStore()
        let player = PlayerStore(server: library.serverURL)
        // Start the queue read while the remaining services initialize.
        player.bindLibrary(library)
        player.restore(using: library)
        self.library = library
        self.player = player
        self.listening = ListeningTracker(player: player, library: library)
        router.library = library
        library.feedback = player.feedback

        library.$serverURL.removeDuplicates().dropFirst()
            .sink { [weak self] server in
                guard let self else { return }
                self.stopSyncPolling()
                self.router.cancelReveal()
                self.player.feedback.undoRemoval()
                self.player.feedback.dismiss()
                self.player.switchServer(to: server)
            }
            .store(in: &subscriptions)

        // Do not count restoring a paused session or buffering as a listen.
        player.clock.$elapsed
            .compactMap { [weak player, weak library] position -> (URL, Track)? in
                guard let player, let library, let track = player.current,
                      position > 0, player.phase == .playing else { return nil }
                return (library.serverURL, track)
            }
            .removeDuplicates { $0.0 == $1.0 && $0.1.id == $1.1.id }
            .sink { [weak library] item in
                library?.recordRecent(item.1)
            }
            .store(in: &subscriptions)

        player.$errorMessage.compactMap { $0 }
            .sink { [weak player] message in
                guard player?.errorMessage == message else { return }
                player?.feedback.show(message)
            }
            .store(in: &subscriptions)

        // Poll server status only while a server-side sync is actually running.
        library.$status
            .map { $0?.syncRunning == true }
            .removeDuplicates()
            .sink { [weak self] running in
                guard let self else { return }
                if running {
                    self.startSyncPolling()
                } else {
                    self.stopSyncPolling()
                }
            }
            .store(in: &subscriptions)
    }

    private func startSyncPolling() {
        guard syncPollTask == nil else { return }
        syncPollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
                guard let self, !Task.isCancelled else { break }
                guard self.library.status?.syncRunning == true else { break }
                await self.library.refresh()
            }
            self?.syncPollTask = nil
        }
    }

    private func stopSyncPolling() {
        syncPollTask?.cancel()
        syncPollTask = nil
    }
}
