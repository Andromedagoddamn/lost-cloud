import Foundation

@main
struct EqualizerSettingsTests {
    static func main() {
        let original = [5, 5, -1, 5, 1]
        var eq = EqualizerSettings(saved: "5,5,-1,5,1", savedCustom: "", selected: "")
        precondition(eq.preset == .custom && eq.gains == original)
        for preset in SoundPreset.allCases {
            eq.select(preset)
            precondition(eq.custom == original && eq.gains.count == 5)
            let restored = EqualizerSettings(saved: eq.gains.map(String.init).joined(separator: ","),
                                             savedCustom: "5,5,-1,5,1", selected: preset.rawValue)
            precondition(restored.preset == preset && restored.custom == original)
        }
        eq.select(.custom)
        precondition(eq.gains == original)
        eq.select(.bass)
        eq.set(5, at: 0)
        precondition(eq.preset == .bass)
        eq.set(-20, at: 1)
        precondition(eq.preset == .custom && eq.gains == [5, -12, 0, -1, 0])
        eq.set(22, at: 4)
        eq.set(0, at: 0)
        precondition(eq.gains == [0, -12, 0, -1, 12])
        for bad in ["", "0,0,,0,0", "0,0,0,0,0,0", "12,0,0,0,-13", "5,3,nan,-1,0"] {
            precondition(EqualizerSettings.decode(bad) == nil)
        }
        precondition(EqualizerSettings(saved: "5,3,0,-1,0", savedCustom: "", selected: "").preset == .bass)
        print("Equalizer settings tests passed")
    }
}
