import Foundation

/// Time-zone-independent calendar date (YYYY-MM-DD) for exact civil date arithmetic
/// without DST drift when working with server-grouped dates.
struct CivilDate: Hashable, Comparable, Codable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    private static let gregorianUTC: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month) else { return nil }
        let maxDay = Self.daysInMonth(year: year, month: month)
        guard (1...maxDay).contains(day) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    init?(iso: String) {
        let parts = iso.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
            return nil
        }
        self.init(year: y, month: m, day: d)
    }

    var isoString: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    var yearMonth: String {
        String(format: "%04d-%02d", year, month)
    }

    private var utcDate: Date {
        let comps = DateComponents(
            calendar: Self.gregorianUTC,
            timeZone: Self.gregorianUTC.timeZone,
            year: year,
            month: month,
            day: day,
            hour: 12
        )
        return Self.gregorianUTC.date(from: comps) ?? Date(timeIntervalSince1970: 0)
    }

    func addingDays(_ delta: Int) -> CivilDate {
        guard let next = Self.gregorianUTC.date(byAdding: .day, value: delta, to: utcDate) else {
            return self
        }
        let comps = Self.gregorianUTC.dateComponents([.year, .month, .day], from: next)
        return CivilDate(year: comps.year ?? year, month: comps.month ?? month, day: comps.day ?? day) ?? self
    }

    /// Signed day count from `self` to `other` (`other - self`).
    func days(to other: CivilDate) -> Int {
        Self.gregorianUTC.dateComponents([.day], from: utcDate, to: other.utcDate).day ?? 0
    }

    static func < (lhs: CivilDate, rhs: CivilDate) -> Bool {
        if lhs.year != rhs.year { return lhs.year < rhs.year }
        if lhs.month != rhs.month { return lhs.month < rhs.month }
        return lhs.day < rhs.day
    }

    static func today(in timeZone: TimeZone = .current, now: Date = Date()) -> CivilDate {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        return CivilDate(year: comps.year ?? 2026, month: comps.month ?? 1, day: comps.day ?? 1)
            ?? CivilDate(year: 2026, month: 1, day: 1)!
    }

    static func parseMonth(_ value: String) -> (year: Int, month: Int)? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].count == 4, parts[1].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]),
              (1...9999).contains(y), (1...12).contains(m) else {
            return nil
        }
        return (y, m)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        guard (1...9999).contains(year), (1...12).contains(month) else { return 30 }
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 30
        }
    }

    static func adjacentMonth(_ yearMonth: String, delta: Int) -> String? {
        guard let parsed = parseMonth(yearMonth) else { return nil }
        let totalMonths = parsed.year * 12 + (parsed.month - 1) + delta
        guard totalMonths >= 0 else { return nil }
        let nextYear = totalMonths / 12
        let nextMonth = (totalMonths % 12) + 1
        guard (1...9999).contains(nextYear), (1...12).contains(nextMonth) else { return nil }
        return String(format: "%04d-%02d", nextYear, nextMonth)
    }

    static func monthsDescending(from start: CivilDate, through end: CivilDate, limit: Int = 120) -> [String] {
        guard start <= end else { return [end.yearMonth] }
        var result: [String] = []
        var year = end.year
        var month = end.month
        while (year > start.year || (year == start.year && month >= start.month)) && result.count < limit {
            result.append(String(format: "%04d-%02d", year, month))
            month -= 1
            if month == 0 {
                month = 12
                year -= 1
            }
        }
        return result
    }
}

enum StatisticsRollingPeriod: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case week = "7", month = "30", quarter = "90", all = "all"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .week: return "7 дней"
        case .month: return "30 дней"
        case .quarter: return "90 дней"
        case .all: return "Всё время"
        }
    }

    var subtitle: String {
        switch self {
        case .week: return "За 7 дней"
        case .month: return "За 30 дней"
        case .quarter: return "За 90 дней"
        case .all: return "За всё время"
        }
    }
}

enum StatisticsSelection: Equatable, Hashable, Sendable {
    case rolling(StatisticsRollingPeriod)
    case calendarMonth(String)

    var cacheToken: String {
        switch self {
        case .rolling(let period):
            return "days:\(period.rawValue)"
        case .calendarMonth(let month):
            return "month:\(month)"
        }
    }

    var displaySubtitle: String {
        switch self {
        case .rolling(let period):
            return period.subtitle
        case .calendarMonth(let month):
            return StatisticsFormatting.monthTitle(month)
        }
    }

    var monthString: String? {
        if case .calendarMonth(let month) = self { return month }
        return nil
    }

