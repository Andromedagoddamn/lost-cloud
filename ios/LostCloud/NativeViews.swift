import SwiftUI
import UIKit

enum AppAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "lostcloud.appearance"
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor
    static func applyToWindows(_ appearance: AppAppearance) {
        let bg = UIColor.lostCloudCanvas
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = appearance.interfaceStyle
                window.backgroundColor = bg
                window.rootViewController?.view.backgroundColor = bg
            }
        }
    }
}

// Keep the canvas black even in elevated sheets. Controls retain system contrast.
extension UIColor {
    static let lostCloudCanvas = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : UIColor.systemGroupedBackground.resolvedColor(with: traits)
    }
}

private struct ScreenCanvas: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content
                .scrollContentBackground(scheme == .dark ? .hidden : .automatic)
                .background(scheme == .dark ? Color.black : Color.clear, ignoresSafeAreaEdges: .all)
                .toolbarBackground(scheme == .dark ? AnyShapeStyle(Color.black) : AnyShapeStyle(Material.bar), for: .navigationBar, .tabBar)
        } else {
            content.background(scheme == .dark ? Color.black : Color.clear, ignoresSafeAreaEdges: .all)
        }
    }
}

extension View {
    func screenCanvas() -> some View { modifier(ScreenCanvas()) }
}

private let accent = Color(red: 0.92, green: 0.35, blue: 0.21)

/// Non-publishing root service container so NativeRootView NEVER invalidates all
/// four tabs on play/pause/skip/auto-cache/sync updates.
@MainActor
private final class AppServices: ObservableObject {
    let library: LibraryStore
    let player: PlayerStore
    let listening: ListeningTracker

    init() {
        let library = LibraryStore()
        let player = PlayerStore(server: library.serverURL)
        player.bindLibrary(library)
        self.library = library
        self.player = player
        self.listening = ListeningTracker(player: player, library: library)
        player.restore(using: library)
    }
}

struct NativeRootView: View {
    @StateObject private var services: AppServices
    @ObservedObject private var presence: PlaybackPresence
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @State private var miniFrame: CGRect = .zero
    @State private var selectedTab = 0

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    init() {
        let services = AppServices()
        _services = StateObject(wrappedValue: services)
        _presence = ObservedObject(wrappedValue: services.player.presence)
    }

    var body: some View {
        let library = services.library
        let player = services.player
        ZStack {
            TabView(selection: $selectedTab) {
                NativeNavigation(presence: presence, isActive: selectedTab == 0) {
                    LibraryScreen(library: library, player: player)
                }
                .tabItem { Label("Медиатека", systemImage: "square.stack.3d.up.fill") }.tag(0)

                NativeNavigation(presence: presence, isActive: selectedTab == 1) {
                    DiscoveryScreen(library: library, player: player)
                }
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }.tag(1)

                NativeNavigation(presence: presence, isActive: selectedTab == 2) {
                    StatisticsScreen(store: library, player: player)
                }
                .tabItem { Label("Статистика", systemImage: "chart.bar.xaxis") }.tag(2)

                NativeNavigation(presence: presence, isActive: selectedTab == 3) {
                    SettingsScreen(player: player, store: library)
                }
                .tabItem { Label("Настройки", systemImage: "slider.horizontal.3") }.tag(3)
            }
            .accentColor(accent)
            .environmentObject(services.listening)
            .onPreferenceChange(MiniPlayerFrameKey.self) { frame in
                if frame != .zero { miniFrame = frame }
            }
            if presence.hasCurrent && miniFrame != .zero {
                PlayerTransition(library: library, player: player, miniFrame: miniFrame)
            }
        }
        .coordinateSpace(name: "playerRoot")
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { AppAppearance.applyToWindows(appearance) }
        .onChange(of: appearanceRaw) { _ in AppAppearance.applyToWindows(appearance) }
        .onReceive(library.$serverURL) { player.switchServer(to: $0) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await services.listening.flush() }
        }
        .task {
            await library.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                if library.status?.syncRunning == true { await library.refresh() }
            }
        }
    }
}

