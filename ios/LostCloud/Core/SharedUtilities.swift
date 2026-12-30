import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Flexible JSON Decoding

struct FlexibleCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }

    init(_ name: String) {
        self.stringValue = name
        self.intValue = nil
    }
}

extension KeyedDecodingContainer where Key == FlexibleCodingKey {
    func decodeFlexible<T: Decodable>(_ type: T.Type, _ primary: String, _ alternate: String) throws -> T {
        let first = FlexibleCodingKey(primary)
        if contains(first) { return try decode(type, forKey: first) }
        return try decode(type, forKey: FlexibleCodingKey(alternate))
    }

    func decodeFlexibleIfPresent<T: Decodable>(_ type: T.Type, _ primary: String, _ alternate: String) throws -> T? {
        let first = FlexibleCodingKey(primary)
        if contains(first) { return try decodeIfPresent(type, forKey: first) }
        return try decodeIfPresent(type, forKey: FlexibleCodingKey(alternate))
    }

    func decodeFlexibleStringID(_ primary: String, _ alternate: String? = nil) throws -> String {
        let key: FlexibleCodingKey
        let first = FlexibleCodingKey(primary)
        if contains(first) {
            key = first
        } else if let alternate {
            key = FlexibleCodingKey(alternate)
        } else {
            key = first
        }
        if let stringID = try? decode(String.self, forKey: key) {
            return stringID
        }
        if let intID = try? decode(Int64.self, forKey: key) {
            return String(intID)
        }
        return String(try decode(UInt64.self, forKey: key))
    }
}

enum NativeAPIError: LocalizedError {
    case invalidServerURL
    case invalidRequestURL
    case invalidTrackID
    case invalidResponse
    case invalidJSON
    case incompleteCatalog
    case server(statusCode: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Укажите адрес сервера HTTP или HTTPS без пути, учётных данных и параметров."
        case .invalidRequestURL:
            return "Некорректный адрес запроса к серверу."
        case .invalidTrackID:
            return "Некорректный идентификатор трека."
        case .invalidResponse:
            return "Сервер вернул некорректный ответ."
        case .invalidJSON:
            return "Не удалось прочитать ответ сервера."
        case .incompleteCatalog:
            return "Сервер вернул неполную коллекцию. Попробуйте обновить её ещё раз."
        case let .server(statusCode, message):
            if let message, !message.isEmpty {
                return "\(message) (HTTP \(statusCode))"
            }
            return "Ошибка сервера (HTTP \(statusCode))."
        }
    }
}

struct EmptyAPIResponse: Decodable {}

// MARK: - Error Helpers

func isCancellationError(_ error: Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
}

func localizedAPIError(_ error: Error) -> String {
    if let api = error as? NativeAPIError { return api.localizedDescription }
    return error.localizedDescription
}

// MARK: - URL & Query Helpers

enum APIQueryBuilder {
    private static let unreservedSegment = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encodePathSegment(_ value: String) -> String? {
        guard !value.isEmpty, value != ".", value != ".." else { return nil }
        return value.addingPercentEncoding(withAllowedCharacters: unreservedSegment)
    }

    /// Encodes query parameters while escaping literal `+` so FastAPI does not decode it as a space.
    static func encodeQuery(_ items: [URLQueryItem]) -> String {
        var components = URLComponents()
        components.queryItems = items
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        guard let a = URLComponents(url: first, resolvingAgainstBaseURL: false),
              let b = URLComponents(url: second, resolvingAgainstBaseURL: false),
              let scheme = a.scheme?.lowercased(), ["http", "https"].contains(scheme),
              scheme == b.scheme?.lowercased(),
              let host = a.host?.lowercased(), !host.isEmpty, host == b.host?.lowercased(),
              a.user == nil, a.password == nil, b.user == nil, b.password == nil else {
            return false
        }
        let defaultPort = scheme == "https" ? 443 : 80
        return (a.port ?? defaultPort) == (b.port ?? defaultPort)
    }

    static func isHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Resolves either an absolute HTTP(S) URL or a path relative to the selected server.
    static func resolveRemoteURL(_ raw: String?, relativeTo server: URL) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if let absolute = URL(string: raw), let scheme = absolute.scheme?.lowercased() {
            return (scheme == "http" || scheme == "https") ? absolute : nil
        }
        return URL(string: raw, relativeTo: server)?.absoluteURL
    }
}

enum SoundCloudURL {
    static func isValidHost(_ host: String) -> Bool {
        let lowered = host.lowercased()
        return lowered == "soundcloud.com" || lowered.hasSuffix(".soundcloud.com")
    }

    static func validated(_ raw: String?) -> URL? {
        guard let raw,
              let url = URL(string: raw),
              APIQueryBuilder.isHTTPURL(url),
              url.user == nil, url.password == nil,
              let host = url.host, isValidHost(host) else { return nil }
        return url
    }

    static func isSupportedLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = validated(trimmed),
              let host = url.host?.lowercased(),
              ["soundcloud.com", "m.soundcloud.com", "on.soundcloud.com", "www.soundcloud.com"].contains(host),
              url.path.count > 1 else { return false }
        return true
    }

    static func profileSlug(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = validated(trimmed),
              let host = url.host?.lowercased(),
              host == "soundcloud.com" || host == "www.soundcloud.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 1, let slug = parts.first, !slug.isEmpty else { return nil }
        return slug
    }
}

