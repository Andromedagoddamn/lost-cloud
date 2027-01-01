import SwiftUI
import UIKit

/// Persistent store for Discovery/Recommendations mixes so scrolling a `List`
/// never cancels or repeatedly refetches `/api/discovery/mixes` or `/api/recommendations`.
@MainActor
final class RecommendationsStore: ObservableObject {
    @Published private(set) var local: [Mix] = []
    @Published private(set) var remote: [Mix] = []
    @Published private(set) var loading = false
    @Published private(set) var failed = false

    /// Shelves that have already played their entrance, so recycling a row never repeats it.
    var revealedShelves: Set<String> = []

    private var loadedServer: URL?
    private var loadTask: Task<Void, Never>?

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        loadedServer = nil
        local = []
        remote = []
        loading = false
        failed = false
        revealedShelves = []
    }

    func loadIfNeeded(library: LibraryStore) async {
        if loadedServer == library.serverURL && (!remote.isEmpty || !local.isEmpty) {
            return
        }
        await reload(library: library)
    }

    func reload(library: LibraryStore) async {
        loadTask?.cancel()
        let server = library.serverURL
        withMotion {
            loading = true
            failed = false
        }

        let task = Task { @MainActor in
            defer {
                if library.serverURL == server {
                    withMotion { loading = false }
                }
            }
            async let stations: MixPage = library.request("/api/discovery/mixes")
            if let page: MixPage = try? await library.request("/api/recommendations"),
               !Task.isCancelled, server == library.serverURL {
                withMotion { local = page.items.filter { !$0.tracks.isEmpty } }
            }
            do {
                let page = try await stations
                guard server == library.serverURL, !Task.isCancelled else { return }
                withMotion { remote = page.items.filter { !$0.tracks.isEmpty } }
                loadedServer = server
            } catch {
                guard server == library.serverURL, !Task.isCancelled, !isCancellationError(error) else { return }
                withMotion { failed = true }
            }
        }
        loadTask = task
        await task.value
    }
}

@MainActor
struct RecommendationsScreen: View {
    @ObservedObject var library: LibraryStore
    let player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = RecommendationsStore()

    var body: some View {
        NavigationView {
            List {
                RecommendationSections(store: store, library: library, player: player, showsMiniPlayerInset: false)
            }
            .screenCanvas()
            .refreshable { await store.reload(library: library) }
            .task(id: library.serverURL) {
                store.reset()
                await store.reload(library: library)
            }
            .navigationTitle("Для вас")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
        }
        .navigationViewStyle(.stack)
    }
}

@MainActor
struct RecommendationSections: View {
    @ObservedObject var store: RecommendationsStore
    @ObservedObject var library: LibraryStore
    let player: PlayerStore
    var showsMiniPlayerInset: Bool = true

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Для вас").font(.title2.bold())
                    Spacer()
                    if store.loading && !store.remote.isEmpty { ProgressView().transition(.glyph) }
                    Button {
                        Task { await store.reload(library: library) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.loading)
                    .accessibilityLabel("Обновить подборки")
                }
                if !store.remote.isEmpty {
                    shelf("remote", store.remote)
                        .transition(.opacity)
                } else if store.loading {
                    ProgressView("Подбираем музыку…")
                        .frame(maxWidth: .infinity, minHeight: 84)
                        .transition(.opacity)
                } else if store.failed {
                    Text("Станции SoundCloud недоступны. Нажмите кнопку обновления.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                } else if library.tracks.isEmpty {
                    Text("Добавьте треки в медиатеку, чтобы получить персональные подборки.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                } else {
                    Text("Новых треков пока нет.")
                        .foregroundColor(.secondary)
                        .transition(.opacity)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }

        if library.status?.soundcloudAuth == "connected" {
            AccountCollections(library: library, player: player, showsMiniPlayerInset: showsMiniPlayerInset)
                .id(library.status?.soundcloudUsername)
        }

        RecentTracksShelf(recentStore: library.recentStore, library: library, player: player)

        if !store.local.isEmpty {
            Section {
                shelf("local", store.local)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                Text("Из медиатеки")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func shelf(_ id: String, _ mixes: [Mix]) -> some View {
        MixShelf(
            mixes: mixes,
            library: library,
            player: player,
            showsMiniPlayerInset: showsMiniPlayerInset,
            revealed: store.revealedShelves.contains(id),
            onReveal: { store.revealedShelves.insert(id) }
        )
    }
}

@MainActor
private struct RecentTracksShelf: View {
    @ObservedObject var recentStore: RecentTracksStore
    let library: LibraryStore
    let player: PlayerStore

    var body: some View {
        if !recentStore.tracks.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(recentStore.tracks) { track in
                            Button {
                                player.activate(track, within: recentStore.tracks, using: library)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    TrackArtwork(track: track, library: library, player: player, size: 96, corner: 12)
                                    Text(track.title).font(.caption.weight(.medium)).lineLimit(1)
                                    Text(track.artist).font(.caption2).foregroundColor(.secondary).lineLimit(1)
                                }
                                .frame(width: 96, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Убрать из недавних", role: .destructive) {
                                    withMotion { library.removeRecentTrack(track) }
                                }
                            }
                            .transition(.glyph)
                        }
                    }
                    .motion(value: recentStore.tracks.map(\.id))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                Text("Недавно слушали")
                    .font(.headline)
                    .foregroundColor(.primary)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
        }
    }
}

@MainActor
private struct MixShelf: View {
    let mixes: [Mix]
    let library: LibraryStore
    let player: PlayerStore
    let showsMiniPlayerInset: Bool
    let onReveal: () -> Void
    @ScaledMetric(relativeTo: .body) private var preferredSize: CGFloat = 154
    @State private var shown: Bool