private struct NativeNavigation<Content: View>: View {
    @ObservedObject var presence: PlaybackPresence
    let isActive: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationView {
            content()
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if presence.hasCurrent {
                        Color.clear.frame(height: 76)
                            .allowsHitTesting(false)
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key: MiniPlayerFrameKey.self, value: isActive ? proxy.frame(in: .global) : .zero)
                            })
                    }
                }
        }
        .navigationViewStyle(.stack)
    }
}

private struct LibraryRowItem: Identifiable, Sendable {
    let track: Track
    let remoteArtwork: URL?
    var id: String { track.id }
}

private struct LibraryScreen: View {
    @ObservedObject var library: LibraryStore
    /// Non-observed reference: prevents 1,500-row ForEach storms on play/pause/auto-cache/download.
    let player: PlayerStore
    @AppStorage("lostcloud.native.query") private var query = ""
    @State private var offlineOnly = false
    @AppStorage("lostcloud.native.sort") private var sort: TrackSort = .downloaded
    @State private var displayed: [Track]
    @State private var displayedItems: [LibraryRowItem]
    @State private var displayedIndex: [String: Int]
    @State private var playerError: String?
    @State private var isFiltering = false
    @State private var lastPrefetchIndex = -100
    @State private var artworkPrefetchTask: Task<Void, Never>?
    @State private var filteringTask: Task<Void, Never>?
    @State private var toDelete: Track?
    @State private var showHistory = false
    @State private var showKaraoke = false
    @State private var showEqualizer = false
    @State private var artistTrack: Track?
    @State private var stationTask: Task<Void, Never>?
    @State private var stationLoading = false
    @State private var stationError: String?
    @State private var stationRequestID = UUID()

