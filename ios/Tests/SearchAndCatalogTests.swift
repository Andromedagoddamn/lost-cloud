import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testSmartSearchParity() {
    let tracks: [Track] = [
        Track(id: "1", title: "Sky", artist: "Playboi Carti"),
        Track(id: "2", title: "Hello", artist: "Adele"),
        Track(id: "3", title: "Моя любовь", artist: "Тест"),
        Track(id: "4", title: "✧ Night—Drive ✧", artist: "Sample"),
        Track(id: "5", title: "Café del Mar", artist: "José"),
        Track(id: "6", title: "Гармония + зерокола", artist: "тик ток тренды"),
    ]
    let cases: [(String, String)] = [
        ("palyboi carti", "1"),
        ("carti sky", "1"),
        ("плейбой карти", "1"),
        ("руддщ", "2"),
        ("МОЯ ЛЮБОВЬ", "3"),
        ("night drive", "4"),
        ("cafe jose", "5"),
        ("uhfvjybz", "6"),
        ("garmoniya", "6"),
        ("garminia", "6"),
    ]
    for (q, expectedID) in cases {
        let hits = NativeSearch.filter(tracks, query: q)
        check(hits.first?.id == expectedID, "Query '\(q)' expected first=\(expectedID), got \(hits.first?.id ?? "nil")")
    }
    check(NativeSearch.filter(tracks, query: "   ").count == tracks.count, "Whitespace query returns all tracks")
    check(NativeSearch.filter(tracks, query: "zzzzqqqq").isEmpty, "Non-matching query returns empty")
    check(!NativeSearch.filter(tracks, query: "a").isEmpty, "Single-char query matches")

    let extended = tracks + [Track(id: "7", title: "東京", artist: "星")]
    check(NativeSearch.filter(extended, query: "東京").map(\.id) == ["7"], "Non-Latin literal query")
    check(NativeSearch.filter(extended, query: "✧").map(\.id) == ["4"], "Symbol query")
    check(NativeSearch.filter(extended, query: "京都").isEmpty, "Unmatched literal query")

    // Dual-slot cache test: switching between two distinct track arrays must never return stale results
    let offline = [tracks[1], tracks[3]]
    check(NativeSearch.filter(offline, query: "hello").first?.id == "2", "Offline slot hit")
    check(NativeSearch.filter(tracks, query: "carti").first?.id == "1", "Main slot still warm")
    check(NativeSearch.filter(offline, query: "carti").isEmpty, "Offline slot does not leak main catalog")
}

private func testFastSorting() {
    let tracks: [Track] = [
        Track(id: "1", title: "Track 10", artist: "я", duration: 200, addedAt: "2026-01-01T10:00:00Z", downloadedAt: "2026-01-01T10:00:00Z", likesPosition: 2),
        Track(id: "2", title: "Track 2", artist: "А", duration: 100, addedAt: "2026-02-01T10:00:00Z", downloadedAt: "2026-03-01T10:00:00Z", likesPosition: 0),
        Track(id: "3", title: "track 1", artist: "б", duration: nil, addedAt: "2026-04-01T10:00:00Z", downloadedAt: nil, localOnly: true),
        Track(id: "4", title: "Ёлка", artist: "Ежик", duration: 150, addedAt: "2026-01-15T10:00:00Z", downloadedAt: "2026-02-01T10:00:00Z", likesPosition: 1),
    ]
    let byTitle = NativeSearch.sort(tracks, by: .title, isFullCatalog: true)
    check(byTitle.map(\.id) == ["3", "2", "1", "4"], "Natural title sort failed: \(byTitle.map(\.title))")
    // Second call hits cached permutation
    let byTitleCached = NativeSearch.sort(tracks, by: .title, isFullCatalog: true)
    check(byTitleCached.map(\.id) == ["3", "2", "1", "4"], "Cached title sort failed")

    let byLikes = NativeSearch.sort(tracks, by: .likes, isFullCatalog: true)
    check(byLikes.map(\.id) == ["3", "2", "4", "1"], "Likes sort failed: \(byLikes.map(\.id))")

    let byDl = NativeSearch.sort(tracks, by: .downloaded, isFullCatalog: true)
    check(byDl.map(\.id) == ["2", "4", "1", "3"], "Downloaded sort failed: \(byDl.map(\.id))")

    let byShort = NativeSearch.sort(tracks, by: .short, isFullCatalog: true)
    check(byShort.map(\.id) == ["2", "4", "1", "3"], "Short sort failed: \(byShort.map(\.id))")
}

