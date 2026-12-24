import UIKit
import AVFoundation
import SwiftUI

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // WebKit's HTML audio element remains on its native output path on iOS.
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
        window.backgroundColor = saved == .light ? .systemGroupedBackground : .black
        let controller = UIHostingController(rootView: NativeRootView())
        controller.view.backgroundColor = window.backgroundColor
        window.rootViewController = controller
        self.window = window
        window.makeKeyAndVisible()
    }
}