    init(library: LibraryStore, player: PlayerStore) {
        _library = ObservedObject(wrappedValue: library)
        self.player = player
        let savedQuery = UserDefaults.standard.string(forKey: "lostcloud.native.query") ?? ""
        let savedSort = TrackSort(rawValue: UserDefaults.standard.string(forKey: "lostcloud.native.sort") ?? "") ?? .downloaded
        let initial = Self.filteredTracks(library.tracks, query: savedQuery, sort: savedSort)
        let server = library.serverURL
        _displayed = State(initialValue: initial)
        _displayedItems = State(initialValue: Self.buildRowItems(initial, server: server))
        _displayedIndex = State(initialValue: Dictionary(initial.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }))
        _playerError = State(initialValue: player.errorMessage)
    }

    nonisolated private static func buildRowItems(_ tracks: [Track], server: URL) -> [LibraryRowItem] {
        tracks.map { track in
            let remote: URL? = track.artworkURL.flatMap { value in
                guard !value.isEmpty else { return nil }
                if value.hasPrefix("https://") || value.hasPrefix("http://") { return URL(string: value) }
                return URL(string: value, relativeTo: server)?.absoluteURL
            }
            return LibraryRowItem(track: track, remoteArtwork: remote)
        }
    }

    private func startStation(_ track: Track) {
        stationTask?.cancel()
        let requestID = UUID()
        stationRequestID = requestID
        stationLoading = true
        let base = library.serverURL
        stationTask = Task {
            do {
                let tracks = try await TrackStation.tracks(for: track, server: base)
                guard !Task.isCancelled, stationRequestID == requestID, base == library.serverURL else { return }
                stationLoading = false
                player.play(track, within: tracks, using: library)
            } catch is CancellationError {
                if stationRequestID == requestID { stationLoading = false }
            } catch {
                guard stationRequestID == requestID else { return }
                stationLoading = false
                stationError = error.localizedDescription
            }
        }
    }

    private func cancelStation() {
        stationRequestID = UUID()
        stationTask?.cancel()
        stationLoading = false
    }

    private func updateDisplayed(offlineSnapshot: [Track]? = nil) {
        artworkPrefetchTask?.cancel()
        let source = offlineOnly ? (offlineSnapshot ?? player.offlineTracks) : library.tracks
        let query = query
        let sort = sort
        filteringTask?.cancel()
        if source.isEmpty {
            displayed = []
            displayedItems = []
            displayedIndex = [:]
            isFiltering = false
            return
        }
        let server = library.serverURL
        isFiltering = true
        filteringTask = Task {
            // Native bit-parallel search runs in <0.5 ms; only coalesce rapid keystrokes by 1 frame (16 ms).
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 16_000_000) }
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () -> ([Track], [LibraryRowItem]) in
                let result = Self.filteredTracks(source, query: query, sort: sort)
                let items = Self.buildRowItems(result, server: server)
                return (result, items)
            }
            let (result, items) = await withTaskCancellationHandler(operation: {
                await work.value
            }, onCancel: {
                work.cancel()
            })
            guard !Task.isCancelled, library.serverURL == server else { return }
            displayed = result
            displayedItems = items
            displayedIndex = Dictionary(result.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            isFiltering = false
            prefetchArtwork(around: 0, force: true)
        }
    }

    private func prefetchArtwork(around index: Int, force: Bool = false) {
        guard displayed.indices.contains(index) else { return }
        if !force && abs(index - lastPrefetchIndex) < 6 { return }
        lastPrefetchIndex = index
        artworkPrefetchTask?.cancel()
        let end = min(displayed.count, index + 25)
        let start = max(0, index - 6)
        let nearby = Array(displayed[index..<end]) + Array(displayed[start..<index].reversed())
        artworkPrefetchTask = Task {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            await ArtworkPrefetch.warm(nearby, library: library, player: player)
        }
    }

    nonisolated private static func filteredTracks(_ source: [Track], query: String, sort: TrackSort) -> [Track] {
        guard !Task.isCancelled else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty ? source : NativeSearch.filter(source, query: trimmed)
        guard !Task.isCancelled else { return [] }
        return NativeSearch.sort(filtered, by: sort, isFullCatalog: trimmed.isEmpty)
    }

    var body: some View {
        List {
            if stationLoading {
                Section { HStack { ProgressView(); Text("Создаём станцию…"); Spacer(); Button("Отмена") { cancelStation() } }.font(.footnote) }
            }
            if let error = library.errorMessage, !error.isEmpty {
                Section { Label(error, systemImage: "wifi.exclamationmark").foregroundColor(.secondary).font(.footnote) }
            }
            if let error = playerError, !error.isEmpty {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundColor(.secondary).font(.footnote) }
            }
            Section {
                if library.isLoading && displayed.isEmpty && library.tracks.isEmpty {
                    HStack { Spacer(); ProgressView("Загружаем медиатеку…"); Spacer() }.padding(.vertical, 30)
                } else if displayed.isEmpty && !isFiltering {
                    EmptyLibrary(offlineOnly: offlineOnly, searching: !query.isEmpty)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    ForEach(displayedItems) { item in
                        let track = item.track
                        Button { cancelStation(); player.play(track, within: displayed, using: library) } label: {
                            LibraryTrackRowHost(item: item, player: player, rowState: player.rowState)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if let index = displayedIndex[track.id] { prefetchArtwork(around: index) }
                        }
                        .contextMenu { TrackActions(track: track, library: library, player: player, queue: displayed, delete: { toDelete = track }, artist: { artistTrack = track }) }
                        .swipeActions(edge: .leading) {
                            Button { artistTrack = track } label: { Label("Исполнитель", systemImage: "person.crop.circle") }.tint(.indigo)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { startStation(track) } label: { Label("Станция", systemImage: "dot.radiowaves.left.and.right") }.tint(accent)
                        }
                    }
                }
            } header: {
                HStack {
                    Text(offlineOnly ? "На устройстве" : "Все треки")
                    Spacer()
                    Text("\(displayed.count)").monospacedDigit()
                }
            }
        }
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Медиатека")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Треки и исполнители")
        .onAppear {
            if displayed.isEmpty && !(offlineOnly ? player.offlineTracks : library.tracks).isEmpty {
                updateDisplayed()
            } else {
                prefetchArtwork(around: 0)
            }
        }
        .onDisappear { artworkPrefetchTask?.cancel() }
        .onChange(of: query) { _ in updateDisplayed() }
        .onChange(of: sort) { _ in updateDisplayed() }
        .onChange(of: offlineOnly) { _ in updateDisplayed() }
        .onChange(of: library.tracks) { _ in updateDisplayed() }
        .onReceive(player.$offlineTracks) { tracks in
            // @Published emits before the property itself changes.
            if offlineOnly { updateDisplayed(offlineSnapshot: tracks) }
        }
        .onReceive(player.$current) { _ in if stationLoading { cancelStation() } }
        .onReceive(player.$errorMessage) { msg in if playerError != msg { playerError = msg } }
        .onChange(of: library.serverURL) { _ in
            cancelStation()
            toDelete = nil
            artistTrack = nil
            updateDisplayed()
        }
        .refreshable { await library.refresh() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    Button { Task { await library.sync() } } label: { Label("Синхронизировать", systemImage: "arrow.triangle.2.circlepath") }
                    Button { showHistory = true } label: { Label("История синхронизаций", systemImage: "clock.arrow.circlepath") }
                    Button { showEqualizer = true } label: { Label("Эквалайзер", systemImage: "slider.vertical.3") }
                    Button { showKaraoke = true } label: { Label("Караоке", systemImage: "mic") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Действия медиатеки")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Показывать", selection: $offlineOnly) {
                        Label("Вся коллекция", systemImage: "music.note.list").tag(false)
                        Label("На устройстве", systemImage: "arrow.down.circle").tag(true)
                    }
                    Picker("Сортировка", selection: $sort) {
                        ForEach(TrackSort.allCases) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease") }
                .accessibilityLabel("Фильтр и сортировка")
            }
        }
        .sheet(isPresented: $showHistory) { NavigationView { HistoryScreen(store: library) }.navigationViewStyle(.stack) }
        .sheet(isPresented: $showKaraoke) { NavigationView { KaraokeScreen() }.navigationViewStyle(.stack) }
        .sheet(isPresented: $showEqualizer) { NavigationView { EqualizerScreen(player: player, library: library) }.navigationViewStyle(.stack) }
        .sheet(item: $artistTrack) { track in NavigationView { ArtistScreen(track: track, library: library, player: player) }.navigationViewStyle(.stack) }
        .alert("Не удалось запустить станцию", isPresented: Binding(get: { stationError != nil }, set: { if !$0 { stationError = nil } })) {
            Button("OK", role: .cancel) { stationError = nil }
        } message: { Text(stationError ?? "") }
        .alert("Удалить из архива?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } })) {
            Button("Удалить", role: .destructive) { if let track = toDelete { Task { await library.delete(track) } }; toDelete = nil }
            Button("Отмена", role: .cancel) { toDelete = nil }
        } message: { Text("Трек будет удалён с сервера. Это не удалит лайк в SoundCloud.") }
    }

}

