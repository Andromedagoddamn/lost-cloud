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
    var lines: [LyricLine]

    var synchronized: Bool {
        lines.contains { $0.time != nil }
    }

    var hasWordTimings: Bool {
        lines.contains { !$0.words.isEmpty }
    }

    /// Higher rank means richer timing information for automatic source selection.
    var qualityRank: Int {
        if hasWordTimings { return 3 }
        if synchronized { return 2 }
        return lines.isEmpty ? 0 : 1
    }

    /// Returns the index of the active line with a gentle lookahead so highlights
    /// and scroll motion land right on the vocal attack.
    func activeIndex(at position: Double, leadIn: Double = 0.22) -> Int? {
        guard synchronized, position.isFinite else { return nil }
        let target = max(0, position + leadIn)
        var found: Int?
        for (index, line) in lines.enumerated() {
            guard let start = line.time else { continue }
            if start <= target {
                found = index
            } else {
                break
            }
        }
        return found
    }

    /// Detects an intro or mid-song instrumental break so the UI can show calm
    /// breathing interlude dots instead of freezing on a finished line.
    func interlude(at position: Double, leadIn: Double = 0.22) -> LyricInterlude? {
        guard synchronized, position.isFinite else { return nil }
        let target = max(0, position + leadIn)

        guard let firstTimedIndex = lines.firstIndex(where: { $0.time != nil }),
              let firstStart = lines[firstTimedIndex].time else { return nil }

        // Intro gap before the first sung line.
        if target < firstStart {
            guard firstStart >= 3.5 else { return nil }
            let start = 0.4
            let end = max(start + 0.5, firstStart - leadIn)
            let progress = min(1, max(0, (position - start) / (end - start)))
            return LyricInterlude(beforeIndex: firstTimedIndex, progress: progress)
        }

        guard let active = activeIndex(at: position, leadIn: leadIn) else { return nil }
        let current = lines[active]
        guard let currentStart = current.time else { return nil }

        // Find the next timed line after the active one.
        let nextPair: (Int, Double)? = lines[(active + 1)...].enumerated().compactMap { offset, line in
            line.time.map { (active + 1 + offset, $0) }
        }.first
        guard let (nextIndex, nextStart) = nextPair else { return nil }

        // Estimate when the current line finishes if the source did not supply an explicit end time.
        let estimatedEnd: Double
        if let explicitEnd = current.end, explicitEnd > currentStart {
            estimatedEnd = min(explicitEnd, nextStart)
        } else if let lastWordEnd = current.words.last?.end, lastWordEnd > currentStart {
            estimatedEnd = min(lastWordEnd, nextStart)
        } else {
            let spokenEstimate = min(5.2, max(2.2, Double(current.text.count) * 0.085))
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
        if let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if raw.contains("<tt") {
                let reader = TimedLyricsXML()
                let parser = XMLParser(data: Data(raw.utf8))
                parser.delegate = reader
                if parser.parse(), !reader.lines.isEmpty {
                    return LyricsDocument(lines: markSyncedStanzas(reader.lines.sorted { ($0.time ?? 0) < ($1.time ?? 0) }))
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

    static func parseLRC(_ raw: String) -> [LyricLine] {
        guard let lineStamp = try? NSRegularExpression(pattern: #"\[(\d{1,3}:\d{2}(?:\.\d+)?)\]"#),
              let wordStamp = try? NSRegularExpression(pattern: #"<(\d{1,3}:\d{2}(?:\.\d+)?)>"#) else { return [] }

        let offset = firstCapture(#"(?i)\[offset:([+-]?\d+)\]"#, in: raw).flatMap(Double.init).map { $0 / 1000 } ?? 0
        var timed: [LyricLine] = []

        for row in raw.components(separatedBy: .newlines) {
            let fullRange = NSRange(row.startIndex..., in: row)
            let matches = lineStamp.matches(in: row, range: fullRange)
            guard !matches.isEmpty else { continue }

            let body = lineStamp.stringByReplacingMatches(in: row, range: fullRange, withTemplate: "")
            let words = parseEnhancedWords(in: body, regex: wordStamp, offset: offset)
            let cleanText: String
            if !words.isEmpty {
                cleanText = words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            } else {
                cleanText = wordStamp.stringByReplacingMatches(
                    in: body,
                    range: NSRange(body.startIndex..., in: body),
                    withTemplate: ""
                ).trimmingCharacters(in: .whitespaces)
            }
            guard !cleanText.isEmpty else { continue }

            for match in matches {
                guard let stampRange = Range(match.range(at: 1), in: row),
                      let rawTime = clock(String(row[stampRange])) else { continue }
                let start = max(0, rawTime - offset)
                // Only attach word timings when there is a single line timestamp (otherwise repeated
                // chorus lines share the same text with different offsets).
                let lineWords = matches.count == 1 ? words : []
                timed.append(LyricLine(time: start, end: lineWords.last?.end, text: cleanText, words: lineWords))
            }
        }

        return timed.sorted { ($0.time ?? 0) < ($1.time ?? 0) }
    }

    private static func parseEnhancedWords(in body: String, regex: NSRegularExpression, offset: Double) -> [LyricWord] {
        let nsRange = NSRange(body.startIndex..., in: body)
        let matches = regex.matches(in: body, range: nsRange)
        guard !matches.isEmpty else { return [] }

        var rawWords: [(start: Double, text: String)] = []
        for (index, match) in matches.enumerated() {
            guard let timeRange = Range(match.range(at: 1), in: body),
                  let tagRange = Range(match.range, in: body),
                  let rawTime = clock(String(body[timeRange])) else { continue }
            let textStart = tagRange.upperBound
            let textEnd = (index + 1 < matches.count)
                ? (Range(matches[index + 1].range, in: body)?.lowerBound ?? body.endIndex)
                : body.endIndex
            let segment = String(body[textStart..<textEnd])
            if !segment.isEmpty {
                rawWords.append((max(0, rawTime - offset), segment))
            }
        }
        guard !rawWords.isEmpty else { return [] }

        var result: [LyricWord] = []
        for index in rawWords.indices {
            let nextStart = index + 1 < rawWords.count ? rawWords[index + 1].start : nil
            let end = nextStart.map { max(rawWords[index].start + 0.08, $0) }
            result.append(LyricWord(start: rawWords[index].start, end: end, text: rawWords[index].text))
        }
        return result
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
    private static func markSyncedStanzas(_ lines: [LyricLine]) -> [LyricLine] {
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

    private static func firstCapture(_ pattern: String, in input: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)),
              let range = Range(match.range(at: 1), in: input) else { return nil }
        return String(input[range])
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

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "p":
            inParagraph = true
            currentStart = attributes["begin"].flatMap(LyricsParser.clock)
            currentEnd = attributes["end"].flatMap(LyricsParser.clock)
            currentText = ""
            currentWords = []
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
            // Preserve whitespace separators between adjacent <span> word elements.
            if !currentWords.isEmpty, string.allSatisfy(\.isWhitespace), !string.isEmpty {
                currentWords[currentWords.count - 1].text += " "
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
        case "span" where inSpan:
            if let start = activeSpanStart {
                let text = activeSpanText
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                // Ensure each word has trailing spacing if TTML spans lacked explicit inter-word spaces.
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
                let start = currentStart ?? normalizedWords.first?.start
                let end = currentEnd ?? normalizedWords.last?.end
                lines.append(LyricLine(time: start, end: end, text: cleaned, words: normalizedWords))
            }
            inParagraph = false
            currentStart = nil
            currentEnd = nil
            currentText = ""
            currentWords = []
        default:
            break
        }
    }
}

struct CachedTrackLyrics: Codable, Equatable {
    var providerID: String
    var document: LyricsDocument
    var savedAt: Date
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

    private func fileURL(for trackID: String) -> URL {
        // Stable FNV-1a 64-bit hex filename avoids CryptoKit dependency in pure Foundation tests.
        var hash: UInt64 = 14695981039346656037
        for byte in trackID.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return directory.appendingPathComponent(String(format: "%016llx.json", hash))
    }

    func load(for trackID: String) -> CachedTrackLyrics? {
        ioQueue.sync {
            let url = fileURL(for: trackID)
            guard let data = try? Data(contentsOf: url),
                  let entry = try? JSONDecoder().decode(CachedTrackLyrics.self, from: data),
                  !entry.document.lines.isEmpty else { return nil }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return entry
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
