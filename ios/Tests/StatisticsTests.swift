import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testCivilDateArithmetic() {
    guard let leap = CivilDate(iso: "2024-02-29") else {
        check(false, "Leap day 2024-02-29 should parse")
        return
    }
    check(CivilDate(iso: "2025-02-29") == nil, "Non-leap Feb 29 must fail")
    check(leap.addingDays(1).isoString == "2024-03-01", "Adding 1 day across leap day")
    check(leap.addingDays(-1).isoString == "2024-02-28", "Subtracting 1 day from leap day")
    check(CivilDate(iso: "2024-01-01")!.days(to: leap) == 59, "Day delta across Jan + Feb")
    check(CivilDate.adjacentMonth("2026-01", delta: -1) == "2025-12", "Previous month across year boundary")
    check(CivilDate.adjacentMonth("2026-12", delta: 1) == "2027-01", "Next month across year boundary")

    let months = CivilDate.monthsDescending(
        from: CivilDate(iso: "2025-11-15")!,
        through: CivilDate(iso: "2026-02-04")!
    )
    check(months == ["2026-02", "2026-01", "2025-12", "2025-11"], "Descending months list: \(months)")
}

private func testSelectionRequestsAndRevalidation() {
    let rolling = StatisticsSelection.rolling(.month)
    check(rolling.requestPath(timeZoneID: "Europe/Moscow") == "/api/listening/statistics?days=30&tz=Europe/Moscow",
          "Rolling request path")
    check(rolling.needsBackgroundRevalidation(timeZoneID: "UTC"), "Rolling period always revalidates")

    let fixedNow = Date(timeIntervalSince1970: 1_772_323_200) // 2026-03-01T00:00:00Z
    check(!StatisticsSelection.calendarMonth("2026-02").needsBackgroundRevalidation(timeZoneID: "UTC", now: fixedNow),
          "Completed past month skips background revalidation")
    check(StatisticsSelection.calendarMonth("2026-03").needsBackgroundRevalidation(timeZoneID: "UTC", now: fixedNow),
          "Current month revalidates in background")
}

private func testStatisticsDecodingAndAnalytics() {
    // Decode snake_case payload
    let json = """
    {
      "totals": {"count": 12, "seconds": 3720},
      "daily": [
        {"date": "2026-02-01", "count": 4, "seconds": 1200},
        {"date": "2026-02-05", "count": 8, "seconds": 2520}
      ],
      "top_tracks": [
        {"track_id": "t1", "count": 5, "seconds": 1500},
        {"track_id": "t2", "count": 4, "seconds": 1200},
        {"track_id": "t3", "count": 3, "seconds": 1020}
      ],
      "month": "2026-02",
      "timezone": "Europe/Moscow",
      "today": "2026-02-20",
      "first_event_date": "2025-10-01",
      "top_artists": [
        {"artist_id": "a1", "artist": "Artist One", "count": 9, "seconds": 2700, "track_count": 2, "sample_track_id": "t1"}
      ]
    }
    """
    guard let resp = try? JSONDecoder().decode(ListeningStatisticsResponse.self, from: Data(json.utf8)) else {
        check(false, "Expected snake_case statistics response to decode")
        return
    }
    check(resp.matches(.calendarMonth("2026-02")), "Matches requested month")
    check(!resp.matches(.rolling(.all)), "Month response does not match rolling selection")
    check(StatisticsAnalytics.effectiveToday(for: resp).isoString == "2026-02-20", "Uses response today")
    check(StatisticsAnalytics.historyStartDate(primary: resp, allStats: nil)?.isoString == "2025-10-01",
          "Uses first_event_date when present")

    let lib: [String: Track] = [
        "t1": Track(id: "t1", title: "Alpha", artist: "Artist One", downloaded: true),
        "t2": Track(id: "t2", title: "Beta", artist: "Artist Two", downloaded: false, availability: "unavailable"),
    ]
    let off: [String: Track] = [
        "t3": Track(id: "t3", title: "Gamma", artist: "Offline Artist"),
    ]

    let onlineResolved = StatisticsAnalytics.resolveTopTracks(
        resp.topTracks,
        limit: nil,
        libraryLookup: { lib[$0] },
        offlineLookup: { off[$0] },
        offlineIDs: ["t3"],
        isOnline: true
    )
    check(onlineResolved.playableQueue.map(\.id) == ["t1", "t3"], "t1 (downloaded) and t3 (offline) playable online")
    check(onlineResolved.rows[1].issue == .unavailableOnServer, "t2 flagged unavailable on server")

    let offlineResolved = StatisticsAnalytics.resolveTopTracks(
        resp.topTracks,
        limit: nil,
        libraryLookup: { lib[$0] },
        offlineLookup: { off[$0] },
        offlineIDs: ["t3"],
        isOnline: false
    )
    check(offlineResolved.playableQueue.map(\.id) == ["t3"], "Only offline t3 playable without network")
    check(offlineResolved.rows[0].issue == .offlineNotDownloaded, "t1 flagged offlineNotDownloaded when offline")

    let recap = StatisticsAnalytics.buildMonthlyRecap(
        month: "2026-02",
        response: resp,
        libraryLookup: { lib[$0] },
        offlineLookup: { off[$0] }
    )
    check(recap.activeDays == 2 && recap.daysInMonth == 28, "Recap active days and month length")
    check(recap.bestDay?.date == "2026-02-05", "Recap best day")
    check(recap.topTracks.map(\.title) == ["Alpha", "Beta", "Gamma"], "Recap top 3 tracks resolved")
    check(recap.topArtist?.artist == "Artist One", "Recap top artist")
}

