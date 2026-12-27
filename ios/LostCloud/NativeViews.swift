import SwiftUI
import UIKit
import Combine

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
    static func applyToWindows(_ appearance: AppAppearance) {
        let bg = UIColor.lostCloudCanvas
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = appearance.interfaceStyle
                window.backgroundColor = bg
                window.rootViewController?.view.backgroundColor = bg
            }
        }
    }
}

// Keep the canvas black even in elevated sheets. Controls retain system contrast.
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
                .toolbarBackground(scheme == .dark ? AnyShapeStyle(Color.black) : AnyShapeStyle(Material.bar), for: .navigationBar, .tabBar)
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

    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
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
        content.accentColor(AppAccent.color(rgb))
    }
}

/// Non-publishing root service container so NativeRootView NEVER invalidates all
/// four tabs on play/pause/skip/auto-cache/sync updates.
@MainActor
private final class AppServices: ObservableObject {
    let library: LibraryStore
    let player: PlayerStore
    let listening: ListeningTracker
    let router = LibraryRouter()
    private var subscriptions = Set<AnyCancellable>()

    init() {
        let library = LibraryStore()
        let player = PlayerStore(server: library.serverURL)
        player.bindLibrary(library)
        self.library = library
        self.player = player
        self.listening = ListeningTracker(player: player, library: library)
        router.library = library
        library.feedback = player.feedback
        player.restore(using: library)
        // Do not count restoring a paused session or buffering as a listen.
        library.$serverURL.removeDuplicates().dropFirst()
            .sink { [weak player, weak router = self.router] server in
                router?.cancelReveal()
                player?.feedback.undoRemoval()
                player?.feedback.dismiss()
                player?.switchServer(to: server)
            }.store(in: &subscriptions)
        player.clock.$elapsed
            .receive(on: DispatchQueue.main)
            .compactMap { [weak player, weak library] position -> (URL, Track)? in
                guard let player, let library, let track = player.current,
                      position > 0, player.phase == .playing else { return nil }
                return (library.serverURL, track)
            }
            .removeDuplicates { $0.0 == $1.0 && $0.1.id == $1.1.id }
            .sink { [weak library] item in library?.recordRecent(item.1) }
            .store(in: &subscriptions)
        player.$errorMessage.removeDuplicates().compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak player] message in
                guard player?.errorMessage == message else { return }
                player?.feedback.show(message)
            }.store(in: &subscriptions)
    }
}

struct NativeRootView: View {
    @StateObject private var services: AppServices
    @ObservedObject private var presence: PlaybackPresence
    @ObservedObject private var router: LibraryRouter
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @State private var miniFrame: CGRect = .zero

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    init() {
        let services = AppServices()
        _services = StateObject(wrappedValue: services)
        _router = ObservedObject(wrappedValue: services.router)
        _presence = ObservedObject(wrappedValue: services.player.presence)
    }

    var body: some View {
        let library = services.library
        let player = services.player
        ZStack {
            NativeTabs(services: services, miniFrame: $miniFrame)
                .ignoresSafeArea()
                .accessibilityHidden(router.playerExpanded)
            if presence.hasCurrent && miniFrame != .zero {
                PlayerTransition(library: library, player: player, miniFrame: miniFrame)
                    .environmentObject(router)
            }
            FeedbackOverlay(
                feedback: player.feedback,
                anchor: presence.hasCurrent ? miniFrame : .zero,
                expanded: router.playerExpanded
            )
        }
        .onChange(of: presence.hasCurrent) { active in
            if !active {
                router.playerExpanded = false
                miniFrame = .zero
            }
        }
        .modifier(AppAccentModifier())
        .coordinateSpace(name: "playerRoot")
        .preferredColorScheme(appearance.colorScheme)
        .onAppear { AppAppearance.applyToWindows(appearance) }
        .onChange(of: appearanceRaw) { _ in AppAppearance.applyToWindows(appearance) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await services.listening.flush() }
        }
        .task {
            await library.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                if library.status?.syncRunning == true { await library.refresh() }
            }
        }
    }
}

/// Keep one hosting controller per tab so switching never rebuilds a list or
/// drops its navigation stack, scroll position or search text.
private struct NativeTabs: UIViewControllerRepresentable {
    @AppStorage(AppAccent.key) private var rgb = AppAccent.initial
    let services: AppServices
    @Binding var miniFrame: CGRect

    func makeUIViewController(context: Context) -> MusicTabController {
        let tabs = MusicTabController()
        tabs.router = services.router
        services.router.tabs = tabs
        let library = services.library
        let player = services.player
        let frame = $miniFrame

        func page<Content: View>(_ index: Int, _ title: String, _ symbol: String,
                                 @ViewBuilder content: () -> Content) -> UIViewController {
            let navigation = NativeNavigation(presence: player.presence, content: content())
                .modifier(TabMotionEffect(effects: tabs.effects(for: index)))
                .modifier(AppAccentModifier())
                .environmentObject(services.listening)
                .environmentObject(services.router)
                .onPreferenceChange(MiniPlayerFrameKey.self) { [weak tabs] value in
                    if let anchor = tabs?.playerFrame(value, from: index) {
                        frame.wrappedValue = anchor
                    }
                }
            let host = UIHostingController(rootView: navigation)
            host.tabBarItem = UITabBarItem(title: title, image: UIImage(systemName: symbol), tag: index)
            return host
        }

        tabs.viewControllers = [
            page(0, "Медиатека", "square.stack.3d.up.fill") {
                LibraryScreen(library: library, player: player)
            },
            page(1, "Поиск", "magnifyingglass") {
                DiscoveryScreen(library: library, player: player)
            },
            page(2, "Статистика", "chart.bar.xaxis") {
                StatisticsScreen(store: library, player: player)
            },
            page(3, "Настройки", "slider.horizontal.3") {
                SettingsScreen(player: player, store: library)
            }
        ]
        tabs.tabBar.tintColor = UIColor(AppAccent.color(rgb))
        return tabs
    }

    // The stores, appearance and playback presence are observed by the hosted views.
    func updateUIViewController(_ controller: MusicTabController, context: Context) {
        controller.tabBar.tintColor = UIColor(AppAccent.color(rgb))
    }
}

private struct TabMotionEffect: ViewModifier {
    @ObservedObject var effects: TabEffects

    func body(content: Content) -> some View {
        content.modifier(TabSoftening(animatableData: effects.phase))
            // Re-emit the settled page's anchor even when its size never changed.
            .transformPreference(MiniPlayerFrameKey.self) { anchor in
                if effects.phase != 0 { anchor = .zero }
            }
    }
}

private struct NativeNavigation<Content: View>: View {
    @ObservedObject var presence: PlaybackPresence
    let content: Content

    var body: some View {
        NavigationView {
            content
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if presence.hasCurrent {
                        Color.clear.frame(height: 76)
                            .allowsHitTesting(false)
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key: MiniPlayerFrameKey.self, value: proxy.frame(in: .global))
                            })
                    }
                }
        }
        .navigationViewStyle(.stack)
    }
}

private struct MiniPlayerFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

func timeString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "0:00" }
    let n = Int(seconds)
    let m = n / 60
    let s = n % 60
    return s < 10 ? "\(m):0\(s)" : "\(m):\(s)"
}
