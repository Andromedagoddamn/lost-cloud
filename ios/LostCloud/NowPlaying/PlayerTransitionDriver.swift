import Foundation

private func boundedProgress(_ value: CGFloat) -> CGFloat {
    value.isFinite ? min(1, max(0, value)) : 0
}

/// Evaluate the damped spring at absolute elapsed time so a missed frame never changes its path.
struct PlayerSpring {
    private static let omega = 2 * Double.pi / 0.48
    private static let decay = 0.86 * omega
    private static let frequency = sqrt(omega * omega - decay * decay)

    private let start: CGFloat
    private let target: CGFloat
    private let cosine: Double
    private let sine: Double
    let duration: TimeInterval

    init(from start: CGFloat, to target: CGFloat, initialVelocity: CGFloat) {
        let start = boundedProgress(start)
        let target = boundedProgress(target)
        self.start = start
        self.target = target

        // t * exp(-decay * t) peaks at 1 / (decay * e). Limit an outward fling
        // near the opposite edge so it can turn around without sticking to that edge.
        let limit = Self.decay * exp(1.0)
        let speed = initialVelocity.isFinite ? Double(initialVelocity) : 0
        let velocity = min(Double(1 - start) * limit, max(-Double(start) * limit, speed))
        let offset = Double(start - target)
        cosine = offset
        sine = (velocity + Self.decay * offset) / Self.frequency

        // First zero of the remaining displacement. Stop there even if a frame skips
        // over the entire overshoot, so a hidden surface can never reappear.
        let direction: Double = target > start ? 1 : -1
        duration = start == target ? 0 : atan2(abs(offset), direction * sine) / Self.frequency
    }

    func progress(at elapsed: TimeInterval) -> CGFloat {
        guard elapsed < duration else { return target }
        guard elapsed > 0 else { return start }
        let angle = Self.frequency * elapsed
        let displacement = exp(-Self.decay * elapsed) * (cosine * cos(angle) + sine * sin(angle))
        return boundedProgress(target + CGFloat(displacement))
    }
}

/// Linear interpolation between endpoints with a smoothstep time parameter for Reduce Motion.
struct PlayerLinearCurve {
    static let duration: TimeInterval = 0.18
    private let start: CGFloat
    private let target: CGFloat

    init(from start: CGFloat, to target: CGFloat) {
        self.start = boundedProgress(start)
        self.target = boundedProgress(target)
    }

    func progress(at elapsed: TimeInterval) -> CGFloat {
        guard elapsed < Self.duration else { return target }
        guard elapsed > 0 else { return start }
        let t = CGFloat(elapsed / Self.duration)
        return start + (target - start) * t * t * (3 - 2 * t)
    }
}

/// Ease-out travel between two page offsets, evaluated at absolute elapsed time.
struct PlayerGlide {
    let start: CGFloat
    let target: CGFloat
    let duration: TimeInterval

    func offset(at elapsed: TimeInterval) -> CGFloat {
        guard duration > 0, elapsed < duration else { return target }
        guard elapsed > 0 else { return start }
        let rest = CGFloat(1 - elapsed / duration)
        return target + (start - target) * rest * rest * rest
    }
}

struct PlayerProgressVelocityTracker {
    private static let window: TimeInterval = 0.070
    private static let pause: TimeInterval = 0.090
    private var samples: [(time: TimeInterval, progress: CGFloat)] = []

    mutating func record(progress: CGFloat, time: TimeInterval) {
        guard progress.isFinite, time.isFinite else { return }
        if let latest = samples.last, time <= latest.time { return }
        samples.removeAll { time - $0.time > Self.window }
        samples.append((time, boundedProgress(progress)))
    }

    /// Slope of a least-squares line through recent displayed positions, in progress/second.
    func velocity(at time: TimeInterval) -> CGFloat {
        guard time.isFinite, samples.count >= 2, let last = samples.last,
              time >= last.time, time - last.time < Self.pause else { return 0 }

        // Center the timestamps before squaring them. Gesture dates may be far from zero.
        let count = Double(samples.count)
        let meanTime = samples.reduce(0.0) { $0 + ($1.time - last.time) } / count
        let meanProgress = samples.reduce(0.0) { $0 + Double($1.progress) } / count
        var covariance = 0.0
        var variance = 0.0
        for sample in samples {
            let dt = (sample.time - last.time) - meanTime
            covariance += dt * (Double(sample.progress) - meanProgress)
            variance += dt * dt
        }
        guard variance > 0 else { return 0 }
        let velocity = covariance / variance
        return velocity.isFinite ? CGFloat(min(8, max(-8, velocity))) : 0
    }
}

#if canImport(UIKit) && canImport(QuartzCore)
import Combine
import QuartzCore
import UIKit

@MainActor
final class PlayerTransitionDriver: ObservableObject {
    enum Phase: Equatable { case idle, dragging, settling }