private func testCatalogChanges() {
    var rows = (0..<64).map { Track(id: String($0), title: String($0), artist: "A", duration: Double($0)) }
    _ = NativeSearch.sort(rows, by: .short, isFullCatalog: true)
    rows[3].title = "Magnolia"
    check(NativeSearch.filter(rows, query: "magnolia").first?.id == "3", "Updated title between sampled rows")
    _ = NativeSearch.sort(rows, by: .short, isFullCatalog: true)
    rows[3].duration = 456
    check(NativeSearch.sort(rows, by: .short, isFullCatalog: true).last?.id == "3", "Duration-only change")
    rows[1].addedAt = "2026-03-01T10:00:00.500Z"
    rows[2].addedAt = "2026-03-01T10:00:00Z"
    let shuffled = [rows[0], rows[2], rows[1]]
    check(NativeSearch.sort(shuffled, by: .recent).map(\.id) == ["1", "2", "0"], "Recent order on offline rows")
    check(NativeSearch.sort(shuffled, by: .oldest).map(\.id) == ["2", "1", "0"], "Oldest order on search hits")

    let server = "https://example.test/"
    rows[0].artworkURL = "/api/artwork/0"
    rows[0].availability = "available"
    rows[1].title = String(repeating: "я", count: 100)
    rows[1].localOnly = false
    rows[1].liked = true
    rows[1].inLibrary = nil
    var data = BinaryCatalog.encode(server: server, etag: "v1", tracks: rows)
    let cached = BinaryCatalog.decode(data)
    check(cached?.tracks == rows && cached?.etag == "v1" && cached?.server == server, "Binary cache round trip")
    check(BinaryCatalog.decode(data.dropLast()) == nil, "Truncated catalog")
    data[8] ^= 1
    check(BinaryCatalog.decode(data) == nil, "Corrupted catalog")
}

private func testPages() {
    let a = Track(id: "A", title: "First", artist: "Test")
    let b = Track(id: "B", title: "Second", artist: "Test")
    var pages = TrackPages()
    let old = pages.begin(append: false)!
    let current = pages.begin(append: false)!
    pages.receive([b], next: 50, for: old)
    pages.fail(old, message: "Too late")
    check(pages.items.isEmpty && pages.busy && pages.error == nil, "Ignore superseded searches")
    pages.receive([a, a], next: 50, for: current)
    let more = pages.begin(append: true)!
    check(more.offset == 50 && pages.begin(append: true) == nil, "Only one page in flight")
    pages.fail(more, message: "Offline")
    let retry = pages.begin(append: true)!
    pages.receive([a, b], next: 50, for: retry)
    check(pages.items == [a, b] && pages.nextOffset == nil, "Stable IDs and no pagination loop")
    check(TrackSearch.path(term: "A+B & C", offset: 0, limit: 50).contains("q=A%2BB%20%26%20C"), "Keep plus in query")
}

@main
struct SearchAndCatalogTestsMain {
    static func main() {
        let covers = [nil, "", "a", "a", "b", "c", "d", "e"].enumerated().map {
            Track(id: String($0.offset), title: "", artist: "", artworkURL: $0.element)
        }
        check(Track.mixCoverTracks(covers).map { $0.id } == ["2", "4", "5", "6"], "Four distinct covers in queue order")
        for count in 0...4 {
            check(Track.mixCoverTracks(Array(covers.suffix(count))).count == count, "Short mix cover fallback")
        }
        testSmartSearchParity()
        testFastSorting()
        testCatalogChanges()
        testPages()
        print("SearchAndCatalogTests OK")
    }
}
