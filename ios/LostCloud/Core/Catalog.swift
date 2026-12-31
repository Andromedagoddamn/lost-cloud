import Foundation

/// A library, search, or artist-page track. Durations are in seconds.
struct Track: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var duration: Double?
    var downloaded: Bool
    /// Either an absolute URL or a path relative to the selected server.
    var artworkURL: String?
    var permalinkURL: String?
    var availability: String?
    var addedAt: String?
    var downloadedAt: String?
    var likedAt: String?
    /// Unix timestamp in seconds, when supplied by the server.
    var releasedAt: Int?
    var likesPosition: Int?
    var localOnly: Bool?
    var liked: Bool?
    var inLibrary: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, duration, downloaded, availability, liked
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
        case addedAt = "added_at"
        case downloadedAt = "downloaded_at"
        case likedAt = "liked_at"
        case releasedAt = "released_at"
        case likesPosition = "likes_position"
        case localOnly = "local_only"
        case inLibrary = "in_library"
    }

    init(
        id: String, title: String, artist: String, duration: Double? = nil,
        downloaded: Bool = false, artworkURL: String? = nil, permalinkURL: String? = nil,
        availability: String? = nil, addedAt: String? = nil, downloadedAt: String? = nil,
        likedAt: String? = nil, releasedAt: Int? = nil, likesPosition: Int? = nil,
        localOnly: Bool? = nil, liked: Bool? = nil, inLibrary: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.duration = duration
        self.downloaded = downloaded
        self.artworkURL = artworkURL
        self.permalinkURL = permalinkURL
        self.availability = availability
        self.addedAt = addedAt
        self.downloadedAt = downloadedAt
        self.likedAt = likedAt
        self.releasedAt = releasedAt
        self.likesPosition = likesPosition
        self.localOnly = localOnly
        self.liked = liked
        self.inLibrary = inLibrary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let stringID = try? container.decode(String.self, forKey: .id) {
            id = stringID
        } else if let integerID = try? container.decode(Int64.self, forKey: .id) {
            id = String(integerID)
        } else {
            id = String(try container.decode(UInt64.self, forKey: .id))
        }
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decode(String.self, forKey: .artist)
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        downloaded = try container.decodeIfPresent(Bool.self, forKey: .downloaded) ?? false
        artworkURL = try container.decodeIfPresent(String.self, forKey: .artworkURL)
        permalinkURL = try container.decodeIfPresent(String.self, forKey: .permalinkURL)
        availability = try container.decodeIfPresent(String.self, forKey: .availability)
        addedAt = try container.decodeIfPresent(String.self, forKey: .addedAt)
        downloadedAt = try container.decodeIfPresent(String.self, forKey: .downloadedAt)
        likedAt = try container.decodeIfPresent(String.self, forKey: .likedAt)
        releasedAt = try container.decodeIfPresent(Int.self, forKey: .releasedAt)
        likesPosition = try container.decodeIfPresent(Int.self, forKey: .likesPosition)
        liked = try container.decodeIfPresent(Bool.self, forKey: .liked)
        inLibrary = try container.decodeIfPresent(Bool.self, forKey: .inLibrary)

        // SQLite emits this column as 0/1; other clients may encode it as a Boolean.
        do {
            localOnly = try container.decodeIfPresent(Int.self, forKey: .localOnly).map { $0 != 0 }
        } catch DecodingError.typeMismatch {
            localOnly = try container.decode(Bool.self, forKey: .localOnly)
        }
    }
}

extension Track {
    func shareLink(stored: Track?) -> URL? {
        for raw in [stored?.permalinkURL, permalinkURL].compactMap({ $0 }) {
            guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.user == nil, url.password == nil,
                  let host = url.host?.lowercased(),
                  host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") else { continue }
            return url
        }
        return nil
    }

    static func mixCoverTracks(_ tracks: [Track]) -> [Track] {
        var seen = Set<String>()
        var covers: [Track] = []
        for track in tracks {
            guard let url = track.artworkURL, !url.isEmpty, seen.insert(url).inserted else { continue }
            covers.append(track)
            if covers.count == 4 { break }
        }
        return covers
    }
}

