import SwiftUI
import UIKit

enum LyricsProvider: String, CaseIterable, Identifiable {
    case bini = "BiniLyrics", better = "BetterLyrics", portato = "BetterLyrics Portato"
    case plus = "LyricsPlus", simp = "SimpMusic", unison = "Unison"
    case captions = "YouTube captions", youtube = "YouTube Music"
    case mega = "Megalobiz", kugou = "KuGou", lrc = "LRCLIB", genius = "Genius"
    var id: String { rawValue }

    /// Fast, high-quality providers queried first before falling back to the full catalog.
    static let primary: [LyricsProvider] = [.lrc, .better, .plus]
    static let fallback: [LyricsProvider] = allCases.filter { !primary.contains($0) }
}

enum LyricsLookup {
    enum Failure: Error { case unavailable }
    typealias Object = [String: Any]

    static func fetch(_ source: LyricsProvider, track: Track) async throws -> LyricsDocument? {
        let title = track.title
        let artist = track.artist.replacingOccurrences(of: #"\s*\(@[^)]+\)$"#, with: "", options: .regularExpression)
        let duration = track.duration.flatMap { $0.isFinite && (1...86400).contains($0) ? Int($0.rounded()) : nil }
        let length = duration.map(String.init)
        let query = "\(artist) \(title)"
        switch source {
        case .lrc:
            let row = try await json("https://lrclib.net/api/get", ["track_name": title, "artist_name": artist, "duration": length])
            return document(row?["syncedLyrics"] as? String, fallback: row?["plainLyrics"] as? String)
        case .better, .portato, .unison:
            let host = source == .unison ? "https://unison.boidu.dev/lyrics" :
                (source == .portato ? "https://lyrics-api.boidu.dev/qq/getLyrics" : "https://lyrics-api.boidu.dev/getLyrics")
            let params = source == .unison ? ["song": title, "artist": artist, "duration": length] : ["s": title, "a": artist, "d": length]
            let row = try await json(host, params)
            let nested = row?["data"] as? Object
            return document((row?["ttml"] ?? nested?["lyrics"]) as? String)
        case .bini:
            let row = try await json("https://lyrics-api.binimum.org/", ["track": title, "artist": artist, "duration": length])
            let results = row?["results"] as? [Object] ?? []
            guard let match = results.first(where: { matches($0["track_name"], $0["artist_name"], title, artist) }),
                  let location = match["lyricsUrl"] as? String,
                  let url = URL(string: location), url.scheme == "https",
                  ["lrc.red", "lyrics-api.binimum.org"].contains(url.host ?? "") else { return nil }
            return document(try await get(location).flatMap { String(data: $0, encoding: .utf8) })
        case .plus:
            let row = try await json("https://lyricsplus.binimum.org/v2/lyrics/get", ["title": title, "artist": artist, "duration": length, "source": "apple,lyricsplus"])
            let lines = (row?["lyrics"] as? [Object] ?? []).compactMap { entry -> LyricLine? in
                guard let text = entry["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let start = (entry["time"] as? Double).map { $0 / 1000 }
                let durationSec = (entry["duration"] as? Double).map { $0 / 1000 }
                let end = (start != nil && durationSec != nil && (durationSec ?? 0) > 0) ? (start! + durationSec!) : nil
                let syllabus = (entry["syllabus"] as? [Object] ?? []).compactMap { item -> LyricWord? in
                    guard let wordText = item["text"] as? String, !wordText.isEmpty,
                          let ms = item["time"] as? Double else { return nil }
                    let wStart = ms / 1000
                    let wDur = (item["duration"] as? Double).map { $0 / 1000 }
                    let wEnd = wDur.flatMap { $0 > 0 ? wStart + $0 : nil }
                    return LyricWord(start: wStart, end: wEnd, text: wordText)
                }
                return LyricLine(time: start, end: end, text: text.trimmingCharacters(in: .whitespacesAndNewlines), words: syllabus)
            }
            return lines.isEmpty ? nil : LyricsDocument(lines: lines)
        case .simp:
            let host = "https://api-lyrics.simpmusic.org/v1/"
            let row = try await json(host + "search", ["q": query, "limit": "10"])
            let items = (row?["data"] as? [Object]) ?? ((row?["data"] as? Object)?["searchResult"] as? [Object]) ?? []
            guard let id = items.first(where: { matches($0["songTitle"] ?? $0["title"], $0["artistName"] ?? $0["artist"], title, artist) })?["videoId"] as? String,
                  validVideoID(id) else { return nil }
            let result = try await json(host + id)
            let entries = result?["data"] as? [Object] ?? []
            return entries.compactMap { document($0["syncedLyrics"] as? String, fallback: ($0["plainLyric"] ?? $0["plainLyrics"]) as? String) }
                .first(where: \.synchronized) ?? entries.compactMap { document(($0["plainLyric"] ?? $0["plainLyrics"]) as? String) }.first
        case .mega:
            let host = "https://api.megalobiz.com/api/public/v1"
            let data = try await json(host + "/search", ["title": title, "artist": artist, "duration": length])
            guard let item = (data?["results"] as? [Object])?.first(where: { matches($0["title"], $0["artist"], title, artist) }),
                  let id = item["id"] as? Int, id > 0 else { return nil }
            let row = try await json(host + "/lrc/\(id)")
            return document(row?["lrc"] as? String)
        case .kugou:
            let host = "https://lyrics.kugou.com/"
            let row = try await json(host + "search", ["ver": "1", "man": "yes", "client": "pc", "keyword": query, "duration": duration.map { String($0 * 1000) }, "hash": ""])
            let candidates = row?["candidates"] as? [Object] ?? []
            guard let match = candidates.first(where: { matches($0["song"], $0["singer"], title, artist) }),
                  let key = match["accesskey"] as? String, let id = match["id"] as? String else { return nil }
            let result = try await json(host + "download", ["ver": "1", "client": "pc", "id": id, "accesskey": key, "fmt": "lrc", "charset": "utf8"])
            return document((result?["content"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap { String(data: $0, encoding: .utf8) })
        case .genius:
            let row = try await json("https://genius.com/api/search", ["q": query])
            let hits = (row?["response"] as? Object)?["hits"] as? [Object] ?? []
            guard let match = hits.compactMap({ $0["result"] as? Object }).first(where: { matches($0["title"], $0["artist_names"], title, artist) }),
                  let location = match["url"] as? String, let url = URL(string: location),
                  url.scheme == "https", url.host == "genius.com" else { return nil }
            guard let html = try await get(location).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
            let pattern = #"(?is)<div\b[^>]*data-lyrics-container="true"[^>]*>(.*?)</div>"#
            let blocks = captures(pattern, html).map {
                $0.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            }
            return document(decodeEntities(blocks.joined(separator: "\n\n")))
        case .captions, .youtube:
            return try await youTube(track: title, artist: artist, duration: duration, captions: source == .captions)
        }
    }

    private static func matches(_ candidate: Any?, _ singer: Any?, _ title: String, _ artist: String) -> Bool {
        guard let candidate = candidate as? String, let singer = singer as? String else { return false }
        let names = normalized(singer)
        return normalized(candidate) == normalized(title) &&
            (names == normalized(artist) || names.split(separator: " ").joined(separator: " ").hasPrefix(normalized(artist) + " "))
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func get(_ endpoint: String, _ query: [String: String?] = [:], post: Object? = nil) async throws -> Data? {
        guard var parts = URLComponents(string: endpoint) else { throw Failure.unavailable }
        if !query.isEmpty { parts.queryItems = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } } }
        guard let url = parts.url else { throw Failure.unavailable }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("LostCloud/2.1 (iOS)", forHTTPHeaderField: "User-Agent")
        if let post {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: post)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw Failure.unavailable }
        if code == 404 || code == 204 { return nil }
        guard code == 200, data.count <= 5_000_000 else { throw Failure.unavailable }
        return data
    }

    private static func json(_ endpoint: String, _ query: [String: String?] = [:], post: Object? = nil) async throws -> Object? {
        guard let data = try await get(endpoint, query, post: post) else { return nil }
        guard let result = try JSONSerialization.jsonObject(with: data) as? Object else { throw Failure.unavailable }
        return result
    }

    private static func validVideoID(_ id: String) -> Bool {
        id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    private static func descendants(_ input: Any?, named key: String) -> [Any] {
        if let node = input as? Object {
            return (node[key].map { [$0] } ?? []) + node.values.flatMap { descendants($0, named: key) }
        }
        return (input as? [Any] ?? []).flatMap { descendants($0, named: key) }
    }

    private static func youTube(track: String, artist: String, duration: Int?, captions: Bool) async throws -> LyricsDocument? {
        let endpoint = "https://music.youtube.com/youtubei/v1/"
        let context: Object = ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20261001.01.00", "hl": "en"]]
        let search = try await json(endpoint + "search", post: ["context": context, "query": "\(track) \(artist)", "params": "EgWKAQIIAWoMEA4QChADEAQQCRAF"])
        let rows = descendants(search, named: "musicResponsiveListItemRenderer").compactMap { $0 as? Object }
        guard let video = rows.compactMap({ row -> String? in
            let names = descendants(row["flexColumns"], named: "text").compactMap { $0 as? String }
            guard names.first.map({ normalized($0) == normalized(track) }) == true,
                  names.dropFirst().contains(where: { normalized($0) == normalized(artist) }) else { return nil }
            if let duration, let displayed = names.compactMap(clock).last, abs(Double(duration) - displayed) > 10 { return nil }
            return descendants(row, named: "videoId").compactMap { $0 as? String }.first(where: validVideoID)
        }).first else { return nil }
        if captions {
            let response = try await json(endpoint + "player", post: ["context": context, "videoId": video])
            if let status = (response?["playabilityStatus"] as? Object)?["status"] as? String, status != "OK" {
                throw Failure.unavailable
            }
            let tracks = descendants(response, named: "captionTracks").first as? [Object] ?? []
            let ordered = tracks.sorted { ($0["kind"] as? String == "asr" ? 1 : 0) < ($1["kind"] as? String == "asr" ? 1 : 0) }
            guard let raw = ordered.first?["baseUrl"] as? String, var link = URLComponents(string: raw),
                  link.scheme == "https", let host = link.host, host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
            link.queryItems = (link.queryItems ?? []).filter { $0.name != "fmt" } + [URLQueryItem(name: "fmt", value: "json3")]
            guard let url = link.url else { return nil }
            let timed = try await json(url.absoluteString)
            let lines = (timed?["events"] as? [Object] ?? []).compactMap { event -> LyricLine? in
                guard let ms = event["tStartMs"] as? Double else { return nil }
                let text = (event["segs"] as? [Object] ?? []).compactMap { $0["utf8"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                let durMs = event["dDurationMs"] as? Double
                let start = ms / 1000
                let end = durMs.flatMap { $0 > 0 ? start + $0 / 1000 : nil }
                return text.isEmpty ? nil : LyricLine(time: start, end: end, text: text)
            }
            return lines.isEmpty ? nil : LyricsDocument(lines: lines)
        }
        let next = try await json(endpoint + "next", post: ["context": context, "videoId": video])
        guard let lyricsID = descendants(next, named: "browseId").compactMap({ $0 as? String }).first(where: { $0.hasPrefix("MPLYt_") }) else { return nil }
        let lyrics = try await json(endpoint + "browse", post: ["context": context, "browseId": lyricsID])
        let shelf = descendants(lyrics, named: "musicDescriptionShelfRenderer").first as? Object
        let runs = (shelf?["description"] as? Object)?["runs"] as? [Object]
        return document(runs?.compactMap { $0["text"] as? String }.joined())
    }

    static func clock(_ value: String) -> Double? {
        LyricsParser.clock(value)
    }

    static func document(_ raw: String?, fallback: String? = nil) -> LyricsDocument? {
        LyricsParser.parse(raw, fallback: fallback)
    }

    private static func captures(_ pattern: String, _ input: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: input, range: NSRange(input.startIndex..., in: input)).compactMap {
            Range($0.range(at: 1), in: input).map { String(input[$0]) }
        }
    }

    private static func decodeEntities(_ input: String) -> String {
        var result = input
        for (escaped, text) in [("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"), ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: escaped, with: text)
        }
        return result
    }
}

private enum LyricsResult {
    case found(LyricsDocument), missing, failed
}

/// Keeps recently fetched lyrics and preferred provider choices in memory and on disk
/// so reopening lyrics (even after app restart or offline) is instantaneous.
@MainActor
private final class LyricsSessionCache {
    static let shared = LyricsSessionCache()

    struct Entry {
        var results: [LyricsProvider: LyricsResult]
        var selected: LyricsProvider?
        var automatic: LyricsProvider?
        var automaticRank: Int
        var searchedPrimary: Bool
        var searchedAll: Bool
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let capacity = 24
    private let disk: LyricsDiskStore

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        disk = LyricsDiskStore(directory: support.appendingPathComponent("LostCloudLyrics", isDirectory: true), maxEntries: 200)
    }

    func entry(for trackID: String) -> Entry? {
        if let cached = entries[trackID] {
            return cached
        }
        guard let saved = disk.load(for: trackID),
              let provider = LyricsProvider(rawValue: saved.providerID) else { return nil }
        let hydrated = Entry(
            results: [provider: .found(saved.document)],
            selected: provider,
            automatic: provider,
            automaticRank: saved.document.qualityRank,
            searchedPrimary: true,
            searchedAll: false
        )
        remember(hydrated, for: trackID)
        return hydrated
    }

    private func remember(_ entry: Entry, for trackID: String) {
        entries[trackID] = entry
        order.removeAll { $0 == trackID }
        order.append(trackID)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }

    func store(_ entry: Entry, for trackID: String) {
        remember(entry, for: trackID)
        if let active = entry.selected ?? entry.automatic,
           case .found(let document) = entry.results[active] {
            disk.save(CachedTrackLyrics(providerID: active.rawValue, document: document, savedAt: Date()), for: trackID)
        }
    }
}

struct LyricsScreen: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let oled: Bool
    @State var choosingProvider: Bool
    @State private var results: [LyricsProvider: LyricsResult] = [:]
    @State private var selected: LyricsProvider?
    @State private var automaticProvider: LyricsProvider?
    @State private var automaticRank = 0
    @State private var searchedPrimary = false
    @State private var searchedAll = false
    @State private var isLoading = false
    @State private var follow = true
    @State private var refreshNonce = 0
    @State private var refreshTrackID: String?
    @State private var loadedTrackID: String?
    @State private var loadingID = UUID()
    @State private var dismissDragOffset: CGFloat = 0

    private var activeProvider: LyricsProvider? {
        loadedTrackID == player.current?.id ? (selected ?? automaticProvider) : nil
    }

    private var activeDocument: LyricsDocument? {
        guard let source = activeProvider, case .found(let document) = results[source] else { return nil }
        return document
    }

    private var isSearching: Bool {
        isLoading && activeDocument == nil
    }

    var body: some View {
        ZStack {
            if oled {
                Color.black.ignoresSafeArea()
            } else if let track = player.current {
                LyricsBackdrop(track: track, library: library, player: player, isPlaying: player.isPlaying)
                    .ignoresSafeArea()
            } else {
                Color(white: 0.06).ignoresSafeArea()
            }

            VStack(spacing: 0) {
                if let track = player.current {
                    header(track)

                    ZStack(alignment: .bottom) {
                        Group {
                            if let source = activeProvider, let document = activeDocument {
                                LyricsStageView(
                                    document: document,
                                    source: source,
                                    player: player,
                                    follow: $follow
                                )
                                .id("\(track.id)-\(source.id)")
                                .transition(.opacity)
                            } else if isSearching {
                                LyricsLoadingSkeleton()
                                    .transition(.opacity)
                            } else {
                                emptyState
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: activeProvider)

                        if let document = activeDocument, document.synchronized, !follow {
                            returnToCurrentPill
                                .padding(.bottom, 12)
                                .transition(
                                    reduceMotion
                                        ? .opacity
                                        : .opacity.combined(with: .move(edge: .bottom))
                                )
                        }
                    }
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: follow)

                    bottomDock(track: track)
                }
            }
            .offset(y: dismissDragOffset)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $choosingProvider) {
            providerPicker
                .preferredColorScheme(.dark)
        }
        .task(id: "\(player.current?.id ?? "")-\(refreshNonce)") {
            guard !Task.isCancelled, let track = player.current else { return }
            let force = refreshTrackID == track.id
            refreshTrackID = nil
            await loadLyrics(for: track, forceRefresh: force)
        }
        .onChange(of: choosingProvider) { opened in
            // An in-flight lookup already checks the picker before its second stage.
            if opened && !isLoading && !searchedAll { refreshNonce += 1 }
        }
    }

    // MARK: - Header

    private func header(_ track: Track) -> some View {
        VStack(spacing: 10) {
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
                .accessibilityHidden(true)

            HStack(spacing: 12) {
                TrackArtwork(track: track, library: library, player: player, size: 46, corner: 9)
                    .shadow(color: .black.opacity(0.32), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть текст")
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 6)
        }
        .contentShape(Rectangle())
        .gesture(headerDismissGesture)
    }

    private var headerDismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard value.translation.height > 0 else {
                    dismissDragOffset = 0
                    return
                }
                dismissDragOffset = value.translation.height * 0.65
            }
            .onEnded { value in
                let shouldDismiss = value.translation.height > 90 || value.predictedEndTranslation.height > 180
                if shouldDismiss {
                    dismiss()
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) {
                        dismissDragOffset = 0
                    }
                }
            }
    }

