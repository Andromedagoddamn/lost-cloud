import Foundation

enum LyricsProvider: String, CaseIterable, Identifiable, Sendable {
    case bini = "BiniLyrics", better = "BetterLyrics", portato = "BetterLyrics Portato"
    case plus = "LyricsPlus", simp = "SimpMusic", unison = "Unison"
    case captions = "YouTube captions", youtube = "YouTube Music"
    case mega = "Megalobiz", kugou = "KuGou", lrc = "LRCLIB", genius = "Genius"
    var id: String { rawValue }

    /// Fast, high-quality providers queried first before falling back to the full catalog.
    static let primary: [LyricsProvider] = [.lrc, .better, .plus]
}

enum LyricsLookup {
    enum Failure: Error { case unavailable }
    typealias Object = [String: Any]

    static func fetchBest(for track: Track) async -> CachedTrackLyrics? {
        await LyricsBestSelection.fetchBest(
            primary: LyricsProvider.primary,
            all: LyricsProvider.allCases,
            providerID: \.rawValue
        ) { provider in
            try await LyricsLookup.fetch(provider, track: track)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    private static let userAgent: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.20"
        return "LostCloud/\(version) (iOS)"
    }()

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
            return LyricsDocument.normalized(lines: lines)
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
            let blocks = extractGeniusContainers(from: html).map {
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
        let normTitle = normalized(title)
        let normArtist = normalized(artist)
        let normSinger = normalized(singer)
        return normalized(candidate) == normTitle &&
            (normSinger == normArtist || normSinger.hasPrefix(normArtist + " "))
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
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let post {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: post)
        }
        let (data, response) = try await session.data(for: request)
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
        let normTrack = normalized(track)
        let normArtist = normalized(artist)
        guard let video = rows.compactMap({ row -> String? in
            let names = descendants(row["flexColumns"], named: "text").compactMap { $0 as? String }
            guard names.first.map({ normalized($0) == normTrack }) == true,
                  names.dropFirst().contains(where: { normalized($0) == normArtist }) else { return nil }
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
            return LyricsDocument.normalized(lines: lines)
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

    /// Extracts `<div data-lyrics-container="true">...</div>` blocks safely even when nested `<div>` elements exist.
    private static func extractGeniusContainers(from html: String) -> [String] {
        guard let openRegex = try? NSRegularExpression(pattern: #"(?i)<div\b[^>]*data-lyrics-container="true"[^>]*>"#),
              let divTagRegex = try? NSRegularExpression(pattern: #"(?i)<(/?)div\b[^>]*>"#) else {
            return []
        }
        let fullRange = NSRange(html.startIndex..., in: html)
        let opens = openRegex.matches(in: html, range: fullRange)
        var blocks: [String] = []
        blocks.reserveCapacity(opens.count)

        for openMatch in opens {
            let contentStartOffset = openMatch.range.location + openMatch.range.length
            guard contentStartOffset < fullRange.length else { continue }
            let searchRange = NSRange(location: contentStartOffset, length: fullRange.length - contentStartOffset)
            var depth = 1
            var contentEndOffset: Int?
            divTagRegex.enumerateMatches(in: html, range: searchRange) { tagMatch, _, stop in
                guard let tagMatch else { return }
                let slashRange = tagMatch.range(at: 1)
                if slashRange.length > 0 {
                    depth -= 1
                    if depth == 0 {
                        contentEndOffset = tagMatch.range.location
                        stop.pointee = true
                    }
                } else {
                    depth += 1
                }
            }
            if let endOffset = contentEndOffset,
               let range = Range(NSRange(location: contentStartOffset, length: endOffset - contentStartOffset), in: html) {
                blocks.append(String(html[range]))
            }
        }
        return blocks
    }

    private static func decodeEntities(_ input: String) -> String {
        var result = input
        // Decode numeric character references (decimal `&#8217;` and hex `&#x2019;`).
        if let numericRegex = try? NSRegularExpression(pattern: #"&#(?:x([0-9A-Fa-f]+)|([0-9]+));"#) {
            let matches = numericRegex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: result) else { continue }
                let codePoint: UInt32?
                if match.range(at: 1).location != NSNotFound, let hexRange = Range(match.range(at: 1), in: result) {
                    codePoint = UInt32(result[hexRange], radix: 16)
                } else if match.range(at: 2).location != NSNotFound, let decRange = Range(match.range(at: 2), in: result) {
                    codePoint = UInt32(result[decRange], radix: 10)
                } else {
                    codePoint = nil
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    result.replaceSubrange(fullRange, with: String(scalar))
                }
            }
        }
        let named: [(String, String)] = [
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&nbsp;", " "),
            ("&mdash;", "—"),
            ("&ndash;", "–"),
            ("&hellip;", "…"),
            ("&lsquo;", "‘"),
            ("&rsquo;", "’"),
            ("&ldquo;", "“"),
            ("&rdquo;", "”"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&"),
        ]
        for (escaped, text) in named {
            result = result.replacingOccurrences(of: escaped, with: text)
        }
        return result
    }
}
