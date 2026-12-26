import Foundation

// MARK: - Pure Swift Models & Analytics (Cross-Platform Testable)

/// Supports both plain JSONDecoder and decoders configured with convertFromSnakeCase.
private struct StatisticsCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private extension KeyedDecodingContainer where Key == StatisticsCodingKey {
    func statField<T: Decodable>(_ type: T.Type, _ camel: String, _ snake: String) throws -> T {
        let camelKey = StatisticsCodingKey(camel)
        return try contains(camelKey) ? decode(type, forKey: camelKey) : decode(type, forKey: StatisticsCodingKey(snake))
    }

    func statOptionalField<T: Decodable>(_ type: T.Type, _ camel: String, _ snake: String) throws -> T? {
        let camelKey = StatisticsCodingKey(camel)
        if contains(camelKey) {
            return try decodeIfPresent(type, forKey: camelKey)
        }
        return try decodeIfPresent(type, forKey: StatisticsCodingKey(snake))
    }
}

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

    /// 0 = Monday, ..., 6 = Sunday.
    var weekdayMondayZero: Int {
        let weekday = Self.gregorianUTC.component(.weekday, from: utcDate) // 1 = Sun, 2 = Mon, ..., 7 = Sat
        return (weekday + 5) % 7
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

    var matchingComparisonWindow: StatisticsComparisonWindow? {
        switch self {
        case .week: return .week
        case .month: return .month
        case .quarter: return .quarter
        case .all: return nil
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

    var rollingPeriod: StatisticsRollingPeriod? {
        if case .rolling(let period) = self { return period }
        return nil
    }

    func requestPath(timeZoneID: String) -> String {
        var components = URLComponents()
        switch self {
        case .rolling(let period):
            components.queryItems = [
                URLQueryItem(name: "days", value: period.rawValue),
                URLQueryItem(name: "tz", value: timeZoneID),
            ]
        case .calendarMonth(let month):
            components.queryItems = [
                URLQueryItem(name: "month", value: month),
                URLQueryItem(name: "tz", value: timeZoneID),
            ]
        }
        let query = (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
        return "/api/listening/statistics?" + query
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
        let values = try decoder.container(keyedBy: StatisticsCodingKey.self)
        trackID = try values.statField(String.self, "trackId", "track_id")
        count = try values.decode(Int.self, forKey: StatisticsCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: StatisticsCodingKey("seconds"))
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
        let values = try decoder.container(keyedBy: StatisticsCodingKey.self)
        artistID = try values.statField(String.self, "artistId", "artist_id")
        artist = try values.decode(String.self, forKey: StatisticsCodingKey("artist"))
        count = try values.decode(Int.self, forKey: StatisticsCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: StatisticsCodingKey("seconds"))
        trackCount = try values.statField(Int.self, "trackCount", "track_count")
        sampleTrackID = try values.statOptionalField(String.self, "sampleTrackId", "sample_track_id")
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
        let values = try decoder.container(keyedBy: StatisticsCodingKey.self)
        count = try values.decode(Int.self, forKey: StatisticsCodingKey("count"))
        seconds = try values.decode(Int.self, forKey: StatisticsCodingKey("seconds"))
        trackCount = try values.statField(Int.self, "trackCount", "track_count")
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
        let values = try decoder.container(keyedBy: StatisticsCodingKey.self)
        totals = try values.decode(ListeningTotals.self, forKey: StatisticsCodingKey("totals"))
        daily = try values.decode([ListeningDay].self, forKey: StatisticsCodingKey("daily"))
        topTracks = try values.statField([ListeningTrackItem].self, "topTracks", "top_tracks")
        month = try values.decodeIfPresent(String.self, forKey: StatisticsCodingKey("month"))
        timezone = try values.decodeIfPresent(String.self, forKey: StatisticsCodingKey("timezone"))
        today = try values.decodeIfPresent(String.self, forKey: StatisticsCodingKey("today"))
        firstEventDate = try values.statOptionalField(String.self, "firstEventDate", "first_event_date")
        hourly = try values.decodeIfPresent([ListeningHour].self, forKey: StatisticsCodingKey("hourly"))
        hourlyMethod = try values.statOptionalField(String.self, "hourlyMethod", "hourly_method")
        topArtists = try values.statOptionalField([ListeningArtistItem].self, "topArtists", "top_artists")
        unmatchedArtists = try values.statOptionalField(
            ListeningUnmatchedArtists.self, "unmatchedArtists", "unmatched_artists"
        )
    }

    var resolvedTimeZoneID: String { timezone ?? "UTC" }
    var isLegacyUTCOnly: Bool { timezone == nil }

    func matches(_ selection: StatisticsSelection) -> Bool {
        switch selection {
        case .rolling:
            return month == nil
        case .calendarMonth(let requested):
            return month == requested
        }
    }
}

enum StatisticsComparisonWindow: Int, CaseIterable, Identifiable, Sendable {
    case week = 7
    case month = 30
    case quarter = 90

    var id: Int { rawValue }
    var shortLabel: String { "\(rawValue) дн." }
}

struct PeriodComparisonResult: Equatable, Sendable {
    let windowDays: Int
    let currentStart: CivilDate
    let currentEnd: CivilDate
    let previousStart: CivilDate
    let previousEnd: CivilDate
    let currentSeconds: Int
    let previousSeconds: Int
    let deltaSeconds: Int
    /// Nil when `previousSeconds == 0` so zero-baseline comparisons never render percentages.
    let percentChange: Int?
}

enum PeriodComparisonStatus: Equatable, Sendable {
    case ready(PeriodComparisonResult)
    case insufficientHistory(requiredDays: Int, availableCompletedDays: Int)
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

struct ActivityMetrics: Equatable, Sendable {
    let totalSeconds: Int
    let totalIntervals: Int
    let activeDays: Int
    let observedDays: Int
    let bestDay: ListeningDay?
    let currentStreak: Int
    let longestStreak: Int
    let averageSecondsPerActiveDay: Int?

    var isEmpty: Bool { activeDays == 0 }
}

enum HeatmapCellKind: Equatable, Sendable {
    case padding
    case beforeHistory
    case future
    case inactive
    case active(level: Int)
}

struct HeatmapCell: Identifiable, Equatable, Sendable {
    let id: String
    let date: CivilDate?
    let count: Int
    let seconds: Int
    let kind: HeatmapCellKind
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

enum StatisticsAnalytics {
    static func effectiveToday(
        for response: ListeningStatisticsResponse,
        fallbackNow: Date = Date()
    ) -> CivilDate {
        if let todayStr = response.today, let parsed = CivilDate(iso: todayStr) {
            return parsed
        }
        if response.month == nil, let lastDate = response.daily.last.flatMap({ CivilDate(iso: $0.date) }) {
            return lastDate
        }
        let tz = TimeZone(identifier: response.resolvedTimeZoneID) ?? TimeZone(secondsFromGMT: 0)!
        return CivilDate.today(in: tz, now: fallbackNow)
    }

    /// Determines the first day with listening events.
    /// Uses `first_event_date` from the 4B server when available, falling back to
    /// the first active day in `days=all` for backward compatibility with 4A servers.
    static func historyStartDate(
        primary: ListeningStatisticsResponse,
        allStats: ListeningStatisticsResponse?,
        primaryIsAll: Bool = false
    ) -> CivilDate? {
        if let first = primary.firstEventDate, let parsed = CivilDate(iso: first) {
            return parsed
        }
        if let first = allStats?.firstEventDate, let parsed = CivilDate(iso: first) {
            return parsed
        }
        let sourceDaily: [ListeningDay]?
        if let allDaily = allStats?.daily {
            sourceDaily = allDaily
        } else if primaryIsAll {
            sourceDaily = primary.daily
        } else {
            sourceDaily = nil
        }
        guard let days = sourceDaily else { return nil }
        return days
            .filter { $0.seconds > 0 || $0.count > 0 }
            .compactMap { CivilDate(iso: $0.date) }
            .min()
    }

    static func resolveTopTracks(
        _ items: [ListeningTrackItem],
        limit: Int?,
        libraryLookup: (String) -> Track?,
        offlineLookup: (String) -> Track?,
        offlineIDs: Set<String>,
        isOnline: Bool
    ) -> ResolvedTopTracksSelection {
        let slice = limit.map { Array(items.prefix($0)) } ?? items
        var rows: [ResolvedTopTrack] = []
        var playableQueue: [Track] = []
        rows.reserveCapacity(slice.count)

        for item in slice {
            let libTrack = libraryLookup(item.trackID)
            let offTrack = offlineLookup(item.trackID)
            let isOffline = offlineIDs.contains(item.trackID)
            let resolved = libTrack ?? offTrack

            let isPlayable: Bool
            let issue: TrackAvailabilityIssue?

            if isOffline, let track = resolved {
                isPlayable = true
                issue = nil
                playableQueue.append(track)
            } else if resolved == nil {
                isPlayable = false
                issue = .missingFromLibrary
            } else if !isOnline {
                isPlayable = false
                issue = .offlineNotDownloaded
            } else if let track = resolved {
                if track.downloaded {
                    isPlayable = true
                    issue = nil
                    playableQueue.append(track)
                } else if track.availability == "unavailable" {
                    isPlayable = false
                    issue = .unavailableOnServer
                } else {
                    isPlayable = true
                    issue = nil
                    playableQueue.append(track)
                }
            } else {
                isPlayable = false
                issue = .missingFromLibrary
            }

            rows.append(
                ResolvedTopTrack(
                    item: item,
                    track: resolved,
                    isOffline: isOffline,
                    isPlayable: isPlayable,
                    issue: issue
                )
            )
        }
        return ResolvedTopTracksSelection(rows: rows, playableQueue: playableQueue)
    }

    static func computeActivityMetrics(
        daily: [ListeningDay],
        historyStart: CivilDate?,
        today: CivilDate
    ) -> ActivityMetrics {
        var totalSeconds = 0
        var totalIntervals = 0
        var activeDays = 0
        var observedDays = 0
        var bestDay: ListeningDay?
        var activeDates: Set<CivilDate> = []
        var parsedDays: [(CivilDate, ListeningDay)] = []
        parsedDays.reserveCapacity(daily.count)

        for day in daily {
            guard let civil = CivilDate(iso: day.date) else { continue }
            parsedDays.append((civil, day))
            if civil <= today, let start = historyStart, civil >= start {
                observedDays += 1
            }
            if day.seconds > 0 {
                totalSeconds += day.seconds
                totalIntervals += day.count
                activeDays += 1
                activeDates.insert(civil)
                if let currentBest = bestDay {
                    if day.seconds > currentBest.seconds ||
                        (day.seconds == currentBest.seconds && day.count > currentBest.count) ||
                        (day.seconds == currentBest.seconds && day.count == currentBest.count && day.date > currentBest.date) {
                        bestDay = day
                    }
                } else {
                    bestDay = day
                }
            } else {
                totalIntervals += day.count
            }
        }

        let sortedActive = activeDates.sorted()
        var longestStreak = 0
        var run = 0
        var previous: CivilDate?
        for date in sortedActive {
            if let prev = previous, prev.addingDays(1) == date {
                run += 1
            } else {
                run = 1
            }
            if run > longestStreak { longestStreak = run }
            previous = date
        }

        let currentStreak: Int
        let maxPeriodDate = parsedDays.map(\.0).max()
        let includesRecent = maxPeriodDate.map { $0 >= today.addingDays(-1) } ?? false
        if includesRecent {
            var cursor = activeDates.contains(today) ? today : today.addingDays(-1)
            var count = 0
            while activeDates.contains(cursor) {
                count += 1
                cursor = cursor.addingDays(-1)
            }
            currentStreak = count
        } else {
            currentStreak = 0
        }

        let average = activeDays > 0 ? Int((Double(totalSeconds) / Double(activeDays)).rounded()) : nil

        return ActivityMetrics(
            totalSeconds: totalSeconds,
            totalIntervals: totalIntervals,
            activeDays: activeDays,
            observedDays: observedDays,
            bestDay: bestDay,
            currentStreak: currentStreak,
            longestStreak: longestStreak,
            averageSecondsPerActiveDay: average
        )
    }

    static func intensityLevel(seconds: Int, peakSeconds: Int) -> Int {
        guard seconds > 0 else { return 0 }
        let peak = max(1, peakSeconds)
        let ratio = Double(seconds) / Double(peak)
        if ratio <= 0.25 { return 1 }
        if ratio <= 0.50 { return 2 }
        if ratio <= 0.75 { return 3 }
        return 4
    }

    static func classifyCell(
        date: CivilDate,
        day: ListeningDay?,
        historyStart: CivilDate?,
        today: CivilDate,
        peakSeconds: Int
    ) -> HeatmapCell {
        let seconds = day?.seconds ?? 0
        let count = day?.count ?? 0
        let kind: HeatmapCellKind
        if date > today {
            kind = .future
        } else if seconds > 0 {
            kind = .active(level: intensityLevel(seconds: seconds, peakSeconds: peakSeconds))
        } else if let start = historyStart, date >= start {
            kind = .inactive
        } else {
            kind = .beforeHistory
        }
        return HeatmapCell(id: date.isoString, date: date, count: count, seconds: seconds, kind: kind)
    }

    /// Builds Monday-first calendar week rows for a single calendar month or compact rolling window.
    static func buildCalendarRows(
        daily: [ListeningDay],
        historyStart: CivilDate?,
        today: CivilDate
    ) -> [[HeatmapCell]] {
        var lookup: [CivilDate: ListeningDay] = [:]
        var dates: [CivilDate] = []
        var peak = 0
        for day in daily {
            guard let civil = CivilDate(iso: day.date) else { continue }
            lookup[civil] = day
            dates.append(civil)
            if day.seconds > peak { peak = day.seconds }
        }
        guard let first = dates.min(), let last = dates.max() else { return [] }
        let leadingPad = first.weekdayMondayZero
        let totalSpan = first.days(to: last) + 1
        var flat: [HeatmapCell] = []
        flat.reserveCapacity(leadingPad + totalSpan + 6)
        for index in 0..<leadingPad {
            flat.append(HeatmapCell(id: "pad-lead-\(index)", date: nil, count: 0, seconds: 0, kind: .padding))
        }
        for offset in 0..<totalSpan {
            let date = first.addingDays(offset)
            flat.append(classifyCell(date: date, day: lookup[date], historyStart: historyStart, today: today, peakSeconds: peak))
        }
        var trailing = 0
        while flat.count % 7 != 0 {
            flat.append(HeatmapCell(id: "pad-trail-\(trailing)", date: nil, count: 0, seconds: 0, kind: .padding))
            trailing += 1
        }
        var rows: [[HeatmapCell]] = []
        var index = 0
        while index < flat.count {
            rows.append(Array(flat[index..<min(index + 7, flat.count)]))
            index += 7
        }
        return rows
    }

    /// Compares two adjacent completed windows of `window.rawValue` days from a single `days=all` response.
    /// Today is strictly excluded from both windows. Requires at least `2 * window.rawValue` completed days
    /// starting at `historyStartDate`.
    static func compareCompletedPeriods(
        allStats: ListeningStatisticsResponse,
        window: StatisticsComparisonWindow,
        fallbackNow: Date = Date()
    ) -> PeriodComparisonStatus {
        let today = effectiveToday(for: allStats, fallbackNow: fallbackNow)
        let w = window.rawValue
        let required = 2 * w
        guard let historyStart = historyStartDate(primary: allStats, allStats: allStats, primaryIsAll: true) else {
            return .insufficientHistory(requiredDays: required, availableCompletedDays: 0)
        }
        let yesterday = today.addingDays(-1)
        let currentStart = today.addingDays(-w)
        let previousEnd = today.addingDays(-w - 1)
        let previousStart = today.addingDays(-required)
        let availableCompleted = max(0, historyStart.days(to: today))

        guard historyStart <= previousStart, availableCompleted >= required else {
            return .insufficientHistory(requiredDays: required, availableCompletedDays: availableCompleted)
        }

        var currentSeconds = 0
        var previousSeconds = 0
        for day in allStats.daily {
            guard let civil = CivilDate(iso: day.date) else { continue }
            if civil >= currentStart && civil <= yesterday {
                currentSeconds += day.seconds
            } else if civil >= previousStart && civil <= previousEnd {
                previousSeconds += day.seconds
            }
        }

        let delta = currentSeconds - previousSeconds
        let percentChange: Int?
        if previousSeconds == 0 {
            percentChange = nil
        } else {
            percentChange = Int((Double(delta) * 100.0 / Double(previousSeconds)).rounded())
        }

        return .ready(
            PeriodComparisonResult(
                windowDays: w,
                currentStart: currentStart,
                currentEnd: yesterday,
                previousStart: previousStart,
                previousEnd: previousEnd,
                currentSeconds: currentSeconds,
                previousSeconds: previousSeconds,
                deltaSeconds: delta,
                percentChange: percentChange
            )
        )
    }

    static func buildMonthlyRecap(
        month: String,
        response: ListeningStatisticsResponse,
        libraryLookup: (String) -> Track?,
        offlineLookup: (String) -> Track?,
        fallbackNow: Date = Date()
    ) -> MonthlyRecapData {
        let parsed = CivilDate.parseMonth(month)
        let daysInMonth = parsed.map { CivilDate.daysInMonth(year: $0.year, month: $0.month) } ?? response.daily.count
        let today = effectiveToday(for: response, fallbackNow: fallbackNow)
        let historyStart = historyStartDate(primary: response, allStats: nil)
        let metrics = computeActivityMetrics(daily: response.daily, historyStart: historyStart, today: today)
        let topTracks: [MonthlyRecapTrack] = response.topTracks.prefix(3).enumerated().map { idx, item in
            let track = libraryLookup(item.trackID) ?? offlineLookup(item.trackID)
            return MonthlyRecapTrack(
                id: item.trackID,
                rank: idx + 1,
                title: track?.title ?? "Трек #\(item.trackID)",
                artist: track?.artist ?? "",
                seconds: item.seconds
            )
        }
        return MonthlyRecapData(
            month: month,
            monthTitle: StatisticsFormatting.monthTitle(month),
            timezone: response.resolvedTimeZoneID,
            totalSeconds: response.totals.seconds,
            activeDays: metrics.activeDays,
            daysInMonth: daysInMonth,
            bestDay: metrics.bestDay,
            topTracks: topTracks,
            topArtist: response.topArtists?.first
        )
    }
}

enum StatisticsFormatting {
    private static let monthNamesNominative = [
        "Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
        "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь",
    ]
    private static let monthNamesGenitive = [
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря",
    ]
    private static let monthNamesShort = [
        "янв", "фев", "мар", "апр", "мая", "июн",
        "июл", "авг", "сен", "окт", "ноя", "дек",
    ]

    static let weekdayHeaders = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        return formatter
    }()

    static func compactDuration(_ seconds: Int) -> String {
        let value = max(0, seconds)
        if value < 60 { return "\(value) с" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes) мин" }
        let hours = minutes / 60
        let rem = minutes % 60
        if rem == 0 { return "\(hours) ч" }
        return "\(hours) ч \(rem) мин"
    }

    /// Formats a delta when the baseline period is 0: strictly in minutes (or seconds if < 60s), never with %.
    static func signedZeroBaselineDelta(_ deltaSeconds: Int) -> String {
        if deltaSeconds == 0 { return "0 мин" }
        let sign = deltaSeconds > 0 ? "+" : "−"
        let absSeconds = abs(deltaSeconds)
        if absSeconds < 60 {
            return "\(sign)\(absSeconds) с"
        }
        let minutes = Int((Double(absSeconds) / 60.0).rounded())
        let formatted = integerFormatter.string(from: NSNumber(value: minutes)) ?? String(minutes)
        return "\(sign)\(formatted) мин"
    }

    static func comparisonDeltaText(_ comparison: PeriodComparisonResult) -> String {
        guard let pct = comparison.percentChange else {
            return signedZeroBaselineDelta(comparison.deltaSeconds)
        }
        if comparison.deltaSeconds == 0 {
            return "0 мин (0%)"
        }
        let sign = comparison.deltaSeconds > 0 ? "+" : "−"
        let pctSign = pct > 0 ? "+" : (pct < 0 ? "−" : "")
        return "\(sign)\(compactDuration(abs(comparison.deltaSeconds))) (\(pctSign)\(abs(pct))%)"
    }

    private static func plural(_ value: Int, one: String, few: String, many: String) -> String {
        let count = max(0, value)
        let formatted = integerFormatter.string(from: NSNumber(value: count)) ?? String(count)
        let mod10 = count % 10
        let mod100 = count % 100
        let word: String
        if mod10 == 1 && mod100 != 11 {
            word = one
        } else if (2...4).contains(mod10) && !(12...14).contains(mod100) {
            word = few
        } else {
            word = many
        }
        return "\(formatted) \(word)"
    }

    static func tracksCount(_ value: Int) -> String {
        plural(value, one: "трек", few: "трека", many: "треков")
    }

    static func daysCount(_ value: Int) -> String {
        plural(value, one: "день", few: "дня", many: "дней")
    }

    static func intervalsCount(_ value: Int) -> String {
        plural(value, one: "интервал", few: "интервала", many: "интервалов")
    }

    static func dayShort(_ date: CivilDate) -> String {
        "\(date.day) \(monthNamesShort[date.month - 1])"
    }

    static func dayShort(_ iso: String) -> String {
        guard let civil = CivilDate(iso: iso) else { return iso }
        return dayShort(civil)
    }

    static func dayFull(_ date: CivilDate) -> String {
        "\(date.day) \(monthNamesGenitive[date.month - 1])"
    }

    static func dayFull(_ iso: String) -> String {
        guard let civil = CivilDate(iso: iso) else { return iso }
        return dayFull(civil)
    }

    static func dayFullWithYear(_ date: CivilDate) -> String {
        "\(date.day) \(monthNamesGenitive[date.month - 1]) \(date.year)"
    }

    static func dateRange(_ start: CivilDate, _ end: CivilDate) -> String {
        if start.year != end.year {
            return "\(dayShort(start)) \(start.year) – \(dayShort(end)) \(end.year)"
        }
        return "\(dayShort(start)) – \(dayShort(end))"
    }

    static func monthTitle(_ yearMonth: String) -> String {
        guard let parsed = CivilDate.parseMonth(yearMonth) else { return yearMonth }
        return "\(monthNamesNominative[parsed.month - 1]) \(parsed.year)"
    }

    static func hourRange(_ hour: Int) -> String {
        let clamped = min(23, max(0, hour))
        let next = (clamped + 1) % 24
        return String(format: "%02d:00–%02d:00", clamped, next)
    }
}

// MARK: - iOS UI, Caching, Network Awareness & Export

#if canImport(UIKit)
import Network
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

private func statisticsErrorMessage(_ error: Error) -> String {
    if error is DecodingError {
        return "Сервер вернул данные в неожиданном формате."
    }
    let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? "Неизвестная ошибка." : description
}

/// Observes device network reachability so offline playback availability considers
/// local cached copies without waiting for a failed request.
@MainActor
private final class StatisticsNetworkMonitor: ObservableObject {
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "LostCloud.stats.network", qos: .utility)

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

/// Caches statistics per (server, period-or-month, timeZone) in memory and on disk.
@MainActor
private final class StatisticsDiskCache {
    static let shared = StatisticsDiskCache()
    private var memory: [StatisticsCacheKey: ListeningStatisticsResponse] = [:]
    private let folder: URL
    private let diskQueue = DispatchQueue(label: "LostCloud.stats.disk.v2", qos: .utility)

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("LostCloudStatsV2", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var excluded = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }

    private func fileURL(for key: StatisticsCacheKey) -> URL {
        folder.appendingPathComponent(key.diskFilename)
    }

    func cached(for key: StatisticsCacheKey) -> ListeningStatisticsResponse? {
        if let hit = memory[key] { return hit }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ListeningStatisticsResponse.self, from: data) else {
            return nil
        }
        memory[key] = decoded
        return decoded
    }

    func store(_ stats: ListeningStatisticsResponse, for key: StatisticsCacheKey) {
        memory[key] = stats
        let url = fileURL(for: key)
        diskQueue.async {
            if let data = try? JSONEncoder().encode(stats) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}

private struct StatisticsNumericTransition: ViewModifier {
    let reduceMotion: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *), !reduceMotion {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

private struct MonthlyRecapPresentation: Identifiable, Equatable {
    let id = UUID()
    let initialMonth: String
}

private struct ShareImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

@MainActor
struct StatisticsScreen: View {
    @EnvironmentObject private var listening: ListeningTracker
    @ObservedObject var store: LibraryStore
    let player: PlayerStore

    @StateObject private var network = StatisticsNetworkMonitor()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sizeCategory) private var sizeCategory
    @Namespace private var tabNamespace

    @State private var selection: StatisticsSelection = .rolling(.all)
    @State private var timeZoneID: String = TimeZone.current.identifier
    @State private var showAdditions = false

    @State private var loadedKey: StatisticsCacheKey?
    @State private var statistics: ListeningStatisticsResponse?
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()

    @State private var loadedAllKey: StatisticsCacheKey?
    @State private var allStatistics: ListeningStatisticsResponse?
    @State private var allLoading = false
    @State private var allError: String?
    @State private var allRequestID = UUID()

    @State private var comparisonWindow: StatisticsComparisonWindow = .week
    @State private var selectedDay = 0
    @State private var inspectingListening = false
    @State private var selectedHeatmapDate: CivilDate?
    @State private var selectedHour: Int?
    @State private var showAllTopTracks = false
    @State private var showAllTopArtists = false

    @State private var offlineTracksByID: [String: Track] = [:]
    @State private var artistSheetTrack: Track?
    @State private var monthlyRecapSheet: MonthlyRecapPresentation?

    @State private var selectedAddition = 0
    @State private var inspectingAdditions = false
    @State private var additions: [ListeningDay] = []

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var cardBackground: Color {
        dark ? Color(red: 24/255, green: 24/255, blue: 27/255) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var cardBorder: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    private var currentKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: selection, timeZoneID: timeZoneID)
    }

    private var allKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: .rolling(.all), timeZoneID: timeZoneID)
    }

    private var effectiveAllStatistics: ListeningStatisticsResponse? {
        if selection == .rolling(.all), loadedKey == currentKey, let statistics {
            return statistics
        }
        if loadedAllKey == allKey {
            return allStatistics
        }
        return nil
    }

    private var availableMonths: [String] {
        let tz = TimeZone(identifier: statistics?.resolvedTimeZoneID ?? timeZoneID) ?? .current
        let today = statistics.map { StatisticsAnalytics.effectiveToday(for: $0) }
            ?? effectiveAllStatistics.map { StatisticsAnalytics.effectiveToday(for: $0) }
            ?? CivilDate.today(in: tz)
        let first = statistics.flatMap {
            StatisticsAnalytics.historyStartDate(
                primary: $0,
                allStats: effectiveAllStatistics,
                primaryIsAll: selection == .rolling(.all)
            )
        } ?? effectiveAllStatistics.flatMap {
            StatisticsAnalytics.historyStartDate(primary: $0, allStats: $0, primaryIsAll: true)
        }
        return CivilDate.monthsDescending(from: first ?? today, through: today)
    }

    private var defaultRecapMonth: String {
        if let activeMonth = selection.monthString {
            return activeMonth
        }
        return availableMonths.first ?? CivilDate.today(in: TimeZone(identifier: timeZoneID) ?? .current).yearMonth
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                tabSwitcher
                if showAdditions {
                    additionsContent
                } else {
                    listeningContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .screenCanvas()
        .navigationTitle("Статистика")
        .onAppear {
            syncOfflineTracks(player.offlineTracks)
        }
        .onReceive(player.$offlineTracks) { tracks in
            syncOfflineTracks(tracks)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            let currentTZ = TimeZone.current.identifier
            if currentTZ != timeZoneID {
                timeZoneID = currentTZ
            }
        }
        .onChange(of: store.serverURL) { _ in
            resetStateForServerChange()
        }
        .task(id: store.tracks) {
            let tracks = store.tracks
            let server = store.serverURL
            let work = Task.detached(priority: .userInitiated) { Self.makeAdditions(tracks) }
            let days = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, store.serverURL == server else { return }
            additions = days
            selectedAddition = max(0, days.count - 1)
            inspectingAdditions = false
        }
        .onChange(of: showAdditions) { shown in
            if shown {
                selectedAddition = max(0, additions.count - 1)
                inspectingAdditions = false
            } else {
                inspectingListening = false
            }
        }
        .onChange(of: selection) { next in
            inspectingListening = false
            selectedHeatmapDate = nil
            selectedHour = nil
            showAllTopTracks = false
            showAllTopArtists = false
            if let matchingWindow = next.rollingPeriod?.matchingComparisonWindow {
                comparisonWindow = matchingWindow
            }
        }
        .refreshable { await refreshVisibleTab() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if #unavailable(iOS 16) {
                    Button { Task { await refreshVisibleTab() } } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .task(id: currentKey) {
            await activateSelection(for: currentKey)
        }
        .sheet(item: $artistSheetTrack) { track in
            NavigationView {
                ArtistScreen(track: track, library: store, player: player)
            }
            .navigationViewStyle(.stack)
        }
        .sheet(item: $monthlyRecapSheet) { presentation in
            StatisticsMonthlyRecapSheet(
                store: store,
                player: player,
                listening: listening,
                offlineTracksByID: offlineTracksByID,
                timeZoneID: timeZoneID,
                initialMonth: presentation.initialMonth,
                availableMonths: availableMonths
            )
        }
    }

    private func syncOfflineTracks(_ tracks: [Track]) {
        offlineTracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func resetStateForServerChange() {
        requestID = UUID()
        allRequestID = UUID()
        loadedKey = nil
        statistics = nil
        loading = false
        error = nil
        loadedAllKey = nil
        allStatistics = nil
        allLoading = false
        allError = nil
        additions = []
        selectedDay = 0
        inspectingListening = false
        selectedHeatmapDate = nil
        selectedHour = nil
        showAllTopTracks = false
        showAllTopArtists = false
        artistSheetTrack = nil
        monthlyRecapSheet = nil
    }

    private func activateSelection(for key: StatisticsCacheKey) async {
        // Hydrate `all` cache first for history start and comparison.
        let companionAllKey = StatisticsCacheKey(server: key.server, selection: .rolling(.all), timeZoneID: key.timeZoneID)
        if loadedAllKey != companionAllKey {
            if let cachedAll = StatisticsDiskCache.shared.cached(for: companionAllKey) {
                loadedAllKey = companionAllKey
                allStatistics = cachedAll
                allError = nil
            } else {
                loadedAllKey = nil
                allStatistics = nil
                allError = nil
            }
        }

        if loadedKey == key, statistics != nil {
            if key.selection != .rolling(.all) && effectiveAllStatistics == nil {
                await loadAllCompanion(for: companionAllKey)
            }
            return
        }

        if let cached = StatisticsDiskCache.shared.cached(for: key) {
            loadedKey = key
            statistics = cached
            selectedDay = max(0, cached.daily.count - 1)
            inspectingListening = false
            selectedHeatmapDate = nil
            selectedHour = nil
            error = nil
            if key.selection == .rolling(.all) {
                loadedAllKey = companionAllKey
                allStatistics = cached
                allError = nil
            } else if effectiveAllStatistics == nil {
                await loadAllCompanion(for: companionAllKey)
            }
            return
        }

        loadedKey = nil
        statistics = nil
        selectedDay = 0
        inspectingListening = false
        selectedHeatmapDate = nil
        selectedHour = nil
        await loadCurrent(for: key, alsoLoadAll: key.selection != .rolling(.all) && effectiveAllStatistics == nil)
    }

    // MARK: - Top Switcher & Period Picker

    private var tabSwitcher: some View {
        HStack(spacing: 0) {
            tabButton(title: "Прослушивания", selected: !showAdditions) {
                if reduceMotion {
                    showAdditions = false
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        showAdditions = false
                    }
                }
            }
            tabButton(title: "Добавления", selected: showAdditions) {
                if reduceMotion {
                    showAdditions = true
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        showAdditions = true
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Раздел статистики")
    }

    private func tabButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .medium : .regular))
                .foregroundColor(selected ? primaryText : (dark ? Color(white: 0.60) : .secondary))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 40)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(dark ? Color(red: 43/255, green: 43/255, blue: 43/255) : Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: dark ? .clear : Color.black.opacity(0.06), radius: 3, y: 1)
                            .matchedGeometryEffect(id: "statsActiveTab", in: tabNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var periodControlsRow: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 10) {
                    periodMenu
                    monthlyRecapButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    periodMenu
                    Spacer(minLength: 8)
                    monthlyRecapButton
                }
            }
        }
    }

    private var periodMenu: some View {
        Menu {
            Section("Периоды") {
                ForEach(StatisticsRollingPeriod.allCases.reversed()) { value in
                    Button {
                        selection = .rolling(value)
                    } label: {
                        if selection == .rolling(value) {
                            Label(value.label, systemImage: "checkmark")
                        } else {
                            Text(value.label)
                        }
                    }
                }
            }
            if !availableMonths.isEmpty {
                Section("Календарный месяц") {
                    ForEach(availableMonths.prefix(12), id: \.self) { ym in
                        Button {
                            selection = .calendarMonth(ym)
                        } label: {
                            if selection == .calendarMonth(ym) {
                                Label(StatisticsFormatting.monthTitle(ym), systemImage: "checkmark")
                            } else {
                                Text(StatisticsFormatting.monthTitle(ym))
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(selection.displaySubtitle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.75)
            }
            .font(.subheadline)
            .foregroundColor(secondaryText)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Период: \(selection.displaySubtitle)")
    }

    private var monthlyRecapButton: some View {
        Button {
            monthlyRecapSheet = MonthlyRecapPresentation(initialMonth: defaultRecapMonth)
        } label: {
            Label("Итоги месяца", systemImage: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundColor(libraryAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(libraryAccent.opacity(dark ? 0.16 : 0.12))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Открыть итоги месяца и экспорт карточки")
    }

    // MARK: - Listening Content

    @ViewBuilder
    private var listeningContent: some View {
        if loading && statistics == nil {
            VStack(alignment: .leading, spacing: 18) {
                periodControlsRow
                HStack {
                    Spacer()
                    ProgressView("Загружаем статистику…")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                    Spacer()
                }
                .padding(.vertical, 48)
            }
        } else if let error = error, statistics == nil {
            VStack(alignment: .leading, spacing: 14) {
                periodControlsRow
                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.red)
                Button("Повторить") {
                    Task { await retryCurrent() }
                }
                .font(.subheadline.weight(.medium))
            }
        } else if let statistics = statistics {
            let today = StatisticsAnalytics.effectiveToday(for: statistics)
            let historyStart = StatisticsAnalytics.historyStartDate(
                primary: statistics,
                allStats: effectiveAllStatistics,
                primaryIsAll: selection == .rolling(.all)
            )
            let metrics = StatisticsAnalytics.computeActivityMetrics(
                daily: statistics.daily,
                historyStart: historyStart,
                today: today
            )

            if let error = error {
                HStack(alignment: .top, spacing: 10) {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.red)
                    Spacer(minLength: 8)
                    Button("Повторить") {
                        Task { await retryCurrent() }
                    }
                    .font(.footnote.weight(.semibold))
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.red.opacity(dark ? 0.14 : 0.08))
                )
            }

            if !statistics.matches(selection) {
                VStack(alignment: .leading, spacing: 10) {
                    periodControlsRow
                    Text("Этот сервер не поддерживает запрос по календарному месяцу. Обновите сервер или выберите период в днях.")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                    Button("Вернуться к «Всё время»") {
                        selection = .rolling(.all)
                    }
                    .font(.subheadline.weight(.medium))
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(cardBorder, lineWidth: 1)
                )
            } else if statistics.totals.count == 0 && statistics.totals.seconds == 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text("0 с")
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .foregroundColor(primaryText)
                    periodControlsRow
                    Text(
                        selection.monthString != nil
                            ? "В выбранном месяце нет записей прослушиваний."
                            : "Здесь появятся треки, которые ты послушаешь в LostCloud."
                    )
                    .font(.subheadline)
                    .foregroundColor(secondaryText)
                    .padding(.top, 8)
                }

                StatisticsActivitySection(
                    daily: statistics.daily,
                    metrics: metrics,
                    historyStart: historyStart,
                    today: today,
                    timezoneLabel: statistics.resolvedTimeZoneID,
                    isCalendarMonth: selection.monthString != nil,
                    selectedDate: $selectedHeatmapDate
                )

                // Still allow comparing completed periods from `all` when a rolling window is empty.
                if selection.monthString == nil {
                    comparisonSection
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(StatisticsFormatting.compactDuration(statistics.totals.seconds))
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundColor(primaryText)
                        .modifier(StatisticsNumericTransition(reduceMotion: reduceMotion))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: statistics.totals.seconds)
                    periodControlsRow
                    HStack(spacing: 8) {
                        Text(StatisticsFormatting.intervalsCount(statistics.totals.count))
                        Text("·")
                        Text(statistics.resolvedTimeZoneID)
                    }
                    .font(.caption)
                    .foregroundColor(secondaryText)
                }

                if !statistics.daily.isEmpty {
                    StatisticsAreaChart(
                        days: statistics.daily,
                        selectedIndex: $selectedDay,
                        inspecting: $inspectingListening,
                        additions: false,
                        height: 230
                    )
                }

                if !statistics.topTracks.isEmpty {
                    StatisticsTopTracksSection(
                        items: statistics.topTracks,
                        showAll: $showAllTopTracks,
                        store: store,
                        player: player,
                        rowState: player.rowState,
                        offlineTracksByID: offlineTracksByID,
                        isOnline: network.isOnline
                    )
                }

                StatisticsActivitySection(
                    daily: statistics.daily,
                    metrics: metrics,
                    historyStart: historyStart,
                    today: today,
                    timezoneLabel: statistics.resolvedTimeZoneID,
                    isCalendarMonth: selection.monthString != nil,
                    selectedDate: $selectedHeatmapDate
                )

                if selection.monthString == nil {
                    comparisonSection
                }

                if let topArtists = statistics.topArtists,
                   !topArtists.isEmpty || (statistics.unmatchedArtists?.seconds ?? 0) > 0 {
                    StatisticsTopArtistsSection(
                        artists: topArtists,
                        unmatched: statistics.unmatchedArtists,
                        showAll: $showAllTopArtists,
                        store: store,
                        onOpenArtist: { track in artistSheetTrack = track }
                    )
                }

                if let hourly = statistics.hourly, hourly.contains(where: { $0.seconds > 0 }) {
                    StatisticsHourlySection(
                        hourly: hourly,
                        timezoneLabel: statistics.resolvedTimeZoneID,
                        selectedHour: $selectedHour
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var comparisonSection: some View {
        StatisticsComparisonSection(
            window: $comparisonWindow,
            allowWindowPicker: selection == .rolling(.all),
            allStatistics: effectiveAllStatistics,
            loading: allLoading,
            error: allError,
            onRetry: {
                Task {
                    await listening.flush()
                    await loadAllCompanion(for: allKey)
                }
            }
        )
    }

    // MARK: - Additions Content

    @ViewBuilder
    private var additionsContent: some View {
        if additions.isEmpty {
            Text("Пока нет треков с датой добавления.")
                .font(.subheadline)
                .foregroundColor(secondaryText)
                .padding(.top, 8)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("За всё время")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                    Spacer()
                    if !store.tracks.isEmpty {
                        Text(StatisticsFormatting.tracksCount(store.tracks.count))
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(secondaryText.opacity(0.8))
                    }
                }
                StatisticsAreaChart(
                    days: additions,
                    selectedIndex: $selectedAddition,
                    inspecting: $inspectingAdditions,
                    additions: true,
                    height: 310
                )
            }
        }
    }

    // MARK: - Loading & Refresh

    private func refreshVisibleTab() async {
        if showAdditions {
            await store.refresh()
        } else {
            let key = currentKey
            await listening.flush()
            guard !Task.isCancelled, !showAdditions, key == currentKey else { return }
            await loadCurrent(for: key, alsoLoadAll: key.selection != .rolling(.all))
        }
    }

    private func retryCurrent() async {
        let key = currentKey
        await listening.flush()
        guard !Task.isCancelled, key == currentKey else { return }
        await loadCurrent(for: key, alsoLoadAll: key.selection != .rolling(.all) && effectiveAllStatistics == nil)
    }

    private func loadCurrent(for key: StatisticsCacheKey, alsoLoadAll: Bool) async {
        let currentID = UUID()
        requestID = currentID
        loading = true
        error = nil
        defer {
            if requestID == currentID { loading = false }
        }

        let companionKey = StatisticsCacheKey(server: key.server, selection: .rolling(.all), timeZoneID: key.timeZoneID)
        async let companionTask: Void = fetchAllCompanionIfNeeded(alsoLoadAll, key: companionKey)

        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let response: ListeningStatisticsResponse = try await store.request(path)
            guard requestID == currentID, key == currentKey, !Task.isCancelled else {
                await companionTask
                return
            }
            if response.matches(key.selection) {
                StatisticsDiskCache.shared.store(response, for: key)
            }
            loadedKey = key
            statistics = response
            selectedDay = max(0, response.daily.count - 1)
            inspectingListening = false
            if key.selection == .rolling(.all) {
                loadedAllKey = companionKey
                allStatistics = response
                allError = nil
            }
        } catch {
            guard requestID == currentID, key == currentKey, !Task.isCancelled else {
                await companionTask
                return
            }
            // Keep existing statistics if they belong to the same server/selection/timezone.
            if loadedKey != key {
                statistics = nil
            }
            self.error = "Не удалось загрузить статистику: \(statisticsErrorMessage(error))"
        }
        await companionTask
    }

    private func fetchAllCompanionIfNeeded(_ needed: Bool, key: StatisticsCacheKey) async {
        guard needed else { return }
        await loadAllCompanion(for: key)
    }

    private func loadAllCompanion(for key: StatisticsCacheKey) async {
        let id = UUID()
        allRequestID = id
        allLoading = true
        allError = nil
        defer {
            if allRequestID == id { allLoading = false }
        }
        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let response: ListeningStatisticsResponse = try await store.request(path)
            guard allRequestID == id, key.server == store.serverURL, key.timeZoneID == timeZoneID, !Task.isCancelled else {
                return
            }
            StatisticsDiskCache.shared.store(response, for: key)
            loadedAllKey = key
            allStatistics = response
        } catch {
            guard allRequestID == id, key.server == store.serverURL, key.timeZoneID == timeZoneID, !Task.isCancelled else {
                return
            }
            if loadedAllKey != key {
                allStatistics = nil
            }
            allError = "Не удалось загрузить историю для сравнения: \(statisticsErrorMessage(error))"
        }
    }

    nonisolated private static func makeAdditions(_ tracks: [Track]) -> [ListeningDay] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date()
        var counts: [Date: Int] = [:]
        for track in tracks {
            if Task.isCancelled { return [] }
            guard let text = track.addedAt, let date = iso.date(from: text) ?? plain.date(from: text), date <= now else { continue }
            counts[calendar.startOfDay(for: date), default: 0] += 1
        }
        guard let first = counts.keys.min() else { return [] }
        let today = calendar.startOfDay(for: now)
        let number = min(36_525, max(1, (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        var days: [ListeningDay] = []
        days.reserveCapacity(number)
        for offset in (1 - number)...0 {
            if Task.isCancelled { return [] }
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let day = calendar.startOfDay(for: date)
            days.append(ListeningDay(date: format.string(from: day), count: 0, seconds: counts[day] ?? 0))
        }
        return days
    }
}

// MARK: - Top Tracks Section (4A.1)

@MainActor
private struct StatisticsTopTracksSection: View {
    let items: [ListeningTrackItem]
    @Binding var showAll: Bool
    @ObservedObject var store: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    let offlineTracksByID: [String: Track]
    let isOnline: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    private var resolved: ResolvedTopTracksSelection {
        StatisticsAnalytics.resolveTopTracks(
            items,
            limit: showAll ? nil : 5,
            libraryLookup: { store.track(withID: $0) },
            offlineLookup: { offlineTracksByID[$0] },
            offlineIDs: rowState.offlineIDs,
            isOnline: isOnline
        )
    }

    var body: some View {
        let selection = resolved
        let queue = selection.playableQueue

        VStack(alignment: .leading, spacing: 10) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) {
                    headerLabels(selection: selection)
                    actionButtons(selection: selection, queue: queue)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    headerLabels(selection: selection)
                    Spacer(minLength: 8)
                    playTopButton(queue: queue)
                }
            }

            VStack(spacing: 2) {
                ForEach(selection.rows) { row in
                    StatisticsTopTrackRow(
                        row: row,
                        queue: queue,
                        store: store,
                        player: player,
                        rowState: rowState
                    )
                }
            }

            if !sizeCategory.isAccessibilityCategory && items.count > 5 {
                showAllButton
            }
        }
        .padding(.top, 4)
    }

    private func headerLabels(selection: ResolvedTopTracksSelection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Топ \(selection.totalCount)")
                .font(.headline)
                .foregroundColor(primaryText)
            Text(selection.availabilityLabel(isOnline: isOnline))
                .font(.caption)
                .foregroundColor(selection.availableCount == 0 ? .red : secondaryText)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func actionButtons(selection: ResolvedTopTracksSelection, queue: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            playTopButton(queue: queue)
            if items.count > 5 {
                showAllButton
            }
        }
    }

    private func playTopButton(queue: [Track]) -> some View {
        Button {
            guard let first = queue.first else { return }
            player.play(first, within: queue, using: store)
        } label: {
            Label("Слушать топ", systemImage: "play.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(queue.isEmpty ? Color.secondary.opacity(0.35) : libraryAccent)
                )
        }
        .buttonStyle(.plain)
        .disabled(queue.isEmpty)
        .accessibilityHint(
            queue.isEmpty
                ? "Нет доступных треков для воспроизведения"
                : "Создаёт новую очередь из \(StatisticsFormatting.tracksCount(queue.count))"
        )
    }

    private var showAllButton: some View {
        Button {
            showAll.toggle()
        } label: {
            Text(showAll ? "Свернуть до 5" : "Показать все (\(items.count))")
                .font(.subheadline.weight(.medium))
                .foregroundColor(libraryAccent)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private struct StatisticsTopTrackRow: View {
    let row: ResolvedTopTrack
    let queue: [Track]
    let store: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    var body: some View {
        let track = row.track
        let isCurrent = track.map {
            rowState.currentID == $0.id && (rowState.currentServer == nil || rowState.currentServer == store.serverURL)
        } ?? false
        let phase = isCurrent ? rowState.phase : .idle
        let isPlaying = isCurrent && (phase == .playing || rowState.isPlaying)

        Button {
            guard let track, row.isPlayable else { return }
            player.activate(track, within: queue, using: store)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if !row.isPlayable {
                        Image(systemName: "slash.circle")
                    } else if isCurrent && phase == .loading && rowState.showsLoadingIndicator {
                        ProgressView()
                            .scaleEffect(0.75)
                    } else if isCurrent && phase == .failed {
                        Image(systemName: "arrow.clockwise")
                    } else if isCurrent && phase == .playing {
                        Image(systemName: "waveform")
                    } else if isCurrent && phase == .paused {
                        Image(systemName: "pause")
                    } else {
                        Image(systemName: isPlaying ? "pause" : "play")
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(
                    isCurrent ? libraryAccent : (dark ? Color(red: 190/255, green: 191/255, blue: 196/255) : .secondary)
                )
                .frame(width: 22, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "Трек недоступен")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isCurrent ? libraryAccent : primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        if let artist = track?.artist, !artist.isEmpty {
                            Text(artist)
                                .lineLimit(1)
                        }
                        if row.isOffline {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .accessibilityLabel("На устройстве")
                        }
                        if let issue = row.issue {
                            Text("· \(issue.label)")
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(secondaryText)
                }
                Spacer(minLength: 8)
                Text(StatisticsFormatting.compactDuration(row.item.seconds))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(secondaryText)
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? Color.primary.opacity(dark ? 0.08 : 0.05) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .disabled(!row.isPlayable)
        .opacity(row.isPlayable ? 1 : 0.52)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText(isPlaying: isPlaying))
    }

    private func accessibilityLabelText(isPlaying: Bool) -> String {
        let title = row.track?.title ?? "Трек недоступен"
        let artist = row.track?.artist ?? ""
        let duration = StatisticsFormatting.compactDuration(row.item.seconds)
        if !row.isPlayable {
            let reason = row.issue?.label ?? "Недоступен"
            return [title, artist, reason, duration].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let state = isPlaying ? "Воспроизводится" : "Воспроизвести"
        return [state, title, artist, duration].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: - Activity Calendar Heatmap & Metrics (4A.2 + 4B)

private struct StatisticsActivitySection: View {
    let daily: [ListeningDay]
    let metrics: ActivityMetrics
    let historyStart: CivilDate?
    let today: CivilDate
    let timezoneLabel: String
    let isCalendarMonth: Bool
    @Binding var selectedDate: CivilDate?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var cardBackground: Color {
        dark ? Color(red: 24/255, green: 24/255, blue: 27/255) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var cardBorder: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    private var rows: [[HeatmapCell]] {
        StatisticsAnalytics.buildCalendarRows(daily: daily, historyStart: historyStart, today: today)
    }

    private var useCompactColumns: Bool {
        !isCalendarMonth && rows.count > 6
    }

    private var selectedCell: HeatmapCell? {
        let allCells = rows.flatMap { $0 }.filter { $0.date != nil }
        if let target = selectedDate, let hit = allCells.first(where: { $0.date == target }) {
            return hit
        }
        return allCells.last(where: { cell in
            if case .active = cell.kind { return true }
            return false
        }) ?? allCells.last(where: { $0.kind != .future }) ?? allCells.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Календарь активности")
                    .font(.headline)
                    .foregroundColor(primaryText)
                Spacer(minLength: 4)
                Text(timezoneLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(dark ? 0.10 : 0.06))
                    )
                    .accessibilityLabel("Часовой пояс календаря: \(timezoneLabel)")
            }

            if metrics.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Нет активных дней")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(primaryText)
                    Text("После первых прослушиваний здесь появятся календарь, лучший день, серия и среднее время.")
                        .font(.caption)
                        .foregroundColor(secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(cardBorder, lineWidth: 1)
                )
            } else {
                metricsGrid
                heatmapCard
            }
        }
    }

    @ViewBuilder
    private var metricsGrid: some View {
        let bestTitle: String = metrics.bestDay.map { StatisticsFormatting.compactDuration($0.seconds) } ?? "—"
        let bestSub: String = metrics.bestDay.map { StatisticsFormatting.dayShort($0.date) } ?? "Нет данных"
        let streakValue: String = isCalendarMonth
            ? StatisticsFormatting.daysCount(metrics.longestStreak)
            : StatisticsFormatting.daysCount(metrics.currentStreak > 0 ? metrics.currentStreak : metrics.longestStreak)
        let streakTitle: String = (!isCalendarMonth && metrics.currentStreak > 0) ? "Текущая серия" : "Лучшая серия"
        let streakSub: String = {
            if !isCalendarMonth && metrics.currentStreak > 0 && metrics.longestStreak > metrics.currentStreak {
                return "Рекорд: \(StatisticsFormatting.daysCount(metrics.longestStreak))"
            }
            return "Активных: \(metrics.activeDays)"
        }()
        let avgValue: String = metrics.averageSecondsPerActiveDay.map { StatisticsFormatting.compactDuration($0) } ?? "—"

        if sizeCategory.isAccessibilityCategory {
            VStack(spacing: 8) {
                metricTile(title: "Лучший день", value: bestTitle, subtitle: bestSub)
                metricTile(title: streakTitle, value: streakValue, subtitle: streakSub)
                metricTile(title: "В среднем за активный день", value: avgValue, subtitle: StatisticsFormatting.daysCount(metrics.activeDays))
            }
        } else {
            HStack(spacing: 8) {
                metricTile(title: "Лучший день", value: bestTitle, subtitle: bestSub)
                metricTile(title: streakTitle, value: streakValue, subtitle: streakSub)
                metricTile(title: "За активный день", value: avgValue, subtitle: StatisticsFormatting.daysCount(metrics.activeDays))
            }
        }
    }

    private func metricTile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(secondaryText)
                .lineLimit(2)
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundColor(primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundColor(secondaryText)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(cardBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }

    private var heatmapCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if useCompactColumns {
                horizontalWeeksHeatmap
            } else {
                calendarRowsHeatmap
            }

            if let cell = selectedCell, let date = cell.date {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(StatisticsFormatting.dayFullWithYear(date))
                        .font(.caption.weight(.semibold))
                        .foregroundColor(primaryText)
                    Spacer(minLength: 4)
                    Text(cellStatusText(cell))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(secondaryText)
                }
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
            }

            heatmapLegend
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(cardBorder, lineWidth: 1)
        )
    }

    private var calendarRowsHeatmap: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(StatisticsFormatting.weekdayHeaders, id: \.self) { label in
                    Text(label)
                        .font(.caption2)
                        .foregroundColor(secondaryText)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 6) {
                    ForEach(week) { cell in
                        heatmapTile(cell: cell, showDayNumber: isCalendarMonth && !sizeCategory.isAccessibilityCategory)
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
        }
    }

    private var horizontalWeeksHeatmap: some View {
        let cellSize: CGFloat = sizeCategory.isAccessibilityCategory ? 20 : 15
        let spacing: CGFloat = 4
        return HStack(alignment: .top, spacing: 6) {
            VStack(spacing: spacing) {
                ForEach(0..<7, id: \.self) { rowIdx in
                    Text(rowIdx % 2 == 0 ? StatisticsFormatting.weekdayHeaders[rowIdx] : "")
                        .font(.system(size: 10))
                        .foregroundColor(secondaryText)
                        .frame(width: 18, height: cellSize, alignment: .leading)
                        .accessibilityHidden(true)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: spacing) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { colIndex, week in
                            VStack(spacing: spacing) {
                                ForEach(week) { cell in
                                    heatmapTile(cell: cell, showDayNumber: false)
                                        .frame(width: cellSize, height: cellSize)
                                }
                            }
                            .id(colIndex == rows.count - 1 ? "latestWeek" : "week-\(colIndex)")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onAppear {
                    proxy.scrollTo("latestWeek", anchor: .trailing)
                }
                .onChange(of: daily.count) { _ in
                    proxy.scrollTo("latestWeek", anchor: .trailing)
                }
            }
        }
    }

    @ViewBuilder
    private func heatmapTile(cell: HeatmapCell, showDayNumber: Bool) -> some View {
        if cell.kind == .padding {
            Color.clear
                .accessibilityHidden(true)
        } else {
            let isSelected = cell.date != nil && selectedCell?.date == cell.date
            Button {
                selectedDate = cell.date
            } label: {
                ZStack {
                    cellFillView(for: cell.kind)
                    if showDayNumber, let day = cell.date?.day {
                        Text("\(day)")
                            .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                            .monospacedDigit()
                            .foregroundColor(dayNumberColor(for: cell.kind))
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: showDayNumber ? 7 : 3.5, style: .continuous)
                        .stroke(isSelected ? primaryText : Color.clear, lineWidth: isSelected ? 1.5 : 0)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cell.date.map { StatisticsFormatting.dayFullWithYear($0) } ?? "")
            .accessibilityValue(cellStatusText(cell))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func cellFillView(for kind: HeatmapCellKind) -> some View {
        let radius: CGFloat = useCompactColumns ? 3.5 : 7
        switch kind {
        case .padding:
            Color.clear
        case .beforeHistory:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    secondaryText.opacity(dark ? 0.35 : 0.30),
                    style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])
                )
        case .future:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.03 : 0.025))
        case .inactive:
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.10 : 0.07))
        case .active(let level):
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(accentFill(for: level))
        }
    }

    private func accentFill(for level: Int) -> Color {
        switch level {
        case 1: return libraryAccent.opacity(dark ? 0.35 : 0.28)
        case 2: return libraryAccent.opacity(dark ? 0.56 : 0.50)
        case 3: return libraryAccent.opacity(dark ? 0.78 : 0.74)
        default: return libraryAccent
        }
    }

    private func dayNumberColor(for kind: HeatmapCellKind) -> Color {
        switch kind {
        case .active(let level) where level >= 3:
            return .white
        case .beforeHistory, .future:
            return secondaryText.opacity(0.6)
        default:
            return primaryText
        }
    }

    private func cellStatusText(_ cell: HeatmapCell) -> String {
        switch cell.kind {
        case .padding:
            return ""
        case .beforeHistory:
            return "До начала наблюдений"
        case .future:
            return "Будущая дата"
        case .inactive:
            return "Нет прослушиваний"
        case .active:
            return "\(StatisticsFormatting.compactDuration(cell.seconds)) · \(StatisticsFormatting.intervalsCount(cell.count))"
        }
    }

    private var heatmapLegend: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 6) {
                    legendPreHistory
                    legendScale
                }
            } else {
                HStack(spacing: 12) {
                    legendPreHistory
                    Spacer(minLength: 4)
                    legendScale
                }
            }
        }
        .font(.caption2)
        .foregroundColor(secondaryText)
    }

    private var legendPreHistory: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(
                    secondaryText.opacity(dark ? 0.45 : 0.35),
                    style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])
                )
                .frame(width: 11, height: 11)
            Text("До наблюдений")
        }
    }

    private var legendScale: some View {
        HStack(spacing: 4) {
            Text("0")
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.10 : 0.07))
                .frame(width: 11, height: 11)
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(accentFill(for: level))
                    .frame(width: 11, height: 11)
            }
            Text("Макс")
        }
    }
}