    func requestPath(timeZoneID: String) -> String {
        let items: [URLQueryItem]
        switch self {
        case .rolling(let period):
            items = [
                URLQueryItem(name: "days", value: period.rawValue),
                URLQueryItem(name: "tz", value: timeZoneID),
            ]
        case .calendarMonth(let month):
            items = [
                URLQueryItem(name: "month", value: month),
                URLQueryItem(name: "tz", value: timeZoneID),
            ]
        }
        return "/api/listening/statistics?" + APIQueryBuilder.encodeQuery(items)
    }

    /// Past completed calendar months are immutable on the server and do not need background revalidation.
    func needsBackgroundRevalidation(timeZoneID: String, now: Date = Date()) -> Bool {
        switch self {
        case .rolling:
            return true
        case .calendarMonth(let month):
            let tz = TimeZone(identifier: timeZoneID) ?? .current
            let currentYearMonth = CivilDate.today(in: tz, now: now).yearMonth
            return month >= currentYearMonth
        }
    }
}

struct StatisticsCacheKey: Equatable, Hashable, Sendable {
    let server: URL
    let selection: StatisticsSelection
    let timeZoneID: String

    var storageString: String {
        "\(server.absoluteString)|\(selection.cacheToken)|\(timeZoneID)"
    }

    var diskFilename: String {
        var hash: UInt64 = 14695981039346656037
        for byte in storageString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx.json", hash)
    }
}

struct ListeningTotals: Codable, Equatable, Sendable {
    let count: Int
    let seconds: Int
}

struct ListeningDay: Codable, Equatable, Sendable {
    let date: String
    let count: Int
    let seconds: Int
}

struct ListeningHour: Codable, Equatable, Identifiable, Sendable {
    let hour: Int
    let count: Int
    let seconds: Int
    var id: Int { hour }
}

struct ListeningTrackItem: Codable, Equatable, Identifiable, Sendable {
    let trackID: String
    let count: Int
    let seconds: Int
    var id: String { trackID }

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case count, seconds
    }

    init(trackID: String, count: Int, seconds: Int) {
        self.trackID = trackID
        self.count = count
        self.seconds = seconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: FlexibleCodingKey.self)
        trackID = try values.decodeFlexible(String.self, "trackId", "track_id")
        count = try values.decode(Int.self, forKey: FlexibleCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: FlexibleCodingKey("seconds"))
    }
}

struct ListeningArtistItem: Codable, Equatable, Identifiable, Sendable {
    let artistID: String
    let artist: String
    let count: Int
    let seconds: Int
    let trackCount: Int
    let sampleTrackID: String?
    var id: String { artistID }

    enum CodingKeys: String, CodingKey {
        case artistID = "artist_id"
        case artist, count, seconds
        case trackCount = "track_count"
        case sampleTrackID = "sample_track_id"
    }

    init(
        artistID: String,
        artist: String,
        count: Int,
        seconds: Int,
        trackCount: Int,
        sampleTrackID: String? = nil
    ) {
        self.artistID = artistID
        self.artist = artist
        self.count = count
        self.seconds = seconds
        self.trackCount = trackCount
        self.sampleTrackID = sampleTrackID
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: FlexibleCodingKey.self)
        artistID = try values.decodeFlexible(String.self, "artistId", "artist_id")
        artist = try values.decode(String.self, forKey: FlexibleCodingKey("artist"))
        count = try values.decode(Int.self, forKey: FlexibleCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: FlexibleCodingKey("seconds"))
        trackCount = try values.decodeFlexible(Int.self, "trackCount", "track_count")
        sampleTrackID = try values.decodeFlexibleIfPresent(String.self, "sampleTrackId", "sample_track_id")
    }
}

struct ListeningUnmatchedArtists: Codable, Equatable, Sendable {
    let count: Int
    let seconds: Int
    let trackCount: Int

    enum CodingKeys: String, CodingKey {
        case count, seconds
        case trackCount = "track_count"
    }

    init(count: Int, seconds: Int, trackCount: Int) {
        self.count = count
        self.seconds = seconds
        self.trackCount = trackCount
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: FlexibleCodingKey.self)
        count = try values.decode(Int.self, forKey: FlexibleCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: FlexibleCodingKey("seconds"))
        trackCount = try values.decodeFlexible(Int.self, "trackCount", "track_count")
    }
}

/// Backward-compatible response model: all 4B/4C fields are optional so the app
/// works cleanly with older LostCloud servers returning only UTC totals/daily/top_tracks.
struct ListeningStatisticsResponse: Codable, Equatable, Sendable {
    let totals: ListeningTotals
    let daily: [ListeningDay]
    let topTracks: [ListeningTrackItem]
    let month: String?
    let timezone: String?
    let today: String?
    let firstEventDate: String?
    let hourly: [ListeningHour]?
    let hourlyMethod: String?
    let topArtists: [ListeningArtistItem]?
    let unmatchedArtists: ListeningUnmatchedArtists?

