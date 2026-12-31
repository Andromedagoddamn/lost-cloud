import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testSmartSearchParity() {
    // Mirror frontend/tests/fixtures/search-parity.json with the full ordered IDs from search.js.
    let tracks: [Track] = [
        Track(id: "1", title: "Sky", artist: "Playboi Carti"),
        Track(id: "2", title: "Hello", artist: "Adele"),
        Track(id: "3", title: "Моя любовь", artist: "Тест"),
        Track(id: "4", title: "✧ Night—Drive ✧", artist: "Sample"),
        Track(id: "5", title: "Café del Mar", artist: "José"),
        Track(id: "6", title: "Гармония + зерокола", artist: "тик ток тренды"),
        Track(id: "7", title: "東京", artist: "星"),
    ]
    let allIDs = tracks.map(\.id)
    let cases: [(String, [String])] = [
        ("palyboi carti", ["1"]),
        ("carti sky", ["1"]),
        ("плейбой карти", ["1"]),
        ("руддщ", ["2"]),
        ("МОЯ ЛЮБОВЬ", ["3"]),
        ("night drive", ["4"]),
        ("cafe jose", ["5"]),
        ("Café José", ["5"]),
        ("uhfvjybz", ["6"]),
        ("garmoniya", ["6"]),
        ("garminia", ["6"]),
        ("✧", ["4"]),
        ("—", ["4"]),
        ("東京", ["7"]),
        ("京都", []),
        ("", allIDs),
        ("   ", allIDs),
        ("zzzzqqqq", []),
        ("a", ["1", "2", "4", "5", "3", "6"]),
    ]
    for (query, expectedIDs) in cases {
        let ids = NativeSearch.filter(tracks, query: query).map(\.id)
        check(ids == expectedIDs, "Query '\(query)' expected \(expectedIDs), got \(ids)")
    }

    // Dual-slot cache test: switching between two distinct track arrays must never return stale results
    let offline = [tracks[1], tracks[3]]
    check(NativeSearch.filter(offline, query: "hello").first?.id == "2", "Offline slot hit")
    check(NativeSearch.filter(tracks, query: "carti").first?.id == "1", "Main slot still warm")
    check(NativeSearch.filter(offline, query: "carti").isEmpty, "Offline slot does not leak main catalog")

    // Regression test for Cyrillic charBit bug (`bucket & 27` mis-mapped letters д/е/ж/з/н/о/п/р/ф/х/ц/ч):
    // single-edit typo queries against Cyrillic words with those letters must match via fuzzy lower bound.
    let cyrillicTracks: [Track] = [
        Track(id: "c1", title: "Дождь на пороге", artist: "Феникс"),
        Track(id: "c2", title: "Ночной поезд", artist: "Холод"),
        Track(id: "c3", title: "Цветы февраля", artist: "Чайка"),
    ]
    check(NativeSearch.filter(cyrillicTracks, query: "дождь порог").first?.id == "c1", "Cyrillic exact prefix match")
    check(NativeSearch.filter(cyrillicTracks, query: "дождь пороге").first?.id == "c1", "Cyrillic д/ж/о/п/р/е match")
    check(NativeSearch.filter(cyrillicTracks, query: "феинкс").first?.id == "c1", "Cyrillic fuzzy swap with ф/е/н")
    check(NativeSearch.filter(cyrillicTracks, query: "хоол").first?.id == "c2", "Cyrillic fuzzy х/о/д")
    check(NativeSearch.filter(cyrillicTracks, query: "феврлая").first?.id == "c3", "Cyrillic fuzzy ф/е/р")
    check(NativeSearch.filter(cyrillicTracks, query: "поезт").first?.id == "c2", "Cyrillic fuzzy п/о/е/з/д (1-edit)")
    check(NativeSearch.filter(cyrillicTracks, query: "дожть").first?.id == "c1", "Cyrillic fuzzy д/о/ж/д (1-edit)")
    check(NativeSearch.filter(cyrillicTracks, query: "пороке").first?.id == "c1", "Cyrillic fuzzy п/о/р/о/г/е (1-edit)")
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

    // NaN / Infinity durations and Latin-1 diacritics must sort deterministically without crashing
    let edgeTracks: [Track] = [
        Track(id: "nan", title: "Café", artist: "Z", duration: .nan),
        Track(id: "inf", title: "Cade", artist: "Z", duration: .infinity),
        Track(id: "ok", title: "Caze", artist: "Z", duration: 50),
    ]
    check(NativeSearch.sort(edgeTracks, by: .short).first?.id == "ok", "Finite duration beats NaN/Inf in short sort")
    check(NativeSearch.sort(edgeTracks, by: .long).first?.id == "ok", "Finite duration beats NaN/Inf in long sort")
    check(NativeSearch.sort(edgeTracks, by: .title).map(\.id) == ["inf", "nan", "ok"], "Latin-1 diacritic folded in title sort")

    // BinaryCatalog strips non-finite duration instead of encoding NaN
    let encodedEdge = BinaryCatalog.encode(server: "https://example.test/", etag: nil, tracks: edgeTracks)
    let decodedEdge = BinaryCatalog.decode(encodedEdge)
    check(decodedEdge?.tracks.first(where: { $0.id == "nan" })?.duration == nil, "BinaryCatalog drops NaN duration")
    check(decodedEdge?.tracks.first(where: { $0.id == "inf" })?.duration == nil, "BinaryCatalog drops Inf duration")
    check(decodedEdge?.tracks.first(where: { $0.id == "ok" })?.duration == 50, "BinaryCatalog keeps finite duration")
}