    // MARK: - Return Pill & Empty State

    private var returnToCurrentPill: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            follow = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(.system(size: 12, weight: .semibold))
                Text("К текущей строке")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        }
        .buttonStyle(LyricPressScaleStyle())
    }

    private var emptyState: some View {
        let hadNetworkError = results.values.contains {
            if case .failed = $0 { return true }
            return false
        }
        return VStack(spacing: 14) {
            Image(systemName: hadNetworkError ? "wifi.exclamationmark" : "quote.bubble")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.white.opacity(0.42))

            VStack(spacing: 5) {
                Text(hadNetworkError ? "Не удалось загрузить текст" : "Текст не найден")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                Text(hadNetworkError ? "Проверьте подключение и попробуйте ещё раз" : "Ни один из источников не вернул текст для этого трека")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.white.opacity(0.52))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }

            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    refreshTrackID = player.current?.id
                    refreshNonce += 1
                } label: {
                    Text("Повторить")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(LyricPressScaleStyle())

                Button {
                    choosingProvider = true
                } label: {
                    Text("Источники")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(LyricPressScaleStyle())
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 32)
    }

    // MARK: - Bottom Dock

    private func bottomDock(track: Track) -> some View {
        VStack(spacing: 10) {
            LyricsScrubber(
                player: player,
                trackID: track.id,
                sourceLabel: sourceCaption,
                onTapSource: { choosingProvider = true }
            )
            .id(track.id)

            HStack(spacing: 40) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.previous()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel("Предыдущий трек")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.toggle()
                } label: {
                    PlayPauseGlyph(playing: player.isPlaying)
                        .frame(width: 24, height: 24)
                        .frame(width: 54, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.next()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LyricPressScaleStyle())
                .accessibilityLabel("Следующий трек")
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, 26)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var sourceCaption: String {
        if let source = activeProvider {
            return source.rawValue
        }
        return isSearching ? "Поиск…" : "Источники"
    }

    // MARK: - Provider Picker Sheet

    private var providerPicker: some View {
        let foundProviders = LyricsProvider.allCases
            .filter { hasLyrics($0) }
            .sorted { qualityRank(of: $0) > qualityRank(of: $1) }
        let otherProviders = LyricsProvider.allCases.filter { !hasLyrics($0) }

        return NavigationView {
            List {
                if !foundProviders.isEmpty {
                    Section(header: Text("Доступно")) {
                        ForEach(foundProviders) { provider in
                            providerRow(provider)
                        }
                    }
                }
                if !otherProviders.isEmpty {
                    Section(header: Text(foundProviders.isEmpty ? "Источники" : "Остальные")) {
                        ForEach(otherProviders) { provider in
                            providerRow(provider)
                        }
                    }
                }
            }
            .screenCanvas()
            .navigationTitle("Источники текста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { choosingProvider = false }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Обновить") {
                        refreshTrackID = player.current?.id
                        refreshNonce += 1
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func providerRow(_ provider: LyricsProvider) -> some View {
        let available = hasLyrics(provider)
        let isActive = activeProvider == provider
        return Button {
            selected = provider
            follow = true
            persistCache()
            choosingProvider = false
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.rawValue)
                        .font(.system(size: 16, weight: isActive ? .semibold : .regular))
                        .foregroundColor(available ? .primary : .secondary)
                    Text(status(provider))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if results[provider] == nil && isLoading {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .disabled(!available)
    }

    // MARK: - Staged Loading & Persistent Cache

    private func loadLyrics(for track: Track, forceRefresh: Bool) async {
        let requestID = UUID()
        loadingID = requestID
        loadedTrackID = track.id
        isLoading = false
        follow = true
        let cached = LyricsSessionCache.shared.entry(for: track.id)
        if let cached, !forceRefresh {
            results = cached.results.filter { _, result in
                if case .failed = result { return false }
                return true
            }
            selected = cached.selected
            automaticProvider = cached.automatic
            automaticRank = cached.automaticRank
            searchedPrimary = cached.searchedPrimary && LyricsProvider.primary.allSatisfy { results[$0] != nil }
            searchedAll = cached.searchedAll && results.count == LyricsProvider.allCases.count
            if activeDocument != nil && !choosingProvider { return }
            if searchedAll { return }
        } else {
            results = [:]
            selected = nil
            automaticProvider = nil
            automaticRank = 0
            searchedPrimary = false
            searchedAll = false
        }

        isLoading = true
        defer { if loadingID == requestID { isLoading = false } }

        // Stage 1: Query only the top 3 fast/high-quality providers first.
        if !searchedPrimary {
            let tier1 = LyricsProvider.primary.filter { results[$0] == nil }
            await queryProviders(tier1, for: track)
            guard !Task.isCancelled, player.current?.id == track.id else { return }
            searchedPrimary = true
            persistCache()
        }

        // Stop early if Stage 1 already found synchronized lyrics (saves 9 HTTP requests),
        // unless the user explicitly opened the source picker to compare all sources.
        let hasSynced = activeDocument?.synchronized == true
        if hasSynced && !choosingProvider {
            return
        }

        // Stage 2: Fallback to the remaining providers if no synced lyrics were found yet.
        let remaining = LyricsProvider.allCases.filter { results[$0] == nil }
        if !remaining.isEmpty {
            await queryProviders(remaining, for: track)
            guard !Task.isCancelled, player.current?.id == track.id else { return }
        }
        // Preserve the last working offline text if refreshing found no replacement.
        if forceRefresh, activeDocument == nil, let cached,
           let source = cached.selected ?? cached.automatic, case .found = cached.results[source] {
            results[source] = cached.results[source]
            selected = source
            automaticProvider = source
            automaticRank = qualityRank(of: source)
        }
        searchedAll = true
        persistCache()
    }

    private func queryProviders(_ providers: [LyricsProvider], for track: Track) async {
        guard !providers.isEmpty else { return }
        await withTaskGroup(of: (LyricsProvider, LyricsResult).self) { group in
            for provider in providers {
                group.addTask {
                    do {
                        let document = try await LyricsLookup.fetch(provider, track: track)
                        return (provider, document.map(LyricsResult.found) ?? .missing)
                    } catch {
                        return (provider, .failed)
                    }
                }
            }
            for await (provider, result) in group {
                guard !Task.isCancelled, player.current?.id == track.id else { break }
                results[provider] = result
                if case .found(let document) = result {
                    let rank = document.qualityRank
                    if automaticProvider == nil || rank > automaticRank {
                        automaticProvider = provider
                        automaticRank = rank
                    }
                }
                persistCache()
            }
        }
    }

    private func persistCache() {
        guard let trackID = loadedTrackID, player.current?.id == trackID, activeDocument != nil else { return }
        LyricsSessionCache.shared.store(
            .init(
                results: results,
                selected: selected,
                automatic: automaticProvider,
                automaticRank: automaticRank,
                searchedPrimary: searchedPrimary,
                searchedAll: searchedAll
            ),
            for: trackID
        )
    }

    private func hasLyrics(_ provider: LyricsProvider) -> Bool {
        if case .found = results[provider] { return true }
        return false
    }

    private func qualityRank(of provider: LyricsProvider) -> Int {
        if case .found(let document) = results[provider] { return document.qualityRank }
        return 0
    }

    private func status(_ provider: LyricsProvider) -> String {
        switch results[provider] {
        case .found(let document):
            let kind: String
            if document.hasWordTimings {
                kind = "По словам"
            } else if document.synchronized {
                kind = "С таймкодами"
            } else {
                kind = "Обычный текст"
            }
            return activeProvider == provider ? "Выбран · \(kind)" : kind
        case .missing: return "Текст не найден"
        case .failed: return "Источник недоступен"
        case nil: return isLoading ? "Идёт поиск…" : "Не проверялся"
        }
    }
}

// MARK: - Ambient Artwork Backdrop

private struct LyricsBackdrop: View {
    let track: Track
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImage: UIImage?
    @State private var loadedTrackID: String?
    @State private var drift = false

    private var artworkImage: UIImage? {
        if loadedTrackID == track.id, let loadedImage { return loadedImage }
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        return ArtworkLoader.cachedImage(local: urls.local, remote: urls.remote, pixels: 192)
    }

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.09, blue: 0.12),
                        Color(red: 0.08, green: 0.08, blue: 0.13),
                        Color(white: 0.04)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if let image = artworkImage {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side * 1.35, height: side * 1.35)
                            .id(track.id)
                            .transition(.opacity)

                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: side * 1.15, height: side * 1.15)
                            .rotationEffect(.degrees(-150))
                            .opacity(0.45)
                            .blendMode(.plusLighter)
                            .id("layer2-\(track.id)")
                            .transition(.opacity)
                    }
                    .scaleEffect(drift ? 1.12 : 1.02)
                    .rotationEffect(.degrees(drift ? 9 : -5))
                    .offset(x: drift ? 22 : -18, y: drift ? -24 : 18)
                    .saturation(1.45)
                    .contrast(1.06)
                    .blur(radius: 66)
                    .drawingGroup(opaque: true)
                }

                // Scrim guarantees effortless legibility even on pure-white album artwork.
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.44), location: 0.0),
                        .init(color: Color.black.opacity(0.52), location: 0.45),
                        .init(color: Color.black.opacity(0.70), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.32)],
                    center: .center,
                    startRadius: side * 0.18,
                    endRadius: side * 0.78
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: track.id)
        .onAppear { updateDrift() }
        .onChange(of: isPlaying) { _ in updateDrift() }
        .task(id: track.id) {
            let urls = ArtworkLoader.urls(for: track, library: library, player: player)
            if let cached = ArtworkLoader.cachedImage(local: urls.local, remote: urls.remote, pixels: 192) {
                loadedImage = cached
                loadedTrackID = track.id
                return
            }
            if let image = await ArtworkLoader.image(local: urls.local, remote: urls.remote, pixels: 192),
               !Task.isCancelled {
                loadedImage = image
                loadedTrackID = track.id
            }
        }
    }

    private func updateDrift() {
        guard !reduceMotion else {
            drift = false
            return
        }
        if isPlaying {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) {
                drift = true
            }
        } else {
            withAnimation(.easeOut(duration: 1.2)) {
                drift = false
            }
        }
    }
}

