import Foundation

enum AppTab: Int {
    case library = 0
    case discovery = 1
    case statistics = 2
    case settings = 3
}

struct TabSlide {
    enum Style { case prism, openSettings, closeSettings }
    let style: Style
    var duration: Double { style == .prism ? 0.20 : 0.24 }

    // Start moving on the first frame. Keep timing separate from the reversible path.
    static func progress(at time: CGFloat) -> CGFloat {
        let remaining = 1 - min(1, max(0, time))
        return 1 - remaining * remaining
    }

    private let direction: CGFloat

    init?(from: Int, to: Int, rightToLeft: Bool, reduceMotion: Bool) {
        guard from != to, !reduceMotion else { return nil }
        style = to == AppTab.settings.rawValue ? .openSettings : (from == AppTab.settings.rawValue ? .closeSettings : .prism)
        direction = (to > from) != rightToLeft ? 1 : -1
    }

    struct Pose: Equatable {
        var x: CGFloat = 0
        var sx: CGFloat = 1
        var sy: CGFloat = 1
        var angle: CGFloat = 0
        var radius: CGFloat = 0
        var opacity: CGFloat = 1
    }

    func poses(at phase: CGFloat, width: CGFloat) -> (outgoing: Pose, incoming: Pose, fringe: CGFloat) {
        let p = min(1, max(0, phase))
        let peak = 4 * p * (1 - p)
        if style == .prism {
            let a = Pose(x: -direction * width * p, sx: 1 - 0.064 * peak, sy: 1 - 0.016 * peak)
            var b = a
            b.x = direction * width * (1 - p)
            return (a, b, direction * peak)
        }
        // Settings is always the top sheet. Closing walks the opening path backwards.
        let opening = style == .openSettings
        let side = opening ? direction : -direction
        let depth = opening ? p : 1 - p
        let scale = 1 - 0.105 * depth
        let base = Pose(
            x: -side * width * 0.11 * depth,
            sx: scale,
            sy: scale,
            opacity: 1 - 0.46 * depth
        )
        let sheet = Pose(
            x: side * width * (1 - depth),
            sy: 1 - 0.023 * peak,
            angle: -side * 0.034 * peak,
            radius: 22 * peak
        )
        return opening ? (base, sheet, 0) : (sheet, base, 0)
    }
}

/// UIKit cannot start a second transition until `completeTransition` returns.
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
import SwiftUI
import UIKit

@MainActor
final class TabEffects: ObservableObject {
    @Published var phase = 0.0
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

    func selectPage(_ tab: AppTab) {
        selectPage(tab.rawValue)
    }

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
        if index != AppTab.library.rawValue { router?.cancelReveal() }
        return selection.shouldSelect(index)
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        animationControllerForTransitionFrom fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        guard let controllers = viewControllers,
              let from = controllers.firstIndex(of: fromVC),
              let to = controllers.firstIndex(of: toVC),
              let slide = TabSlide(
                  from: from,
                  to: to,
                  rightToLeft: tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft,
                  reduceMotion: UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning
              )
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
                if next != AppTab.library.rawValue {
                    self.router?.cancelReveal()
                }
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
        slide.duration
    }

    // Two narrow spectral edges travel with the live pages without rasterizing full screens.
    private func prismEdge(on page: UIView, right: Bool) -> UIView {
        let width: CGFloat = 12
        let edge = UIView(frame: CGRect(
            x: right ? page.bounds.maxX - width : page.bounds.minX,
            y: page.bounds.minY,
            width: width,
            height: page.bounds.height
        ))
        edge.isUserInteractionEnabled = false
        edge.autoresizingMask = [.flexibleHeight, right ? .flexibleLeftMargin : .flexibleRightMargin]
        let tint = right ? UIColor.systemCyan : UIColor.systemPink
        let gradient = CAGradientLayer()
        gradient.frame = edge.bounds
        gradient.startPoint = CGPoint(x: right ? 1 : 0, y: 0.5)
        gradient.endPoint = CGPoint(x: right ? 0 : 1, y: 0.5)
        gradient.colors = [
            tint.cgColor,
            tint.withAlphaComponent(0.25).cgColor,
            tint.withAlphaComponent(0).cgColor
        ]
        gradient.locations = [0, 0.14, 1]
        edge.layer.addSublayer(gradient)
        edge.alpha = 0
        page.addSubview(edge)
        return edge
    }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let outgoing = context.view(forKey: .from),
              let incoming = context.view(forKey: .to),
              let destination = context.viewController(forKey: .to) else {
            context.completeTransition(false)
            return
        }
        let container = context.containerView
        let width = container.bounds.width
        owner?.beginSlide()
        let slide = self.slide
        let fringe = slide.poses(at: 0.5, width: width).fringe
        incoming.frame = context.finalFrame(for: destination)
        if slide.style == .closeSettings {
            container.insertSubview(incoming, belowSubview: outgoing)
        } else {
            container.addSubview(incoming)
        }
        let edges = fringe == 0 ? [] : [
            prismEdge(on: outgoing, right: fringe > 0),
            prismEdge(on: incoming, right: fringe < 0)
        ]
        let sheet = slide.style == .openSettings ? incoming : outgoing
        let oldRadius = sheet.layer.cornerRadius
        let oldClip = sheet.clipsToBounds
        if slide.style != .prism { sheet.clipsToBounds = true }

        func apply(_ phase: CGFloat) {
            let frame = slide.poses(at: phase, width: width)
            for (page, pose) in [(outgoing, frame.outgoing), (incoming, frame.incoming)] {
                page.transform = CGAffineTransform(translationX: pose.x, y: 0)
                    .rotated(by: pose.angle)
                    .scaledBy(x: pose.sx, y: pose.sy)
                page.alpha = pose.opacity
            }
            for edge in edges { edge.alpha = 0.46 * abs(frame.fringe) }
            if slide.style != .prism {
                sheet.layer.cornerRadius = oldRadius + frame.outgoing.radius + frame.incoming.radius
            }
        }

        apply(0)
        for effect in effects { effect.phase = 1 }
        let steps = 16
        UIView.animateKeyframes(
            withDuration: slide.duration,
            delay: 0,
            options: [.calculationModeLinear, .allowUserInteraction]
        ) {
            for step in 1...steps {
                UIView.addKeyframe(
                    withRelativeStartTime: Double(step - 1) / Double(steps),
                    relativeDuration: 1 / Double(steps)
                ) {
                    apply(TabSlide.progress(at: CGFloat(step) / CGFloat(steps)))
                }
            }
        } completion: { [weak owner] _ in
            let completed = !context.transitionWasCancelled
            for edge in edges { edge.removeFromSuperview() }
            (completed ? outgoing : incoming).removeFromSuperview()
            sheet.layer.cornerRadius = oldRadius
            sheet.clipsToBounds = oldClip
            outgoing.transform = .identity
            incoming.transform = .identity
            outgoing.alpha = 1
            incoming.alpha = 1
            context.completeTransition(completed)
            owner?.finishSlide()
        }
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
            self.tabs?.selectPage(.library)
        }
    }

    func cancelReveal() {
        revealTask?.cancel()
        pendingReveal = nil
    }

    func showSettings() {
        cancelReveal()
        tabs?.selectPage(.settings)
    }
}
#endif
