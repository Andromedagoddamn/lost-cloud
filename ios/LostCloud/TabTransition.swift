import Foundation

struct TabSlide {
    static let duration = 0.21
    private let direction: CGFloat

    init?(from: Int, to: Int, rightToLeft: Bool, reduceMotion: Bool) {
        guard from != to, !reduceMotion else { return nil }
        direction = (to > from) != rightToLeft ? 1 : -1
    }

    // One screen even when skipping intermediate tabs. No overshoot exposing the canvas.
    func distance(width: CGFloat) -> CGFloat { direction * width }

    static func blur(at phase: Double) -> CGFloat {
        let t = min(1, max(0, phase))
        // Peak during the fast first quarter, then settle to a crisp resting page.
        return CGFloat(17 * t * pow(1 - t, 3))
    }
}

/// UIKit cannot start a second transition until completeTransition returns.
struct TabSelection {
    private var moving = false
    private var pending: Int?

    func playerFrame(_ frame: CGRect, from index: Int, selected: Int) -> CGRect? {
        guard !moving, index == selected, !frame.isEmpty else { return nil }
        return frame
    }

    mutating func begin() { moving = true }

    mutating func shouldSelect(_ index: Int) -> Bool {
        guard moving else { return true }
        pending = index
        return false
    }

    mutating func finish(selected: Int) -> Int? {
        defer {
            moving = false
            pending = nil
        }
        return pending == selected ? nil : pending
    }
}

#if canImport(UIKit)
import UIKit
import SwiftUI

@MainActor
final class TabEffects: ObservableObject {
    @Published var phase = 0.0
}

struct TabSoftening: ViewModifier, Animatable {
    var animatableData: Double

    func body(content: Content) -> some View {
        content.blur(radius: TabSlide.blur(at: animatableData))
    }
}

final class MusicTabController: UITabBarController, UITabBarControllerDelegate {
    private var selection = TabSelection()
    private var pageEffects: [Int: TabEffects] = [:]

    func effects(for index: Int) -> TabEffects {
        if let effect = pageEffects[index] { return effect }
        let effect = TabEffects()
        pageEffects[index] = effect
        return effect
    }

    weak var router: LibraryRouter?

    func selectPage(_ index: Int) {
        guard viewControllers?.indices.contains(index) == true,
              selection.shouldSelect(index), index != selectedIndex else { return }
        selectedIndex = index
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        delegate = self
        view.backgroundColor = .lostCloudCanvas
    }

    func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
        guard let index = viewControllers?.firstIndex(of: viewController) else { return false }
        if index != 0 { router?.cancelReveal() }
        return selection.shouldSelect(index)
    }

    func tabBarController(_ tabBarController: UITabBarController,
                          animationControllerForTransitionFrom fromVC: UIViewController,
                          to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        guard let controllers = viewControllers,
              let from = controllers.firstIndex(of: fromVC), let to = controllers.firstIndex(of: toVC),
              let slide = TabSlide(from: from, to: to,
                                   rightToLeft: tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft,
                                   reduceMotion: UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning)
        else { return nil }
        return TabAnimator(slide: slide, owner: self, effects: [effects(for: from), effects(for: to)])
    }

    func playerFrame(_ frame: CGRect, from index: Int) -> CGRect? {
        selection.playerFrame(frame, from: index, selected: selectedIndex)
    }

    fileprivate func beginSlide() {
        selection.begin()
    }

    fileprivate func finishSlide() {
        // Leave UIKit's selection callback before applying the most recent tap.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let next = self.selection.finish(selected: self.selectedIndex)
            for effect in self.pageEffects.values where effect.phase != 0 {
                effect.phase = 0
            }
            if let next, self.viewControllers?.indices.contains(next) == true {
                self.selectedIndex = next
            }
        }
    }
}

private final class TabAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let slide: TabSlide
    private weak var owner: MusicTabController?

    private let effects: [TabEffects]

    init(slide: TabSlide, owner: MusicTabController, effects: [TabEffects]) {
        self.effects = effects
        self.slide = slide
        self.owner = owner
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        TabSlide.duration
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let outgoing = context.view(forKey: .from), let incoming = context.view(forKey: .to),
              let destination = context.viewController(forKey: .to) else {
            context.completeTransition(false)
            return
        }
        let container = context.containerView
        let travel = slide.distance(width: container.bounds.width)
        owner?.beginSlide()
        incoming.frame = context.finalFrame(for: destination)
        container.addSubview(incoming)
        incoming.layoutIfNeeded()
        incoming.transform = CGAffineTransform(translationX: travel, y: 0)

        // Only the two child views move. The native tab bar and player remain live.
        let animator = UIViewPropertyAnimator(
            duration: TabSlide.duration,
            controlPoint1: CGPoint(x: 0.17, y: 0.88),
            controlPoint2: CGPoint(x: 0.29, y: 1)
        ) {
            outgoing.transform = CGAffineTransform(translationX: -travel, y: 0)
            incoming.transform = .identity
        }
        animator.isUserInteractionEnabled = false
        animator.addCompletion { [weak owner] _ in
            let completed = !context.transitionWasCancelled
            (completed ? outgoing : incoming).removeFromSuperview()
            outgoing.transform = .identity
            incoming.transform = .identity
            context.completeTransition(completed)
            owner?.finishSlide()
        }
        // The destination must be laid out at phase zero on its first appearance.
        withAnimation(.linear(duration: TabSlide.duration)) {
            for effect in effects { effect.phase = 1 }
        }
        animator.startAnimation()
    }
}

@MainActor
final class LibraryRouter: ObservableObject {
    @Published var playerExpanded = false
    @Published var pendingReveal: Track?
    weak var tabs: MusicTabController?
    weak var library: LibraryStore?
    private var revealTask: Task<Void, Never>?

    func reveal(_ track: Track, server: URL) {
        cancelReveal()
        revealTask = Task { [weak self] in
            // Let the player settle before navigating behind it.
            if !UIAccessibility.isReduceMotionEnabled {
                do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            }
            guard !Task.isCancelled, let self, self.library?.serverURL == server else { return }
            self.pendingReveal = track
            self.tabs?.selectPage(0)
        }
    }

    func cancelReveal() {
        revealTask?.cancel()
        pendingReveal = nil
    }

    func showSettings() {
        cancelReveal()
        tabs?.selectPage(3)
    }
}
#endif
