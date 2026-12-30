import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testStandardLRC() {
    let raw = """
    [ti:Test Song]
    [ar:Artist]
    [offset:500]
    [00:05.00]First line
    [00:12.50][00:30.00]Repeated chorus
    [00:20.00]After instrumental
    """
    guard let doc = LyricsParser.parse(raw) else {
        check(false, "Expected parsed LRC document")
        return
    }
    check(doc.synchronized, "LRC should be synchronized")
    check(!doc.hasWordTimings, "Standard LRC has no word timings")
    check(doc.qualityRank == 2, "Standard LRC rank should be 2")
    check(doc.lines.count == 4, "Expected 4 timed lines, got \(doc.lines.count)")
    check(abs((doc.lines[0].time ?? -1) - 4.5) < 0.01, "Offset should shift 5.0 -> 4.5")
    check(doc.lines[1].text == "Repeated chorus", "Chorus should sort second")
    check(doc.lines[2].text == "After instrumental", "Third line should be sorted chronologically")
    check(doc.lines[3].text == "Repeated chorus", "Second chorus occurrence should be last")
    check(doc.lines[2].startsStanza, "Long pause between 12.0 and 19.5 should mark stanza")
}

private func testEnhancedLRCWordTimings() {
    let raw = """
    [00:10.00]<00:10.00>Hello <00:10.50>world <00:11.20>tonight
    [00:15.00]<00:15.00>Second <00:15.40>line
    """
    guard let doc = LyricsParser.parse(raw) else {
        check(false, "Expected enhanced LRC document")
        return
    }
    check(doc.synchronized, "Enhanced LRC is synced")
    check(doc.hasWordTimings, "Enhanced LRC has word timings")
    check(doc.qualityRank == 3, "Enhanced LRC quality rank should be 3")
    check(doc.lines.count == 2, "Expected 2 lines")
    check(doc.lines[0].text == "Hello world tonight", "Unexpected joined text: \(doc.lines[0].text)")
    check(doc.lines[0].words.count == 3, "Expected 3 words, got \(doc.lines[0].words.count)")
    check(abs(doc.lines[0].words[0].start - 10.0) < 0.001, "Word 0 start")
    check(abs((doc.lines[0].words[0].end ?? -1) - 10.5) < 0.001, "Word 0 end should match next word start")
    check(abs(doc.lines[0].words[2].start - 11.2) < 0.001, "Word 2 start")

    // Leading untagged text before first <mm:ss.xx> must be preserved in words too
    let withLeading = "[00:05.00]Intro <00:06.00>beat <00:06.80>drops"
    guard let leadingDoc = LyricsParser.parse(withLeading) else {
        check(false, "Expected leading-word LRC to parse")
        return
    }
    check(leadingDoc.lines[0].text == "Intro beat drops", "Full leading text preserved")
    check(leadingDoc.lines[0].words.map(\.text) == ["Intro ", "beat ", "drops"],
          "Leading text included in word timings: \(leadingDoc.lines[0].words.map(\.text))")
    check(abs(leadingDoc.lines[0].words[0].start - 5.0) < 0.001, "Leading word starts at line timestamp")
}