enum TrackSort: String, CaseIterable, Identifiable, Sendable {
    case likes = "Недавно в Likes"
    case downloaded = "Недавно скачанные"
    case released = "По дате выхода"
    case recent = "Недавно добавленные"
    case oldest = "Сначала старые"
    case title = "Название"
    case artist = "Исполнитель"
    case short = "Короче"
    case long = "Длиннее"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .likes: return "heart"
        case .downloaded: return "arrow.down.circle"
        case .recent, .oldest, .released: return "calendar"
        case .title, .artist: return "textformat.abc"
        case .short, .long: return "clock"
        }
    }
}

/// Compact versioned binary format (`LCB2`) for near-instant cold-launch catalog loading.
/// Interns `"available"` and `"/api/artwork/<id>"` via flag bits and verifies integrity with FNV-1a 64.
enum BinaryCatalog {
    private static let magic: UInt32 = 0x3242434C // "LCB2"
    private static let availAvailable = "available"
    private static let artworkPrefix = "/api/artwork/"

    @inline(__always)
    private static func fnv1a64(_ ptr: UnsafePointer<UInt8>, count: Int) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        var i = 0
        while i < count {
            h ^= UInt64(ptr[i])
            h &*= 1099511628211
            i &+= 1
        }
        return h
    }

    static func encode(server: String, etag: String?, tracks: [Track]) -> Data {
        var out = Data()
        out.reserveCapacity(tracks.count * 320 + 64)

        @inline(__always) func putU32(_ v: UInt32) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putU64(_ v: UInt64) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putI64(_ v: Int64) {
            var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        @inline(__always) func putStr(_ s: String) {
            var copy = s
            copy.withUTF8 { buf in
                var len = UInt32(buf.count)
                while len >= 0x80 { out.append(UInt8((len & 0x7F) | 0x80)); len >>= 7 }
                out.append(UInt8(len))
                if let p = buf.baseAddress, buf.count > 0 { out.append(p, count: buf.count) }
            }
        }

        putU32(magic)
        putStr(server)
        putStr(etag ?? "")
        putU32(UInt32(tracks.count))
        for t in tracks {
            var flags: UInt32 = 0
            if t.downloaded { flags |= 1 << 0 }
            let finiteDuration = t.duration.flatMap { $0.isFinite ? $0 : nil }
            if finiteDuration != nil { flags |= 1 << 1 }
            let isLocalArtwork = t.artworkURL == (artworkPrefix + t.id)
            if isLocalArtwork {
                flags |= 1 << 16
            } else if t.artworkURL != nil {
                flags |= 1 << 2
            }
            if t.permalinkURL != nil { flags |= 1 << 3 }
            let isAvail = t.availability == availAvailable
            if isAvail {
                flags |= 1 << 17
            } else if t.availability != nil {
                flags |= 1 << 4
            }
            if t.addedAt != nil { flags |= 1 << 5 }
            if t.downloadedAt != nil { flags |= 1 << 6 }
            if t.likedAt != nil { flags |= 1 << 7 }
            if t.releasedAt != nil { flags |= 1 << 8 }
            if t.likesPosition != nil { flags |= 1 << 9 }
            if let lo = t.localOnly { flags |= 1 << 10; if lo { flags |= 1 << 11 } }
            if let lk = t.liked { flags |= 1 << 12; if lk { flags |= 1 << 13 } }
            if let il = t.inLibrary { flags |= 1 << 14; if il { flags |= 1 << 15 } }
            putU32(flags)
            putStr(t.id)
            putStr(t.title)
            putStr(t.artist)
            if let v = finiteDuration { putI64(Int64(bitPattern: v.bitPattern)) }
            if !isLocalArtwork, let v = t.artworkURL { putStr(v) }
            if let v = t.permalinkURL { putStr(v) }
            if !isAvail, let v = t.availability { putStr(v) }
            if let v = t.addedAt { putStr(v) }
            if let v = t.downloadedAt { putStr(v) }
            if let v = t.likedAt { putStr(v) }
            if let v = t.releasedAt { putI64(Int64(v)) }
            if let v = t.likesPosition { putI64(Int64(v)) }
        }
        let checksum = out.withUnsafeBytes { raw -> UInt64 in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return fnv1a64(base, count: raw.count)
        }
        putU64(checksum)
        return out
    }

    static func decode(_ data: Data) -> (server: String, etag: String?, tracks: [Track])? {
        data.withUnsafeBytes { raw in
            guard raw.count >= 16, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let payloadCount = raw.count - 8
            var expectedChecksum: UInt64 = 0
            memcpy(&expectedChecksum, base.advanced(by: payloadCount), 8)
            guard UInt64(littleEndian: expectedChecksum) == fnv1a64(base, count: payloadCount) else { return nil }

            var pos = 0
            @inline(__always) func getU32() -> UInt32? {
                guard pos &+ 4 <= payloadCount else { return nil }
                var v: UInt32 = 0; memcpy(&v, base.advanced(by: pos), 4); pos &+= 4; return UInt32(littleEndian: v)
            }
            @inline(__always) func getI64() -> Int64? {
                guard pos &+ 8 <= payloadCount else { return nil }
                var v: Int64 = 0; memcpy(&v, base.advanced(by: pos), 8); pos &+= 8; return Int64(littleEndian: v)
            }
            @inline(__always) func getStr() -> String? {
                var len = 0, shift = 0
                while true {
                    guard pos < payloadCount else { return nil }
                    let b = base[pos]; pos &+= 1
                    len |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift &+= 7
                    if shift > 28 { return nil }
                }
                guard pos &+ len <= payloadCount else { return nil }
                let s = String(decoding: UnsafeBufferPointer(start: base.advanced(by: pos), count: len), as: UTF8.self)
                pos &+= len
                return s
            }

            guard getU32() == magic, let server = getStr(), let etagRaw = getStr(), let count = getU32() else { return nil }
            guard Int(count) <= (payloadCount - pos) / 7 else { return nil }
            var tracks: [Track] = []
            tracks.reserveCapacity(Int(count))
            for _ in 0..<Int(count) {
                guard let flags = getU32(), let id = getStr(), let title = getStr(), let artist = getStr() else { return nil }
                let downloaded = (flags & (1 << 0)) != 0
                let duration: Double? = (flags & (1 << 1)) != 0 ? getI64().map { Double(bitPattern: UInt64(bitPattern: $0)) } : nil
                let artworkURL: String? = (flags & (1 << 16)) != 0 ? (artworkPrefix + id) : ((flags & (1 << 2)) != 0 ? getStr() : nil)
                let permalinkURL: String? = (flags & (1 << 3)) != 0 ? getStr() : nil
                let availability: String? = (flags & (1 << 17)) != 0 ? availAvailable : ((flags & (1 << 4)) != 0 ? getStr() : nil)
                let addedAt: String? = (flags & (1 << 5)) != 0 ? getStr() : nil
                let downloadedAt: String? = (flags & (1 << 6)) != 0 ? getStr() : nil
                let likedAt: String? = (flags & (1 << 7)) != 0 ? getStr() : nil
                let releasedAt: Int? = (flags & (1 << 8)) != 0 ? getI64().map { Int($0) } : nil
                let likesPosition: Int? = (flags & (1 << 9)) != 0 ? getI64().map { Int($0) } : nil
                guard flags & (1 << 1) == 0 || duration?.isFinite == true,
                      flags & (1 << 2) == 0 || artworkURL != nil,
                      flags & (1 << 3) == 0 || permalinkURL != nil,
                      flags & (1 << 4) == 0 || availability != nil,
                      flags & (1 << 5) == 0 || addedAt != nil,
                      flags & (1 << 6) == 0 || downloadedAt != nil,
                      flags & (1 << 7) == 0 || likedAt != nil,
                      flags & (1 << 8) == 0 || releasedAt != nil,
                      flags & (1 << 9) == 0 || likesPosition != nil else { return nil }
                let localOnly: Bool? = (flags & (1 << 10)) != 0 ? ((flags & (1 << 11)) != 0) : nil
                let liked: Bool? = (flags & (1 << 12)) != 0 ? ((flags & (1 << 13)) != 0) : nil
                let inLibrary: Bool? = (flags & (1 << 14)) != 0 ? ((flags & (1 << 15)) != 0) : nil
                tracks.append(Track(
                    id: id, title: title, artist: artist, duration: duration, downloaded: downloaded,
                    artworkURL: artworkURL, permalinkURL: permalinkURL, availability: availability,
                    addedAt: addedAt, downloadedAt: downloadedAt, likedAt: likedAt,
                    releasedAt: releasedAt, likesPosition: likesPosition,
                    localOnly: localOnly, liked: liked, inLibrary: inLibrary
                ))
            }
            guard pos == payloadCount else { return nil }
            return (server, etagRaw.isEmpty ? nil : etagRaw, tracks)
        }
    }
}

