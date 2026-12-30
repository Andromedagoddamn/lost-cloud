import AVFoundation
import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // The playback category permits audio with the screen locked or in the background.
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

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let saved = AppAppearance(rawValue: UserDefaults.standard.string(forKey: AppAppearance.storageKey) ?? "") ?? .system
        if #unavailable(iOS 16) {
            // SwiftUI List and Form use UITableView on iOS 15.
            UITableView.appearance(for: UITraitCollection(userInterfaceStyle: .dark)).backgroundColor = .black
        }
        let controller = UIHostingController(rootView: NativeRootView())
        window.rootViewController = controller
        AppAppearance.apply(saved, to: window)
        self.window = window
        window.makeKeyAndVisible()
    }
}
