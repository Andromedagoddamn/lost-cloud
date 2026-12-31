import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct LyricWord: Equatable, Codable {
    var start: Double
    var end: Double?
    var text: String
}

struct LyricLine: Equatable, Codable {
    var time: Double?
    var end: Double?
    var text: String
    var words: [LyricWord] = []
    var isSectionHeader: Bool = false
    var startsStanza: Bool = false
}

struct LyricInterlude: Equatable {
    /// Index of the line the interlude precedes (0 for an intro before the first line).
    var beforeIndex: Int
    /// Normalized 0...1 progress through the instrumental interval.
    var progress: Double
}

struct LyricsDocument: Equatable, Codable {
    var lines: [LyricLine] {
        didSet { rebuildIndex() }
    }

    private(set) var synchronized: Bool = false
    private(set) var hasWordTimings: Bool = false
    private(set) var firstTimedIndex: Int? = nil
    private var canBinarySearch: Bool = false

    enum CodingKeys: String, CodingKey {
        case lines
    }

    init(lines: [LyricLine]) {
        self.lines = lines
        rebuildIndex()
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.lines = try container.decode([LyricLine].self, forKey: .lines)
        rebuildIndex()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lines, forKey: .lines)
    }

    static func == (lhs: LyricsDocument, rhs: LyricsDocument) -> Bool {
        lhs.lines == rhs.lines
    }

    /// Normalizes timed lines from any provider (sorting chronologically and marking stanza breaks)
    /// so binary search and interlude detection always operate on ordered timestamps.
    static func normalized(lines: [LyricLine]) -> LyricsDocument? {
        guard !lines.isEmpty else { return nil }
        let hasTimed = lines.contains { $0.time != nil }
        guard hasTimed else { return LyricsDocument(lines: lines) }

        var timed: [LyricLine] = []
        var untimed: [LyricLine] = []
        timed.reserveCapacity(lines.count)
        for line in lines {
            if line.time != nil {
                timed.append(line)
            } else {
                untimed.append(line)
            }
        }
        timed.sort { ($0.time ?? 0) < ($1.time ?? 0) }
        let marked = LyricsParser.markSyncedStanzas(timed)
        return LyricsDocument(lines: marked + untimed)
    }

    private mutating func rebuildIndex() {
        var anyTimed = false
        var anyWords = false
        var firstTimed: Int?
        var allTimedAndSorted = !lines.isEmpty
        var previousTime = -Double.infinity

        for index in lines.indices {
            let line = lines[index]
            if !line.words.isEmpty { anyWords = true }
            if let time = line.time, time.isFinite {
                anyTimed = true
                if firstTimed == nil { firstTimed = index }
                if time < previousTime {
                    allTimedAndSorted = false
                }
                previousTime = time
            } else {
                allTimedAndSorted = false
            }
        }

        synchronized = anyTimed
        hasWordTimings = anyWords
        firstTimedIndex = firstTimed
        canBinarySearch = allTimedAndSorted
    }

    /// Higher rank means richer timing information for automatic source selection.
    var qualityRank: Int {
        if hasWordTimings { return 3 }
        if synchronized { return 2 }
        return lines.isEmpty ? 0 : 1
    }

    /// Returns the index of the active line with a gentle lookahead so highlights
    /// and scroll motion land right on the vocal attack. O(log N) binary search
    /// when all lines carry sorted timestamps (the standard synced path).
    func activeIndex(at position: Double, leadIn: Double = 0.22) -> Int? {
        guard !lines.isEmpty, position.isFinite else { return nil }
        let target = max(0, position + leadIn)
        if canBinarySearch {
            var lo = 0, hi = lines.count
            while lo < hi {
                let mid = (lo &+ hi) &>> 1
                if let t = lines[mid].time, t <= target {
                    lo = mid &+ 1
                } else {
                    hi = mid
                }
            }
            return lo > 0 ? lo - 1 : nil
        }
        return linearActiveIndex(target: target)
    }

    private func linearActiveIndex(target: Double) -> Int? {
        var found: Int?
        var bestTime = -Double.infinity
        for (index, line) in lines.enumerated() {
            guard let start = line.time, start.isFinite else { continue }
            if start <= target && start >= bestTime {
                bestTime = start
                found = index
            }
        }
        return found
    }

    /// Detects an intro or mid-song instrumental break so the UI can show calm
    /// breathing interlude dots instead of freezing on a finished line.
    func interlude(at position: Double, leadIn: Double = 0.22) -> LyricInterlude? {
        guard !lines.isEmpty, position.isFinite,
              let firstIdx = firstTimedIndex,
              let firstStart = lines[firstIdx].time else { return nil }
        let target = max(0, position + leadIn)

        // Intro gap before the first sung line.
        if target < firstStart {
            guard firstStart >= 3.5 else { return nil }
            let start = 0.4
            let end = max(start + 0.5, firstStart - leadIn)
            let progress = min(1, max(0, (position - start) / (end - start)))
            return LyricInterlude(beforeIndex: firstIdx, progress: progress)
        }

        guard let active = activeIndex(at: position, leadIn: leadIn) else { return nil }
        let current = lines[active]
        guard let currentStart = current.time else { return nil }

        // Zero-allocation scan for the next timed line after the active one.
        var nextIndex = -1
        var nextStart = 0.0
        var idx = active &+ 1
        while idx < lines.count {
            if let t = lines[idx].time {
                nextIndex = idx
                nextStart = t
                break
            }
            idx &+= 1
        }
        guard nextIndex >= 0 else { return nil }

        // Estimate when the current line finishes if the source did not supply an explicit end time.
        let estimatedEnd: Double
        if let explicitEnd = current.end, explicitEnd > currentStart {
            estimatedEnd = min(explicitEnd, nextStart)
        } else if let lastWordEnd = current.words.last?.end, lastWordEnd > currentStart {
            estimatedEnd = min(lastWordEnd, nextStart)
        } else {
            let spokenEstimate = min(5.2, max(2.2, Double(current.text.utf8.count) * 0.085))
            estimatedEnd = min(currentStart + spokenEstimate, nextStart)
        }

        let quietGap = nextStart - estimatedEnd
        guard quietGap >= 5.0 else { return nil }

        let dotStart = estimatedEnd + 0.65
        let dotEnd = nextStart - leadIn
        guard position >= dotStart, position < dotEnd, dotEnd > dotStart + 0.5 else { return nil }

        let progress = min(1, max(0, (position - dotStart) / (dotEnd - dotStart)))
        return LyricInterlude(beforeIndex: nextIndex, progress: progress)
    }
}