private func testAdditionsBucketingAndFormatting() {
    let utc = TimeZone(secondsFromGMT: 0)!
    let now = StatisticsAnalytics.parseISO8601Date("2026-03-03T12:00:00Z")!
    let tracks = [
        Track(id: "1", title: "A", artist: "X", addedAt: "2026-03-01T10:00:00Z"),
        Track(id: "2", title: "B", artist: "X", addedAt: "2026-03-01T23:59:59.500Z"),
        Track(id: "3", title: "C", artist: "X", addedAt: "2026-03-03T08:00:00+02:00"),
        Track(id: "4", title: "Future", artist: "X", addedAt: "2026-03-04T00:00:00Z"),
    ]
    let additions = StatisticsAnalytics.buildAdditions(tracks, now: now, timeZone: utc)
    check(additions.map(\.date) == ["2026-03-01", "2026-03-02", "2026-03-03"], "Continuous date range: \(additions.map(\.date))")
    check(additions.map(\.seconds) == [2, 0, 1], "Daily addition counts: \(additions.map(\.seconds))")

    // Formatting & thread-safe Russian pluralization
    check(StatisticsFormatting.compactDuration(45) == "45 с", "Seconds formatting")
    check(StatisticsFormatting.compactDuration(125) == "2 мин", "Minutes formatting")
    check(StatisticsFormatting.compactDuration(3600) == "1 ч", "Exact hour formatting")
    check(StatisticsFormatting.compactDuration(3720) == "1 ч 2 мин", "Hour + minutes formatting")
    check(StatisticsFormatting.compactDuration(3_600_000) == "1\u{00A0}000 ч", "Grouped large hours")
    check(StatisticsFormatting.tracksCount(1) == "1 трек", "1 track")
    check(StatisticsFormatting.tracksCount(2) == "2 трека", "2 tracks")
    check(StatisticsFormatting.tracksCount(5) == "5 треков", "5 tracks")
    check(StatisticsFormatting.tracksCount(11) == "11 треков", "11 tracks")
    check(StatisticsFormatting.tracksCount(21) == "21 трек", "21 tracks")
    check(StatisticsFormatting.tracksCount(1234) == "1\u{00A0}234 трека", "1234 grouped tracks")
    check(StatisticsFormatting.intervalsCount(3) == "3 интервала", "3 intervals")
    check(StatisticsFormatting.monthTitle("2026-02") == "Февраль 2026", "Month title")
    check(StatisticsFormatting.hourRange(23) == "23:00–00:00", "Wrap midnight hour range")
}

