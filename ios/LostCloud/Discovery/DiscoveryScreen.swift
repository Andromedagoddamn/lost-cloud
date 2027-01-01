import SwiftUI

struct DiscoveryScreen: View {
    @ObservedObject var library: LibraryStore
    let player: PlayerStore

    @StateObject private var recommendations = RecommendationsStore()
    @State private var query = ""
    @State private var activeSearchTerm: String?
    @State private var searched = false
    @State private var searchGeneration: UInt64 = 0

    @State private var pages = TrackPages()
    @State private var searchTask: Task<Void, Never>?

    @State private var searchedArtists: [ArtistProfile] = []
    @State private var artistNextOffset: Int?
    @State private var artistSearchBusy = false
    @State private var artistSearchError: String?
    @State private var artistSearchSupported = true
    @State private var artistSearchTask: Task<Void, Never>?
    @State private var showAllArtists = false

    @State private var history: [String]
    @State private var localSuggestions: [Track] = []
    @State private var localFilterTask: Task<Void, Never>?
    @State private var localFilterGeneration: UInt64 = 0

    @State private var artistDestination: ArtistDestination?
    /// Mirrors a non-empty query inside an animated transaction for the toolbar button.
    @State private var showsSubmit = false

    private struct LayoutKey: Equatable {
        let libraryError: String?
        let typing: Bool
        let searched: Bool
        let suggestions: [String]
        let artists: Int
        let artistsBusy: Bool
        let artistError: String?
        let moreArtists: Bool
        let allArtists: Bool
        let tracks: TrackPages.MotionKey
    }

    private var layoutKey: LayoutKey {
        LayoutKey(
            libraryError: library.errorMessage,
            typing: !trimmedQuery.isEmpty,
            searched: searched,
            suggestions: localSuggestions.map(\.id),
            artists: searchedArtists.count,
            artistsBusy: artistSearchBusy,
            artistError: artistSearchError,
            moreArtists: artistNextOffset != nil,
            allArtists: showAllArtists,
            tracks: pages.motionKey
        )
    }

