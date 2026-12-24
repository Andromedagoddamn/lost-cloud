import Foundation

// Minimal Track & TrackSort definitions matching NativeAPI.swift / NativeViews.swift for standalone Linux Swift testing.
enum TrackSort: String, CaseIterable, Identifiable, Sendable {
    case likes, downloaded, released, recent, oldest, title, artist, short, long
    var id: String { rawValue }
}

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

@main
struct SearchAndCatalogTestsMain {
    static func main() {
        testSmartSearchParity()
        testFastSorting()
        print("SearchAndCatalogTests OK")
    }
}