enum LyricsParser {
    static func clock(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("ms") {
            return Double(trimmed.dropLast(2)).flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil }
        }
        if trimmed.hasSuffix("s") {
            return Double(trimmed.dropLast()).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
        let parts = trimmed.split(separator: ":")
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ Double($0)?.isFinite == true && Double($0)! >= 0 }) else { return nil }
        return parts.reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    static func parse(_ raw: String?, fallback: String? = nil) -> LyricsDocument? {
        if let raw, raw.utf8.contains(where: { $0 > 32 }) {
            let hasTT: Bool = {
                var s = raw
                return s.withUTF8 { b in
                    guard b.count >= 3 else { return false }
                    let lim = b.count &- 2
                    var i = 0
                    while i < lim {
                        if b[i] == 60 && b[i &+ 1] == 116 && b[i &+ 2] == 116 { return true }
                        i &+= 1
                    }
                    return false
                }
            }()
            if hasTT {
                let reader = TimedLyricsXML()
                let parser = XMLParser(data: Data(raw.utf8))
                parser.delegate = reader
                if parser.parse(), !reader.lines.isEmpty {
                    return LyricsDocument.normalized(lines: reader.lines)
                }
                return parse(fallback)
            }

            let timed = parseLRC(raw)
            if !timed.isEmpty {
                return LyricsDocument(lines: markSyncedStanzas(timed))
            }

            let plain = parsePlain(fallback ?? raw)
            return plain.isEmpty ? nil : LyricsDocument(lines: plain)
        }
        return fallback.flatMap { parse($0) }
    }

    @inline(__always)
    private static func parseClockUTF8(_ buf: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Double? {
        var i = start
        var acc = 0.0
        var parts = 0
        while i < end {
            var whole = 0
            var digits = 0
            while i < end && buf[i] >= 48 && buf[i] <= 57 {
                whole = whole &* 10 &+ Int(buf[i] &- 48)
                digits &+= 1
                i &+= 1
            }
            guard digits > 0 else { return nil }
            if parts == 0 && digits > 3 { return nil }
            if parts > 0 && digits != 2 { return nil }
            var val = Double(whole)
            if i < end && buf[i] == 46 {
                i &+= 1
                var frac = 0.0
                var div = 0.1
                var fDigits = 0
                while i < end && buf[i] >= 48 && buf[i] <= 57 {
                    frac += Double(buf[i] &- 48) * div
                    div *= 0.1
                    fDigits &+= 1
                    i &+= 1
                }
                guard fDigits > 0 else { return nil }
                val += frac
            }
            acc = acc * 60.0 + val
            parts &+= 1
            if i < end {
                guard buf[i] == 58 else { return nil }
                i &+= 1
            }
        }
        return (2...3).contains(parts) ? acc : nil
    }

    static func parseLRC(_ raw: String) -> [LyricLine] {
        var copy = raw
        return copy.withUTF8 { buf -> [LyricLine] in
            let n = buf.count
            guard n > 0 else { return [] }

            // Fast zero-regex scan for [offset:±N] anywhere in the input.
            var offset = 0.0
            var scan = 0
            while scan &+ 9 < n {
                if buf[scan] == 91,
                   (buf[scan &+ 1] | 32) == 111, (buf[scan &+ 2] | 32) == 102,
                   (buf[scan &+ 3] | 32) == 102, (buf[scan &+ 4] | 32) == 115,
                   (buf[scan &+ 5] | 32) == 101, (buf[scan &+ 6] | 32) == 116,
                   buf[scan &+ 7] == 58 {
                    var k = scan &+ 8
                    var sign = 1.0
                    if k < n && buf[k] == 45 { sign = -1.0; k &+= 1 }
                    else if k < n && buf[k] == 43 { k &+= 1 }
                    var val = 0, digits = 0
                    while k < n && buf[k] >= 48 && buf[k] <= 57 {
                        val = val &* 10 &+ Int(buf[k] &- 48)
                        digits &+= 1
                        k &+= 1
                    }
                    if digits > 0 && k < n && buf[k] == 93 {
                        offset = sign * Double(val) / 1000.0
                        break
                    }
                }
                scan &+= 1
            }

            var timed: [LyricLine] = []
            timed.reserveCapacity(96)
            var stamps: [Double] = []
            stamps.reserveCapacity(4)
            var bodyBytes: ContiguousArray<UInt8> = []
            bodyBytes.reserveCapacity(128)
            var textBytes: ContiguousArray<UInt8> = []
            textBytes.reserveCapacity(128)

            var lineStart = 0
            while lineStart < n {
                var lineEnd = lineStart
                while lineEnd < n && buf[lineEnd] != 10 && buf[lineEnd] != 13 { lineEnd &+= 1 }

                stamps.removeAll(keepingCapacity: true)
                bodyBytes.removeAll(keepingCapacity: true)

                // Extract all [mm:ss.xx] stamps on this line (supports leading and inline stamps).
                var p = lineStart
                var hasLT = false
                while p < lineEnd {
                    if buf[p] == 91 {
                        var close = p &+ 1
                        while close < lineEnd && buf[close] != 93 && buf[close] != 91 { close &+= 1 }
                        if close < lineEnd && buf[close] == 93, let t = parseClockUTF8(buf, p &+ 1, close) {
                            stamps.append(t)
                            p = close &+ 1
                            continue
                        }
                    }
                    if buf[p] == 60 { hasLT = true }
                    bodyBytes.append(buf[p])
                    p &+= 1
                }

                if !stamps.isEmpty && !bodyBytes.isEmpty {
                    var words: [LyricWord] = []
                    var leadingWordText: String?
                    let cleanText: String
                    if hasLT {
                        let bn = bodyBytes.count
                        var rawWords: [(Double, Int, Int)] = []
                        var leadingEnd = 0
                        textBytes.removeAll(keepingCapacity: true)
                        bodyBytes.withUnsafeBufferPointer { bBuf in
                            var pos = 0
                            while pos < bn {
                                if bBuf[pos] == 60 {
                                    var gt = pos &+ 1
                                    while gt < bn && bBuf[gt] != 62 && bBuf[gt] != 60 { gt &+= 1 }
                                    if gt < bn && bBuf[gt] == 62, let wt = parseClockUTF8(bBuf, pos &+ 1, gt) {
                                        let segStart = gt &+ 1
                                        var segEnd = segStart
                                        while segEnd < bn {
                                            if bBuf[segEnd] == 60 {
                                                var ngt = segEnd &+ 1
                                                while ngt < bn && bBuf[ngt] != 62 && bBuf[ngt] != 60 { ngt &+= 1 }
                                                if ngt < bn && bBuf[ngt] == 62, parseClockUTF8(bBuf, segEnd &+ 1, ngt) != nil {
                                                    break
                                                }
                                            }
                                            segEnd &+= 1
                                        }
                                        if segEnd > segStart {
                                            if rawWords.isEmpty { leadingEnd = textBytes.count }
                                            rawWords.append((max(0, wt - offset), segStart, segEnd))
                                            for k in segStart..<segEnd { textBytes.append(bBuf[k]) }
                                        }
                                        pos = segEnd
                                        continue
                                    }
                                }
                                if rawWords.isEmpty { textBytes.append(bBuf[pos]) }
                                pos &+= 1
                            }
                            if !rawWords.isEmpty, let bBase = bBuf.baseAddress {
                                // Preserve any non-whitespace leading text before the first <mm:ss.xx> tag.
                                if leadingEnd > 0 {
                                    var ls = 0
                                    while ls < leadingEnd && (textBytes[ls] == 32 || textBytes[ls] == 9) { ls &+= 1 }
                                    if ls < leadingEnd {
                                        leadingWordText = String(decoding: textBytes[ls..<leadingEnd], as: UTF8.self)
                                    }
                                }
                                words.reserveCapacity(rawWords.count + (leadingWordText == nil ? 0 : 1))
                                for i in 0..<rawWords.count {
                                    let (st, s0, s1) = rawWords[i]
                                    let end = i + 1 < rawWords.count ? max(st + 0.08, rawWords[i + 1].0) : nil
                                    let seg = String(decoding: UnsafeBufferPointer(start: bBase.advanced(by: s0), count: s1 - s0), as: UTF8.self)
                                    words.append(LyricWord(start: st, end: end, text: seg))
                                }
                            }
                        }
                        var ts = 0, te = textBytes.count
                        while ts < te && (textBytes[ts] == 32 || textBytes[ts] == 9) { ts &+= 1 }
                        while te > ts && (textBytes[te &- 1] == 32 || textBytes[te &- 1] == 9) { te &-= 1 }
                        cleanText = ts < te ? String(decoding: textBytes[ts..<te], as: UTF8.self) : ""
                    } else {
                        var ts = 0, te = bodyBytes.count
                        while ts < te && (bodyBytes[ts] == 32 || bodyBytes[ts] == 9) { ts &+= 1 }
                        while te > ts && (bodyBytes[te &- 1] == 32 || bodyBytes[te &- 1] == 9) { te &-= 1 }
                        cleanText = ts < te ? String(decoding: bodyBytes[ts..<te], as: UTF8.self) : ""
                    }

                    if !cleanText.isEmpty {
                        for st in stamps {
                            let start = max(0, st - offset)
                            var lineWords: [LyricWord] = []
                            if stamps.count == 1 && !words.isEmpty {
                                if let leading = leadingWordText {
                                    let firstEnd = max(start + 0.08, words[0].start)
                                    lineWords.append(LyricWord(start: start, end: firstEnd, text: leading))
                                }
                                lineWords.append(contentsOf: words)
                            }
                            timed.append(LyricLine(time: start, end: lineWords.last?.end, text: cleanText, words: lineWords))
                        }
                    }
                }

                lineStart = lineEnd &+ 1
                if lineStart < n && buf[lineEnd] == 13 && buf[lineStart] == 10 { lineStart &+= 1 }
            }
            return timed.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
        }
    }

    static func parsePlain(_ raw: String) -> [LyricLine] {
        var result: [LyricLine] = []
        var pendingStanzaBreak = false

        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !result.isEmpty { pendingStanzaBreak = true }
                continue
            }
            // Skip LRC metadata headers like [ar:Artist], [ti:Title], [length:03:20].
            if trimmed.range(of: #"^\[[a-zA-Z]+:[^\]]*\]$"#, options: .regularExpression) != nil {
                continue
            }

            if let header = sectionHeaderTitle(from: trimmed) {
                result.append(LyricLine(
                    time: nil,
                    text: header,
                    isSectionHeader: true,
                    startsStanza: !result.isEmpty
                ))
                pendingStanzaBreak = false
                continue
            }

            result.append(LyricLine(
                time: nil,
                text: trimmed,
                isSectionHeader: false,
                startsStanza: pendingStanzaBreak
            ))
            pendingStanzaBreak = false
        }
        return result
    }

    static func sectionHeaderTitle(from line: String) -> String? {
        guard line.hasPrefix("["), line.hasSuffix("]"), line.count >= 3, line.count <= 48 else { return nil }
        let inner = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !inner.isEmpty, !inner.contains("["), !inner.contains("]") else { return nil }
        // Exclude pure timestamps like [01:23] or key:value metadata.
        if inner.range(of: #"^\d{1,3}:\d{2}"#, options: .regularExpression) != nil { return nil }
        if inner.range(of: #"^[a-zA-Z]+:"#, options: .regularExpression) != nil { return nil }
        return inner
    }

    /// Marks subtle stanza breaks in synced lyrics when there is a meaningful vocal pause.
    static func markSyncedStanzas(_ lines: [LyricLine]) -> [LyricLine] {
        var output = lines
        for index in 1..<output.count {
            guard let prev = output[index - 1].time, let curr = output[index].time else { continue }
            let prevEnd = output[index - 1].end ?? prev
            if curr - prevEnd >= 5.5 && curr - prev >= 6.5 {
                output[index].startsStanza = true
            }
        }
        return output
    }
}

private final class TimedLyricsXML: NSObject, XMLParserDelegate {
    var lines: [LyricLine] = []
    private var currentStart: Double?
    private var currentEnd: Double?
    private var currentText = ""
    private var currentWords: [LyricWord] = []
    private var inParagraph = false
    private var activeSpanStart: Double?
    private var activeSpanEnd: Double?
    private var activeSpanText = ""
    private var inSpan = false
    private var pendingInterWordSpace = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "p":
            inParagraph = true
            currentStart = attributes["begin"].flatMap(LyricsParser.clock)
            currentEnd = attributes["end"].flatMap(LyricsParser.clock)
            currentText = ""
            currentWords = []
            pendingInterWordSpace = false
        case "span" where inParagraph:
            if let begin = attributes["begin"].flatMap(LyricsParser.clock) {
                inSpan = true
                activeSpanStart = begin
                activeSpanEnd = attributes["end"].flatMap(LyricsParser.clock)
                activeSpanText = ""
            }
        case "br" where inParagraph:
            if inSpan { activeSpanText += "\n" } else { currentText += "\n" }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }
        if inSpan {
            activeSpanText += string
        } else {
            currentText += string
            // Remember inter-span whitespace, applied only if another word span actually follows.
            if !currentWords.isEmpty, string.allSatisfy(\.isWhitespace), !string.isEmpty {
                pendingInterWordSpace = true
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "span" where inSpan:
            if let start = activeSpanStart {
                let text = activeSpanText
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if pendingInterWordSpace, !currentWords.isEmpty {
                        if !currentWords[currentWords.count - 1].text.hasSuffix(" ") && !text.hasPrefix(" ") {
                            currentWords[currentWords.count - 1].text += " "
                        }
                    }
                    pendingInterWordSpace = false
                    currentWords.append(LyricWord(start: start, end: activeSpanEnd, text: text))
                }
                currentText += text
            }
            inSpan = false
            activeSpanStart = nil
            activeSpanEnd = nil
            activeSpanText = ""
        case "p" where inParagraph:
            let cleaned = currentText
                .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                var normalizedWords = currentWords
                if normalizedWords.count >= 2 {
                    for i in 0..<(normalizedWords.count - 1) {
                        if !normalizedWords[i].text.hasSuffix(" ") && !normalizedWords[i + 1].text.hasPrefix(" ") {
                            normalizedWords[i].text += " "
                        }
                    }
                    // If spans represent full syllables without spaces, keep original concatenation when it matches.
                    let joinedRaw = currentWords.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    if joinedRaw == cleaned {
                        normalizedWords = currentWords
                    }
                }
                if !normalizedWords.isEmpty {
                    let lastIndex = normalizedWords.count - 1
                    normalizedWords[lastIndex].text = normalizedWords[lastIndex].text
                        .replacingOccurrences(of: #"[ \t\r\n]+$"#, with: "", options: .regularExpression)
                }
                let start = currentStart ?? normalizedWords.first?.start
                let end = currentEnd ?? normalizedWords.last?.end
                lines.append(LyricLine(time: start, end: end, text: cleaned, words: normalizedWords))
            }
            inParagraph = false
            currentStart = nil
            currentEnd = nil
            currentText = ""
            currentWords = []
            pendingInterWordSpace = false
        default:
            break
        }
    }
}

