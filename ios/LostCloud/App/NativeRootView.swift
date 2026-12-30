import SwiftUI
import UIKit

struct NativeRootView: View {
    @StateObject private var services = AppServices()

    var body: some View {
        NativeRootContent(
            services: services,
            presence: services.player.presence,
            router: services.router
        )
    }
}

private struct NativeRootContent: View {
    let services: AppServices
    @ObservedObject var presence: PlaybackPresence
    @ObservedObject var router: LibraryRouter
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @State private var miniFrame: CGRect = .zero

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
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

        func page<Content: View>(
            _ tab: AppTab,
            _ title: String,
            _ symbol: String,
            @ViewBuilder content: () -> Content
        ) -> UIViewController {
            let index = tab.rawValue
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
            page(.library, "Медиатека", "square.stack.3d.up.fill") {
                LibraryScreen(library: library, player: player)
            },
            page(.discovery, "Поиск", "magnifyingglass") {
                DiscoveryScreen(library: library, player: player)
            },
            page(.statistics, "Статистика", "chart.bar.xaxis") {
                StatisticsScreen(store: library, player: player)
            },
            page(.settings, "Настройки", "slider.horizontal.3") {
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
        content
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