// MARK: - Cache Storage & Hashing

enum CacheStorage {
    static func applicationSupportDirectory(subpath: String? = nil, excludeFromBackup: Bool = true) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var folder = subpath.map { base.appendingPathComponent($0, isDirectory: true) } ?? base
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if excludeFromBackup {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        return folder
    }

    static func writeProtectedAtomic(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    private static let hexLUT: [UInt8] = [
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
        0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66
    ]

    /// Lowercase hexadecimal encoding using a static 16-byte ASCII lookup table
    /// written directly into the destination string's UTF-8 buffer (zero intermediate allocations).
    static func hexString<B: ContiguousBytes>(_ bytes: B) -> String {
        bytes.withUnsafeBytes { raw in
            let byteCount = raw.count
            guard byteCount > 0 else { return "" }
            let charCount = byteCount &* 2
            return String(unsafeUninitializedCapacity: charCount) { out in
                hexLUT.withUnsafeBufferPointer { lut in
                    var offset = 0
                    for byte in raw {
                        out[offset] = lut[Int(byte >> 4)]
                        out[offset &+ 1] = lut[Int(byte & 0x0F)]
                        offset &+= 2
                    }
                }
                return charCount
            }
        }
    }

    #if canImport(CryptoKit)
    static func sha256Hex(_ input: String) -> String {
        var hasher = SHA256()
        var copy = input
        copy.withUTF8 { buffer in
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
        }
        return hexString(hasher.finalize())
    }
    #endif
}

// MARK: - Formatting & Russian Pluralization

func timeString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "0:00" }
    let n = Int(seconds)
    let m = n / 60
    let s = n % 60
    return s < 10 ? "\(m):0\(s)" : "\(m):\(s)"
}

enum RussianPlural {
    static func group(_ value: Int) -> String {
        let negative = value < 0
        let digits = String(abs(value))
        guard digits.count > 3 else { return negative ? "-\(digits)" : digits }
        var out = ""
        out.reserveCapacity(digits.count + digits.count / 3)
        for (offset, ch) in digits.enumerated() {
            let remaining = digits.count - offset
            if offset > 0 && remaining % 3 == 0 { out.append("\u{00A0}") }
            out.append(ch)
        }
        return negative ? "-\(out)" : out
    }

    static func format(_ count: Int, one: String, few: String, many: String, grouped: Bool = false) -> String {
        let absCount = abs(count)
        let mod100 = absCount % 100
        let mod10 = absCount % 10
        let noun: String
        if mod100 >= 11 && mod100 <= 14 {
            noun = many
        } else if mod10 == 1 {
            noun = one
        } else if mod10 >= 2 && mod10 <= 4 {
            noun = few
        } else {
            noun = many
        }
        let numberText = grouped ? group(count) : String(count)
        return "\(numberText) \(noun)"
    }

    static func tracks(_ count: Int, grouped: Bool = false) -> String {
        format(count, one: "трек", few: "трека", many: "треков", grouped: grouped)
    }
}

@MainActor
enum DateFormatting {
    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let sqliteUTC: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let mediumDateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func parseISO(_ raw: String) -> Date? {
        isoFractional.date(from: raw) ?? isoPlain.date(from: raw) ?? sqliteUTC.date(from: raw)
    }

    static func syncMediumDateTime(_ raw: String) -> String {
        guard let date = parseISO(raw) else { return raw }
        return mediumDateTime.string(from: date)
    }
}

// MARK: - Unified Sync History Models

struct SyncHistoryPage: Decodable {
    let items: [SyncHistoryRun]
}

struct SyncHistoryRun: Decodable, Identifiable {
    let id: Int
    let startedAt: String
    let finishedAt: String?
    let status: String
    let newTracks: Int
    let error: String?
    let trackCount: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: FlexibleCodingKey.self)
        id = try container.decode(Int.self, forKey: FlexibleCodingKey("id"))
        startedAt = try container.decodeFlexibleIfPresent(String.self, "started_at", "startedAt") ?? ""
        finishedAt = try container.decodeFlexibleIfPresent(String.self, "finished_at", "finishedAt")
        status = try container.decodeIfPresent(String.self, forKey: FlexibleCodingKey("status")) ?? ""
        newTracks = try container.decodeFlexibleIfPresent(Int.self, "new_tracks", "newTracks") ?? 0
        error = try container.decodeIfPresent(String.self, forKey: FlexibleCodingKey("error"))
        trackCount = try container.decodeFlexibleIfPresent(Int.self, "track_count", "trackCount") ?? 0
    }
}

struct SyncRunTracks: Decodable {
    let items: [SyncRunTrack]
}

struct SyncRunTrack: Decodable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let status: String
    let error: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: FlexibleCodingKey.self)
        id = try container.decodeFlexibleStringID("id", "track_id")
        title = try container.decodeIfPresent(String.self, forKey: FlexibleCodingKey("title")) ?? ""
        artist = try container.decodeIfPresent(String.self, forKey: FlexibleCodingKey("artist")) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: FlexibleCodingKey("status")) ?? ""
        error = try container.decodeFlexibleIfPresent(String.self, "error", "message")
    }
}

// MARK: - UIKit Helpers

#if canImport(UIKit)
@MainActor
enum AppHaptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)

    static func selection() {
        selectionGenerator.selectionChanged()
    }

    static func lightImpact() {
        lightImpactGenerator.impactOccurred()
    }
}

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
#endif