    enum CodingKeys: String, CodingKey {
        case totals, daily, month, timezone, today, hourly
        case topTracks = "top_tracks"
        case firstEventDate = "first_event_date"
        case hourlyMethod = "hourly_method"
        case topArtists = "top_artists"
        case unmatchedArtists = "unmatched_artists"
    }

    init(
        totals: ListeningTotals,
        daily: [ListeningDay],
        topTracks: [ListeningTrackItem],
        month: String? = nil,
        timezone: String? = nil,
        today: String? = nil,
        firstEventDate: String? = nil,
        hourly: [ListeningHour]? = nil,
        hourlyMethod: String? = nil,
        topArtists: [ListeningArtistItem]? = nil,
        unmatchedArtists: ListeningUnmatchedArtists? = nil
    ) {
        self.totals = totals
        self.daily = daily
        self.topTracks = topTracks
        self.month = month
        self.timezone = timezone
        self.today = today
        self.firstEventDate = firstEventDate
        self.hourly = hourly
        self.hourlyMethod = hourlyMethod
        self.topArtists = topArtists
        self.unmatchedArtists = unmatchedArtists
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: FlexibleCodingKey.self)
        totals = try values.decode(ListeningTotals.self, forKey: FlexibleCodingKey("totals"))
        daily = try values.decode([ListeningDay].self, forKey: FlexibleCodingKey("daily"))
        topTracks = try values.decodeFlexible([ListeningTrackItem].self, "topTracks", "top_tracks")
        month = try values.decodeIfPresent(String.self, forKey: FlexibleCodingKey("month"))
        timezone = try values.decodeIfPresent(String.self, forKey: FlexibleCodingKey("timezone"))
        today = try values.decodeIfPresent(String.self, forKey: FlexibleCodingKey("today"))
        firstEventDate = try values.decodeFlexibleIfPresent(String.self, "firstEventDate", "first_event_date")
        hourly = try values.decodeIfPresent([ListeningHour].self, forKey: FlexibleCodingKey("hourly"))
        hourlyMethod = try values.decodeFlexibleIfPresent(String.self, "hourlyMethod", "hourly_method")
        topArtists = try values.decodeFlexibleIfPresent([ListeningArtistItem].self, "topArtists", "top_artists")
        unmatchedArtists = try values.decodeFlexibleIfPresent(
            ListeningUnmatchedArtists.self, "unmatchedArtists", "unmatched_artists"
        )
    }

    var resolvedTimeZoneID: String { timezone ?? "UTC" }

    func matches(_ selection: StatisticsSelection) -> Bool {
        switch selection {
        case .rolling:
            return month == nil
        case .calendarMonth(let requested):
            return month == requested
        }
    }
}

enum TrackAvailabilityIssue: Equatable, Sendable {
    case missingFromLibrary
    case unavailableOnServer
    case offlineNotDownloaded

    var label: String {
        switch self {
        case .missingFromLibrary: return "Нет в медиатеке"
        case .unavailableOnServer: return "Недоступен"
        case .offlineNotDownloaded: return "Нет на устройстве"
        }
    }
}

struct ResolvedTopTrack: Identifiable, Sendable {
    let item: ListeningTrackItem
    let track: Track?
    let isOffline: Bool
    let isPlayable: Bool
    let issue: TrackAvailabilityIssue?
    var id: String { item.trackID }
}

struct ResolvedTopTracksSelection: Sendable {
    let rows: [ResolvedTopTrack]
    let playableQueue: [Track]
    var availableCount: Int { playableQueue.count }
    var totalCount: Int { rows.count }

    func availabilityLabel(isOnline: Bool) -> String {
        if isOnline {
            return "Доступно \(availableCount) из \(totalCount)"
        }
        return "Без сети · доступно \(availableCount) из \(totalCount)"
    }
}

struct MonthlyRecapTrack: Identifiable, Equatable, Sendable {
    let id: String
    let rank: Int
    let title: String
    let artist: String
    let seconds: Int
}

struct MonthlyRecapData: Equatable, Sendable {
    let month: String
    let monthTitle: String
    let timezone: String
    let totalSeconds: Int
    let activeDays: Int
    let daysInMonth: Int
    let bestDay: ListeningDay?
    let topTracks: [MonthlyRecapTrack]
    let topArtist: ListeningArtistItem?

    var isEmpty: Bool { totalSeconds == 0 && activeDays == 0 }
}
