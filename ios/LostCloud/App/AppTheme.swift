import SwiftUI
import UIKit

enum AppAppearance: String, CaseIterable, Identifiable {
    static let storageKey = "lostcloud.appearance"
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Системная"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor
    static func apply(_ appearance: AppAppearance, to window: UIWindow) {
        let bg = UIColor.lostCloudCanvas
        window.overrideUserInterfaceStyle = appearance.interfaceStyle
        window.backgroundColor = bg
        window.rootViewController?.view.backgroundColor = bg
    }

    @MainActor
    static func applyToWindows(_ appearance: AppAppearance, animated: Bool = false) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                // The last rendered frame still has the old colours, so it can dissolve over the new ones.
                let previous = animated && !window.isHidden ? window.snapshotView(afterScreenUpdates: false) : nil
                apply(appearance, to: window)
                guard let previous else { continue }
                previous.isUserInteractionEnabled = false
                window.addSubview(previous)
                UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                    previous.alpha = 0
                } completion: { _ in
                    previous.removeFromSuperview()
                }
            }
        }
    }
}

// Keep the canvas OLED black even in elevated sheets while controls keep system contrast.
extension UIColor {
    static let lostCloudCanvas = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : UIColor.systemGroupedBackground.resolvedColor(with: traits)
    }
}

private struct ScreenCanvas: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content
                .scrollContentBackground(scheme == .dark ? .hidden : .automatic)
                .background(scheme == .dark ? Color.black : Color.clear, ignoresSafeAreaEdges: .all)
                .toolbarBackground(
                    scheme == .dark ? AnyShapeStyle(Color.black) : AnyShapeStyle(Material.bar),
                    for: .navigationBar, .tabBar
                )
        } else {
            content.background(scheme == .dark ? Color.black : Color.clear, ignoresSafeAreaEdges: .all)
        }
    }
}

extension View {
    func screenCanvas() -> some View { modifier(ScreenCanvas()) }
}

let libraryAccent = Color.accentColor

enum AppAccent {
    static let key = "appearance.accentRGB"
    static let initial = 0xEB5936

    static var currentRGB: Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? initial
    }

    static var currentUIColor: UIColor {
        UIColor(color(currentRGB))
    }

    static func color(_ rgb: Int) -> Color {
        Color(
            .sRGB,
            red: Double((rgb >> 16) & 255) / 255,
            green: Double((rgb >> 8) & 255) / 255,
            blue: Double(rgb & 255) / 255
        )
    }

    static func rgb(_ color: Color) -> Int? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return (byte(r) << 16) | (byte(g) << 8) | byte(b)
    }
}

struct AppAccentModifier: ViewModifier {
    @AppStorage(AppAccent.key) private var rgb = AppAccent.initial

    func body(content: Content) -> some View {
        content.tint(AppAccent.color(rgb))
    }
}