// MARK: - Editorial Lyrics Stage

private struct LyricsStageView: View {
    let document: LyricsDocument
    let source: LyricsProvider
    @ObservedObject var player: PlayerStore
    @ObservedObject private var clock: PlaybackClock
    @Binding var follow: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(document: LyricsDocument, source: LyricsProvider, player: PlayerStore, follow: Binding<Bool>) {
        self.document = document
        self.source = source
        self.player = player
        self.clock = player.clock
        self._follow = follow
    }

    var body: some View {
        // Outer stage ticks at 10 Hz for line/interlude transitions; word-level illumination
        // runs inside ActiveWordTimedLine so inactive blurred rows never re-render at 20 Hz.
        let shouldTick = document.synchronized && player.isPlaying

        TimelineView(.periodic(from: .now, by: shouldTick ? 0.10 : 3600)) { _ in
            let position = player.displayPosition
            let active = document.activeIndex(at: position)
            let interlude = document.interlude(at: position)
            let isInMidInterlude = interlude != nil && interlude?.beforeIndex != document.lines.firstIndex(where: { $0.time != nil })
            let focusedIndex = isInMidInterlude ? nil : active
            let scrollTarget: String? = {
                if let interlude { return "interlude-\(interlude.beforeIndex)" }
                if let active { return "line-\(active)" }
                return nil
            }()

            GeometryReader { geo in
                let topInset = max(24, geo.size.height * 0.14)
                let bottomInset = max(140, geo.size.height * 0.48)
                let isRegularWidth = geo.size.width > 640

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: document.synchronized ? 20 : 14) {
                            ForEach(document.lines.indices, id: \.self) { index in
                                let line = document.lines[index]

                                if let interlude, interlude.beforeIndex == index {
                                    InterludeDotsView(progress: interlude.progress)
                                        .id("interlude-\(index)")
                                        .padding(.top, index == 0 ? 4 : 10)
                                        .padding(.bottom, 6)
                                        .transition(.opacity)
                                }

                                let row = LyricRowView(
                                    line: line,
                                    index: index,
                                    focusedIndex: focusedIndex,
                                    activeIndex: active,
                                    player: player,
                                    synchronized: document.synchronized,
                                    following: follow,
                                    isRegularWidth: isRegularWidth,
                                    reduceMotion: reduceMotion
                                )

                                Group {
                                    if let time = line.time {
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            follow = true
                                            player.seek(time)
                                            scrollTo("line-\(index)", with: proxy, animated: !reduceMotion)
                                        } label: {
                                            row
                                        }
                                        .buttonStyle(LyricLineTapStyle())
                                    } else {
                                        row
                                    }
                                }
                                .id("line-\(index)")
                                .padding(.top, line.startsStanza && index > 0 ? (document.synchronized ? 12 : 16) : 0)
                            }

                            Text("Источник: \(source.rawValue)")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.30))
                                .padding(.top, 28)
                        }
                        .frame(maxWidth: 640, alignment: .leading)
                        .padding(.horizontal, isRegularWidth ? 44 : 28)
                        .padding(.top, topInset)
                        .padding(.bottom, bottomInset)
                        .frame(maxWidth: .infinity)
                    }
                    .modifier(HideScrollIndicatorsModifier())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 10).onChanged { _ in
                            if document.synchronized && follow {
                                follow = false
                            }
                        }
                    )
                    .onAppear {
                        if follow, let target = scrollTarget {
                            scrollTo(target, with: proxy, animated: false)
                        }
                    }
                    .onChange(of: scrollTarget) { target in
                        guard follow, let target else { return }
                        scrollTo(target, with: proxy, animated: !reduceMotion)
                    }
                    .onChange(of: follow) { enabled in
                        guard enabled, let target = scrollTarget else { return }
                        scrollTo(target, with: proxy, animated: !reduceMotion)
                    }
                }
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .white, location: 0.07),
                            .init(color: .white, location: 0.87),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
    }

    private func scrollTo(_ id: String, with proxy: ScrollViewProxy, animated: Bool) {
        let anchor = UnitPoint(x: 0.5, y: 0.30)
        if animated {
            withAnimation(.spring(response: 0.56, dampingFraction: 0.88)) {
                proxy.scrollTo(id, anchor: anchor)
            }
        } else {
            proxy.scrollTo(id, anchor: anchor)
        }
    }
}