    init(library: LibraryStore, player: PlayerStore) {
        self._library = ObservedObject(wrappedValue: library)
        self.player = player
        self._history = State(initialValue: SearchHistoryStore.load(for: library.serverURL))
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            if let libError = library.errorMessage, !libError.isEmpty {
                Section {
                    InlineErrorRow(message: libError) {
                        AppHaptics.lightImpact()
                        Task { await library.refresh() }
                    }
                    .disabled(library.isLoading)
                }
            }

            if !searched {
                if trimmedQuery.isEmpty {
                    emptyQuerySections
                } else {
                    typingSections
                }
            } else {
                searchResultSections
            }
        }
        .motion(value: layoutKey)
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: "Треки, исполнители или ссылка")
        .task(id: library.serverURL) {
            await recommendations.loadIfNeeded(library: library)
        }
        .onChange(of: query) { newValue in
            let term = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if showsSubmit == term.isEmpty {
                withMotion { showsSubmit = !term.isEmpty }
            }
            if searched && term == activeSearchTerm { return }
            resetSearch()
            updateLocalSuggestions(for: term)
        }
        .onChange(of: library.catalogRevision) { _ in
            guard !searched else { return }
            let term = trimmedQuery
            if term.count >= 2 { updateLocalSuggestions(for: term) } else { localSuggestions = [] }
        }
        .onChange(of: library.serverURL) { newServer in
            artistDestination = nil
            resetSearch()
            recommendations.reset()
            localFilterTask?.cancel()
            localFilterTask = nil
            localFilterGeneration &+= 1
            localSuggestions = []
            artistSearchSupported = true
            history = SearchHistoryStore.load(for: newServer)
            query = ""
        }
        .onSubmit(of: .search) { submitSearch() }
        .sheet(item: $artistDestination) { destination in
            NavigationView {
                switch destination {
                case let .track(track):
                    ArtistScreen(track: track, library: library, player: player)
                case let .profile(profile):
                    ArtistScreen(profile: profile, library: library, player: player)
                }
            }
            .navigationViewStyle(.stack)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if showsSubmit {
                    let isLink = SoundCloudSelection.isLink(trimmedQuery)
                    Button { submitSearch() } label: {
                        Crossfade(id: isLink, alignment: .trailing) { Text(isLink ? "Открыть" : "Найти") }
                    }
                    .disabled(pages.busy && pages.items.isEmpty)
                    .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyQuerySections: some View {
        RecommendationSections(store: recommendations, library: library, player: player, showsMiniPlayerInset: true)

        if !history.isEmpty {
            Section {
                ForEach(history, id: \.self) { term in
                    Button {
                        runHistoryQuery(term)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                            Text(term)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { runHistoryQuery(term) } label: {
                            Label("Искать", systemImage: "magnifyingglass")
                        }
                        Button(role: .destructive) { removeHistory(term) } label: {
                            Label("Удалить из истории", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { removeHistory(term) } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Недавние запросы")
                    Spacer()
                    Button("Очистить") { clearHistory() }
                        .font(.caption.weight(.semibold))
                        .textCase(nil)
                }
            }
        }
    }

    @ViewBuilder
    private var typingSections: some View {
        Section {
            Button { submitSearch() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(libraryAccent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SoundCloudSelection.isLink(trimmedQuery) ? "Открыть в LostCloud" : "Искать в SoundCloud")
                            .font(.body.weight(.medium))
                            .foregroundColor(libraryAccent)
                        Text("«\(trimmedQuery)»")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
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

        if trimmedQuery.count >= 2 && !localSuggestions.isEmpty {
            Section("В вашей медиатеке") {
                ForEach(localSuggestions) { track in
                    DiscoveryTrackRow(
                        track: track,
                        queue: localSuggestions,
                        library: library,
                        player: player,
                        showArchiveButton: false,
                        onOpenArtist: { artistDestination = .track(track) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var searchResultSections: some View {
        if !SoundCloudSelection.isLink(activeSearchTerm ?? trimmedQuery) {
            artistResultsSection
        }

        PaginatedTracksSection(
            pages: pages,
            library: library,
            player: player,
            emptyText: searchedArtists.isEmpty ? "Ничего не найдено." : "Треки не найдены.",
            onOpenArtist: { artistDestination = .track($0) },
            onRetry: retryTrackSearch,
            onLoadMore: { searchTracks(term: activeSearchTerm ?? trimmedQuery, append: true) }
        )
    }

    @ViewBuilder
    private var artistResultsSection: some View {
        if artistSearchSupported {
            if artistSearchBusy && searchedArtists.isEmpty {
                Section("Исполнители") {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Ищем исполнителей…")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
            } else if !searchedArtists.isEmpty {
                let visibleArtists = showAllArtists ? searchedArtists : Array(searchedArtists.prefix(5))
                Section("Исполнители") {
                    ForEach(visibleArtists) { artist in
                        ArtistRowButton(
                            avatarURL: APIQueryBuilder.resolveRemoteURL(artist.avatarURL, relativeTo: library.serverURL),
                            title: artist.name ?? "Неизвестный исполнитель",
                            subtitle: artist.trackCount.map { RussianPlural.tracks($0) }
                        ) {
                            artistDestination = .profile(artist)
                        }
                    }

                    if let error = artistSearchError {
                        InlineErrorRow(message: error, tint: .secondary, onAction: loadMoreArtists)
                    }

                    if searchedArtists.count > 5 && !showAllArtists {
                        Button("Показать всех (\(searchedArtists.count))") { showAllArtists = true }
                    } else if artistSearchBusy {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else if artistNextOffset != nil && artistSearchError == nil {
                        Button("Показать ещё исполнителей") { loadMoreArtists() }
                    }
                }
            } else if let error = artistSearchError {
                Section("Исполнители") {
                    InlineErrorRow(message: error, tint: .secondary, onAction: retryArtistSearch)
                }
            }
        } else {
            let fallback = derivedArtists(from: pages.items)
            if !fallback.isEmpty {
                Section("Исполнители из найденных треков") {
                    ForEach(fallback) { item in
                        ArtistRowButton(
                            avatarURL: APIQueryBuilder.resolveRemoteURL(item.sampleTrack.artworkURL, relativeTo: library.serverURL),
                            title: item.name,
                            subtitle: fallbackSubtitle(for: item)
                        ) {
                            artistDestination = .track(item.sampleTrack)
                        }
                    }
                }
            }
        }
    }

    private func fallbackSubtitle(for item: DerivedArtist) -> String {
        if let handle = item.handle {
            return item.matchCount > 1 ? "@\(handle) · \(RussianPlural.tracks(item.matchCount))" : "@\(handle)"
        }
        return "По треку «\(item.sampleTrack.title)»"
    }

    // MARK: - Search Execution

    private func resetSearch() {
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        artistSearchTask?.cancel()
        artistSearchTask = nil
        pages = TrackPages()
        searchedArtists = []
        artistNextOffset = nil
        artistSearchBusy = false
        artistSearchError = nil
        showAllArtists = false
        searched = false
        activeSearchTerm = nil
    }

    private func updateLocalSuggestions(for term: String) {
        localFilterTask?.cancel()
        localFilterTask = nil
        localFilterGeneration &+= 1
        let generation = localFilterGeneration
        guard term.count >= 2 else {
            localSuggestions = []
            return
        }
        let snapshot = library.tracks
        let server = library.serverURL
        guard !snapshot.isEmpty else {
            localSuggestions = []
            return
        }
        localFilterTask = Task {
            do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> [Track] in
                guard !Task.isCancelled else { return [] }
                return Array(NativeSearch.filter(snapshot, query: term).prefix(5))
            }
            let matches = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled,
                  localFilterGeneration == generation,
                  library.serverURL == server,
                  !searched,
                  query.trimmingCharacters(in: .whitespacesAndNewlines) == term else {
                return
            }
            localSuggestions = matches
        }
    }

    private func runHistoryQuery(_ term: String) {
        AppHaptics.lightImpact()
        dismissKeyboard()
        localFilterTask?.cancel()
        localFilterTask = nil
        localFilterGeneration &+= 1
        localSuggestions = []
        activeSearchTerm = term
        searched = true
        query = term
        performNewSearch(term: term)
    }

    private func removeHistory(_ term: String) {
        AppHaptics.lightImpact()
        withMotion { history = SearchHistoryStore.remove(term, for: library.serverURL) }
    }

    private func clearHistory() {
        AppHaptics.lightImpact()
        withMotion { history = SearchHistoryStore.clear(for: library.serverURL) }
    }

    private func submitSearch() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        AppHaptics.lightImpact()
        dismissKeyboard()
        localFilterTask?.cancel()
        localFilterTask = nil
        localFilterGeneration &+= 1
        localSuggestions = []
        activeSearchTerm = term
        searched = true
        performNewSearch(term: term)
    }

    private func performNewSearch(term: String) {
        let server = library.serverURL
        if !SoundCloudSelection.isLink(term) {
            history = SearchHistoryStore.record(term, for: server)
        }
        searchGeneration &+= 1
        let generation = searchGeneration
        searchTask?.cancel()
        artistSearchTask?.cancel()
        searchedArtists = []
        artistNextOffset = nil
        artistSearchError = nil
        showAllArtists = false

        searchTracks(term: term, append: false, generation: generation)
        if artistSearchSupported && !SoundCloudSelection.isLink(term) {
            searchArtists(term: term, offset: 0, append: false, generation: generation)
        }
    }

    private func retryTrackSearch() {
        let term = activeSearchTerm ?? trimmedQuery
        guard !term.isEmpty else { return }
        AppHaptics.lightImpact()
        searchTracks(term: term, append: !pages.items.isEmpty, generation: searchGeneration)
    }

    private func retryArtistSearch() {
        let term = activeSearchTerm ?? trimmedQuery
        guard !term.isEmpty else { return }
        AppHaptics.lightImpact()
        searchArtists(term: term, offset: 0, append: false, generation: searchGeneration)
    }

    private func loadMoreArtists() {
        guard !artistSearchBusy, let offset = artistNextOffset else { return }
        let term = activeSearchTerm ?? trimmedQuery
        guard !term.isEmpty else { return }
        searchArtists(term: term, offset: offset, append: true, generation: searchGeneration)
    }

    private func searchTracks(term: String, append: Bool, generation: UInt64? = nil) {
        let activeGeneration = generation ?? searchGeneration
        guard !term.isEmpty, let request = pages.begin(append: append) else { return }
        searchTask?.cancel()
        let server = library.serverURL
        searchTask = Task {
            // Ensure cancellation never leaves `pages.busy` stuck at `true`.
            defer {
                if searchGeneration == activeGeneration && server == library.serverURL && pages.active == request {
                    pages.fail(request, message: nil)
                }
            }
            guard !Task.isCancelled, searchGeneration == activeGeneration, server == library.serverURL else { return }
            do {
                if SoundCloudSelection.isLink(term) {
                    let tracks = try await SoundCloudSelection.load(term, library: library)
                    guard !Task.isCancelled, searchGeneration == activeGeneration, server == library.serverURL else { return }
                    pages.receive(tracks, next: nil, for: request)
                    return
                }
                let path = TrackSearch.path(term: term, offset: request.offset, limit: 50)
                let response: SearchResults = try await library.request(path)
                guard !Task.isCancelled, searchGeneration == activeGeneration, server == library.serverURL else { return }
                pages.receive(response.items, next: response.nextOffset, for: request)
            } catch {
                guard searchGeneration == activeGeneration, server == library.serverURL else { return }
                pages.fail(request, message: isCancellationError(error) ? nil : error.localizedDescription)
            }
        }
    }

    private func searchArtists(term: String, offset: Int, append: Bool, generation: UInt64) {
        artistSearchTask?.cancel()
        artistSearchBusy = true
        artistSearchError = nil
        let server = library.serverURL
        artistSearchTask = Task {
            defer {
                if searchGeneration == generation && server == library.serverURL {
                    artistSearchBusy = false
                }
            }
            guard !Task.isCancelled, searchGeneration == generation, server == library.serverURL else { return }
            do {
                let path = ArtistSearchPath.search(term: term, offset: offset, limit: 10)
                let response: ArtistSearchResults = try await library.request(path)
                guard !Task.isCancelled, searchGeneration == generation, server == library.serverURL else { return }
                let valid = response.items.filter(\.hasNumericID)
                if append {
                    var seen = Set(searchedArtists.map(\.id))
                    searchedArtists.append(contentsOf: valid.filter { seen.insert($0.id).inserted })
                } else {
                    var seen = Set<String>()
                    searchedArtists = valid.filter { seen.insert($0.id).inserted }
                }
                artistNextOffset = response.nextOffset.flatMap { $0 > offset ? $0 : nil }
            } catch {
                guard searchGeneration == generation, server == library.serverURL else { return }
                if isCancellationError(error) { return }
                if isUnsupportedEndpoint(error) {
                    artistSearchSupported = false
                    searchedArtists = []
                    artistNextOffset = nil
                    artistSearchError = nil
                } else {
                    artistSearchError = error.localizedDescription
                }
            }
        }
    }
}