    init(
        mixes: [Mix],
        library: LibraryStore,
        player: PlayerStore,
        showsMiniPlayerInset: Bool,
        revealed: Bool,
        onReveal: @escaping () -> Void
    ) {
        self.mixes = mixes
        self.library = library
        self.player = player
        self.showsMiniPlayerInset = showsMiniPlayerInset
        self.onReveal = onReveal
        self._shown = State(initialValue: revealed)
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(mixes.enumerated()), id: \.element.id) { index, mix in
                    if let first = mix.tracks.first {
                        MixTile(
                            mix: mix,
                            first: first,
                            library: library,
                            player: player,
                            size: min(preferredSize, 205),
                            showsMiniPlayerInset: showsMiniPlayerInset
                        )
                        .opacity(shown ? 1 : 0)
                        .offset(y: shown ? 0 : 14)
                        .motion(AppMotion.standard.delay(Double(min(index, 4)) * 0.05), value: shown)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .onAppear {
            guard !shown else { return }
            shown = true
            onReveal()
        }
    }
}

/// Off-main CoreGraphics composer and LRU cache for 2-to-4 cover mix mosaics
/// using the exact 22% horizontal + vertical linear crossfade (0.39...0.61).
private enum MixArtworkComposer {
    private static let cache = MemoryLRU<String, UIImage>(maxEntries: 32)
    private static let edge: CGFloat = 0.61

    static func cached(for key: String) -> UIImage? {
        cache.get(key)
    }

    static func composite(_ images: [UIImage], pixelSize: Int, cacheKey: String?) -> UIImage? {
        guard !images.isEmpty, pixelSize > 0 else { return nil }
        if let cacheKey, let hit = cache.get(cacheKey) { return hit }

        let size = CGFloat(pixelSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let gradient = CGGradient(
            colorSpace: colorSpace,
            colorComponents: [0, 0, 0, 0, 0, 0, 0, 1],
            locations: [0, 1],
            count: 2
        ) else { return nil }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        let result = renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            if images.count >= 3 {
                let side = size * edge
                let topRow = renderPair(images[0], images[1], width: size, height: side, gradient: gradient, format: format)
                topRow.draw(in: CGRect(x: 0, y: 0, width: size, height: side))

                cg.saveGState()
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                let bottomRect = CGRect(x: 0, y: size - side, width: size, height: side)
                if images.count >= 4 {
                    let bottomRow = renderPair(images[2], images[3], width: size, height: side, gradient: gradient, format: format)
                    bottomRow.draw(in: bottomRect)
                } else {
                    drawAspectFill(images[2], in: bottomRect, context: cg)
                }
                cg.saveGState()
                cg.setBlendMode(.destinationIn)
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: size * (1 - edge)),
                    end: CGPoint(x: 0, y: size * edge),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
                cg.restoreGState()
                cg.endTransparencyLayer()
                cg.restoreGState()
            } else if images.count == 2 {
                let fullRect = CGRect(x: 0, y: 0, width: size, height: size)
                drawAspectFill(images[0], in: fullRect, context: cg)

                cg.saveGState()
                cg.beginTransparencyLayer(auxiliaryInfo: nil)
                drawAspectFill(images[1], in: fullRect, context: cg)
                cg.saveGState()
                cg.setBlendMode(.destinationIn)
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: size * (1 - edge), y: 0),
                    end: CGPoint(x: size * edge, y: 0),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
                cg.restoreGState()
                cg.endTransparencyLayer()
                cg.restoreGState()
            } else {
                drawAspectFill(images[0], in: CGRect(x: 0, y: 0, width: size, height: size), context: cg)
            }
        }

        if let cacheKey {
            cache.set(result, for: cacheKey, cost: 1)
        }
        return result
    }