private struct LyricRowView: View {
    let line: LyricLine
    let index: Int
    let focusedIndex: Int?
    let activeIndex: Int?
    let player: PlayerStore
    let synchronized: Bool
    let following: Bool
    let isRegularWidth: Bool
    let reduceMotion: Bool

    private var isFocused: Bool {
        synchronized && focusedIndex == index
    }

    private var distanceFromReference: Int {
        guard let ref = focusedIndex ?? activeIndex else { return index }
        return index - ref
    }

    private var textOpacity: Double {
        if !synchronized { return 0.90 }
        if isFocused { return 1.0 }
        if !following { return 0.78 }
        let dist = distanceFromReference
        if dist < 0 {
            return dist == -1 ? 0.30 : 0.24
        }
        switch dist {
        case 1: return 0.44
        case 2: return 0.34
        default: return 0.26
        }
    }

    private var textScale: CGFloat {
        guard synchronized else { return 1.0 }
        if isFocused { return 1.0 }
        return following ? 0.945 : 0.97
    }

    private var blurRadius: CGFloat {
        guard synchronized, following, !reduceMotion, !isFocused else { return 0 }
        let dist = abs(distanceFromReference)
        switch dist {
        case 0: return 0
        case 1: return distanceFromReference > 0 ? 0.45 : 1.0
        case 2: return 1.35
        default: return 1.9
        }
    }

