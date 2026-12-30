import Foundation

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
    /// Uses `first_event_date` from 4B+ servers when available, falling back to
    /// the first active day in `days=all` for backward compatibility with older servers.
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
                if track.downloaded || track.availability != "unavailable" {
                    isPlayable = true
                    issue = nil
                    playableQueue.append(track)
                } else {
                    isPlayable = false
                    issue = .unavailableOnServer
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

    static func summarizeDailyActivity(_ daily: [ListeningDay]) -> (activeDays: Int, bestDay: ListeningDay?) {
        var activeDays = 0
        var bestDay: ListeningDay?
        for day in daily where day.seconds > 0 {
            guard CivilDate(iso: day.date) != nil else { continue }
            activeDays += 1
            if let currentBest = bestDay {
                if day.seconds > currentBest.seconds ||
                    (day.seconds == currentBest.seconds && day.count > currentBest.count) ||
                    (day.seconds == currentBest.seconds && day.count == currentBest.count && day.date > currentBest.date) {
                    bestDay = day
                }
            } else {
                bestDay = day
            }
        }
        return (activeDays, bestDay)
    }

    static func buildMonthlyRecap(
        month: String,
        response: ListeningStatisticsResponse,
        libraryLookup: (String) -> Track?,
        offlineLookup: (String) -> Track?
    ) -> MonthlyRecapData {
        let parsed = CivilDate.parseMonth(month)
        let daysInMonth = parsed.map { CivilDate.daysInMonth(year: $0.year, month: $0.month) } ?? response.daily.count
        let summary = summarizeDailyActivity(response.daily)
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
            activeDays: summary.activeDays,
            daysInMonth: daysInMonth,
            bestDay: summary.bestDay,
            topTracks: topTracks,
            topArtist: response.topArtists?.first
        )
    }

    /// Thread-safe, zero-DateFormatter bucketing of library additions by local civil date.
    static func buildAdditions(
        _ tracks: [Track],
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [ListeningDay] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var counts: [CivilDate: Int] = [:]

        for track in tracks {
            if Task.isCancelled { return [] }
            guard let raw = track.addedAt,
                  let date = parseISO8601Date(raw),
                  date <= now else { continue }
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            guard let y = comps.year, let m = comps.month, let d = comps.day,
                  let civil = CivilDate(year: y, month: m, day: d) else { continue }
            counts[civil, default: 0] += 1
        }

        guard let first = counts.keys.min() else { return [] }
        let today = CivilDate.today(in: timeZone, now: now)
        let span = min(36_525, max(1, first.days(to: today) + 1))
        let start = today.addingDays(1 - span)

        var days: [ListeningDay] = []
        days.reserveCapacity(span)
        var cursor = start
        for _ in 0..<span {
            if Task.isCancelled { return [] }
            days.append(ListeningDay(date: cursor.isoString, count: 0, seconds: counts[cursor] ?? 0))
            cursor = cursor.addingDays(1)
        }
        return days
    }

    /// Pure-arithmetic RFC 3339 / ISO-8601 UTC timestamp parser (safe on any thread, no DateFormatter allocations).
    static func parseISO8601Date(_ raw: String) -> Date? {
        let bytes = Array(raw.utf8)
        let count = bytes.count
        guard count >= 19,
              bytes[4] == 45, bytes[7] == 45,
              (bytes[10] == 84 || bytes[10] == 116 || bytes[10] == 32),
              bytes[13] == 58, bytes[16] == 58 else {
            return nil
        }

        func readDigits(_ start: Int, _ length: Int) -> Int? {
            guard start + length <= count else { return nil }
            var value = 0
            for i in start..<(start + length) {
                let c = bytes[i]
                guard c >= 48 && c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            return value
        }

        guard let year = readDigits(0, 4),
              let month = readDigits(5, 2), (1...12).contains(month),
              let day = readDigits(8, 2), (1...CivilDate.daysInMonth(year: year, month: month)).contains(day),
              let hour = readDigits(11, 2), (0...23).contains(hour),
              let minute = readDigits(14, 2), (0...59).contains(minute),
              let second = readDigits(17, 2), (0...60).contains(second) else {
            return nil
        }

        var idx = 19
        var fractionalSeconds = 0.0
        if idx < count && bytes[idx] == 46 {
            idx += 1
            var div = 0.1
            var fracDigits = 0
            while idx < count && bytes[idx] >= 48 && bytes[idx] <= 57 {
                fractionalSeconds += Double(bytes[idx] - 48) * div
                div *= 0.1
                fracDigits += 1
                idx += 1
            }
            guard fracDigits > 0 else { return nil }
        }

        var tzOffsetSeconds = 0
        if idx < count {
            let tz = bytes[idx]
            if tz == 90 || tz == 122 { // 'Z' / 'z'
                idx += 1
            } else if tz == 43 || tz == 45 { // '+' / '-'
                let sign = tz == 43 ? 1 : -1
                idx += 1
                guard let tzH = readDigits(idx, 2), tzH <= 23 else { return nil }
                idx += 2
                if idx < count && bytes[idx] == 58 { idx += 1 }
                guard let tzM = readDigits(idx, 2), tzM <= 59 else { return nil }
                idx += 2
                tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
            }
            guard idx == count else { return nil }
        }

        // Convert civil UTC date to Unix epoch days (Howard Hinnant's algorithm).
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let daysSinceEpoch = era * 146_097 + doe - 719_468

        let epochSeconds = Double(daysSinceEpoch * 86_400 + hour * 3600 + minute * 60 + second - tzOffsetSeconds)
            + fractionalSeconds
        return Date(timeIntervalSince1970: epochSeconds)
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

    static func compactDuration(_ seconds: Int) -> String {
        let value = max(0, seconds)
        if value < 60 { return "\(value) с" }
        let minutes = value / 60
        if minutes < 60 { return "\(minutes) мин" }
        let hours = minutes / 60
        let rem = minutes % 60
        let groupedHours = RussianPlural.group(hours)
        if rem == 0 { return "\(groupedHours) ч" }
        return "\(groupedHours) ч \(rem) мин"
    }

    static func tracksCount(_ value: Int) -> String {
        RussianPlural.tracks(max(0, value), grouped: true)
    }

    static func daysCount(_ value: Int) -> String {
        RussianPlural.format(max(0, value), one: "день", few: "дня", many: "дней", grouped: true)
    }

    static func intervalsCount(_ value: Int) -> String {
        RussianPlural.format(max(0, value), one: "интервал", few: "интервала", many: "интервалов", grouped: true)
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
