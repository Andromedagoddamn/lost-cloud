import SwiftUI

struct ArchiveActionButton: View {
    let track: Track
    let library: LibraryStore
    @ObservedObject var archiveStore: ArchiveStateStore

    init(track: Track, library: LibraryStore) {
        self.track = track
        self.library = library
        self._archiveStore = ObservedObject(wrappedValue: library.archiveStore)
    }

    var body: some View {
        let state = archiveStore.states[track.id] ?? library.archiveState(track)
        ZStack {
            switch state {
            case .idle:
                Button { triggerSave() } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(libraryAccent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Добавить в архив")
                .transition(.glyph)
            case .saving:
                ProgressView()
                    .frame(width: 44, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Сохраняем")
                    .transition(.glyph)
            case .saved:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("В архиве")
                    .transition(.glyph)
            case .failed:
                Button { triggerSave() } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(.red)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Повторить")
                .accessibilityHint("Повторить добавление в архив")
                .transition(.glyph)
            }
        }
        .motion(.spring(response: 0.34, dampingFraction: 0.62), value: state)
    }

    private func triggerSave() {
        let server = library.serverURL
        Task {
            guard library.serverURL == server else { return }
            await library.save(track)
        }
    }
}

struct DiscoveryTrackRow: View {
    let track: Track
    let queue: [Track]
    let library: LibraryStore
    let player: PlayerStore
    @ObservedObject var archiveStore: ArchiveStateStore
    var showArchiveButton: Bool = true
    var onOpenArtist: (() -> Void)? = nil

    init(
        track: Track,
        queue: [Track],
        library: LibraryStore,
        player: PlayerStore,
        showArchiveButton: Bool = true,
        onOpenArtist: (() -> Void)? = nil
    ) {
        self.track = track
        self.queue = queue
        self.library = library
        self.player = player
        self._archiveStore = ObservedObject(wrappedValue: library.archiveStore)
        self.showArchiveButton = showArchiveButton
        self.onOpenArtist = onOpenArtist
    }

    private var canSwipeToSave: Bool {
        guard showArchiveButton else { return false }
        let state = archiveStore.states[track.id] ?? library.archiveState(track)
        switch state {
        case .saving, .saved: return false
        case .idle, .failed: return true
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                AppHaptics.lightImpact()
                player.activate(track, within: queue, using: library)
            } label: {
                PlaybackTrackRow(track: track, library: library, player: player)
            }
            .buttonStyle(.plain)

            if showArchiveButton {
                ArchiveActionButton(track: track, library: library)
            }
        }
        .contextMenu {
            TrackActions(
                track: track,
                library: library,
                player: player,
                queue: queue,
                artist: onOpenArtist
            )
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                AppHaptics.lightImpact()
                player.playNext(track, using: library)
            } label: {
                Label("Далее", systemImage: "text.insert")
            }
            .tint(.indigo)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canSwipeToSave {
                Button {
                    AppHaptics.lightImpact()
                    Task { await library.save(track) }
                } label: {
                    Label("В архив", systemImage: "plus")
                }
                .tint(libraryAccent)
            }
        }
    }
}

extension TrackPages {
    /// Everything that adds, removes or replaces rows in `PaginatedTracksSection`.
    /// The list around the section animates on it, since a section cannot do that itself.
    struct MotionKey: Equatable {
        let first: String?
        let count: Int
        let busy: Bool
        let error: String?
        let hasMore: Bool
    }

    var motionKey: MotionKey {
        MotionKey(first: items.first?.id, count: items.count, busy: busy, error: error, hasMore: nextOffset != nil)
    }
}

struct PaginatedTracksSection: View {
    let pages: TrackPages
    let library: LibraryStore
    let player: PlayerStore
    let emptyText: String
    var onOpenArtist: ((Track) -> Void)? = nil
    let onRetry: () -> Void
    let onLoadMore: () -> Void

    var body: some View {
        Section("Треки") {
            if pages.busy && pages.items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 10)
            }

            if let error = pages.error {
                InlineErrorRow(message: error, icon: "wifi.exclamationmark", tint: .secondary, onAction: onRetry)
            }

            ForEach(pages.items) { track in
                DiscoveryTrackRow(
                    track: track,
                    queue: pages.items,
                    library: library,
                    player: player,
                    showArchiveButton: true,
                    onOpenArtist: onOpenArtist.map { handler in { handler(track) } }
                )
            }

            if pages.busy && !pages.items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if pages.nextOffset != nil && pages.error == nil {
                Button("Показать ещё", action: onLoadMore)
            }

            if pages.items.isEmpty && !pages.busy && pages.error == nil {
                Text(emptyText).foregroundColor(.secondary)
            }
        }
    }
}

struct ArtistRowButton: View {
    let avatarURL: URL?
    let title: String
    let subtitle: String?
    let action: () -> Void

    var body: some View {
        Button {
            AppHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 12) {
                ArtistAvatar(url: avatarURL, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
