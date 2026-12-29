import SwiftUI
import UIKit

private let accent = libraryAccent

private struct SearchResults: Decodable {
    let items: [Track]
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case nextOffset = "next_offset"
    }
}

private struct ArtistProfile: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
    let avatarURL: String?
    let permalinkURL: String?
    let trackCount: Int?
    let followersCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, name
        case avatarURL = "avatar_url"
        case permalinkURL = "permalink_url"
        case trackCount = "track_count"
        case followersCount = "followers_count"
    }

    init(
        id: String,
        name: String?,
        avatarURL: String? = nil,
        permalinkURL: String? = nil,
        trackCount: Int? = nil,
        followersCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.permalinkURL = permalinkURL
        self.trackCount = trackCount
        self.followersCount = followersCount
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let stringID = try? container.decode(String.self, forKey: .id) {
            id = stringID
        } else if let integerID = try? container.decode(Int64.self, forKey: .id) {
            id = String(integerID)
        } else if let uintID = try? container.decode(UInt64.self, forKey: .id) {
            id = String(uintID)
        } else {
            id = ""
        }
        name = try container.decodeIfPresent(String.self, forKey: .name)
        avatarURL = try container.decodeIfPresent(String.self, forKey: .avatarURL)
        permalinkURL = try container.decodeIfPresent(String.self, forKey: .permalinkURL)
        trackCount = try container.decodeIfPresent(Int.self, forKey: .trackCount)
        followersCount = try container.decodeIfPresent(Int.self, forKey: .followersCount)
    }

    var hasNumericID: Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

private struct ArtistSearchResults: Decodable {
    let items: [ArtistProfile]
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case nextOffset = "next_offset"
    }
}

private struct ArtistResults: Decodable {
    let artist: ArtistProfile?
    let items: [Track]
    let total: Int?
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case artist, items, total
        case nextOffset = "next_offset"
    }
}

private enum ArtistSearchPath {
    static func search(term: String, offset: Int, limit: Int) -> String {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        // FastAPI treats a literal '+' as a space in a query string.
        let query = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return "/api/search/artists?" + query
    }

    private static let strictPathSegmentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func tracks(artistID: String, offset: Int, limit: Int) -> String {
        let encoded = artistID.addingPercentEncoding(withAllowedCharacters: strictPathSegmentAllowed) ?? artistID
        return "/api/artists/\(encoded)/tracks?offset=\(offset)&limit=\(limit)"
    }

    static func byTrack(trackID: String, offset: Int, limit: Int) -> String {
        let encoded = trackID.addingPercentEncoding(withAllowedCharacters: strictPathSegmentAllowed) ?? trackID
        return "/api/artists/by-track/\(encoded)?offset=\(offset)&limit=\(limit)"
    }
}

private enum SearchHistoryStore {
    private static let storageKey = "lostcloud.search.history.v1"
    static let maxEntries = 15

    private static func all() -> [String: [String]] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: [String]] ?? [:]
    }

    private static func saveAll(_ map: [String: [String]]) {
        UserDefaults.standard.set(map, forKey: storageKey)
    }

    static func load(for server: URL) -> [String] {
        Array((all()[server.absoluteString] ?? []).prefix(maxEntries))
    }

    @discardableResult
    static func record(_ query: String, for server: URL) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = server.absoluteString
        var map = all()
        var entries = map[key] ?? []
        guard !trimmed.isEmpty else { return Array(entries.prefix(maxEntries)) }
        entries.removeAll { $0.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        entries.insert(trimmed, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        map[key] = entries
        saveAll(map)
        return entries
    }

    @discardableResult
    static func remove(_ query: String, for server: URL) -> [String] {
        let key = server.absoluteString
        var map = all()
        var entries = map[key] ?? []
        entries.removeAll { $0 == query }
        if entries.isEmpty {
            map.removeValue(forKey: key)
        } else {
            map[key] = entries
        }
        saveAll(map)
        return entries
    }

    @discardableResult
    static func clear(for server: URL) -> [String] {
        var map = all()
        map.removeValue(forKey: server.absoluteString)
        saveAll(map)
        return []
    }
}