private func testTTMLWordAndLineParsing() {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <tt xmlns="http://www.w3.org/ns/ttml">
      <body>
        <div>
          <p begin="00:08.000" end="00:11.000">
            <span begin="00:08.000" end="00:09.000">Midnight</span>
            <span begin="00:09.000" end="00:11.000">lights</span>
          </p>
          <p begin="00:22.000" end="00:25.000">Still awake</p>
        </div>
      </body>
    </tt>
    """
    guard let doc = LyricsParser.parse(xml) else {
        check(false, "Expected parsed TTML document")
        return
    }
    check(doc.synchronized, "TTML should be synced")
    check(doc.hasWordTimings, "TTML with spans should have word timings")
    check(doc.lines.count == 2, "Expected 2 TTML lines, got \(doc.lines.count)")
    check(doc.lines[0].words.count == 2, "Expected 2 words in line 0")
    check(doc.lines[0].words[0].text == "Midnight ", "Inter-word space preserved between spans")
    check(doc.lines[0].words[1].text == "lights", "No trailing XML indentation attached to last word: '\(doc.lines[0].words[1].text)'")
    check(doc.lines[0].text.contains("Midnight") && doc.lines[0].text.contains("lights"), "Line 0 text")
    check(abs((doc.lines[0].end ?? -1) - 11.0) < 0.01, "Explicit end time parsed")

    // Intro interlude before 8.0s
    let intro = doc.interlude(at: 4.0)
    check(intro?.beforeIndex == 0, "Should detect intro interlude before line 0")
    check((intro?.progress ?? -1) > 0.3 && (intro?.progress ?? 2) < 0.7, "Intro progress mid-way")

    // Active line with 0.22s lead-in
    check(doc.activeIndex(at: 7.80) == 0, "Lead-in should activate line 0 at 7.80s")
    check(doc.activeIndex(at: 7.50) == nil, "Should still be nil at 7.50s")

    // Mid-song instrumental break between 11.0s and 22.0s (gap 11s >= 5s)
    let midBreak = doc.interlude(at: 16.0)
    check(midBreak?.beforeIndex == 1, "Should detect instrumental break before line 1")
    check((midBreak?.progress ?? -1) > 0.3 && (midBreak?.progress ?? 2) < 0.7, "Mid break progress")

    // No interlude once line 1 begins
    check(doc.interlude(at: 22.1) == nil, "No interlude during active line 1")
}

private func testPlainLyricsStanzasAndSections() {
    let plain = """
    [ar:Ignored Artist]
    [Verse 1]
    First verse line one
    First verse line two

    [Припев]
    Chorus line one
    Chorus line two
    """
    guard let doc = LyricsParser.parse(plain) else {
        check(false, "Expected plain lyrics document")
        return
    }
    check(!doc.synchronized, "Plain lyrics must not be synchronized")
    check(doc.qualityRank == 1, "Plain lyrics quality rank should be 1")
    check(doc.lines.count == 6, "Expected 6 lines (2 section headers + 4 lyrics), got \(doc.lines.count)")
    check(doc.lines[0].isSectionHeader && doc.lines[0].text == "Verse 1", "Section header 1 parsed cleanly")
    check(!doc.lines[1].isSectionHeader && doc.lines[1].text == "First verse line one", "Body line 1")
    check(doc.lines[3].isSectionHeader && doc.lines[3].text == "Припев", "Russian section header parsed")
    check(doc.lines[3].startsStanza, "Section header after verse starts new stanza")
}

private func testDiskCachePersistenceAndEviction() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-lyrics-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = LyricsDiskStore(directory: dir, maxEntries: 2)
    let doc1 = LyricsDocument(lines: [
        LyricLine(time: 1.0, end: 3.0, text: "Line one", words: [LyricWord(start: 1.0, end: 2.0, text: "Line "), LyricWord(start: 2.0, end: 3.0, text: "one")])
    ])
    let doc2 = LyricsDocument(lines: [LyricLine(time: 2.0, text: "Line two")])
    let doc3 = LyricsDocument(lines: [LyricLine(time: 3.0, text: "Line three")])

    store.save(CachedTrackLyrics(providerID: "LRCLIB", document: doc1, savedAt: Date(timeIntervalSince1970: 100)), for: "track-1")
    let loaded1 = store.load(for: "track-1")
    check(loaded1?.providerID == "LRCLIB", "Provider ID round-trip")
    check(loaded1?.document == doc1, "Word-synced document round-trip")

    // Re-open store on same folder to verify persistence across launches
    let reopened = LyricsDiskStore(directory: dir, maxEntries: 2)
    check(reopened.load(for: "track-1")?.document == doc1, "Persisted across store instances")

    // Save two more tracks so LRU cap (2) evicts the oldest entry
    Thread.sleep(forTimeInterval: 0.02)
    reopened.save(CachedTrackLyrics(providerID: "BetterLyrics", document: doc2, savedAt: Date()), for: "track-2")
    Thread.sleep(forTimeInterval: 0.02)
    reopened.save(CachedTrackLyrics(providerID: "LyricsPlus", document: doc3, savedAt: Date()), for: "track-3")

    check(reopened.load(for: "track-1") == nil, "Oldest track should be evicted by LRU limit")
    check(reopened.load(for: "track-2")?.document == doc2, "Track 2 should remain")
    check(reopened.load(for: "track-3")?.document == doc3, "Track 3 should remain")

    reopened.remove(for: "track-2")
    check(reopened.load(for: "track-2") == nil, "Explicit removal clears disk entry")
}

private func testNormalizedUnsortedAndAsyncLoad() async {
    let unsorted = [
        LyricLine(time: 20.0, text: "Later"),
        LyricLine(time: 5.0, text: "First"),
        LyricLine(time: 12.0, text: "Middle"),
    ]
    guard let normalized = LyricsDocument.normalized(lines: unsorted) else {
        check(false, "Expected normalized document")
        return
    }
    check(normalized.lines.map(\.text) == ["First", "Middle", "Later"], "Normalized sorts chronologically")
    check(normalized.activeIndex(at: 13.0) == 1, "Binary search works after normalization")
    check(normalized.firstTimedIndex == 0, "Precomputed firstTimedIndex")

    // Direct unsorted document still safely resolves activeIndex without breaking binary search
    let rawUnsorted = LyricsDocument(lines: unsorted)
    check(rawUnsorted.activeIndex(at: 13.0) == 2, "Fallback handles direct unsorted LyricsDocument")

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lc-lyrics-async-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = LyricsDiskStore(directory: dir, maxEntries: 4)
    store.save(CachedTrackLyrics(providerID: "LRCLIB", document: normalized, savedAt: Date()), for: "async-track")
    let loaded = await store.loadAsync(for: "async-track")
    check(loaded?.document == normalized, "Async disk load matches saved document")
}

@main
struct LyricsTestsMain {
    static func main() async {
        testStandardLRC()
        testEnhancedLRCWordTimings()
        testTTMLWordAndLineParsing()
        testPlainLyricsStanzasAndSections()
        testDiskCachePersistenceAndEviction()
        await testNormalizedUnsortedAndAsyncLoad()
        print("LyricsTests OK")
    }
}
