import Foundation

enum SoundPreset: String, CaseIterable {
    case custom = "Свой", flat = "Ровно", bass = "Бас", voice = "Вокал", soft = "Мягкий"

    var title: String {
        switch self {
        case .custom: return "Свой звук"
        case .flat: return "Ровный звук"
        case .bass: return "Больше баса"
        case .voice: return "Вокал"
        case .soft: return "Мягкий звук"
        }
    }

    func values(custom: [Int]) -> [Int] {
        switch self {
        case .custom: return custom
        case .flat: return [0, 0, 0, 0, 0]
        case .bass: return [5, 3, 0, -1, 0]
        case .voice: return [-2, 0, 3, 3, 0]
        case .soft: return [2, 1, 0, -2, -3]
        }
    }
}

struct EqualizerSettings {
    static let enabledKey = "lostcloud.eq.enabled"
    static let gainsKey = "lostcloud.eq.gains"
    static let customKey = "lostcloud.eq.custom"
    static let presetKey = "lostcloud.eq.preset"
    static let frequencies = ["60 Гц", "250 Гц", "1 кГц", "4 кГц", "12 кГц"]

    private(set) var preset: SoundPreset
    private(set) var custom: [Int]
    var gains: [Int] { preset.values(custom: custom) }

    init(saved: String, savedCustom: String, selected: String) {
        let values = Self.decode(saved) ?? [0, 0, 0, 0, 0]
        let previous = SoundPreset(rawValue: selected)
        let match = SoundPreset.allCases.first { $0 != .custom && $0.values(custom: []) == values }
        preset = previous == .custom ? .custom : (match ?? .custom)
        custom = preset == .custom ? values : (Self.decode(savedCustom) ?? values)
    }

    static func decode(_ text: String) -> [Int]? {
        let fields = text.split(separator: ",", omittingEmptySubsequences: false)
        let values = fields.compactMap { Int($0) }
        guard fields.count == 5, values.count == 5, values.allSatisfy({ (-12...12).contains($0) }) else { return nil }
        return values
    }

    static func encode(_ values: [Int]) -> String {
        values.map(String.init).joined(separator: ",")
    }

    mutating func select(_ selection: SoundPreset) { preset = selection }

    mutating func set(_ value: Int, at index: Int) {
        let bounded = min(12, max(-12, value))
        guard gains.indices.contains(index), gains[index] != bounded else { return }
        custom = gains
        custom[index] = bounded
        preset = .custom
    }
}
