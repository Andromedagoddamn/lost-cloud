import Combine
import Foundation

/// High-frequency elapsed time publisher observed only by progress views and listening tracker.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var elapsed: Double = 0
}

/// Ultra-lightweight 1-bit observable so the root TabView never re-renders on
/// play/pause/skip/download/auto-cache changes.
@MainActor
final class PlaybackPresence: ObservableObject {
    @Published var hasCurrent = false
}

/// Scoped row-indicator observable watched ONLY by visible list cells and
/// selection bars, never by 1,500-row List parents.
@MainActor
final class PlaybackRowState: ObservableObject {
    @Published var currentID: String?
    @Published var currentServer: URL?
    @Published var isPlaying = false
    @Published var phase: PlaybackPhase = .idle
    @Published var showsLoadingIndicator = false
    @Published var offlineIDs: Set<String> = []
    @Published var downloadingIDs: Set<String> = []
}