    var body: some View {
        Group {
            if line.isSectionHeader {
                Text(line.text.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.35)
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.top, 4)
                    .padding(.bottom, -4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isFocused, !line.words.isEmpty {
                ActiveWordTimedLine(words: line.words, player: player, fontSize: isRegularWidth ? 32 : 26)
                    .shadow(color: .white.opacity(0.22), radius: 10, y: 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(line.text)
                    .font(.system(
                        size: synchronized ? (isRegularWidth ? 32 : 26) : (isRegularWidth ? 24 : 21),
                        weight: synchronized ? .bold : .semibold
                    ))
                    .tracking(synchronized ? -0.35 : -0.15)
                    .lineSpacing(synchronized ? 4 : 5)
                    .foregroundColor(.white.opacity(textOpacity))
                    .shadow(color: isFocused ? .white.opacity(0.24) : .clear, radius: 12, y: 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scaleEffect(textScale, anchor: .leading)
        .blur(radius: blurRadius)
        .animation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86), value: isFocused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: following)
        .contentShape(Rectangle())
    }
}

private struct ActiveWordTimedLine: View {
    let words: [LyricWord]
    @ObservedObject var player: PlayerStore
    let fontSize: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.04, paused: !player.isPlaying)) { _ in
            let now = player.displayPosition + 0.08
            words.enumerated().reduce(Text("")) { partial, pair in
                let (idx, word) = pair
                let nextStart = idx + 1 < words.count ? words[idx + 1].start : nil
                let end = word.end ?? nextStart ?? (word.start + 0.35)
                let span = max(0.12, end - word.start)
                let progress = min(1, max(0, (now - word.start) / span))
                let opacity = 0.40 + 0.60 * progress
                return partial + Text(word.text).tracking(-0.35).foregroundColor(.white.opacity(opacity))
            }
            .font(.system(size: fontSize, weight: .bold))
            .lineSpacing(4)
        }
    }
}