private func testSharedUtilities() {
    // APIQueryBuilder
    check(APIQueryBuilder.encodeQuery([URLQueryItem(name: "q", value: "a+b c")]) == "q=a%2Bb%20c", "Query encodes + as %2B")
    check(APIQueryBuilder.encodePathSegment("..") == nil && APIQueryBuilder.encodePathSegment("id/1") == "id%2F1", "Path segment safety")
    check(APIQueryBuilder.sameOrigin(URL(string: "https://example.com:443/a")!, URL(string: "https://EXAMPLE.COM/b")!), "Same origin default port")
    check(!APIQueryBuilder.sameOrigin(URL(string: "http://example.com/")!, URL(string: "https://example.com/")!), "Different scheme")

    // SoundCloudURL
    check(SoundCloudURL.validated("https://soundcloud.com/artist/track") != nil, "Valid SC URL")
    check(SoundCloudURL.validated("https://soundcloud.com.evil.org/a") == nil, "Reject suffix spoofing")
    check(SoundCloudURL.profileSlug(from: "https://soundcloud.com/my-profile") == "my-profile", "Profile slug extraction")
    check(SoundCloudURL.profileSlug(from: "https://soundcloud.com/my-profile/track") == nil, "Track URL is not a profile slug")

    // SyncRunTrack flexible decoding ("id"/"error" and fallback "track_id"/"message")
    let serverJSON = Data(#"{"id": 123, "title": "Song", "artist": "Art", "status": "failed", "error": "Timeout"}"#.utf8)
    let fallbackJSON = Data(#"{"track_id": "t9", "title": "Song2", "artist": "Art2", "status": "ok", "message": "Done"}"#.utf8)
    let r1 = try? JSONDecoder().decode(SyncRunTrack.self, from: serverJSON)
    let r2 = try? JSONDecoder().decode(SyncRunTrack.self, from: fallbackJSON)
    check(r1?.id == "123" && r1?.error == "Timeout", "Decodes server id/error")
    check(r2?.id == "t9" && r2?.error == "Done", "Decodes fallback track_id/message")

    // Zero-alloc hex LUT correctness (parity with %02x formatting across all 256 byte values)
    check(CacheStorage.hexString(Data()) == "", "Empty bytes produce empty hex string")
    let allBytes = (UInt8(0)...UInt8(255)).map { $0 }
    let expectedAllHex = allBytes.map { String(format: "%02x", $0) }.joined()
    check(CacheStorage.hexString(allBytes) == expectedAllHex, "LUT hexString matches %02x across 0x00...0xFF")
    let sample32 = Data((0..<32).map { UInt8(($0 * 37 + 13) & 0xFF) })
    let sampleHex = CacheStorage.hexString(sample32)
    check(sampleHex.count == 64 && sampleHex == sample32.map { String(format: "%02x", $0) }.joined(),
          "32-byte digest encodes to 64 lowercase hex chars")
    #if canImport(CryptoKit)
    check(
        CacheStorage.sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "SHA-256 empty string vector"
    )
    check(
        CacheStorage.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        "SHA-256 'abc' vector"
    )
    #endif
}

@main
struct StatisticsTestsMain {
    static func main() {
        testCivilDateArithmetic()
        testSelectionRequestsAndRevalidation()
        testStatisticsDecodingAndAnalytics()
        testAdditionsBucketingAndFormatting()
        testSharedUtilities()
        print("StatisticsTests OK")
    }
}
