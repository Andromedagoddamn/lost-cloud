import UIKit
import AVFoundation
import SwiftUI

/// Keeps Apple ProMotion displays locked at 120 Hz while the app is active in
/// foreground, preventing iOS adaptive refresh rate step-downs to 60/80 Hz during
/// drags, springs, scrolling, and transitions. Pauses automatically in background.
@MainActor
final class ProMotionLock {
    static let shared = ProMotionLock()
    private var displayLink: CADisplayLink?

    func start() {
        if displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            }
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = false
    }

    func pause() {
        displayLink?.isPaused = true
    }

    @objc private func tick() {}
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // The playback category permits audio with the screen locked or the app in the background.
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        } catch {
            NSLog("LostCloud: unable to configure audio session: %@", error.localizedDescription)
        }
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let saved = AppAppearance(rawValue: UserDefaults.standard.string(forKey: AppAppearance.storageKey) ?? "") ?? .system
        window.overrideUserInterfaceStyle = saved.interfaceStyle
        window.backgroundColor = .lostCloudCanvas
        if #unavailable(iOS 16) {
            // SwiftUI List and Form use UITableView on iOS 15.
            UITableView.appearance(for: UITraitCollection(userInterfaceStyle: .dark)).backgroundColor = .black
        }
        let controller = UIHostingController(rootView: NativeRootView())
        controller.view.backgroundColor = window.backgroundColor
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
        ProMotionLock.shared.start()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        ProMotionLock.shared.start()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        ProMotionLock.shared.pause()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        ProMotionLock.shared.pause()
    }
}
