import SwiftUI

enum LyricsProvider: String, CaseIterable, Identifiable {
    case bini = "BiniLyrics", better = "BetterLyrics", portato = "BetterLyrics Portato"
    case plus = "LyricsPlus", simp = "SimpMusic", unison = "Unison"
    case captions = "YouTube captions", youtube = "YouTube Music"
    case mega = "Megalobiz", kugou = "KuGou", lrc = "LRCLIB", genius = "Genius"
    var id: String { rawValue }
}

struct LyricLine {
    var time: Double?
    var text: String
}

struct LyricsDocument {
    var lines: [LyricLine]
    var synchronized: Bool { lines.contains { $0.time != nil } }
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
            let lines = (row?["lyrics"] as? [Object] ?? []).compactMap { row -> LyricLine? in
                guard let text = row["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return LyricLine(time: (row["time"] as? Double).map { $0 / 1000 }, text: text)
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
            return document(decodeEntities(blocks.joined(separator: "\n")))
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
        request.setValue("LostCloud/1.5 (iOS)", forHTTPHeaderField: "User-Agent")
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
                return text.isEmpty ? nil : LyricLine(time: ms / 1000, text: text)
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
        if value.hasSuffix("ms") { return Double(value.dropLast(2)).map { $0 / 1000 } }
        if value.hasSuffix("s") { return Double(value.dropLast()) }
        let parts = value.split(separator: ":")
        guard (2...3).contains(parts.count), parts.allSatisfy({ Double($0)?.isFinite == true && Double($0)! >= 0 }) else { return nil }
        return parts.reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    static func document(_ raw: String?, fallback: String? = nil) -> LyricsDocument? {
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if raw.contains("<tt") {
                let reader = TimedLyricsXML()
                let parser = XMLParser(data: Data(raw.utf8))
                parser.delegate = reader
                if parser.parse(), !reader.lines.isEmpty {
                    return LyricsDocument(lines: reader.lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) })
                }
                return document(fallback)
            }
            let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}:\d{2}(?:\.\d+)?)\]"#)
            let offset = captures(#"(?i)\[offset:([+-]?\d+)\]"#, raw).first.flatMap(Double.init).map { $0 / 1000 } ?? 0
            let timed = raw.components(separatedBy: .newlines).flatMap { row -> [LyricLine] in
                let range = NSRange(row.startIndex..., in: row)
                let text = stamp.stringByReplacingMatches(in: row, range: range, withTemplate: "")
                    .replacingOccurrences(of: #"<\d+:\d+(?:\.\d+)?>"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { return [] }
                return stamp.matches(in: row, range: range).compactMap { match in
                    guard let range = Range(match.range(at: 1), in: row), let time = clock(String(row[range])) else { return nil }
                    return LyricLine(time: max(0, time - offset), text: text)
                }
            }.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
            if !timed.isEmpty { return LyricsDocument(lines: timed) }
            let plain = (fallback ?? raw).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0.range(of: #"^\[[a-zA-Z]+:"#, options: .regularExpression) == nil }
            return plain.isEmpty ? nil : LyricsDocument(lines: plain.map { LyricLine(time: nil, text: $0) })
        }
        return fallback.flatMap { document($0) }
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

private final class TimedLyricsXML: NSObject, XMLParserDelegate {
    var lines: [LyricLine] = []
    private var current: LyricLine?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "p" { current = LyricLine(time: attributes["begin"].flatMap(LyricsLookup.clock), text: "") }
        if name == "br" { current?.text += "\n" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { current?.text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "p", var line = current else { return }
        line.text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.text.isEmpty { lines.append(line) }
        current = nil
    }
}

private enum LyricsResult {
    case found(LyricsDocument), missing, failed
}

struct LyricsScreen: View {
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var choosingProvider: Bool
    @State private var results: [LyricsProvider: LyricsResult] = [:]
    @State private var selected: LyricsProvider?
    @State private var follow = true
    @State private var retry = 0

    @State private var automaticProvider: LyricsProvider?
    @State private var automaticIsSynchronized = false

    private var activeProvider: LyricsProvider? { selected ?? automaticProvider }

    var body: some View {
        Group {
            if choosingProvider {
                providerPicker
            } else {
                reader
            }
        }
        .preferredColorScheme(.dark)
        .task(id: "\(player.current?.id ?? "")-\(retry)") { await loadLyrics() }
    }

    private var reader: some View {
        VStack(spacing: 0) {
            if let track = player.current {
                header(track)
                if let source = activeProvider, case .found(let document) = results[source] {
                    lyricBody(document)
                        .id("\(track.id)-\(source.id)")
                    footer(source, synced: document.synchronized)
                } else {
                    Spacer()
                    if results.count < LyricsProvider.allCases.count {
                        ProgressView("Ищем текст песни…").tint(.white)
                    } else {
                        Label(results.values.contains(where: {
                            if case .failed = $0 { return true }; return false
                        }) ? "Текст недоступен" : "Текст не найден", systemImage: "text.magnifyingglass")
                        Button("Повторить поиск") { retry += 1 }.padding(.top, 14)
                    }
                    Spacer()
                }
            }
        }
        .foregroundStyle(.white)
        .tint(Color(red: 1, green: 0.60, blue: 0.39))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [Color(red: 0.24, green: 0.11, blue: 0.10), Color(red: 0.10, green: 0.09, blue: 0.16), Color(white: 0.045)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
    }

    private func loadLyrics() async {
        results = [:]
        selected = nil
        automaticProvider = nil
        automaticIsSynchronized = false
        follow = true
        guard let track = player.current else { return }
        await withTaskGroup(of: (LyricsProvider, LyricsResult).self) { group in
            for provider in LyricsProvider.allCases {
                group.addTask {
                    do {
                        let document = try await LyricsLookup.fetch(provider, track: track)
                        return (provider, document.map(LyricsResult.found) ?? .missing)
                    } catch { return (provider, .failed) }
                }
            }
            for await (provider, result) in group {
                guard !Task.isCancelled, player.current?.id == track.id else { break }
                results[provider] = result
                if case .found(let document) = result,
                   automaticProvider == nil || (!automaticIsSynchronized && document.synchronized) {
                    automaticProvider = provider
                    automaticIsSynchronized = document.synchronized
                }
            }
        }
    }

    private func header(_ track: Track) -> some View {
        HStack(spacing: 12) {
            TrackArtwork(track: track, library: library, player: player, size: 52, corner: 10)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(.headline).lineLimit(1)
                Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { player.toggle() } label: {
                PlayPauseGlyph(playing: player.isPlaying).frame(width: 20, height: 20)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
                    .background(.white.opacity(0.10), in: Circle())
            }
            .accessibilityLabel("Закрыть текст")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private func lyricBody(_ document: LyricsDocument) -> some View {
        TimelineView(.periodic(from: .now, by: 0.20)) { _ in
            let position = player.displayPosition
            let active = document.synchronized ? document.lines.lastIndex { ($0.time ?? .infinity) <= position } : nil
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(document.lines.indices, id: \.self) { index in
                            let line = document.lines[index]
                            if let time = line.time {
                                Button {
                                    follow = true
                                    player.seek(time)
                                    proxy.scrollTo(index, anchor: .center)
                                } label: {
                                    lyricText(line.text, active: index == active, dimmed: active != nil && index != active)
                                }
                                .buttonStyle(.plain)
                            } else {
                                lyricText(line.text, active: false, dimmed: false)
                            }
                        }
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 30)
                    .frame(maxWidth: .infinity)
                }
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in
                    if document.synchronized { follow = false }
                })
                .onAppear { if follow, let active { proxy.scrollTo(active, anchor: .center) } }
                .onChange(of: active) { index in
                    guard follow, let index else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32)) { proxy.scrollTo(index, anchor: .center) }
                }
                .onChange(of: follow) { enabled in
                    if enabled, let active { proxy.scrollTo(active, anchor: .center) }
                }
            }
        }
    }

    private func lyricText(_ text: String, active: Bool, dimmed: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(active ? Color.orange : .clear)
                .frame(width: 3, height: 26)
                .padding(.top, 6)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(.white.opacity(dimmed ? 0.52 : 1))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private func footer(_ source: LyricsProvider, synced: Bool) -> some View {
        HStack {
            Button { choosingProvider = true } label: {
                Label(source.rawValue, systemImage: "text.bubble")
            }
            Spacer()
            if synced && !follow {
                Button("К текущей строке") { follow = true }
            } else {
                Text(synced ? "С таймкодами" : "Без таймкодов").foregroundStyle(.secondary)
            }
        }
        .font(.footnote.weight(.medium))
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var providerPicker: some View {
        NavigationView {
            List {
                ForEach(LyricsProvider.allCases) { provider in
                    Button {
                        selected = provider
                        follow = true
                        choosingProvider = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(provider.rawValue).foregroundStyle(.primary)
                                Text(status(provider)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if results[provider] == nil { ProgressView() }
                            else if activeProvider == provider { Image(systemName: "checkmark") }
                        }
                    }
                    .disabled(!hasLyrics(provider))
                }
            }
            .navigationTitle("Источники текста")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Готово") { choosingProvider = false } }
                ToolbarItem(placement: .primaryAction) { Button("Обновить") { retry += 1 } }
            }
        }.navigationViewStyle(.stack)
    }

    private func hasLyrics(_ provider: LyricsProvider) -> Bool {
        if case .found = results[provider] { return true }
        return false
    }

    private func status(_ provider: LyricsProvider) -> String {
        switch results[provider] {
        case .found(let result):
            return (activeProvider == provider ? "Выбран · " : "") + (result.synchronized ? "С таймкодами" : "Без таймкодов")
        case .missing: return "Текст не найден"
        case .failed: return "Источник недоступен"
        case nil: return "Идёт поиск"
        }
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
        // Two halves share their inner edge at rest, forming a single triangle.
        let play: [[CGPoint]] = [
            [CGPoint(x: 0.16, y: 0.08), CGPoint(x: 0.47, y: 0.26), CGPoint(x: 0.47, y: 0.74), CGPoint(x: 0.16, y: 0.92)],
            [CGPoint(x: 0.47, y: 0.26), CGPoint(x: 0.90, y: 0.50), CGPoint(x: 0.90, y: 0.50), CGPoint(x: 0.47, y: 0.74)]
        ]
        let pause: [[CGPoint]] = [
            [CGPoint(x: 0.15, y: 0.09), CGPoint(x: 0.42, y: 0.09), CGPoint(x: 0.42, y: 0.91), CGPoint(x: 0.15, y: 0.91)],
            [CGPoint(x: 0.58, y: 0.09), CGPoint(x: 0.85, y: 0.09), CGPoint(x: 0.85, y: 0.91), CGPoint(x: 0.58, y: 0.91)]
        ]
        var path = Path()
        for side in 0..<2 {
            let points = zip(play[side], pause[side]).map { a, b in
                CGPoint(x: rect.minX + (a.x + (b.x - a.x) * phase) * rect.width,
                        y: rect.minY + (a.y + (b.y - a.y) * phase) * rect.height)
            }
            for index in points.indices {
                let corner = points[index]
                let previous = points[(index + 3) % 4]
                let next = points[(index + 1) % 4]
                let inner = side == 0 ? (1...2).contains(index) : index == 0 || index == 3
                let rounding: CGFloat = inner ? 0.14 * phase : 0.14
                let start = CGPoint(x: corner.x + (previous.x - corner.x) * rounding, y: corner.y + (previous.y - corner.y) * rounding)
                let end = CGPoint(x: corner.x + (next.x - corner.x) * rounding, y: corner.y + (next.y - corner.y) * rounding)
                if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
                path.addQuadCurve(to: end, control: corner)
            }
            path.closeSubpath()
        }
        return path
    }
}