private struct EmptyLibrary: View {
    var offlineOnly: Bool
    var searching: Bool
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: searching ? "magnifyingglass" : (offlineOnly ? "arrow.down.circle" : "music.note.list"))
                .font(.system(size: 31, weight: .light)).foregroundColor(accent)
            Text(searching ? "Ничего не найдено" : (offlineOnly ? "Здесь будут ваши загрузки" : "Медиатека пока пуста"))
                .font(.headline)
            Text(searching ? "Попробуйте другой запрос." : (offlineOnly ? "Сохраните трек на устройство через меню рядом с ним." : "Подключите профиль и запустите синхронизацию в настройках."))
                .font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).padding(.vertical, 38).padding(.horizontal, 28)
    }
}

/// Mounted lazily ONLY for visible list rows so row-indicator changes update ~12
/// cells on screen instead of re-evaluating 1,500 ForEach elements.
private struct LibraryTrackRowHost: View {
    let item: LibraryRowItem
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState

    var body: some View {
        let track = item.track
        let isCurrent = rowState.currentID == track.id
        TrackRowCell(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            duration: track.duration,
            isCurrent: isCurrent,
            isPlaying: isCurrent && rowState.isPlaying,
            isOffline: rowState.offlineIDs.contains(track.id),
            isDownloading: rowState.downloadingIDs.contains(track.id),
            artworkLocal: player.offlineArtworkURL(for: track),
            artworkRemote: item.remoteArtwork
        ).equatable()
    }
}