    private static func renderPair(
        _ left: UIImage,
        _ right: UIImage,
        width: CGFloat,
        height: CGFloat,
        gradient: CGGradient,
        format: UIGraphicsImageRendererFormat
    ) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { rendererContext in
            let cg = rendererContext.cgContext
            drawAspectFill(left, in: CGRect(x: 0, y: 0, width: height, height: height), context: cg)

            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            drawAspectFill(right, in: CGRect(x: width - height, y: 0, width: height, height: height), context: cg)
            cg.saveGState()
            cg.setBlendMode(.destinationIn)
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: width * (1 - edge), y: 0),
                end: CGPoint(x: width * edge, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
            cg.restoreGState()
            cg.endTransparencyLayer()
            cg.restoreGState()
        }
    }

    private static func drawAspectFill(_ image: UIImage, in rect: CGRect, context: CGContext) {
        let imgW = image.size.width * image.scale
        let imgH = image.size.height * image.scale
        guard imgW > 0, imgH > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = max(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.midX - drawW * 0.5,
            y: rect.midY - drawH * 0.5,
            width: drawW,
            height: drawH
        )
        context.saveGState()
        context.clip(to: rect)
        image.draw(in: drawRect)
        context.restoreGState()
    }
}

@MainActor
private struct MixArtwork: View {
    private struct CoverSource: Sendable {
        let id: String
        let local: URL?
        let remote: URL?
    }

    let tracks: [Track]
    let fallback: Track
    let library: LibraryStore
    let player: PlayerStore
    let size: CGFloat

    @State private var composite: (key: String, image: UIImage)?

    private var pixelSize: Int {
        size <= 160 ? 384 : 512
    }

    private var coverPixels: Int {
        size * 0.61 <= 72 ? 192 : 384
    }