private func testLocalOnlyDecoding() throws {
    let json = """
    [
        {"id":"zero", "title":"T", "artist":"A", "local_only":0},
        {"id":"one", "title":"T", "artist":"A", "local_only":1},
        {"id":"true", "title":"T", "artist":"A", "local_only":true},
        {"id":"false", "title":"T", "artist":"A", "local_only":false},
        {"id":"null", "title":"T", "artist":"A", "local_only":null},
        {"id":"omitted", "title":"T", "artist":"A"}
    ]
    """
    let tracks = try JSONDecoder().decode([Track].self, from: Data(json.utf8))
    let expected: [Bool?] = [false, true, true, false, nil, nil]
    check(tracks.map(\.localOnly) == expected, "Unexpected local_only values: \(tracks.map(\.localOnly))")
    let data = BinaryCatalog.encode(server: "https://example.test/", etag: nil, tracks: tracks)
    check(BinaryCatalog.decode(data)?.tracks == tracks, "BinaryCatalog preserves local_only including false and nil")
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

private func testRangeSelection() {
    let tracks = (0..<1500).map { Track(id: String($0), title: "", artist: "") }
    let add = TrackRangeSelection(tracks: tracks, anchor: 5, original: ["2", "7", "outside"])
    check(add.selection(through: 5) == ["2", "5", "7", "outside"], "Hold selects anchor")
    check(add.selection(through: 9) == ["2", "5", "6", "7", "8", "9", "outside"], "Fast downward sweep")
    check(add.selection(through: 3) == ["2", "3", "4", "5", "7", "outside"], "Reverse across anchor")
    check(add.selection(through: 1499).count == 1497, "Long drag reaches last item")
    let remove = TrackRangeSelection(tracks: tracks, anchor: 7, original: ["0", "4", "7", "9"])
    check(remove.selection(through: 0) == ["9"], "Drag from checked row clears range")
    check(remove.selection(through: 5) == ["0", "4", "9"], "Reverse restores selection")
    check(remove.selection(through: 9) == ["0", "4"], "Downward deselection")
    check(remove.selection(through: -1) == remove.original, "Stale marker")
    let swept = add.selection(through: 80)
    let erase = TrackRangeSelection(tracks: tracks, anchor: 80, original: swept)
    check(erase.selection(through: 5) == ["2", "outside"], "Second gesture can erase the entire selected range")
    check(erase.selection(through: 79) == swept.subtracting(["79", "80"]), "Retracing an erase restores checks")
    check(add.selection(through: 5) == add.original.union(["5"]), "Returning to the anchor restores untouched checks")
}

private func testSelectionColumn() {
    // The full height of each inset-grouped row is usable, including the
    // margins above and below its label. The artwork starts at x = 74.
    let row = CGRect(x: 20, y: 139, width: 700, height: 95)
    let marker = CGRect(x: 40, y: 154, width: 34, height: 65)
    let column = TrackRangeSelection.columnFrame(marker: marker, row: row, rightToLeft: false)
    check(column == CGRect(x: 20, y: 139, width: 54, height: 95), "Cover the full checkmark column")
    let next = column.offsetBy(dx: 0, dy: row.height)
    for y in stride(from: row.minY, to: next.maxY, by: 0.5) {
        let point = CGPoint(x: 22, y: y)
        check(column.contains(point) != next.contains(point), "No dead space or overlap between tracks")
    }
    check(!column.contains(CGPoint(x: 75, y: 175)), "Artwork remains scrollable")
    let wide = TrackRangeSelection.columnFrame(
        marker: CGRect(x: 640, y: 160, width: 60, height: 85),
        row: CGRect(x: 20, y: 139, width: 700, height: 130), rightToLeft: true
    )
    check(wide == CGRect(x: 640, y: 139, width: 80, height: 130), "Mirror a large indicator with variable row height")

    var hold = TrackRangeSelection.Motion(y: 8, time: 0)
    check(!hold.track(y: 10, time: 0.1), "Quick tap at edge stays on one row")
    check(hold.track(y: 8, time: 0.3) && hold.direction == 0, "Hold at edge starts autoscroll")
    var swipe = TrackRangeSelection.Motion(y: 590, time: 0)
    check(swipe.track(y: 598, time: 0.03) && swipe.direction > 0, "Quick downward swipe starts immediately")
    check(swipe.track(y: 596, time: 0.04) && swipe.direction > 0, "Ignore small finger jitter")
    check(swipe.track(y: 592, time: 0.06) && swipe.direction < 0, "Reverse without leaving the edge zone")
    for h: CGFloat in [100, 440, 780] {
        check(TrackRangeSelection.velocity(y: h / 2, height: h) == 0, "No scrolling in middle")
        check(TrackRangeSelection.velocity(y: -5, height: h) == -720, "Upper cap")
        check(TrackRangeSelection.velocity(y: h + 5, height: h) == 720, "Lower cap")
        check(TrackRangeSelection.velocity(y: 8, height: h) < TrackRangeSelection.velocity(y: 24, height: h), "Accelerate near edge")
    }

    func advance(_ offset: CGFloat, _ y: CGFloat, dt: CGFloat = 1.0 / 60, direction: CGFloat = 0) -> CGFloat {
        TrackRangeSelection.scrollOffset(from: offset, y: y, height: 600, seconds: dt,
                                         topInset: 80, contentHeight: 2_000, direction: direction)
    }
    check(advance(200, 592, direction: swipe.direction) == 200, "Stop scrolling down as soon as the drag reverses")
    check(advance(200, 8, direction: swipe.direction) < 200, "Continue upward at the opposite edge")
    check(advance(200, 8, direction: 1) == 200, "Stop scrolling up when moving down")
    check(advance(-78, 0) == -80, "Stop at the top below navigation")
    check(advance(1_316, 600) == 1_320, "Last track clears bottom action bar")
    check(advance(100, 300) == 100, "Stop when the finger returns to the middle")
    check(advance(100, 600, dt: 1) == 124, "A slow frame cannot skip a page")
    var offset: CGFloat = 100
    for _ in 0..<60 { offset = advance(offset, 600) }
    check(offset == 820, "Stationary finger keeps scrolling")
    for _ in 0..<60 { offset = advance(offset, 0) }
    check(offset == 100, "Autoscroll works in reverse")
}

@main
struct SearchAndCatalogTestsMain {
    static func main() throws {
        let covers = [nil, "", "a", "a", "b", "c", "d", "e"].enumerated().map {
            Track(id: String($0.offset), title: "", artist: "", artworkURL: $0.element)
        }
        check(Track.mixCoverTracks(covers).map { $0.id } == ["2", "4", "5", "6"], "Four distinct covers in queue order")
        for count in 0...4 {
            check(Track.mixCoverTracks(Array(covers.suffix(count))).count == count, "Short mix cover fallback")
        }
        let shareTrack = Track(id: "s", title: "", artist: "", permalinkURL: "https://soundcloud.com/a/b")
        var stored = shareTrack
        stored.permalinkURL = "https://on.soundcloud.com/demo"
        check(shareTrack.shareLink(stored: stored)?.absoluteString == stored.permalinkURL, "Use current archive link")
        for bad in ["file:///tmp/test", "https://soundcloud.com.example.org/test", "https://user@soundcloud.com/a/b", "http://localhost/audio"] {
            stored.permalinkURL = bad
            check(stored.shareLink(stored: nil) == nil, "Do not share local or untrusted URLs")
            check(shareTrack.shareLink(stored: stored)?.absoluteString == shareTrack.permalinkURL, "Fall back to track URL")
        }
        testRangeSelection()
        testSelectionColumn()
        testSmartSearchParity()
        testFastSorting()
        try testLocalOnlyDecoding()
        testCatalogChanges()
        testPages()
        print("SearchAndCatalogTests OK")
    }
}