    @Published private(set) var progress: CGFloat = 0
    @Published private(set) var phase: Phase = .idle
    var isTransitioning: Bool { phase != .idle }

    @MainActor
    private final class DisplayTarget: NSObject {
        weak var driver: PlayerTransitionDriver?

        @objc func tick(_ link: CADisplayLink) {
            guard let driver else {
                link.invalidate()
                return
            }
            driver.advance(link)
        }
    }

    private struct Settlement {
        let target: CGFloat
        let startTime: CFTimeInterval
        let position: (TimeInterval) -> CGFloat
        let completion: @MainActor (Bool) -> Void
    }

    private var link: CADisplayLink?
    private var settlement: Settlement?
    private var tracker = PlayerProgressVelocityTracker()

    deinit {
        link?.invalidate()
    }

    func beginDrag() {
        // Keep the last displayed position, including when interrupting a spring.
        stop()
        phase = .dragging
    }

    func updateDrag(progress value: CGFloat, time: TimeInterval) {
        guard phase == .dragging, value.isFinite else { return }
        let position = boundedProgress(value)
        tracker.record(progress: position, time: time)
        if progress != position { progress = position }
    }

    func settle(to target: CGFloat, time: TimeInterval, reduceMotion: Bool,
                initialVelocity: CGFloat? = nil, onSettled: @escaping @MainActor (Bool) -> Void) {
        let destination = boundedProgress(target)
        let velocity = initialVelocity ?? tracker.velocity(at: time)
        stop()
        guard progress != destination else {
            phase = .idle
            onSettled(destination >= 0.5)
            return
        }

        let position: (TimeInterval) -> CGFloat
        if reduceMotion {
            position = PlayerLinearCurve(from: progress, to: destination).progress(at:)
        } else {
            position = PlayerSpring(from: progress, to: destination, initialVelocity: velocity).progress(at:)
        }
        // Gesture event dates and the display link use different clock domains.
        settlement = Settlement(target: destination, startTime: CACurrentMediaTime(),
                                position: position, completion: onSettled)
        phase = .settling
        let proxy = DisplayTarget()
        proxy.driver = self
        let timer = CADisplayLink(target: proxy, selector: #selector(DisplayTarget.tick(_:)))
        timer.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link = timer
        timer.add(to: .main, forMode: .common)
    }

    func snap(to target: CGFloat) {
        stop()
        let position = boundedProgress(target)
        if progress != position { progress = position }
        if phase != .idle { phase = .idle }
    }

    func cancel() {
        snap(to: progress)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        settlement = nil
        tracker = PlayerProgressVelocityTracker()
    }

    private func advance(_ timer: CADisplayLink) {
        guard timer === link, let settlement else { return }
        let elapsed = timer.targetTimestamp - settlement.startTime
        let position = settlement.position(elapsed)
        if position == settlement.target {
            snap(to: settlement.target)
            settlement.completion(settlement.target >= 0.5)
        } else if progress != position {
            progress = position
        }
    }
}

/// Horizontal page offset of the artwork and captions. Unlike a SwiftUI animation it always
/// holds the offset that is on screen, so a touch can pick the page up in mid-flight.
@MainActor
final class PlayerPageDriver: ObservableObject {
    @Published private(set) var offset: CGFloat = 0

    @MainActor
    private final class DisplayTarget: NSObject {
        weak var driver: PlayerPageDriver?

        @objc func tick(_ link: CADisplayLink) {
            guard let driver else {
                link.invalidate()
                return
            }
            driver.advance(link)
        }
    }

    private var link: CADisplayLink?
    private var glide: PlayerGlide?
    private var startTime: CFTimeInterval = 0
    private var completion: (@MainActor () -> Void)?

    deinit {
        link?.invalidate()
    }

    func set(_ value: CGFloat) {
        stop()
        let value = value.isFinite ? value : 0
        if offset != value { offset = value }
    }

    func glide(to target: CGFloat, duration: TimeInterval, completion: (@MainActor () -> Void)? = nil) {
        stop()
        guard abs(offset - target) > 0.1 else {
            set(target)
            completion?()
            return
        }
        glide = PlayerGlide(start: offset, target: target, duration: duration)
        startTime = CACurrentMediaTime()
        self.completion = completion
        let proxy = DisplayTarget()
        proxy.driver = self
        let timer = CADisplayLink(target: proxy, selector: #selector(DisplayTarget.tick(_:)))
        timer.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link = timer
        timer.add(to: .main, forMode: .common)
    }

    private func stop() {
        link?.invalidate()
        link = nil
        glide = nil
        completion = nil
    }

    private func advance(_ timer: CADisplayLink) {
        guard timer === link, let glide else { return }
        let elapsed = timer.targetTimestamp - startTime
        guard elapsed < glide.duration else {
            let finished = completion
            set(glide.target)
            finished?()
            return
        }
        offset = glide.offset(at: elapsed)
    }
}
#endif