    var body: some View {
        let covers = Track.mixCoverTracks(tracks)
        Group {
            if covers.count >= 2 {
                let sources: [CoverSource] = covers.map { track in
                    let urls = ArtworkLoader.urls(for: track, library: library, player: player)
                    return CoverSource(id: track.id, local: urls.local, remote: urls.remote)
                }
                let cacheKey = "\(pixelSize)|" + sources.map {
                    "\($0.local?.path ?? "")~\($0.remote?.absoluteString ?? $0.id)"
                }.joined(separator: "|")
                let displayed: UIImage? = {
                    if let composite, composite.key == cacheKey { return composite.image }
                    return MixArtworkComposer.cached(for: cacheKey)
                }()

                ZStack {
                    if let displayed {
                        Image(uiImage: displayed)
                            .resizable()
                            .scaledToFill()
                            .zIndex(1)
                            .transition(.opacity)
                    } else if let first = sources.first {
                        DirectTrackArtwork(
                            trackID: first.id,
                            local: first.local,
                            remote: first.remote,
                            size: size,
                            corner: 0,
                            preferredPixels: pixelSize
                        )
                        // Stays opaque underneath until the mosaic has fully covered it.
                        .transition(.asymmetric(
                            insertion: .identity,
                            removal: .opacity.animation(.linear(duration: 0.05).delay(0.3))
                        ))
                    }
                }
                .task(id: cacheKey) {
                    if let cached = MixArtworkComposer.cached(for: cacheKey) {
                        if composite?.key != cacheKey || composite?.image !== cached {
                            composite = (cacheKey, cached)
                        }
                        return
                    }
                    let targetCoverPixels = coverPixels
                    let targetPixelSize = pixelSize
                    var loadedByIndex: [Int: UIImage] = [:]
                    await withTaskGroup(of: (Int, UIImage?).self) { group in
                        for (index, source) in sources.enumerated() {
                            group.addTask {
                                let img = await ArtworkLoader.image(
                                    local: source.local,
                                    remote: source.remote,
                                    pixels: targetCoverPixels
                                )
                                return (index, img)
                            }
                        }
                        for await (index, image) in group {
                            if let image {
                                loadedByIndex[index] = image
                            }
                        }
                    }
                    guard !Task.isCancelled else { return }
                    let orderedImages = (0..<sources.count).compactMap { loadedByIndex[$0] }
                    guard !orderedImages.isEmpty else { return }
                    let cacheKeyIfComplete = orderedImages.count == sources.count ? cacheKey : nil
                    let rendered = await Task.detached(priority: .userInitiated) {
                        MixArtworkComposer.composite(
                            orderedImages,
                            pixelSize: targetPixelSize,
                            cacheKey: cacheKeyIfComplete
                        )
                    }.value
                    guard !Task.isCancelled, let rendered else { return }
                    withMotion(.easeOut(duration: 0.3)) { composite = (cacheKey, rendered) }
                }
            } else {
                TrackArtwork(
                    track: covers.first ?? fallback,
                    library: library,
                    player: player,
                    size: size,
                    corner: 0
                )
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct MixTile: View {
    let mix: Mix
    let first: Track
    let library: LibraryStore
    let player: PlayerStore
    let size: CGFloat
    let showsMiniPlayerInset: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            NavigationLink {
                MixTracks(
                    title: mix.title,
                    tracks: mix.tracks,
                    library: library,
                    player: player,
                    showsMiniPlayerInset: showsMiniPlayerInset
                )
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    ZStack(alignment: .bottomLeading) {
                        MixArtwork(tracks: mix.tracks, fallback: first, library: library, player: player, size: size)
                        LinearGradient(colors: [.clear, .black.opacity(0.82)], startPoint: .center, endPoint: .bottom)
                        HStack(spacing: 5) {
                            Image(systemName: "waveform").foregroundColor(libraryAccent)
                            Text(mix.seed == nil ? "АРХИВ" : "МИКС").font(.caption.bold())
                            Spacer()
                            Text("\(mix.tracks.count)").font(.caption.monospacedDigit())
                        }
                        .padding(12)
                        .foregroundColor(.white)
                    }
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(mix.seed ?? mix.tracks.prefix(3).map(\.artist).joined(separator: ", "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                .frame(width: size, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Открыть подборку " + mix.title)

            Button {
                player.play(first, within: mix.tracks, using: library)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(.black.opacity(0.64), in: Circle())
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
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
    let library: LibraryStore
    let player: PlayerStore
    @ObservedObject var presence: PlaybackPresence
    let showsMiniPlayerInset: Bool

    init(
        title: String,
        tracks: [Track],
        library: LibraryStore,
        player: PlayerStore,
        showsMiniPlayerInset: Bool = true
    ) {
        self.title = title
        self.tracks = tracks
        self.library = library
        self.player = player
        self._presence = ObservedObject(wrappedValue: player.presence)
        self.showsMiniPlayerInset = showsMiniPlayerInset
    }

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
            if showsMiniPlayerInset && presence.hasCurrent {
                Color.clear.frame(height: 76)
            }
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

    let library: LibraryStore
    let player: PlayerStore
    let showsMiniPlayerInset: Bool
    @State private var page: Page?
    @State private var failed = false

    var body: some View {
        Section("SoundCloud") {
            if let page {
                ForEach(page.items.indices, id: \.self) { i in
                    let group = page.items[i]
                    DisclosureGroup(group.title) {
                        ForEach(group.entries.indices, id: \.self) { j in
                            let entry = group.entries[j]
                            NavigationLink(entry.title) {
                                AccountDestination(
                                    title: entry.title,
                                    url: entry.url,
                                    library: library,
                                    player: player,
                                    showsMiniPlayerInset: showsMiniPlayerInset
                                )
                            }
                        }
                    }
                }
                if page.items.isEmpty {
                    Text("Пока нет доступных подборок.").foregroundColor(.secondary)
                }
            } else if failed {
                Button("Обновить подборки аккаунта") { withMotion { failed = false } }
            } else {
                ProgressView().task {
                    let server = library.serverURL
                    do {
                        let response: Page = try await library.request("/api/soundcloud/library")
                        if !Task.isCancelled, library.serverURL == server { withMotion { page = response } }
                    } catch NativeAPIError.server(statusCode: 401, message: _) {
                        if !Task.isCancelled, library.serverURL == server {
                            withMotion { failed = true }
                            await library.refresh()
                        }
                    } catch {
                        if !Task.isCancelled, library.serverURL == server { withMotion { failed = true } }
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
    let library: LibraryStore
    let player: PlayerStore
    var showsMiniPlayerInset: Bool = false

    @State private var tracks: [Track]?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let tracks, !tracks.isEmpty {
                MixTracks(
                    title: title,
                    tracks: tracks,
                    library: library,
                    player: player,
                    showsMiniPlayerInset: showsMiniPlayerInset
                )
                .transition(.opacity)
            } else if failed {
                VStack(spacing: 16) {
                    Text("SoundCloud не предоставил треки для воспроизведения.")
                        .multilineTextAlignment(.center)
                    Button("Повторить") { withMotion { failed = false } }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .screenCanvas()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .screenCanvas()
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .task(id: url) {
                        let server = library.serverURL
                        do {
                            let result = try await SoundCloudSelection.load(url, library: library)
                            if !Task.isCancelled, library.serverURL == server {
                                withMotion {
                                    tracks = result
                                    failed = result.isEmpty
                                }
                            }
                        } catch {
                            if !Task.isCancelled, library.serverURL == server { withMotion { failed = true } }
                        }
                    }
            }
        }
    }
}
