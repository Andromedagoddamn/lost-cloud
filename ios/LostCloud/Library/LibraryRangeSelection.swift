import SwiftUI
import UIKit

/// The recognizer lives on the list so recycling the first row does not end a drag.
@MainActor
final class LibraryRangeDrag: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    private let markers = NSHashTable<RangeMarker>.weakObjects()
    private weak var scroll: UIScrollView?
    private weak var origin: RangeMarker?
    weak var actionBar: UIView?
    private var link: CADisplayLink?
    private var session: TrackRangeSelection?
    private var selection: Binding<Set<String>>?
    private var lastIndex: Int?
    private var finger = CGPoint.zero
    private var motion: TrackRangeSelection.Motion?

    private lazy var press: UILongPressGestureRecognizer = {
        let recognizer = UILongPressGestureRecognizer(target: self, action: #selector(handle(_:)))
        recognizer.minimumPressDuration = 0
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesBegan = true
        recognizer.delegate = self
        return recognizer
    }()

    var needsAttach: Bool { scroll == nil }

    deinit {
        link?.invalidate()
    }

    func attach(_ marker: RangeMarker, to list: UIScrollView) {
        markers.add(marker)
        guard scroll !== list else { return }
        stop()
        scroll = list
        list.addGestureRecognizer(press)
    }

    func stop() {
        finish()
        scroll?.removeGestureRecognizer(press)
        scroll = nil
    }

    func finish() {
        link?.invalidate()
        link = nil
        origin = nil
        session = nil
        selection = nil
        lastIndex = nil
        motion = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let list = scroll, session == nil, !UIAccessibility.isVoiceOverRunning else { return false }
        let point = touch.location(in: list)
        origin = markers.allObjects.first { marker in
            marker.column(in: list)?.contains(point) == true
        }
        return origin != nil
    }

    // Let the list pan normally everywhere except touches starting in the column.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        otherGestureRecognizer === scroll?.panGestureRecognizer
    }

    @objc private func handle(_ sender: UILongPressGestureRecognizer) {
        guard let window = scroll?.window else { finish(); return }
        finger = sender.location(in: window)
        switch sender.state {
        case .began:
            guard let marker = origin, let start = marker.start?() else { finish(); return }
            if let list = scroll, list.isDecelerating {
                list.setContentOffset(list.contentOffset, animated: false)
            }
            motion = TrackRangeSelection.Motion(y: finger.y, time: CACurrentMediaTime())
            session = start.0
            selection = start.1
            select(start.0.anchor)
            AppHaptics.selection()
            let timer = CADisplayLink(target: self, selector: #selector(tick(_:)))
            timer.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link = timer
            timer.add(to: .main, forMode: .common)
        case .changed:
            update(seconds: 0)
        case .ended:
            update(seconds: 0)
            finish()
        case .cancelled, .failed:
            finish()
        default:
            break
        }
    }

    @objc private func tick(_ timer: CADisplayLink) {
        update(seconds: CGFloat(timer.targetTimestamp - timer.timestamp))
    }

    private func update(seconds: CGFloat) {
        guard session != nil, let list = scroll, let window = list.window,
              window.windowScene?.activationState == .foregroundActive else { finish(); return }
        guard motion?.track(y: finger.y, time: CACurrentMediaTime()) == true, let motion else { return }
        let inset = list.adjustedContentInset
        let top = list.bounds.minY + inset.top
        var bottom = list.bounds.maxY - inset.bottom
        if let bar = actionBar, bar.window === window {
            bottom = min(bottom, bar.convert(bar.bounds, to: list).minY)
        }
        let height = bottom - top
        guard height > 0 else { return }
        let y = list.convert(finger, from: window).y - top
        if seconds > 0 {
            let next = TrackRangeSelection.scrollOffset(
                from: list.contentOffset.y, y: y, height: height, seconds: seconds,
                topInset: inset.top, contentHeight: list.contentSize.height, direction: motion.direction
            )
            guard next != list.contentOffset.y else { return }
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: next), animated: false)
        }

        // Re-read cell frames after scrolling. The original cell can be recycled
        // and the finger may have drifted horizontally away from the checkmarks.
        let visibleTop = list.bounds.minY + inset.top
        let target = visibleTop + min(height, max(0, y))
        var nearest: RangeMarker?
        var distance = CGFloat.infinity
        for marker in markers.allObjects {
            guard let frame = marker.column(in: list),
                  frame.maxY > visibleTop, frame.minY < visibleTop + height else { continue }
            if target >= frame.minY && target < frame.maxY {
                select(marker.index)
                return
            }
            let delta = abs(frame.midY - target)
            if delta < distance {
                distance = delta
                nearest = marker
            }
        }
        if let nearest { select(nearest.index) }
    }

    private func select(_ index: Int) {
        guard index != lastIndex, let session, session.tracks.indices.contains(index) else { return }
        lastIndex = index
        let ids = session.selection(through: index)
        if selection?.wrappedValue != ids { selection?.wrappedValue = ids }
    }
}

struct SelectionBarBoundary: UIViewRepresentable {
    let drag: LibraryRangeDrag

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        drag.actionBar = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        drag.actionBar = view
    }
}

final class RangeMarker: UIView {
    weak var drag: LibraryRangeDrag?
    private weak var cell: UIView?
    var index = 0
    var start: (() -> (TrackRangeSelection, Binding<Set<String>>)?)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachIfPossible()
    }

    func attachIfPossible() {
        guard window != nil else { return }
        var ancestor = superview
        cell = nil
        while let view = ancestor {
            if view is UITableViewCell || view is UICollectionViewCell { cell = view }
            if let list = view as? UIScrollView {
                drag?.attach(self, to: list)
                return
            }
            ancestor = view.superview
        }
    }

    func column(in list: UIScrollView) -> CGRect? {
        guard window != nil, window === list.window, !bounds.isEmpty, isDescendant(of: list) else { return nil }
        let marker = convert(bounds, to: list)
        let row = cell.map { $0.convert($0.bounds, to: list) } ?? marker.insetBy(dx: -24, dy: -16)
        return TrackRangeSelection.columnFrame(
            marker: marker, row: row, rightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft
        )
    }
}

struct RangeTarget: UIViewRepresentable {
    let drag: LibraryRangeDrag
    let index: Int
    let start: () -> (TrackRangeSelection, Binding<Set<String>>)?

    func makeUIView(context: Context) -> RangeMarker {
        let marker = RangeMarker()
        marker.isUserInteractionEnabled = false
        marker.drag = drag
        return marker
    }

    func updateUIView(_ marker: RangeMarker, context: Context) {
        marker.index = index
        marker.start = start
        if drag.needsAttach {
            marker.attachIfPossible()
        }
    }
}