struct CachedTrackLyrics: Codable, Equatable, Sendable {
    var providerID: String
    var document: LyricsDocument
    var savedAt: Date
}

/// Pure Foundation staged best-lyrics selector: queries primary providers first,
/// stops early if synchronized lyrics are found, and otherwise queries the remaining
/// providers to pick the highest `qualityRank` document.
enum LyricsBestSelection {
    static func fetchBest<Provider: Hashable & Sendable>(
        primary: [Provider],
        all: [Provider],
        providerID: @Sendable (Provider) -> String,
        fetch: @escaping @Sendable (Provider) async throws -> LyricsDocument?
    ) async -> CachedTrackLyrics? {
        var bestProvider: Provider?
        var bestDocument: LyricsDocument?
        var bestRank = 0

        func consider(_ provider: Provider, _ document: LyricsDocument?) {
            guard let document, !document.lines.isEmpty else { return }
            let rank = document.qualityRank
            if bestProvider == nil || rank > bestRank {
                bestProvider = provider
                bestDocument = document
                bestRank = rank
            }
        }

        await queryBatch(primary, fetch: fetch, onResult: consider)
        guard !Task.isCancelled else { return nil }

        if bestDocument?.synchronized != true {
            let primarySet = Set(primary)
            let remaining = all.filter { !primarySet.contains($0) }
            if !remaining.isEmpty {
                await queryBatch(remaining, fetch: fetch, onResult: consider)
                guard !Task.isCancelled else { return nil }
            }
        }

        guard let provider = bestProvider, let document = bestDocument else { return nil }
        return CachedTrackLyrics(providerID: providerID(provider), document: document, savedAt: Date())
    }