private struct DerivedArtist: Identifiable, Hashable {
    let id: String
    let name: String
    let handle: String?
    let sampleTrack: Track
    let matchCount: Int
}

private enum ArtistDestination: Identifiable {
    case track(Track)
    case profile(ArtistProfile)

    var id: String {
        switch self {
        case let .track(track): return "track:\(track.id)"
        case let .profile(profile): return "artist:\(profile.id)"
        }
    }
}

private func isUnsupportedEndpoint(_ error: Error) -> Bool {
    if case let NativeAPIError.server(statusCode, _) = error {
        return statusCode == 404 || statusCode == 405 || statusCode == 501
    }
    return false
}

private func isCancellationError(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

private func resolvedAvatarURL(_ raw: String?, relativeTo server: URL) -> URL? {
    guard let raw, !raw.isEmpty else { return nil }
    if let absolute = URL(string: raw), absolute.scheme != nil {
        return absolute
    }
    return URL(string: raw, relativeTo: server)?.absoluteURL
}

private func russianTrackCount(_ count: Int) -> String {
    let mod100 = abs(count) % 100
    let mod10 = abs(count) % 10
    let word: String
    if mod100 >= 11 && mod100 <= 14 {
        word = "треков"
    } else if mod10 == 1 {
        word = "трек"
    } else if mod10 >= 2 && mod10 <= 4 {
        word = "трека"
    } else {
        word = "треков"
    }
    return "\(count) \(word)"
}

private func soundCloudProfileSlug(from permalink: String?) -> String? {
    guard let permalink, let url = URL(string: permalink),
          let host = url.host?.lowercased(),
          host == "soundcloud.com" || host == "www.soundcloud.com" else {
        return nil
    }
    let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
    guard parts.count >= 2 else { return nil }
    let slug = parts[0].lowercased()
    guard !slug.isEmpty, slug != "discover", slug != "charts", slug != "sets", slug != "stream" else {
        return nil
    }
    return slug
}

private func derivedArtists(from tracks: [Track]) -> [DerivedArtist] {
    var order: [String] = []
    var buckets: [String: (name: String, handle: String?, sample: Track, count: Int)] = [:]
    for track in tracks {
        let slug = soundCloudProfileSlug(from: track.permalinkURL)
        // Identical display names do not prove two tracks belong to the same profile.
        let key = slug.map { "slug:\($0)" } ?? "track:\(track.id)"
        if var existing = buckets[key] {
            existing.count += 1
            buckets[key] = existing
        } else {
            order.append(key)
            buckets[key] = (name: track.artist, handle: slug, sample: track, count: 1)
        }
    }
    return order.prefix(8).compactMap { key in
        guard let bucket = buckets[key] else { return nil }
        return DerivedArtist(
            id: key,
            name: bucket.name,
            handle: bucket.handle,
            sampleTrack: bucket.sample,
            matchCount: bucket.count
        )
    }
}

private struct ArchiveActionButton: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    var body: some View {
        Group {
            switch library.archiveState(track) {
            case .idle:
                Button {
                    triggerSave()
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Добавить в архив")
            case .saving:
                ProgressView()
                    .frame(width: 44, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Сохраняем")
            case .saved:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("В архиве")
            case .failed:
                Button {
                    triggerSave()
                } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundColor(.red)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Повторить")
                .accessibilityHint("Повторить добавление в архив")
            }
        }
    }

    private func triggerSave() {
        let server = library.serverURL
        Task {
            guard library.serverURL == server else { return }
            await library.save(track)
        }
    }
}

private struct CatalogRefreshErrorRow: View {
    let message: String
    let isLoading: Bool
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Button("Повторить", action: onRetry)
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderless)
                .disabled(isLoading)
                .accessibilityHint("Повторить обновление каталога")
        }
        .padding(.vertical, 2)
    }
}

private struct DiscoveryTrackRow: View {
    let track: Track
    let queue: [Track]
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    var showArchiveButton: Bool = true
    var onOpenArtist: (() -> Void)? = nil
    var onRemoveRecent: (() -> Void)? = nil

