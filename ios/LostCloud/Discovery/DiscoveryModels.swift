import Foundation

struct SearchResults: Decodable {
    let items: [Track]
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case nextOffset = "next_offset"
    }
}

struct ArtistProfile: Decodable, Identifiable, Hashable {
    let id: String
    let name: String?
    let avatarURL: String?
    let trackCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, name
        case avatarURL = "avatar_url"
        case trackCount = "track_count"
    }

    init(id: String, name: String?, avatarURL: String? = nil, trackCount: Int? = nil) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.trackCount = trackCount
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
        trackCount = try container.decodeIfPresent(Int.self, forKey: .trackCount)
    }

    var hasNumericID: Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

struct ArtistSearchResults: Decodable {
    let items: [ArtistProfile]
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case items
        case nextOffset = "next_offset"
    }
}

struct ArtistResults: Decodable {
    let artist: ArtistProfile?
    let items: [Track]
    let total: Int?
    let nextOffset: Int?

    enum CodingKeys: String, CodingKey {
        case artist, items, total
        case nextOffset = "next_offset"
    }
}

enum ArtistSearchPath {
    static func search(term: String, offset: Int, limit: Int) -> String {
        let query = APIQueryBuilder.encodeQuery([
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit))
        ])
        return "/api/search/artists?" + query
    }

    static func tracks(artistID: String, offset: Int, limit: Int) -> String {
        let encoded = APIQueryBuilder.encodePathSegment(artistID) ?? artistID
        return "/api/artists/\(encoded)/tracks?offset=\(offset)&limit=\(limit)"
    }

    static func byTrack(trackID: String, offset: Int, limit: Int) -> String {
        let encoded = APIQueryBuilder.encodePathSegment(trackID) ?? trackID
        return "/api/artists/by-track/\(encoded)?offset=\(offset)&limit=\(limit)"
    }
}

enum SearchHistoryStore {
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
        if entries.isEmpty { map.removeValue(forKey: key) } else { map[key] = entries }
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

struct DerivedArtist: Identifiable, Hashable {
    let id: String
    let name: String
    let handle: String?
    let sampleTrack: Track
    let matchCount: Int
}

enum ArtistDestination: Identifiable {
    case track(Track)
    case profile(ArtistProfile)

    var id: String {
        switch self {
        case let .track(track): return "track:\(track.id)"
        case let .profile(profile): return "artist:\(profile.id)"
        }
    }
}

struct Mix: Decodable, Identifiable {
    let title: String
    let seed: String?
    let tracks: [Track]
    var id: String { title + "/" + (tracks.first?.id ?? "") }
}

struct MixPage: Decodable {
    let items: [Mix]
}

struct SoundCloudSelection: Decodable {
    let items: [Track]
    let localID: String?

    enum CodingKeys: String, CodingKey {
        case items
        case localID = "local_id"
    }

    static func isLink(_ term: String) -> Bool {
        SoundCloudURL.isSupportedLink(term)
    }

    @MainActor
    static func load(_ value: String, library: LibraryStore) async throws -> [Track] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLink(trimmed), var source = URLComponents(string: trimmed) else {
            throw NativeAPIError.invalidRequestURL
        }
        source.query = nil
        source.fragment = nil
        let encoded = APIQueryBuilder.encodeQuery([URLQueryItem(name: "url", value: source.string)])
        let page: Self = try await library.request("/api/discovery/open?" + encoded)
        if let id = page.localID, let track = library.track(withID: id) { return [track] }
        return page.items
    }
}

func isUnsupportedEndpoint(_ error: Error) -> Bool {
    if case let NativeAPIError.server(statusCode, _) = error {
        return statusCode == 404 || statusCode == 405 || statusCode == 501
    }
    return false
}

func derivedArtists(from tracks: [Track]) -> [DerivedArtist] {
    var order: [String] = []
    var buckets: [String: (name: String, handle: String?, sample: Track, count: Int)] = [:]
    for track in tracks {
        let slug = trackPermalinkProfileSlug(track.permalinkURL)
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

private func trackPermalinkProfileSlug(_ permalink: String?) -> String? {
    guard let url = SoundCloudURL.validated(permalink),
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
