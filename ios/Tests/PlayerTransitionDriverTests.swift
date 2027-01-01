import Foundation

@main
struct PlayerTransitionDriverTests {
    static func main() {
        testRelease()
        testInterruption()
        testFrameSchedules()
        testVelocityTracker()
        testReducedMotion()
        testEndpoints()
        testPageGlide()
        print("Player transition spring, interruption, frame timing, velocity, Reduce Motion, bounds and page glide OK")
    }

    private static func close(_ value: CGFloat, _ expected: CGFloat, tolerance: CGFloat = 1e-9) {
        precondition(abs(value - expected) < tolerance, "Expected \(expected), got \(value)")
    }

    private static func testRelease() {
        for start: CGFloat in [0.4, 0.5, 0.55] {
            for target: CGFloat in [0, 1] {
                let direction: CGFloat = target == 1 ? 1 : -1
                for speed: CGFloat in [-8, -2, 0, 2, 8] {
                    let velocity = direction * speed
                    let spring = PlayerSpring(from: start, to: target, initialVelocity: velocity)
                    precondition(spring.progress(at: 0) == start)
                    let initialSlope = (spring.progress(at: 1e-7) - start) / 1e-7
                    close(initialSlope, velocity, tolerance: 0.0001)
                    let delta = direction * (spring.progress(at: 1.0 / 120) - start)
                    precondition(speed < 0 ? delta < 0 : delta > 0)

                    precondition(spring.duration > 0 && spring.duration < 0.5)
                    let before = spring.progress(at: spring.duration - 0.0001)
                    precondition((target - before) * direction > 0)
                    close(before, target, tolerance: 0.001)
                    precondition(spring.progress(at: spring.duration) == target)
                    precondition(spring.progress(at: spring.duration + 1) == target)
                }
            }
        }
    }

    private static func testInterruption() {
        for target: CGFloat in [0, 1] {
            let spring = PlayerSpring(from: 0.5, to: target, initialVelocity: target == 1 ? 2 : -2)
            for time in [0.030, 0.080, 0.150] {
                let captured = spring.progress(at: time)
                precondition(captured > 0 && captured < 1)
                let reversed = PlayerSpring(from: captured, to: 1 - target,
                                            initialVelocity: target == 1 ? -2 : 2)
                precondition(reversed.progress(at: 0) == captured)
                let next = reversed.progress(at: 1.0 / 120)
                precondition(target == 1 ? next < captured : next > captured)
            }
        }
    }

    private static func testFrameSchedules() {
        let intervals = [[1.0 / 60], [1.0 / 80], [1.0 / 120], [0.004, 0.008, 0.016, 0.050]]
        // Independent reference from numerical integration of x'' = -k(x - target) - c x'
        // at 10 microsecond steps, stopped at the first target crossing.
        let checkpoints = [0.05, 0.10, 0.15, 0.20, 0.35, 0.50]
        let expected: [[CGFloat]] = [
            [0.29917880272, 0.19221089929, 0.10979978746, 0.05581076214, 0.00089502624, 0],
            [0.44641129632, 0.59887585086, 0.74790173760, 0.85882185736, 0.99079785769, 1]
        ]
        for (target, positions) in expected.enumerated() {
            for schedule in intervals {
                let spring = PlayerSpring(from: 0.4, to: CGFloat(target), initialVelocity: -1.5)
                var elapsed = 0.0
                var frame = 0
                for (checkpoint, expectedPosition) in zip(checkpoints, positions) {
                    while elapsed < checkpoint - 1e-12 {
                        elapsed = min(checkpoint, elapsed + schedule[frame % schedule.count])
                        frame += 1
                        let progress = spring.progress(at: elapsed)
                        precondition((0...1).contains(progress))
                    }
                    close(spring.progress(at: elapsed), expectedPosition)
                }
            }
        }
    }