    private var canSwipeToSave: Bool {
        guard showArchiveButton else { return false }
        switch library.archiveState(track) {
        case .saving, .saved:
            return false
        case .idle, .failed:
            return true
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.activate(track, within: queue, using: library)
            } label: {
                TrackRow(track: track, library: library, player: player)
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
            if let onRemoveRecent {
                Button(role: .destructive, action: onRemoveRecent) {
                    Label("Убрать из недавних", systemImage: "xmark.circle")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playNext(track, using: library)
            } label: {
                Label("Далее", systemImage: "text.insert")
            }
            .tint(.indigo)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: onRemoveRecent != nil) {
            if let onRemoveRecent {
                Button(role: .destructive) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onRemoveRecent()
                } label: {
                    Label("Удалить", systemImage: "trash")
                }
            } else if canSwipeToSave {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await library.save(track) }
                } label: {
                    Label("В архив", systemImage: "plus")
                }
                .tint(accent)
            }
        }
    }
}

struct DiscoveryScreen: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore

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

    init(library: LibraryStore, player: PlayerStore) {
        self._library = ObservedObject(wrappedValue: library)
        self._player = ObservedObject(wrappedValue: player)
        self._history = State(initialValue: SearchHistoryStore.load(for: library.serverURL))
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        List {
            if let libError = library.errorMessage, !libError.isEmpty {
                Section {
                    CatalogRefreshErrorRow(message: libError, isLoading: library.isLoading) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await library.refresh() }
                    }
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
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: "Треки, исполнители или ссылка")
        .onChange(of: query) { newValue in
            let term = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if searched && term == activeSearchTerm {
                return
            }
            resetSearch()
            updateLocalSuggestions(for: term)
        }
        .onChange(of: library.tracks) { _ in
            guard !searched else { return }
            let term = trimmedQuery
            if term.count >= 2 {
                updateLocalSuggestions(for: term)
            } else {
                localSuggestions = []
            }
        }
        .onChange(of: library.serverURL) { newServer in
            artistDestination = nil
            resetSearch()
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
                if !trimmedQuery.isEmpty {
                    Button(SoundCloudSelection.isLink(trimmedQuery) ? "Открыть" : "Найти") { submitSearch() }
                        .disabled(pages.busy && pages.items.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyQuerySections: some View {
        RecommendationSections(library: library, player: player)
            .id(library.serverURL)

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
                        Button {
                            runHistoryQuery(term)
                        } label: {
                            Label("Искать", systemImage: "magnifyingglass")
                        }
                        Button(role: .destructive) {
                            removeHistory(term)
                        } label: {
                            Label("Удалить из истории", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            removeHistory(term)
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Недавние запросы")
                    Spacer()
                    Button("Очистить") {
                        clearHistory()
                    }
                    .font(.caption.weight(.semibold))
                    .textCase(nil)
                }
            }
        }
    }

    @ViewBuilder
    private var typingSections: some View {
        Section {
            Button {
                submitSearch()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SoundCloudSelection.isLink(trimmedQuery) ? "Открыть в LostCloud" : "Искать в SoundCloud")
                            .font(.body.weight(.medium))
                            .foregroundColor(accent)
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
                HStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundColor(.secondary)
                        .accessibilityHidden(true)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Button("Повторить") {
                        retryTrackSearch()
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }

            ForEach(pages.items) { track in
                DiscoveryTrackRow(
                    track: track,
                    queue: pages.items,
                    library: library,
                    player: player,
                    showArchiveButton: true,
                    onOpenArtist: { artistDestination = .track(track) }
                )
            }

            if pages.busy && !pages.items.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            } else if pages.nextOffset != nil {
                Button("Показать ещё") {
                    searchTracks(term: activeSearchTerm ?? trimmedQuery, append: true)
                }
            }

            if pages.items.isEmpty && !pages.busy && pages.error == nil {
                Text(searchedArtists.isEmpty ? "Ничего не найдено." : "Треки не найдены.")
                    .foregroundColor(.secondary)
            }
        }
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
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            artistDestination = .profile(artist)
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatar(
                                    url: resolvedAvatarURL(artist.avatarURL, relativeTo: library.serverURL),
                                    size: 44
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(artist.name ?? "Неизвестный исполнитель")
                                        .font(.body.weight(.medium))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    if let trackCount = artist.trackCount {
                                        Text(russianTrackCount(trackCount))
                                            .font(.caption)
                                            .foregroundColor(.secondary)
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

                    if let error = artistSearchError {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundColor(.secondary)
                                .accessibilityHidden(true)
                            Text(error)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Spacer(minLength: 8)
                            Button("Повторить") {
                                loadMoreArtists()
                            }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                        }
                    }

                    if searchedArtists.count > 5 && !showAllArtists {
                        Button("Показать всех (\(searchedArtists.count))") {
                            showAllArtists = true
                        }
                    } else if artistSearchBusy {
                        HStack {
                            Spacer()
                            ProgressView()
                            Spacer()
                        }
                    } else if artistNextOffset != nil {
                        Button("Показать ещё исполнителей") {
                            loadMoreArtists()
                        }
                    }
                }
            } else if let error = artistSearchError {
                Section("Исполнители") {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.secondary)
                            .accessibilityHidden(true)
                        Text(error)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Button("Повторить") {
                            retryArtistSearch()
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                }
            }
        } else {
            let fallback = derivedArtists(from: pages.items)
            if !fallback.isEmpty {
                Section("Исполнители из найденных треков") {
                    ForEach(fallback) { item in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            artistDestination = .track(item.sampleTrack)
                        } label: {
                            HStack(spacing: 12) {
                                ArtistAvatar(
                                    url: resolvedAvatarURL(item.sampleTrack.artworkURL, relativeTo: library.serverURL),
                                    size: 44
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.body.weight(.medium))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text(fallbackSubtitle(for: item))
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
                }
            }
        }
    }

    private func fallbackSubtitle(for item: DerivedArtist) -> String {
        if let handle = item.handle {
            if item.matchCount > 1 {
                return "@\(handle) · \(russianTrackCount(item.matchCount))"
            }
            return "@\(handle)"
        }
        return "По треку «\(item.sampleTrack.title)»"
    }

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
            do {
                try await Task.sleep(nanoseconds: 16_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> [Track] in
                guard !Task.isCancelled else { return [] }
                return Array(NativeSearch.filter(snapshot, query: term).prefix(5))
            }
            let matches = await withTaskCancellationHandler(operation: {
                await work.value
            }, onCancel: {
                work.cancel()
            })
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        history = SearchHistoryStore.remove(term, for: library.serverURL)
    }

    private func clearHistory() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        history = SearchHistoryStore.clear(for: library.serverURL)
    }

    private func submitSearch() {
        let term = trimmedQuery
        guard !term.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        dismissKeyboard()
        localFilterTask?.cancel()
        localFilterTask = nil
        localFilterGeneration &+= 1
        localSuggestions = []
        activeSearchTerm = term
        searched = true
        performNewSearch(term: term)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        searchTracks(term: term, append: !pages.items.isEmpty, generation: searchGeneration)
    }

    private func retryArtistSearch() {
        let term = activeSearchTerm ?? trimmedQuery
        guard !term.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
                artistSearchBusy = false
            } catch {
                guard searchGeneration == generation, server == library.serverURL else { return }
                artistSearchBusy = false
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

struct ArtistScreen: View {
    private enum Source {
        case track(Track)
        case profile(ArtistProfile)
    }

    @Environment(\.dismiss) private var dismiss
    private let source: Source
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var pages = TrackPages()
    @State private var profile: ArtistProfile?
    @State private var totalTracks: Int?
    @State private var loadTask: Task<Void, Never>?

    init(track: Track, library: LibraryStore, player: PlayerStore) {
        self.source = .track(track)
        self._library = ObservedObject(wrappedValue: library)
        self._player = ObservedObject(wrappedValue: player)
    }

    fileprivate init(profile: ArtistProfile, library: LibraryStore, player: PlayerStore) {
        self.source = .profile(profile)
        self._library = ObservedObject(wrappedValue: library)
        self._player = ObservedObject(wrappedValue: player)
        self._profile = State(initialValue: profile)
        self._totalTracks = State(initialValue: profile.trackCount)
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
                        url: resolvedAvatarURL(profile?.avatarURL, relativeTo: library.serverURL),
                        size: 64
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName)
                            .font(.title2.weight(.bold))
                        if let total = totalTracks ?? profile?.trackCount, total > 0 {
                            Text(russianTrackCount(total))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.vertical, 12)
            }

            if let libError = library.errorMessage, !libError.isEmpty {
                Section {
                    CatalogRefreshErrorRow(message: libError, isLoading: library.isLoading) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await library.refresh() }
                    }
                }
            }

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
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundColor(.secondary)
                            .accessibilityHidden(true)
                        Text(error)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 8)
                        Button("Повторить") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            startLoad(append: !pages.items.isEmpty)
                        }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                }

                ForEach(pages.items) { item in
                    DiscoveryTrackRow(
                        track: item,
                        queue: pages.items,
                        library: library,
                        player: player,
                        showArchiveButton: true
                    )
                }

                if pages.busy && !pages.items.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else if pages.nextOffset != nil {
                    Button("Показать ещё") {
                        startLoad(append: true)
                    }
                }

                if pages.items.isEmpty && !pages.busy && pages.error == nil {
                    Text("У исполнителя нет доступных треков.")
                        .foregroundColor(.secondary)
                }
            }
        }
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
            guard !Task.isCancelled, server == library.serverURL else { return }
            do {
                let result: ArtistResults = try await library.request(path)
                guard !Task.isCancelled, pages.active == request, server == library.serverURL else { return }
                if let artist = result.artist {
                    profile = ArtistProfile(
                        id: artist.id.isEmpty ? (profile?.id ?? "") : artist.id,
                        name: artist.name ?? profile?.name,
                        avatarURL: artist.avatarURL ?? profile?.avatarURL,
                        permalinkURL: artist.permalinkURL ?? profile?.permalinkURL,
                        trackCount: artist.trackCount ?? profile?.trackCount,
                        followersCount: artist.followersCount ?? profile?.followersCount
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

private struct Mix: Decodable, Identifiable {
    let title: String
    let seed: String?
    let tracks: [Track]
    var id: String { title + "/" + (tracks.first?.id ?? "") }
}

private struct MixPage: Decodable {
    let items: [Mix]
}

private struct SoundCloudSelection: Decodable {
    let items: [Track]
    let localID: String?
    enum CodingKeys: String, CodingKey {
        case items
        case localID = "local_id"
    }

    static func isLink(_ term: String) -> Bool {
        guard let url = URL(string: term), url.scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return ["soundcloud.com", "m.soundcloud.com", "on.soundcloud.com", "www.soundcloud.com"].contains(host)
    }

    @MainActor
    static func load(_ value: String, library: LibraryStore) async throws -> [Track] {
        guard isLink(value), var source = URLComponents(string: value) else { throw NativeAPIError.invalidRequestURL }
        source.query = nil
        source.fragment = nil
        var query = URLComponents()
        query.queryItems = [URLQueryItem(name: "url", value: source.string)]
        let encoded = (query.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        let page: Self = try await library.request("/api/discovery/open?" + encoded)
        if let id = page.localID, let track = library.track(withID: id) { return [track] }
        return page.items
    }
}

@MainActor
struct RecommendationsScreen: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @State private var refreshID = UUID()

    var body: some View {
        NavigationView {
            List {
                RecommendationSections(library: library, player: player)
                    .id(library.serverURL)
            }
            .screenCanvas()
            .id(refreshID)
            .refreshable { refreshID = UUID() }
            .navigationTitle("Для вас")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .navigationViewStyle(.stack)
    }
}

@MainActor
private struct RecommendationSections: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var local: [Mix] = []
    @State private var remote: [Mix] = []
    @State private var loading = true
    @State private var failed = false
    @State private var reload = 0

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Для вас").font(.title2.bold())
                    Spacer()
                    if loading && !remote.isEmpty { ProgressView() }
                    Button {
                        reload += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.borderless)
                    .disabled(loading)
                    .accessibilityLabel("Обновить подборки")
                }
                if !remote.isEmpty {
                    MixShelf(mixes: remote, library: library, player: player)
                } else if loading {
                    ProgressView("Подбираем музыку…")
                        .frame(maxWidth: .infinity, minHeight: 84)
                } else if failed {
                    Text("Станции SoundCloud недоступны. Нажмите кнопку обновления.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else if library.tracks.isEmpty {
                    Text("Добавьте треки в медиатеку, чтобы получить персональные подборки.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else {
                    Text("Новых треков пока нет.").foregroundColor(.secondary)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .task(id: reload) { await load() }
        }
        if library.status?.soundcloudAuth == "connected" {
            AccountCollections(library: library, player: player)
                .id(library.status?.soundcloudUsername)
        }
        if !library.recentTracks.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(library.recentTracks) { track in
                            Button {
                                player.activate(track, within: library.recentTracks, using: library)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    TrackArtwork(track: track, library: library, player: player, size: 96, corner: 12)
                                    Text(track.title).font(.caption.weight(.medium)).lineLimit(1)
                                    Text(track.artist).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                }.frame(width: 96, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Убрать из недавних", role: .destructive) { library.removeRecentTrack(track) }
                            }
                        }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Text("Недавно слушали").font(.headline).foregroundColor(.primary).textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
        }
        if !local.isEmpty {
            Section {
                MixShelf(mixes: local, library: library, player: player)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                Text("Из медиатеки").font(.headline).foregroundColor(.primary).textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func load() async {
        let server = library.serverURL
        loading = true
        failed = false
        async let stations: MixPage = library.request("/api/discovery/mixes")
        if let page: MixPage = try? await library.request("/api/recommendations"),
           !Task.isCancelled, server == library.serverURL {
            local = page.items.filter { !$0.tracks.isEmpty }
        }
        do {
            let page = try await stations
            guard server == library.serverURL, !Task.isCancelled else { return }
            remote = page.items.filter { !$0.tracks.isEmpty }
        } catch {
            guard server == library.serverURL, !Task.isCancelled else { return }
            failed = true
        }
        loading = false
    }
}

@MainActor
private struct MixShelf: View {
    let mixes: [Mix]
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @ScaledMetric(relativeTo: .body) private var preferredSize: CGFloat = 154

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(mixes) { mix in
                    if let first = mix.tracks.first {
                        MixTile(mix: mix, first: first, library: library, player: player,
                                size: min(preferredSize, 205))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

@MainActor
private struct MixArtwork: View {
    let tracks: [Track]
    let fallback: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    let size: CGFloat

    // Blend each pair first, then blend the two opaque rows. The centre
    // receives equal contributions from all four covers without a dark seam.
    private let edge: CGFloat = 0.61

    private func blend(horizontal: Bool) -> LinearGradient {
        LinearGradient(
            stops: [.init(color: .clear, location: 1 - edge),
                    .init(color: .black, location: edge)],
            startPoint: horizontal ? .leading : .top,
            endPoint: horizontal ? .trailing : .bottom
        )
    }

    private func cover(_ track: Track, side: CGFloat) -> some View {
        TrackArtwork(track: track, library: library, player: player, size: side, corner: 0,
                     preferredPixels: side <= 110 ? 192 : 1024)
    }

    private func pair(_ left: Track, _ right: Track, height: CGFloat) -> some View {
        cover(left, side: height)
            .frame(width: size, height: height, alignment: .leading)
            .overlay {
                cover(right, side: height)
                    .frame(width: size, height: height, alignment: .trailing)
                    .mask(blend(horizontal: true))
            }
    }

    var body: some View {
        let covers = Track.mixCoverTracks(tracks)
        let side = size * edge
        Group {
            if covers.count >= 3 {
                pair(covers[0], covers[1], height: side)
                    .frame(width: size, height: size, alignment: .top)
                    .overlay {
                        Group {
                            if covers.count == 4 {
                                pair(covers[2], covers[3], height: side)
                            } else {
                                cover(covers[2], side: size).frame(height: side).clipped()
                            }
                        }
                        .frame(width: size, height: size, alignment: .bottom)
                        .mask(blend(horizontal: false))
                    }
            } else if covers.count == 2 {
                cover(covers[0], side: size)
                    .overlay { cover(covers[1], side: size).mask(blend(horizontal: true)) }
            } else {
                cover(covers.first ?? fallback, side: size)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct MixTile: View {
    let mix: Mix
    let first: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    let size: CGFloat

    var body: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink {
                MixTracks(title: mix.title, tracks: mix.tracks, library: library, player: player)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    ZStack(alignment: .bottomLeading) {
                        MixArtwork(tracks: mix.tracks, fallback: first, library: library, player: player, size: size)
                        LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                        HStack(spacing: 5) {
                            Image(systemName: "waveform").foregroundColor(accent)
                            Text(mix.seed == nil ? "АРХИВ" : "МИКС").font(.caption.bold())
                            Spacer()
                            Text("\(mix.tracks.count)").font(.caption.monospacedDigit())
                        }.padding(12).foregroundColor(.white)
                    }
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(mix.seed ?? mix.tracks.prefix(3).map(\.artist).joined(separator: ", "))
                        .font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                .frame(width: size, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Открыть подборку " + mix.title)
            Button {
                player.play(first, within: mix.tracks, using: library)
            } label: {
                Image(systemName: "play.fill").font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white).frame(width: 34, height: 34)
                    .background(.black.opacity(0.64), in: Circle())
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Слушать подборку " + mix.title)
        }
    }
}

@MainActor
private struct MixTracks: View {
    let title: String
    let tracks: [Track]
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore

    var body: some View {
        List {
            if let first = tracks.first {
                Button {
                    player.play(first, within: tracks, using: library)
                } label: {
                    Label("Слушать всё", systemImage: "play.fill").font(.headline)
                }
            }
            ForEach(tracks) { track in
                DiscoveryTrackRow(track: track, queue: tracks, library: library, player: player)
            }
        }
        .screenCanvas()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if player.current != nil { Color.clear.frame(height: 76) }
        }
    }
}

@MainActor
private struct AccountCollections: View {
    struct Page: Decodable {
        struct Group: Decodable {
            struct Entry: Decodable {
                let title: String
                let url: String
            }
            let title: String
            let entries: [Entry]
        }
        let items: [Group]
    }
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var page: Page?
    @State private var failed = false

    var body: some View {
        Section("SoundCloud") {
            if let page = page {
                ForEach(page.items.indices, id: \.self) { i in
                    let group = page.items[i]
                    DisclosureGroup(group.title) {
                        ForEach(group.entries.indices, id: \.self) { j in
                            let entry = group.entries[j]
                            NavigationLink(entry.title) {
                                AccountDestination(title: entry.title, url: entry.url, library: library, player: player)
                            }
                        }
                    }
                }
                if page.items.isEmpty { Text("Пока нет доступных подборок.").foregroundColor(.secondary) }
            } else if failed {
                Button("Обновить подборки аккаунта") { failed = false }
            } else {
                ProgressView().task {
                    do {
                        let response: Page = try await library.request("/api/soundcloud/library")
                        if !Task.isCancelled { page = response }
                    } catch NativeAPIError.server(statusCode: 401, message: _) {
                        if !Task.isCancelled { failed = true; await library.refresh() }
                    } catch {
                        if !Task.isCancelled { failed = true }
                    }
                }
            }
        }
    }
}

@MainActor
struct AccountDestination: View {
    let title: String
    let url: String
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var tracks: [Track]?
    @State private var failed = false

    var body: some View {
        if let tracks = tracks, !tracks.isEmpty {
            MixTracks(title: title, tracks: tracks, library: library, player: player)
        } else if failed {
            VStack(spacing: 16) {
                Text("SoundCloud не предоставил треки для воспроизведения.").multilineTextAlignment(.center)
                Button("Повторить") { failed = false }
            }.padding()
        } else {
            ProgressView().task {
                do {
                    let result = try await SoundCloudSelection.load(url, library: library)
                    if !Task.isCancelled { tracks = result; failed = result.isEmpty }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
    }
}