// MARK: - Instrumental Interlude Indicator

private struct InterludeDotsView: View {
    let progress: Double

    var body: some View {
        HStack(spacing: 9) {
            ForEach(0..<3, id: \.self) { index in
                let sliceStart = Double(index) / 3.0
                let local = min(1, max(0, (progress - sliceStart) * 3.0))
                let activeOpacity = 0.24 + 0.72 * local
                let scale = 0.84 + 0.24 * sin(local * .pi * 0.5)
                Circle()
                    .fill(Color.white.opacity(activeOpacity))
                    .frame(width: 9, height: 9)
                    .scaleEffect(scale)
                    .shadow(color: .white.opacity(0.28 * local), radius: 6)
            }
        }
        .padding(.vertical, 6)
        .accessibilityLabel("Инструментальный проигрыш")
    }
}

// MARK: - Loading Skeleton

private struct LyricsLoadingSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private let widths: [CGFloat] = [0.76, 0.52, 0.86, 0.64, 0.78, 0.44]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(widths.indices, id: \.self) { index in
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(pulse ? 0.17 : 0.08))
                        .frame(width: geo.size.width * widths[index], height: 22)
                }
                .frame(height: 22)
            }

            Text("Ищем текст песни…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 8)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

// MARK: - Slim Interactive Scrubber

private struct LyricsScrubber: View {
    @ObservedObject var player: PlayerStore
    @ObservedObject private var clock: PlaybackClock
    let trackID: String
    let sourceLabel: String
    let onTapSource: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragProgress: Double? = nil
    private var dragging: Bool { dragProgress != nil }

    init(player: PlayerStore, trackID: String, sourceLabel: String, onTapSource: @escaping () -> Void) {
        self.player = player
        self.clock = player.clock
        self.trackID = trackID
        self.sourceLabel = sourceLabel
        self.onTapSource = onTapSource
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: dragging ? nil : 0.10, paused: !player.isPlaying && !dragging)) { _ in
            let duration = player.duration.isFinite ? max(0, player.duration) : 0
            let rawPosition = duration > 0
                ? min(duration, max(0, dragProgress.map { $0 * duration } ?? player.displayPosition))
                : 0
            let fraction = duration > 0 ? min(1, max(0, rawPosition / duration)) : 0

            VStack(spacing: 6) {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let barHeight: CGFloat = dragging ? 8 : 4.5
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.22))
                            .frame(height: barHeight)
                        Capsule()
                            .fill(Color.white.opacity(dragging ? 0.98 : 0.86))
                            .frame(width: max(barHeight, width * CGFloat(fraction)), height: barHeight)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($dragProgress) { value, progress, _ in
                                guard duration > 0, player.current?.id == trackID else { return }
                                if progress == nil { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                                progress = min(1, max(0, Double(value.location.x / width)))
                            }
                            .onEnded { value in
                                guard duration > 0, player.current?.id == trackID else { return }
                                let finalFraction = min(1, max(0, Double(value.location.x / width)))
                                player.seek(finalFraction * duration)
                            }
                    )
                    .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.82), value: dragging)
                }
                .frame(height: 24)
                .accessibilityElement()
                .accessibilityLabel("Позиция воспроизведения")
                .accessibilityValue("\(timeString(rawPosition)) из \(timeString(duration))")
                .accessibilityAdjustableAction { direction in
                    guard duration > 0, player.current?.id == trackID else { return }
                    let step = max(5, duration * 0.05)
                    switch direction {
                    case .increment: player.seek(min(duration, rawPosition + step))
                    case .decrement: player.seek(max(0, rawPosition - step))
                    @unknown default: break
                    }
                }

                HStack {
                    Text(timeString(rawPosition))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.54))

                    Spacer(minLength: 8)

                    Button(action: onTapSource) {
                        HStack(spacing: 4) {
                            Text(sourceLabel)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.56))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(LyricPressScaleStyle())
                    .accessibilityLabel("Источник текста: \(sourceLabel)")

                    Spacer(minLength: 8)

                    Text("−" + timeString(max(0, duration - rawPosition)))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
        }
    }
}