// MARK: - Adjacent Completed-Period Comparison (4A.3)

private struct StatisticsComparisonSection: View {
    @Binding var window: StatisticsComparisonWindow
    let allowWindowPicker: Bool
    let allStatistics: ListeningStatisticsResponse?
    let loading: Bool
    let error: String?
    let onRetry: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var cardBackground: Color {
        dark ? Color(red: 24/255, green: 24/255, blue: 27/255) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var cardBorder: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) {
                    titleHeader
                    if allowWindowPicker { windowPicker }
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    titleHeader
                    Spacer(minLength: 4)
                    if allowWindowPicker { windowPicker }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                if loading && allStatistics == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Загружаем историю для сравнения…")
                            .font(.caption)
                            .foregroundColor(secondaryText)
                    }
                } else if let error = error, allStatistics == nil {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                    Button("Повторить", action: onRetry)
                        .font(.caption.weight(.semibold))
                } else if let allStats = allStatistics {
                    let status = StatisticsAnalytics.compareCompletedPeriods(allStats: allStats, window: window)
                    switch status {
                    case .insufficientHistory(let required, let available):
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Недостаточно истории")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(primaryText)
                            Text("Для сравнения двух периодов по \(StatisticsFormatting.daysCount(window.rawValue)) нужно минимум \(StatisticsFormatting.daysCount(required)) завершённой истории (доступно \(available)).")
                                .font(.caption)
                                .foregroundColor(secondaryText)
                        }
                    case .ready(let comparison):
                        readyComparisonContent(comparison)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
    }

    private var titleHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Сравнение периодов")
                .font(.headline)
                .foregroundColor(primaryText)
            Text("Завершённые дни · без сегодняшнего дня")
                .font(.caption)
                .foregroundColor(secondaryText)
        }
    }

    private var windowPicker: some View {
        Picker("Окно сравнения", selection: $window) {
            ForEach(StatisticsComparisonWindow.allCases) { item in
                Text(item.shortLabel).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 190)
        .accessibilityLabel("Длина сравниваемых периодов")
    }

    @ViewBuilder
    private func readyComparisonContent(_ comparison: PeriodComparisonResult) -> some View {
        let deltaColor: Color = comparison.deltaSeconds > 0
            ? .green
            : (comparison.deltaSeconds < 0 ? secondaryText : primaryText)

        VStack(alignment: .leading, spacing: 4) {
            Text(StatisticsFormatting.comparisonDeltaText(comparison))
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundColor(deltaColor)
            if comparison.previousSeconds == 0 {
                Text("В предыдущем периоде прослушиваний не было — разница указана без процентов.")
                    .font(.caption2)
                    .foregroundColor(secondaryText)
            }
        }

        if sizeCategory.isAccessibilityCategory {
            VStack(spacing: 8) {
                periodRangeTile(
                    label: "Текущий период",
                    range: StatisticsFormatting.dateRange(comparison.currentStart, comparison.currentEnd),
                    seconds: comparison.currentSeconds,
                    highlighted: true
                )
                periodRangeTile(
                    label: "Предыдущий период",
                    range: StatisticsFormatting.dateRange(comparison.previousStart, comparison.previousEnd),
                    seconds: comparison.previousSeconds,
                    highlighted: false
                )
            }
        } else {
            HStack(spacing: 10) {
                periodRangeTile(
                    label: "Текущий",
                    range: StatisticsFormatting.dateRange(comparison.currentStart, comparison.currentEnd),
                    seconds: comparison.currentSeconds,
                    highlighted: true
                )
                periodRangeTile(
                    label: "Предыдущий",
                    range: StatisticsFormatting.dateRange(comparison.previousStart, comparison.previousEnd),
                    seconds: comparison.previousSeconds,
                    highlighted: false
                )
            }
        }
    }

    private func periodRangeTile(label: String, range: String, seconds: Int, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(highlighted ? libraryAccent : secondaryText)
            Text(StatisticsFormatting.compactDuration(seconds))
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundColor(primaryText)
            Text(range)
                .font(.caption2)
                .foregroundColor(secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(dark ? 0.05 : 0.035))
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Top Artists Section (4B)

@MainActor
private struct StatisticsTopArtistsSection: View {
    let artists: [ListeningArtistItem]
    let unmatched: ListeningUnmatchedArtists?
    @Binding var showAll: Bool
    @ObservedObject var store: LibraryStore
    let onOpenArtist: (Track) -> Void

    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    private var visibleArtists: [ListeningArtistItem] {
        showAll ? artists : Array(artists.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Топ исполнителей")
                    .font(.headline)
                    .foregroundColor(primaryText)
                Spacer()
                if artists.count > 5 {
                    Button {
                        showAll.toggle()
                    } label: {
                        Text(showAll ? "Свернуть" : "Все (\(artists.count))")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(libraryAccent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 2) {
                ForEach(Array(visibleArtists.enumerated()), id: \.element.id) { index, item in
                    let sampleTrack = item.sampleTrackID.flatMap { store.track(withID: $0) }
                    artistRow(rank: index + 1, item: item, sampleTrack: sampleTrack)
                }
            }

            if let unmatched = unmatched, unmatched.seconds > 0 || unmatched.count > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "questionmark.circle")
                        .font(.caption)
                        .foregroundColor(secondaryText)
                    Text("Неопознанные записи: \(StatisticsFormatting.tracksCount(unmatched.trackCount))")
                        .font(.caption)
                        .foregroundColor(secondaryText)
                    Spacer(minLength: 4)
                    Text(StatisticsFormatting.compactDuration(unmatched.seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(secondaryText)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func artistRow(rank: Int, item: ListeningArtistItem, sampleTrack: Track?) -> some View {
        let content = HStack(spacing: 12) {
            Text("\(rank)")
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundColor(rank == 1 ? libraryAccent : secondaryText)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.artist)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(StatisticsFormatting.tracksCount(item.trackCount))
                    .font(.caption)
                    .foregroundColor(secondaryText)
            }
            Spacer(minLength: 8)
            Text(StatisticsFormatting.compactDuration(item.seconds))
                .font(.caption.monospacedDigit())
                .foregroundColor(secondaryText)
            if sampleTrack != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(secondaryText.opacity(0.65))
            }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        if let sampleTrack {
            Button {
                onOpenArtist(sampleTrack)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(rank). \(item.artist), \(StatisticsFormatting.tracksCount(item.trackCount)), \(StatisticsFormatting.compactDuration(item.seconds))")
            .accessibilityHint("Открыть страницу исполнителя")
        } else {
            content
                .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Hourly Activity Chart (4B)

private struct StatisticsHourlySection: View {
    let hourly: [ListeningHour]
    let timezoneLabel: String
    @Binding var selectedHour: Int?

    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var cardBackground: Color {
        dark ? Color(red: 24/255, green: 24/255, blue: 27/255) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    private var cardBorder: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    private var normalizedHours: [ListeningHour] {
        var map: [Int: ListeningHour] = [:]
        for item in hourly where (0..<24).contains(item.hour) {
            map[item.hour] = item
        }
        return (0..<24).map { hour in
            map[hour] ?? ListeningHour(hour: hour, count: 0, seconds: 0)
        }
    }

    private var peakHour: ListeningHour {
        normalizedHours.max { a, b in
            if a.seconds != b.seconds { return a.seconds < b.seconds }
            return a.hour > b.hour
        } ?? ListeningHour(hour: 0, count: 0, seconds: 0)
    }

    private var inspectedHour: ListeningHour {
        let hours = normalizedHours
        if let chosen = selectedHour, (0..<24).contains(chosen) {
            return hours[chosen]
        }
        return peakHour
    }

    var body: some View {
        let hours = normalizedHours
        let peak = max(1, peakHour.seconds)
        let inspected = inspectedHour

        VStack(alignment: .leading, spacing: 10) {
            Text("Активность по часам")
                .font(.headline)
                .foregroundColor(primaryText)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(StatisticsFormatting.hourRange(inspected.hour))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(primaryText)
                    Spacer(minLength: 8)
                    Text("\(StatisticsFormatting.compactDuration(inspected.seconds)) · \(StatisticsFormatting.intervalsCount(inspected.count))")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(secondaryText)
                }

                GeometryReader { geo in
                    let barAreaHeight = max(20, geo.size.height - 4)
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(hours) { item in
                            let ratio = CGFloat(item.seconds) / CGFloat(peak)
                            let barHeight = item.seconds > 0 ? max(4, barAreaHeight * ratio) : 2
                            let isInspected = item.hour == inspected.hour
                            let isPeak = item.hour == peakHour.hour && item.seconds > 0
                            Button {
                                selectedHour = item.hour
                            } label: {
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(
                                            isInspected
                                                ? libraryAccent
                                                : (isPeak
                                                    ? libraryAccent.opacity(0.75)
                                                    : (item.seconds > 0
                                                        ? primaryText.opacity(dark ? 0.42 : 0.32)
                                                        : Color.primary.opacity(dark ? 0.10 : 0.08)))
                                        )
                                        .frame(height: barHeight)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 88)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("График активности по часам")
                .accessibilityValue(
                    "\(StatisticsFormatting.hourRange(inspected.hour)), \(StatisticsFormatting.compactDuration(inspected.seconds)), \(StatisticsFormatting.intervalsCount(inspected.count))"
                )
                .accessibilityAdjustableAction { direction in
                    let current = selectedHour ?? peakHour.hour
                    switch direction {
                    case .increment:
                        selectedHour = min(23, current + 1)
                    case .decrement:
                        selectedHour = max(0, current - 1)
                    @unknown default:
                        break
                    }
                }

                HStack {
                    Text("00")
                    Spacer()
                    Text("06")
                    Spacer()
                    Text("12")
                    Spacer()
                    Text("18")
                    Spacer()
                    Text("23")
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(secondaryText)
                .accessibilityHidden(true)

                Text("Способ подсчёта: по часу начала интервала (\(timezoneLabel)). Вся длительность относится к часу старта без разбивки на границе часов.")
                    .font(.caption2)
                    .foregroundColor(secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
        }
    }
}

// MARK: - Monthly Recap Preview & UIGraphicsImageRenderer Export (4C)

@MainActor
private struct StatisticsMonthlyRecapSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    @ObservedObject var store: LibraryStore
    let player: PlayerStore
    let listening: ListeningTracker
    let offlineTracksByID: [String: Track]
    let timeZoneID: String
    let initialMonth: String
    let availableMonths: [String]

    @State private var selectedMonth: String
    @State private var loadedMonthKey: StatisticsCacheKey?
    @State private var response: ListeningStatisticsResponse?
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()
    @State private var shareItem: ShareImageItem?
    @State private var initialServer: URL

    init(
        store: LibraryStore,
        player: PlayerStore,
        listening: ListeningTracker,
        offlineTracksByID: [String: Track],
        timeZoneID: String,
        initialMonth: String,
        availableMonths: [String]
    ) {
        _store = ObservedObject(wrappedValue: store)
        self.player = player
        self.listening = listening
        self.offlineTracksByID = offlineTracksByID
        self.timeZoneID = timeZoneID
        self.initialMonth = initialMonth
        self.availableMonths = availableMonths
        _selectedMonth = State(initialValue: initialMonth)
        _initialServer = State(initialValue: store.serverURL)
    }

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    private var currentMonthKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: .calendarMonth(selectedMonth), timeZoneID: timeZoneID)
    }

    private var latestAllowedMonth: String {
        availableMonths.first ?? CivilDate.today(in: TimeZone(identifier: timeZoneID) ?? .current).yearMonth
    }

    private var earliestAllowedMonth: String? {
        availableMonths.last
    }

    private var canGoPrevious: Bool {
        guard let prev = CivilDate.adjacentMonth(selectedMonth, delta: -1) else { return false }
        if let earliest = earliestAllowedMonth {
            return prev >= earliest
        }
        return true
    }

    private var canGoNext: Bool {
        guard let next = CivilDate.adjacentMonth(selectedMonth, delta: 1) else { return false }
        return next <= latestAllowedMonth
    }

    private var recap: MonthlyRecapData? {
        guard let response, response.matches(.calendarMonth(selectedMonth)) else { return nil }
        return StatisticsAnalytics.buildMonthlyRecap(
            month: selectedMonth,
            response: response,
            libraryLookup: { store.track(withID: $0) },
            offlineLookup: { offlineTracksByID[$0] }
        )
    }

    var body: some View {
        NavigationView {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    monthNavigator

                    if loading && response == nil {
                        HStack {
                            Spacer()
                            ProgressView("Готовим карточку месяца…")
                                .font(.subheadline)
                                .foregroundColor(secondaryText)
                            Spacer()
                        }
                        .padding(.vertical, 56)
                    } else if let error = error, response == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error)
                                .font(.subheadline)
                                .foregroundColor(.red)
                            Button("Повторить") {
                                Task {
                                    await listening.flush()
                                    await loadMonth(for: currentMonthKey)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    } else if let response = response, !response.matches(.calendarMonth(selectedMonth)) {
                        Text("Этот сервер не поддерживает итоги по календарному месяцу. Обновите сервер, чтобы сформировать карточку месяца.")
                            .font(.subheadline)
                            .foregroundColor(secondaryText)
                            .padding(.vertical, 24)
                    } else if let recap = recap {
                        if let error = error {
                            HStack {
                                Text(error).font(.footnote).foregroundColor(.red)
                                Spacer()
                                Button("Повторить") {
                                    Task {
                                        await listening.flush()
                                        await loadMonth(for: currentMonthKey)
                                    }
                                }
                                .font(.footnote.weight(.semibold))
                            }
                        }

                        StatisticsMonthlyRecapPreviewCard(recap: recap)

                        if recap.isEmpty {
                            Text("В этом месяце нет прослушиваний — карточка для отправки недоступна.")
                                .font(.footnote)
                                .foregroundColor(secondaryText)
                        } else {
                            Button {
                                let rendered = StatisticsShareCardRenderer.render(recap: recap, dark: dark)
                                shareItem = ShareImageItem(image: rendered)
                            } label: {
                                Label("Поделиться карточкой", systemImage: "square.and.arrow.up")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(libraryAccent)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .screenCanvas()
            .navigationTitle("Итоги месяца")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await listening.flush()
                await loadMonth(for: currentMonthKey)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if #unavailable(iOS 16) {
                        Button {
                            Task {
                                await listening.flush()
                                await loadMonth(for: currentMonthKey)
                            }
                        } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onChange(of: store.serverURL) { next in
            if next != initialServer {
                dismiss()
            }
        }
        .task(id: currentMonthKey) {
            if let cached = StatisticsDiskCache.shared.cached(for: currentMonthKey) {
                loadedMonthKey = currentMonthKey
                response = cached
                error = nil
                return
            }
            loadedMonthKey = nil
            response = nil
            await listening.flush()
            guard !Task.isCancelled else { return }
            await loadMonth(for: currentMonthKey)
        }
        .sheet(item: $shareItem) { item in
            StatisticsShareSheet(items: [item.image])
        }
    }

    private var monthNavigator: some View {
        HStack(spacing: 12) {
            Button {
                if let prev = CivilDate.adjacentMonth(selectedMonth, delta: -1) {
                    selectedMonth = prev
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(!canGoPrevious)
            .accessibilityLabel("Предыдущий месяц")

            Spacer(minLength: 4)

            Menu {
                ForEach(availableMonths.isEmpty ? [selectedMonth] : availableMonths, id: \.self) { ym in
                    Button {
                        selectedMonth = ym
                    } label: {
                        if ym == selectedMonth {
                            Label(StatisticsFormatting.monthTitle(ym), systemImage: "checkmark")
                        } else {
                            Text(StatisticsFormatting.monthTitle(ym))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(StatisticsFormatting.monthTitle(selectedMonth))
                        .font(.headline)
                        .foregroundColor(primaryText)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(secondaryText)
                }
            }
            .accessibilityLabel("Выбрать месяц: \(StatisticsFormatting.monthTitle(selectedMonth))")

            Spacer(minLength: 4)

            Button {
                if let next = CivilDate.adjacentMonth(selectedMonth, delta: 1) {
                    selectedMonth = next
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(!canGoNext)
            .accessibilityLabel("Следующий месяц")
        }
    }

    private func loadMonth(for key: StatisticsCacheKey) async {
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer {
            if requestID == id { loading = false }
        }
        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let fetched: ListeningStatisticsResponse = try await store.request(path)
            guard requestID == id, key == currentMonthKey, !Task.isCancelled else { return }
            if fetched.matches(key.selection) {
                StatisticsDiskCache.shared.store(fetched, for: key)
            }
            loadedMonthKey = key
            response = fetched
        } catch {
            guard requestID == id, key == currentMonthKey, !Task.isCancelled else { return }
            if loadedMonthKey != key {
                response = nil
            }
            self.error = "Не удалось загрузить итоги месяца: \(statisticsErrorMessage(error))"
        }
    }
}

private struct StatisticsMonthlyRecapPreviewCard: View {
    let recap: MonthlyRecapData
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 245/255, green: 245/255, blue: 247/255) : Color(red: 20/255, green: 20/255, blue: 24/255) }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 184/255) : Color(red: 92/255, green: 94/255, blue: 102/255) }
    private var tileFill: Color { dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("LOSTCLOUD")
                    .font(.caption2.weight(.bold))
                    .tracking(1.5)
                    .foregroundColor(libraryAccent)
                Spacer()
                Text(recap.timezone)
                    .font(.caption2)
                    .foregroundColor(secondaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(recap.monthTitle)
                    .font(.title2.weight(.bold))
                    .foregroundColor(primaryText)
                Text(StatisticsFormatting.compactDuration(recap.totalSeconds))
                    .font(.system(size: 40, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundColor(primaryText)
                Text("время прослушивания")
                    .font(.caption)
                    .foregroundColor(secondaryText)
            }

            let bestText = recap.bestDay.map {
                "\(StatisticsFormatting.dayShort($0.date)) · \(StatisticsFormatting.compactDuration($0.seconds))"
            } ?? "—"

            if sizeCategory.isAccessibilityCategory {
                VStack(spacing: 8) {
                    previewStat(title: "Активные дни", value: "\(recap.activeDays) из \(recap.daysInMonth)")
                    previewStat(title: "Лучший день", value: bestText)
                }
            } else {
                HStack(spacing: 10) {
                    previewStat(title: "Активные дни", value: "\(recap.activeDays) из \(recap.daysInMonth)")
                    previewStat(title: "Лучший день", value: bestText)
                }
            }

            if !recap.topTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("ТОП-3 ТРЕКА")
                        .font(.caption2.weight(.bold))
                        .tracking(1.1)
                        .foregroundColor(secondaryText)
                    ForEach(recap.topTracks) { track in
                        HStack(spacing: 10) {
                            Text("\(track.rank)")
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundColor(track.rank == 1 ? libraryAccent : secondaryText)
                                .frame(width: 18, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(primaryText)
                                    .lineLimit(2)
                                if !track.artist.isEmpty {
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(secondaryText)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 6)
                            Text(StatisticsFormatting.compactDuration(track.seconds))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(secondaryText)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(tileFill)
                        )
                    }
                }
            }

            if let topArtist = recap.topArtist {
                HStack(spacing: 8) {
                    Text("Главный исполнитель:")
                        .font(.caption)
                        .foregroundColor(secondaryText)
                    Text(topArtist.artist)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(StatisticsFormatting.compactDuration(topArtist.seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(libraryAccent)
                }
                .padding(.top, 2)
            }
        }
        .padding(20)
        .background(
            ZStack {
                LinearGradient(
                    colors: dark
                        ? [Color(red: 22/255, green: 20/255, blue: 24/255), Color(red: 11/255, green: 11/255, blue: 13/255)]
                        : [Color(red: 255/255, green: 251/255, blue: 248/255), Color(red: 245/255, green: 244/255, blue: 247/255)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [libraryAccent.opacity(dark ? 0.24 : 0.14), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 240
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    private func previewStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(secondaryText)
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundColor(primaryText)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tileFill)
        )
    }
}

/// Renders a crisp 1080x1350 monthly recap card using UIGraphicsImageRenderer (iOS 15.4+).
private enum StatisticsShareCardRenderer {
    static func render(recap: MonthlyRecapData, dark: Bool) -> UIImage {
        let size = CGSize(width: 1080, height: 1350)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let accent = UIColor(red: 0.92, green: 0.35, blue: 0.21, alpha: 1.0)
        let bgTop = dark
            ? UIColor(red: 22/255, green: 20/255, blue: 25/255, alpha: 1)
            : UIColor(red: 255/255, green: 250/255, blue: 246/255, alpha: 1)
        let bgBottom = dark
            ? UIColor(red: 10/255, green: 10/255, blue: 12/255, alpha: 1)
            : UIColor(red: 242/255, green: 241/255, blue: 246/255, alpha: 1)
        let primary = dark
            ? UIColor(red: 245/255, green: 245/255, blue: 247/255, alpha: 1)
            : UIColor(red: 20/255, green: 20/255, blue: 24/255, alpha: 1)
        let secondary = dark
            ? UIColor(red: 170/255, green: 172/255, blue: 180/255, alpha: 1)
            : UIColor(red: 92/255, green: 94/255, blue: 104/255, alpha: 1)
        let tileBg = dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.045)
        let tileBorder = dark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.08)

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colorSpace = CGColorSpaceCreateDeviceRGB()

            // Background linear gradient
            if let gradient = CGGradient(
                colorsSpace: colorSpace,
                colors: [bgTop.cgColor, bgBottom.cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            // Warm accent glow in top-right corner
            if let glow = CGGradient(
                colorsSpace: colorSpace,
                colors: [accent.withAlphaComponent(dark ? 0.28 : 0.16).cgColor, accent.withAlphaComponent(0).cgColor] as CFArray,
                locations: [0, 1]
            ) {
                cg.drawRadialGradient(
                    glow,
                    startCenter: CGPoint(x: size.width - 120, y: 120),
                    startRadius: 20,
                    endCenter: CGPoint(x: size.width - 120, y: 120),
                    endRadius: 620,
                    options: []
                )
            }

            let margin: CGFloat = 76
            let contentWidth = size.width - margin * 2
            var y: CGFloat = 84

            // Header row: LOSTCLOUD + timezone
            drawText(
                "LOSTCLOUD",
                in: CGRect(x: margin, y: y, width: contentWidth * 0.55, height: 34),
                font: .systemFont(ofSize: 24, weight: .bold),
                color: accent,
                kern: 3.0
            )
            drawText(
                recap.timezone,
                in: CGRect(x: margin + contentWidth * 0.5, y: y + 2, width: contentWidth * 0.5, height: 32),
                font: .systemFont(ofSize: 22, weight: .medium),
                color: secondary,
                alignment: .right
            )
            y += 66

            // Month title
            drawText(
                recap.monthTitle,
                in: CGRect(x: margin, y: y, width: contentWidth, height: 64),
                font: .systemFont(ofSize: 50, weight: .bold),
                color: primary
            )
            y += 80

            // Hero listening time
            drawText(
                StatisticsFormatting.compactDuration(recap.totalSeconds),
                in: CGRect(x: margin, y: y, width: contentWidth, height: 112),
                font: .monospacedDigitSystemFont(ofSize: 94, weight: .bold),
                color: primary
            )
            y += 112
            drawText(
                "время прослушивания",
                in: CGRect(x: margin, y: y, width: contentWidth, height: 36),
                font: .systemFont(ofSize: 26, weight: .medium),
                color: secondary
            )
            y += 68

            // Two stat tiles: Active days + Best day
            let tileGap: CGFloat = 24
            let tileWidth = (contentWidth - tileGap) / 2
            let tileHeight: CGFloat = 148
            let bestText = recap.bestDay.map {
                "\(StatisticsFormatting.dayShort($0.date)) · \(StatisticsFormatting.compactDuration($0.seconds))"
            } ?? "—"

            drawStatTile(
                rect: CGRect(x: margin, y: y, width: tileWidth, height: tileHeight),
                title: "Активные дни",
                value: "\(recap.activeDays) из \(recap.daysInMonth)",
                fill: tileBg,
                border: tileBorder,
                titleColor: secondary,
                valueColor: primary
            )
            drawStatTile(
                rect: CGRect(x: margin + tileWidth + tileGap, y: y, width: tileWidth, height: tileHeight),
                title: "Лучший день",
                value: bestText,
                fill: tileBg,
                border: tileBorder,
                titleColor: secondary,
                valueColor: primary
            )
            y += tileHeight + 52

            // Top 3 Tracks
            if !recap.topTracks.isEmpty {
                drawText(
                    "ТОП-3 ТРЕКА",
                    in: CGRect(x: margin, y: y, width: contentWidth, height: 34),
                    font: .systemFont(ofSize: 22, weight: .bold),
                    color: secondary,
                    kern: 2.2
                )
                y += 46

                let rowHeight: CGFloat = 128
                let rowGap: CGFloat = 18
                for track in recap.topTracks.prefix(3) {
                    let rect = CGRect(x: margin, y: y, width: contentWidth, height: rowHeight)
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: 24)
                    tileBg.setFill()
                    path.fill()
                    tileBorder.setStroke()
                    path.lineWidth = 1.5
                    path.stroke()

                    drawText(
                        "\(track.rank)",
                        in: CGRect(x: rect.minX + 28, y: rect.minY + 42, width: 40, height: 44),
                        font: .monospacedDigitSystemFont(ofSize: 32, weight: .bold),
                        color: track.rank == 1 ? accent : secondary
                    )

                    let durationWidth: CGFloat = 190
                    let textX = rect.minX + 82
                    let textWidth = rect.width - 82 - durationWidth - 36
                    drawText(
                        track.title,
                        in: CGRect(x: textX, y: rect.minY + (track.artist.isEmpty ? 42 : 26), width: textWidth, height: 42),
                        font: .systemFont(ofSize: 31, weight: .semibold),
                        color: primary
                    )
                    if !track.artist.isEmpty {
                        drawText(
                            track.artist,
                            in: CGRect(x: textX, y: rect.minY + 72, width: textWidth, height: 34),
                            font: .systemFont(ofSize: 24, weight: .regular),
                            color: secondary
                        )
                    }
                    drawText(
                        StatisticsFormatting.compactDuration(track.seconds),
                        in: CGRect(x: rect.maxX - durationWidth - 28, y: rect.minY + 46, width: durationWidth, height: 38),
                        font: .monospacedDigitSystemFont(ofSize: 26, weight: .semibold),
                        color: secondary,
                        alignment: .right
                    )
                    y += rowHeight + rowGap
                }
            }

            // Footer: Top Artist if available
            if let topArtist = recap.topArtist {
                let footerRect = CGRect(x: margin, y: size.height - 140, width: contentWidth, height: 74)
                let path = UIBezierPath(roundedRect: footerRect, cornerRadius: 20)
                tileBg.setFill()
                path.fill()
                drawText(
                    "Главный исполнитель: \(topArtist.artist)",
                    in: CGRect(x: footerRect.minX + 26, y: footerRect.minY + 21, width: footerRect.width - 230, height: 34),
                    font: .systemFont(ofSize: 25, weight: .semibold),
                    color: primary
                )
                drawText(
                    StatisticsFormatting.compactDuration(topArtist.seconds),
                    in: CGRect(x: footerRect.maxX - 196, y: footerRect.minY + 21, width: 170, height: 34),
                    font: .monospacedDigitSystemFont(ofSize: 25, weight: .bold),
                    color: accent,
                    alignment: .right
                )
            }
        }
    }

    private static func drawStatTile(
        rect: CGRect,
        title: String,
        value: String,
        fill: UIColor,
        border: UIColor,
        titleColor: UIColor,
        valueColor: UIColor
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 24)
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 1.5
        path.stroke()

        drawText(
            title,
            in: CGRect(x: rect.minX + 28, y: rect.minY + 28, width: rect.width - 56, height: 32),
            font: .systemFont(ofSize: 24, weight: .medium),
            color: titleColor
        )
        drawText(
            value,
            in: CGRect(x: rect.minX + 28, y: rect.minY + 72, width: rect.width - 56, height: 48),
            font: .monospacedDigitSystemFont(ofSize: 34, weight: .bold),
            color: valueColor
        )
    }

    private static func drawText(
        _ text: String,
        in rect: CGRect,
        font: UIFont,
        color: UIColor,
        alignment: NSTextAlignment = .left,
        kern: CGFloat = 0
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        if kern != 0 {
            attrs[.kern] = kern
        }
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)
    }
}

private struct StatisticsShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Area Chart & Scrub Overlay

private struct StatisticsAreaChart: View {
    let days: [ListeningDay]
    @Binding var selectedIndex: Int
    @Binding var inspecting: Bool
    var additions = false
    var height: CGFloat = 250

    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var safeIndex: Int { min(max(0, selectedIndex), max(0, days.count - 1)) }
    private var selected: ListeningDay { days[safeIndex] }
    private var peak: Int { max(1, days.map(\.seconds).max() ?? 0) }

    private var gridColor: Color { dark ? Color(red: 41/255, green: 41/255, blue: 45/255) : Color.primary.opacity(0.10) }
    private var areaFill: Color { dark ? Color(red: 36/255, green: 36/255, blue: 40/255) : Color.primary.opacity(0.08) }
    private var strokeColor: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var crosshairColor: Color { dark ? Color(red: 138/255, green: 139/255, blue: 144/255) : Color.secondary.opacity(0.6) }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var tooltipFill: Color { dark ? Color(red: 18/255, green: 18/255, blue: 20/255) : Color(uiColor: .secondarySystemGroupedBackground) }
    private var tooltipBorder: Color { dark ? Color(red: 51/255, green: 52/255, blue: 56/255) : Color.primary.opacity(0.12) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let size = geometry.size
                let points = graphPoints(in: size)
                let selectedX = xPosition(for: safeIndex, width: size.width)
                let tooltipWidth: CGFloat = min(156, max(124, size.width * 0.44))
                let preferredRight = selectedX + 10
                let tooltipX = preferredRight + tooltipWidth <= size.width
                    ? preferredRight
                    : max(0, selectedX - 10 - tooltipWidth)

                ZStack(alignment: .topLeading) {
                    Path { path in
                        let w = size.width
                        let h = size.height
                        path.move(to: CGPoint(x: 0, y: 0.5))
                        path.addLine(to: CGPoint(x: w, y: 0.5))
                        path.move(to: CGPoint(x: 0, y: h * 0.5))
                        path.addLine(to: CGPoint(x: w, y: h * 0.5))
                        path.move(to: CGPoint(x: 0, y: h - 0.5))
                        path.addLine(to: CGPoint(x: w, y: h - 0.5))
                    }
                    .stroke(gridColor, lineWidth: 1)

                    Path { path in
                        guard let first = points.first, let last = points.last else { return }
                        path.move(to: CGPoint(x: first.x, y: size.height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: last.x, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(areaFill)

                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                    if inspecting {
                        Path { path in
                            path.move(to: CGPoint(x: selectedX, y: 0))
                            path.addLine(to: CGPoint(x: selectedX, y: size.height))
                        }
                        .stroke(crosshairColor, lineWidth: 1)

                        tooltipView(width: tooltipWidth)
                            .offset(x: tooltipX, y: 8)
                            .allowsHitTesting(false)
                    }

                    ChartScrubOverlay(
                        dayCount: days.count,
                        inspecting: inspecting
                    ) { index in
                        selectedIndex = index
                        if !inspecting { inspecting = true }
                    }
                }
            }
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(additions ? "График добавлений" : "График прослушиваний")
            .accessibilityValue(selectedDescription)
            .accessibilityAdjustableAction { direction in
                inspecting = true
                switch direction {
                case .increment:
                    selectedIndex = min(days.count - 1, safeIndex + 1)
                case .decrement:
                    selectedIndex = max(0, safeIndex - 1)
                @unknown default:
                    break
                }
            }

            HStack {
                Text(StatisticsFormatting.dayShort(days[0].date))
                Spacer()
                Text(StatisticsFormatting.dayShort(days[days.count - 1].date))
            }
            .font(.caption)
            .foregroundColor(secondaryText)
            .padding(.horizontal, 14)

            if !additions {
                Text(selectedDescription)
                    .font(.subheadline)
                    .foregroundColor(secondaryText)
                    .monospacedDigit()
            }
        }
    }

    private func tooltipView(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(StatisticsFormatting.dayFull(selected.date))
                .font(.caption)
                .foregroundColor(secondaryText)
                .lineLimit(1)
            Text(additions ? StatisticsFormatting.tracksCount(selected.seconds) : StatisticsFormatting.compactDuration(selected.seconds))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(strokeColor)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tooltipFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tooltipBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(dark ? 0.55 : 0.12), radius: 8, y: 4)
    }

    private var selectedDescription: String {
        let day = StatisticsFormatting.dayShort(selected.date)
        return additions
            ? "\(day) · добавлено: \(StatisticsFormatting.tracksCount(selected.seconds))"
            : "\(day) · \(StatisticsFormatting.compactDuration(selected.seconds))"
    }

    private func xPosition(for index: Int, width: CGFloat) -> CGFloat {
        guard days.count > 1 else { return width * 0.5 }
        return width * CGFloat(index) / CGFloat(days.count - 1)
    }

    private func graphPoints(in size: CGSize) -> [CGPoint] {
        let topInset: CGFloat = 1
        let plotHeight = max(1, size.height - 2)
        let maximum = CGFloat(peak)
        if days.count == 1 {
            let y = topInset + plotHeight * (1 - CGFloat(max(0, days[0].seconds)) / maximum)
            return [CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]
        }
        if days.count <= 500 {
            return days.indices.map { i in
                CGPoint(
                    x: size.width * CGFloat(i) / CGFloat(days.count - 1),
                    y: topInset + plotHeight * (1 - CGFloat(max(0, days[i].seconds)) / maximum)
                )
            }
        }
        let buckets = 400
        return (0..<buckets).map { bucket in
            let start = bucket * days.count / buckets
            let end = (bucket + 1) * days.count / buckets
            let seconds = days[start..<end].map(\.seconds).max() ?? 0
            return CGPoint(
                x: size.width * CGFloat(bucket) / CGFloat(buckets - 1),
                y: topInset + plotHeight * (1 - CGFloat(max(0, seconds)) / maximum)
            )
        }
    }
}

private struct ChartScrubOverlay: UIViewRepresentable {
    let dayCount: Int
    let inspecting: Bool
    let onSelect: (Int) -> Void

    func makeUIView(context: Context) -> ChartScrubView {
        ChartScrubView(frame: .zero)
    }

    func updateUIView(_ view: ChartScrubView, context: Context) {
        if view.dayCount != dayCount || !inspecting {
            view.lastReportedIndex = nil
        }
        view.dayCount = dayCount
        view.onSelect = onSelect
    }
}

private final class ChartScrubView: UIView {
    var dayCount = 0
    var lastReportedIndex: Int?
    var onSelect: ((Int) -> Void)?
    private let feedback = UISelectionFeedbackGenerator()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        addGestureRecognizer(ChartScrubGesture(target: nil, action: nil))
    }

    required init?(coder: NSCoder) { nil }

    func prepareHaptics() {
        feedback.prepare()
    }

    func report(x: CGFloat, force: Bool) {
        guard dayCount > 0, bounds.width > 0 else { return }
        let clamped = min(1, max(0, x / bounds.width))
        let index = dayCount > 1
            ? min(dayCount - 1, max(0, Int((Double(clamped) * Double(dayCount - 1)).rounded())))
            : 0
        if force || index != lastReportedIndex {
            if index != lastReportedIndex {
                feedback.selectionChanged()
            }
            lastReportedIndex = index
            onSelect?(index)
        }
    }
}

private final class ChartScrubGesture: UIGestureRecognizer {
    private var activeTouch: UITouch?
    private var startPoint: CGPoint = .zero
    private var scrubView: ChartScrubView? { view as? ChartScrubView }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        startPoint = touch.location(in: view)
        scrubView?.prepareHaptics()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: view)
        let dx = location.x - startPoint.x
        let dy = location.y - startPoint.y
        if state == .possible {
            guard max(abs(dx), abs(dy)) >= 4 else { return }
            guard abs(dx) >= abs(dy) else {
                state = .failed
                return
            }
            state = .began
            scrubView?.report(x: location.x, force: true)
            return
        }
        guard state == .began || state == .changed else { return }
        state = .changed
        scrubView?.report(x: location.x, force: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: view)
        activeTouch = nil
        if state == .possible {
            scrubView?.report(x: location.x, force: true)
            state = .ended
        } else if state == .began || state == .changed {
            scrubView?.report(x: location.x, force: false)
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouch = nil
        if state == .began || state == .changed {
            state = .cancelled
        } else {
            state = .failed
        }
    }

    override func reset() {
        activeTouch = nil
        super.reset()
    }
}
#endif