/// Pure value-type list cell so SwiftUI skips diffing unchanged rows during 120 Hz scrolling.
struct TrackRowCell: View, Equatable {
    let trackID: String
    let title: String
    let artist: String
    let duration: Double?
    let isCurrent: Bool
    let isPlaying: Bool
    let isOffline: Bool
    let isDownloading: Bool
    let artworkLocal: URL?
    let artworkRemote: URL?

    var body: some View {
        HStack(spacing: 12) {
            DirectTrackArtwork(trackID: trackID, local: artworkLocal, remote: artworkRemote)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).lineLimit(1).foregroundColor(isCurrent ? accent : .primary)
                HStack(spacing: 5) {
                    Text(artist).lineLimit(1)
                    if isOffline { Image(systemName: "arrow.down.circle.fill").font(.caption2).accessibilityLabel("На устройстве") }
                }.font(.subheadline).foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            if isDownloading { ProgressView() }
            else if isPlaying { Image(systemName: "waveform").foregroundColor(accent) }
            else if let duration, duration > 0 { Text(timeString(duration)).font(.caption.monospacedDigit()).foregroundColor(.secondary) }
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

struct TrackRow: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    var body: some View {
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        TrackRowCell(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            duration: track.duration,
            isCurrent: player.current?.id == track.id,
            isPlaying: player.current?.id == track.id && player.isPlaying,
            isOffline: player.isOffline(track),
            isDownloading: player.downloadingIDs.contains(track.id),
            artworkLocal: urls.local,
            artworkRemote: urls.remote
        ).equatable()
    }
}

struct TrackActions: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    let queue: [Track]
    var delete: (() -> Void)?
    var artist: (() -> Void)?
    var body: some View {
        Button { player.play(track, within: queue, using: library) } label: { Label("Воспроизвести", systemImage: "play") }
        if let artist = artist { Button(action: artist) { Label("Исполнитель", systemImage: "person.crop.circle") } }
        if player.isOffline(track) {
            if player.isAutomatic(track) {
                Button { player.pin(track) } label: { Label("Хранить постоянно", systemImage: "pin") }
            }
            Button { player.removeOffline(track) } label: { Label("Убрать с устройства", systemImage: "arrow.down.circle.badge.minus") }
        } else {
            Button { Task { await player.download(track, using: library) } } label: { Label("Сохранить на устройство", systemImage: "arrow.down.circle") }
        }
        if let delete = delete {
            Button(role: .destructive, action: delete) { Label("Удалить из архива", systemImage: "trash") }
        } else if library.track(withID: track.id) == nil {
            Button { Task { await library.save(track) } } label: { Label("Добавить в архив", systemImage: "plus") }
        }
    }
}

private struct MiniPlayerFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

func timeString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "0:00" }
    let n = Int(seconds)
    let m = n / 60
    let s = n % 60
    return s < 10 ? "\(m):0\(s)" : "\(m):\(s)"
}

private struct SearchResults: Decodable { let items: [Track]; let nextOffset: Int?; enum CodingKeys: String, CodingKey { case items; case nextOffset = "next_offset" } }
private struct ArtistProfile: Decodable {
    let name: String?
    let avatarURL: String?
    enum CodingKeys: String, CodingKey { case name; case avatarURL = "avatar_url" }
}
private struct ArtistResults: Decodable {
    let artist: ArtistProfile?
    let items: [Track]
    let total: Int?
    let nextOffset: Int?
    enum CodingKeys: String, CodingKey { case artist, items, total; case nextOffset = "next_offset" }
}

