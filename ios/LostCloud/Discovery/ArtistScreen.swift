import SwiftUI

struct ArtistScreen: View {
    private enum Source {
        case track(Track)
        case profile(ArtistProfile)
    }

    @Environment(\.dismiss) private var dismiss
    private let source: Source
    @ObservedObject var library: LibraryStore
    let player: PlayerStore
    @State private var pages = TrackPages()
    @State private var profile: ArtistProfile?
    @State private var totalTracks: Int?
    @State private var loadTask: Task<Void, Never>?

    init(track: Track, library: LibraryStore, player: PlayerStore) {
        self.source = .track(track)
        self._library = ObservedObject(wrappedValue: library)
        self.player = player
    }

    init(profile: ArtistProfile, library: LibraryStore, player: PlayerStore) {
        self.source = .profile(profile)
        self._library = ObservedObject(wrappedValue: library)
        self.player = player
        self._profile = State(initialValue: profile)
        self._totalTracks = State(initialValue: profile.trackCount)
    }

    private struct LayoutKey: Equatable {
        let name: String
        let total: Int?
        let libraryError: String?
        let tracks: TrackPages.MotionKey
    }

    private var layoutKey: LayoutKey {
        LayoutKey(
            name: displayName,
            total: totalTracks ?? profile?.trackCount,
            libraryError: library.errorMessage,
            tracks: pages.motionKey
        )
    }

    private var displayName: String {
        if let name = profile?.name, !name.isEmpty { return name }
        switch source {
        case let .track(track): return track.artist
        case let .profile(artist): return artist.name ?? "Неизвестный исполнитель"
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    ArtistAvatar(
                        url: APIQueryBuilder.resolveRemoteURL(profile?.avatarURL, relativeTo: library.serverURL),
                        size: 64
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Crossfade(id: displayName, alignment: .leading) {
                            Text(displayName)
                                .font(.title2.weight(.bold))
                        }
                        if let total = totalTracks ?? profile?.trackCount, total > 0 {
                            Text(RussianPlural.tracks(total))
                                .font(.caption.monospacedDigit())
                                .rollingNumber()
                                .foregroundColor(.secondary)
                                .transition(.opacity)
                        }
                    }
                }
                .padding(.vertical, 12)
            }

            if let libError = library.errorMessage, !libError.isEmpty {
                Section {
                    InlineErrorRow(message: libError) {
                        AppHaptics.lightImpact()
                        Task { await library.refresh() }
                    }
                    .disabled(library.isLoading)
                }
            }

            PaginatedTracksSection(
                pages: pages,
                library: library,
                player: player,
                emptyText: "У исполнителя нет доступных треков.",
                onRetry: {
                    AppHaptics.lightImpact()
                    startLoad(append: !pages.items.isEmpty)
                },
                onLoadMore: { startLoad(append: true) }
            )
        }
        .motion(value: layoutKey)
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Исполнитель")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Готово") { dismiss() }
            }
        }
        .task {
            if pages.items.isEmpty && !pages.busy && pages.error == nil {
                startLoad(append: false)
            }
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
        .onChange(of: library.serverURL) { _ in
            loadTask?.cancel()
            loadTask = nil
            dismiss()
        }
    }

    private func startLoad(append: Bool) {
        guard let request = pages.begin(append: append) else { return }
        loadTask?.cancel()
        let server = library.serverURL
        let path: String
        switch source {
        case let .track(track):
            path = ArtistSearchPath.byTrack(trackID: track.id, offset: request.offset, limit: 50)
        case let .profile(artist):
            path = ArtistSearchPath.tracks(artistID: artist.id, offset: request.offset, limit: 50)
        }
        loadTask = Task {
            defer {
                if server == library.serverURL && pages.active == request {
                    pages.fail(request, message: nil)
                }
            }
            guard !Task.isCancelled, server == library.serverURL else { return }
            do {
                let result: ArtistResults = try await library.request(path)
                guard !Task.isCancelled, pages.active == request, server == library.serverURL else { return }
                if let artist = result.artist {
                    profile = ArtistProfile(
                        id: artist.id.isEmpty ? (profile?.id ?? "") : artist.id,
                        name: artist.name ?? profile?.name,
                        avatarURL: artist.avatarURL ?? profile?.avatarURL,
                        trackCount: artist.trackCount ?? profile?.trackCount
                    )
                }
                if let total = result.total {
                    totalTracks = total
                }
                pages.receive(result.items, next: result.nextOffset, for: request)
            } catch {
                guard pages.active == request, server == library.serverURL else { return }
                pages.fail(request, message: isCancellationError(error) ? nil : error.localizedDescription)
            }
        }
    }
}