// MARK: - Helpers & Button Styles

private struct HideScrollIndicatorsModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.scrollIndicators(.hidden)
        } else {
            content
        }
    }
}

private struct LyricLineTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

private struct LyricPressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// A single filled silhouette that splits along the center as play becomes pause.
struct PlayPauseGlyph: View {
    var playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PlayPauseShape(phase: playing ? 1 : 0)
            .fill(Color.primary)
            .animation(reduceMotion ? nil : .timingCurve(0.32, 0.02, 0.20, 1, duration: 0.28), value: playing)
            .accessibilityHidden(true)
    }
}

private struct PlayPauseShape: Shape {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let phase = min(1, max(0, phase))
        // Uniform circular-arc rounded play triangle (exact G1 tangents) morphing into
        // two rounded pause bars. At rest (phase == 0) emit a single closed contour so
        // anti-aliasing can never reveal an internal seam.
        func point(_ x: CGFloat, _ y: CGFloat, _ px: CGFloat, _ py: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x + (px - x) * phase) * rect.width,
                    y: rect.minY + (y + (py - y) * phase) * rect.height)
        }
        var path = Path()
        if phase <= 0.001 {
            path.move(to: point(0.160, 0.160, 0.15, 0.16))
            path.addCurve(to: point(0.280, 0.0905, 0.22, 0.09),
                          control1: point(0.160, 0.0986, 0.15, 0.121),
                          control2: point(0.2264, 0.0601, 0.181, 0.09))
            path.addLine(to: point(0.8745, 0.4305, 0.78, 0.09))
            path.addCurve(to: point(0.9148, 0.500, 0.85, 0.16),
                          control1: point(0.8994, 0.4448, 0.819, 0.09),
                          control2: point(0.9148, 0.4713, 0.85, 0.121))
            path.addCurve(to: point(0.8745, 0.5695, 0.78, 0.91),
                          control1: point(0.9148, 0.5287, 0.85, 0.879),
                          control2: point(0.8994, 0.5552, 0.819, 0.91))
            path.addLine(to: point(0.280, 0.9095, 0.22, 0.91))
            path.addCurve(to: point(0.160, 0.840, 0.15, 0.84),
                          control1: point(0.2264, 0.9399, 0.181, 0.91),
                          control2: point(0.160, 0.9014, 0.15, 0.879))
            path.closeSubpath()
            return path
        }

        path.move(to: point(0.160, 0.160, 0.15, 0.16))
        path.addCurve(to: point(0.280, 0.0905, 0.22, 0.09),
                      control1: point(0.160, 0.0986, 0.15, 0.121),
                      control2: point(0.2264, 0.0601, 0.181, 0.09))
        path.addLine(to: point(0.47, 0.1993, 0.35, 0.09))
        path.addQuadCurve(to: point(0.47, 0.1993, 0.42, 0.16), control: point(0.47, 0.1993, 0.42, 0.09))
        path.addLine(to: point(0.47, 0.8007, 0.42, 0.84))
        path.addQuadCurve(to: point(0.47, 0.8007, 0.35, 0.91), control: point(0.47, 0.8007, 0.42, 0.91))
        path.addLine(to: point(0.280, 0.9095, 0.22, 0.91))
        path.addCurve(to: point(0.160, 0.840, 0.15, 0.84),
                      control1: point(0.2264, 0.9399, 0.181, 0.91),
                      control2: point(0.160, 0.9014, 0.15, 0.879))
        path.closeSubpath()

        path.move(to: point(0.47, 0.1993, 0.58, 0.16))
        path.addQuadCurve(to: point(0.47, 0.1993, 0.65, 0.09), control: point(0.47, 0.1993, 0.58, 0.09))
        path.addLine(to: point(0.8745, 0.4305, 0.78, 0.09))
        path.addCurve(to: point(0.9148, 0.500, 0.85, 0.16),
                      control1: point(0.8994, 0.4448, 0.819, 0.09),
                      control2: point(0.9148, 0.4713, 0.85, 0.121))
        path.addLine(to: point(0.9148, 0.500, 0.85, 0.84))
        path.addCurve(to: point(0.8745, 0.5695, 0.78, 0.91),
                      control1: point(0.9148, 0.5287, 0.85, 0.879),
                      control2: point(0.8994, 0.5552, 0.819, 0.91))
        path.addLine(to: point(0.47, 0.8007, 0.65, 0.91))
        path.addQuadCurve(to: point(0.47, 0.8007, 0.58, 0.84), control: point(0.47, 0.8007, 0.58, 0.91))
        path.closeSubpath()
        return path
    }
}