    private static func queryBatch<Provider: Sendable>(
        _ providers: [Provider],
        fetch: @escaping @Sendable (Provider) async throws -> LyricsDocument?,
        onResult: (Provider, LyricsDocument?) -> Void
    ) async {
        guard !providers.isEmpty else { return }
        await withTaskGroup(of: (Provider, LyricsDocument?).self) { group in
            for provider in providers {
                group.addTask {
                    do {
                        return (provider, try await fetch(provider))
                    } catch {
                        return (provider, nil)
                    }
                }
            }
            for await (provider, document) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                onResult(provider, document)
            }
        }
    }
}

/// Lightweight on-disk LRU cache for lyrics so songs open instantaneously across app launches
/// and remain readable offline.
final class LyricsDiskStore: @unchecked Sendable {
    private let directory: URL
    private let maxEntries: Int
    private let ioQueue = DispatchQueue(label: "LostCloud.lyrics.disk", qos: .utility)

    init(directory: URL, maxEntries: Int = 200) {
        self.directory = directory
        self.maxEntries = max(1, maxEntries)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    static func read(from url: URL) -> CachedTrackLyrics? {
        guard let data = try? Data(contentsOf: url),
              let entry = try? JSONDecoder().decode(CachedTrackLyrics.self, from: data),
              !entry.document.lines.isEmpty else { return nil }
        return entry
    }

    static func loadAsync(from url: URL) async -> CachedTrackLyrics? {
        await Task.detached(priority: .userInitiated) {
            Self.read(from: url)
        }.value
    }

    @discardableResult
    static func write(_ entry: CachedTrackLyrics, to url: URL) -> Bool {
        guard !entry.document.lines.isEmpty,
              let data = try? JSONEncoder().encode(entry) else { return false }
        do {
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            return true
        } catch {
            return false
        }
    }

    private func fileURL(for trackID: String) -> URL {
        // Stable FNV-1a 64-bit hex filename avoids CryptoKit dependency in pure Foundation tests.
        var hash: UInt64 = 14695981039346656037
        for byte in trackID.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return directory.appendingPathComponent(String(format: "%016llx.json", hash))
    }

    private func readEntryOnQueue(for trackID: String) -> (CachedTrackLyrics, URL)? {
        let url = fileURL(for: trackID)
        guard let entry = Self.read(from: url) else { return nil }
        return (entry, url)
    }

    func load(for trackID: String) -> CachedTrackLyrics? {
        let hit: (CachedTrackLyrics, URL)? = ioQueue.sync {
            readEntryOnQueue(for: trackID)
        }
        guard let (entry, url) = hit else { return nil }
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return entry
    }

    func loadAsync(for trackID: String) async -> CachedTrackLyrics? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                guard let (entry, url) = self.readEntryOnQueue(for: trackID) else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
                continuation.resume(returning: entry)
            }
        }
    }

    func save(_ entry: CachedTrackLyrics, for trackID: String) {
        ioQueue.async { [directory, maxEntries] in
            let url = self.fileURL(for: trackID)
            guard let data = try? JSONEncoder().encode(entry) else { return }
            #if os(iOS)
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try? data.write(to: url, options: .atomic)
            #endif
            Self.trimIfNeeded(in: directory, maxEntries: maxEntries, keeping: url)
        }
    }

    func remove(for trackID: String) {
        ioQueue.async {
            try? FileManager.default.removeItem(at: self.fileURL(for: trackID))
        }
    }

    private static func trimIfNeeded(in directory: URL, maxEntries: Int, keeping protectedURL: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles
        ), files.count > maxEntries else { return }

        let sorted = files
            .filter { $0 != protectedURL }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                return d0 < d1
            }
        let excess = files.count - maxEntries
        for file in sorted.prefix(excess) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