    private static func testVelocityTracker() {
        let epoch = 800_000_000.0
        for direction: CGFloat in [-1, 1] {
            var tracker = PlayerProgressVelocityTracker()
            for i in 0...12 {
                let t = Double(i) * 0.01
                tracker.record(progress: 0.5 + direction * 2 * CGFloat(t), time: epoch + t)
            }
            close(tracker.velocity(at: epoch + 0.12), direction * 2, tolerance: 0.00001)
            // Duplicate, out-of-order and non-finite samples must not corrupt the fit.
            tracker.record(progress: 0, time: epoch + 0.12)
            tracker.record(progress: 1, time: epoch + 0.11)
            tracker.record(progress: .infinity, time: epoch + 0.13)
            tracker.record(progress: .nan, time: epoch + 0.13)
            tracker.record(progress: 1, time: .nan)
            tracker.record(progress: 0, time: .infinity)
            close(tracker.velocity(at: epoch + 0.13), direction * 2, tolerance: 0.00001)
            precondition(tracker.velocity(at: epoch + 0.22) == 0)
            precondition(tracker.velocity(at: .nan) == 0)
            tracker.record(progress: 0.5, time: epoch + 0.23)
            precondition(tracker.velocity(at: epoch + 0.23) == 0)
        }

        // A diagonal drag supplies the damped progress, including small finger jitter.
        var diagonal = PlayerProgressVelocityTracker()
        for i in 0...12 {
            let t = Double(i) * 0.005
            let noise: CGFloat = i.isMultiple(of: 2) ? 0.001 : -0.001
            diagonal.record(progress: 0.1 + 0.775 * CGFloat(t) + noise, time: t)
        }
        close(diagonal.velocity(at: 0.06), 0.775)
        for i in 7...16 {
            diagonal.record(progress: 0.15, time: Double(i) * 0.01)
        }
        close(diagonal.velocity(at: 0.16), 0)

        var fast = PlayerProgressVelocityTracker()
        fast.record(progress: 0, time: 0)
        fast.record(progress: 1, time: 0)
        precondition(fast.velocity(at: 0) == 0)
        fast.record(progress: 1, time: 0.001)
        precondition(fast.velocity(at: 0.001) == 8)
        fast.record(progress: 1, time: 1)
        fast.record(progress: 0, time: 1.001)
        precondition(fast.velocity(at: 1.001) == -8)
    }

    private static func testReducedMotion() {
        for target: CGFloat in [0, 1] {
            let curve = PlayerLinearCurve(from: 1 - target, to: target)
            precondition(curve.progress(at: 0) == 1 - target)
            close(curve.progress(at: 0.045), target == 1 ? 0.15625 : 0.84375)
            close(curve.progress(at: 0.09), 0.5)
            precondition(curve.progress(at: 0.179) != target)
            precondition(curve.progress(at: 0.18) == target)
            precondition(curve.progress(at: 0.50) == target)
        }
    }

    private static func testEndpoints() {
        for start: CGFloat in [0, 0.00001, 0.1, 0.99, 0.99999, 1] {
            for target: CGFloat in [0, 1] {
                for velocity: CGFloat in [-100, -8, 0, 8, 100, .nan, .infinity] {
                    let spring = PlayerSpring(from: start, to: target, initialVelocity: velocity)
                    var reached = start == target
                    for frame in 0...1000 {
                        let p = spring.progress(at: Double(frame) / 1000)
                        precondition((0...1).contains(p))
                        if reached { precondition(p == target) }
                        reached = p == target
                    }
                    precondition(reached)
                }
            }
        }
        let outside = PlayerSpring(from: -1, to: 2, initialVelocity: 0)
        precondition(outside.progress(at: 0) == 0 && outside.progress(at: 1) == 1)
    }

    private static func testPageGlide() {
        for (start, target) in [(CGFloat(0), CGFloat(-390)), (120, 390), (-250, 0)] {
            let glide = PlayerGlide(start: start, target: target, duration: 0.28)
            precondition(glide.offset(at: -1) == start && glide.offset(at: 0) == start)
            precondition(glide.offset(at: 0.28) == target && glide.offset(at: 5) == target)
            var rest = abs(target - start)
            for frame in 1..<34 {
                let next = abs(target - glide.offset(at: Double(frame) / 120))
                precondition(next < rest, "The page must move towards its target in every frame")
                rest = next
            }

            // A touch in mid-flight starts a new glide from the offset that is on screen.
            let caught = glide.offset(at: 0.1)
            let back = PlayerGlide(start: caught, target: start, duration: 0.28)
            precondition(back.offset(at: 0) == caught && back.offset(at: 0.28) == start)
        }
        precondition(PlayerGlide(start: 7, target: 42, duration: 0).offset(at: 0) == 42)
    }
}