private struct DiscoveryScreen: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var query = ""
    @State private var pages = TrackPages()
    @State private var searchTask: Task<Void, Never>?
    @State private var searched = false
    @State private var artistTrack: Track?
    var body: some View {
        List {
            if !searched {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "sparkle.magnifyingglass").font(.system(size: 34)).foregroundColor(accent)
                    Text("Ищите дальше").font(.title2.weight(.bold))
                    Text("Найдите трек в SoundCloud, послушайте его или добавьте в свой архив.").font(.subheadline).foregroundColor(.secondary)
                }.padding(.vertical, 24).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let error = pages.error { Text(error).font(.subheadline).foregroundColor(.secondary) }
            if pages.busy && pages.items.isEmpty { HStack { Spacer(); ProgressView(); Spacer() } }
            ForEach(pages.items) { track in
                Button { player.play(track, within: pages.items, using: library) } label: { TrackRow(track: track, library: library, player: player) }
                    .buttonStyle(.plain)
                    .contextMenu { TrackActions(track: track, library: library, player: player, queue: pages.items, artist: { artistTrack = track }) }
                    .swipeActions(edge: .trailing) {
                        Button { Task { await library.save(track) } } label: { Label("В архив", systemImage: "plus") }.tint(accent)
                    }
            }
            if pages.nextOffset != nil && !pages.busy { Button("Показать ещё") { search(append: true) } }
            if searched && pages.items.isEmpty && !pages.busy && pages.error == nil { Text("Ничего не найдено.").foregroundColor(.secondary) }
        }
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: "Треки в SoundCloud")
        .onChange(of: query) { _ in resetSearch() }
        .onChange(of: library.serverURL) { _ in
            artistTrack = nil
            resetSearch()
        }
        .onSubmit(of: .search) { search(append: false) }
        .sheet(item: $artistTrack) { track in NavigationView { ArtistScreen(track: track, library: library, player: player) }.navigationViewStyle(.stack) }
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Найти") { search(append: false) }.disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pages.busy) } }
    }
    private func resetSearch() {
        searchTask?.cancel()
        searchTask = nil
        pages = TrackPages()
        searched = false
    }

    private func search(append: Bool) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let request = pages.begin(append: append) else { return }
        searchTask?.cancel()
        searched = true
        let server = library.serverURL
        searchTask = Task {
            guard !Task.isCancelled, server == library.serverURL else { return }
            do {
                let path = TrackSearch.path(term: term, offset: request.offset, limit: 50)
                let response: SearchResults = try await library.request(path)
                guard !Task.isCancelled, server == library.serverURL else { return }
                pages.receive(response.items, next: response.nextOffset, for: request)
            } catch {
                guard !Task.isCancelled, server == library.serverURL else { return }
                pages.fail(request, message: error.localizedDescription)
            }
        }
    }
}

struct ArtistScreen: View {
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @State private var pages = TrackPages()
    @State private var profile: ArtistProfile?

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    ArtistAvatar(url: profile?.avatarURL.flatMap { URL(string: $0, relativeTo: library.serverURL)?.absoluteURL }, size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ИСПОЛНИТЕЛЬ").font(.caption2.weight(.bold)).tracking(1).foregroundColor(accent)
                        Text(profile?.name ?? track.artist).font(.title2.weight(.bold))
                    }
                }.padding(.vertical, 16)
            }
            Section("Треки") {
                if pages.busy && pages.items.isEmpty { ProgressView() }
                if let error = pages.error { Text(error).font(.subheadline).foregroundColor(.secondary) }
                ForEach(pages.items) { item in
                    Button { player.play(item, within: pages.items, using: library) } label: { TrackRow(track: item, library: library, player: player) }
                        .buttonStyle(.plain)
                        .contextMenu { TrackActions(track: item, library: library, player: player, queue: pages.items) }
                        .swipeActions { Button { Task { await library.save(item) } } label: { Label("В архив", systemImage: "plus") }.tint(accent) }
                }
                if pages.nextOffset != nil && !pages.busy { Button("Показать ещё") { Task { await load(append: true) } } }
            }
        }
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("Исполнитель").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Готово") { dismiss() } } }
        .task { if pages.items.isEmpty { await load(append: false) } }
        .onChange(of: library.serverURL) { _ in dismiss() }
    }
    private func load(append: Bool) async {
        guard let request = pages.begin(append: append) else { return }
        let server = library.serverURL
        do {
            let id = track.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? track.id
            let result: ArtistResults = try await library.request("/api/artists/by-track/\(id)?offset=\(request.offset)&limit=50")
            guard pages.active == request, server == library.serverURL else { return }
            if let artist = result.artist { profile = artist }
            pages.receive(result.items, next: result.nextOffset, for: request)
        } catch {
            pages.fail(request, message: Task.isCancelled ? nil : error.localizedDescription)
        }
    }
}