/// Each request belongs to one result set. Replacing the set invalidates any
/// outstanding page, including a previous search for the same text.
struct TrackPages {
    struct Request: Equatable {
        let id = UUID()
        let offset: Int
    }

    private(set) var items: [Track] = []
    private(set) var nextOffset: Int?
    private(set) var active: Request?
    private(set) var error: String?
    var busy: Bool { active != nil }

    mutating func begin(append: Bool) -> Request? {
        if append {
            guard !busy, nextOffset != nil else { return nil }
        } else {
            self = TrackPages()
        }
        let request = Request(offset: nextOffset ?? 0)
        active = request
        error = nil
        return request
    }

    mutating func receive(_ page: [Track], next: Int?, for request: Request) {
        guard active == request else { return }
        var seen = Set(items.map(\.id))
        items.append(contentsOf: page.filter { seen.insert($0.id).inserted })
        nextOffset = next.flatMap { $0 > request.offset ? $0 : nil }
        active = nil
    }

    mutating func fail(_ request: Request, message: String?) {
        guard active == request else { return }
        active = nil
        error = message
    }
}

enum TrackSearch {
    static func path(term: String, offset: Int, limit: Int) -> String {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        let query = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return "/api/search/tracks?" + query
    }
}

/// Recompute from the gesture's starting selection, so retracing a drag restores
/// previously checked rows and fast movements cannot skip intermediate tracks.
struct TrackRangeSelection {
    let tracks: [Track]
    let anchor: Int
    let original: Set<String>

    func selection(through end: Int) -> Set<String> {
        guard tracks.indices.contains(anchor), tracks.indices.contains(end) else { return original }
        let range = min(anchor, end)...max(anchor, end)
        let ids = tracks[range].lazy.map(\.id)
        return original.contains(tracks[anchor].id) ? original.subtracting(ids) : original.union(ids)
    }

    /// The marker spans the checkmark and the gap before the cover. Include
    /// the row's vertical padding and leading inset, leaving the cover free.
    static func columnFrame(marker: CGRect, row: CGRect, rightToLeft: Bool) -> CGRect {
        let leadingInset: CGFloat = 24
        let left = rightToLeft ? marker.minX : max(row.minX, marker.minX - leadingInset)
        let right = rightToLeft ? min(row.maxX, marker.maxX + leadingInset) : marker.maxX
        return CGRect(x: left, y: row.minY, width: max(0, right - left), height: row.height)
    }

    /// Window coordinates stay stable as cells move underneath the finger.
    struct Motion {
        private var turningPoint: CGFloat
        private let startedAt: TimeInterval
        private(set) var direction: CGFloat = 0

        init(y: CGFloat, time: TimeInterval) {
            turningPoint = y
            startedAt = time
        }

        mutating func track(y: CGFloat, time: TimeInterval) -> Bool {
            let delta = y - turningPoint
            // Follow movement immediately, allowing a little jitter before reversing.
            if abs(delta) >= 5 || direction * delta > 0 {
                turningPoint = y
                direction = delta > 0 ? 1 : -1
            }
            // Select on touch-down, but do not scroll on a quick tap at the edge.
            return direction != 0 || time - startedAt >= 0.22
        }
    }

    /// Points per second. A stationary finger keeps scrolling in the edge zone.
    static func velocity(y: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 0 }
        let zone = min(72, height / 3)
        let pressure = min(1, max(0, 1 - min(y, height - y) / zone))
        return (y < height / 2 ? -1 : 1) * 720 * pressure * pressure
    }

    static func scrollOffset(
        from offset: CGFloat, y: CGFloat, height: CGFloat, seconds: CGFloat,
        topInset: CGFloat, contentHeight: CGFloat, direction: CGFloat
    ) -> CGFloat {
        let speed = velocity(y: y, height: height)
        guard speed != 0, seconds > 0, speed * direction >= 0 else { return offset }
        let upper = max(-topInset, contentHeight - height - topInset)
        return min(upper, max(-topInset, offset + speed * min(seconds, 1 / 30)))
    }
}
