import Foundation

private let size = CGSize(width: 320, height: 86)
private let lens = LiquidMotion.Lens(size: size, fraction: 0.5)
private let offset = 0.6 * (lens.width / 2 - lens.cap)
private let left = CGPoint(x: size.width / 2 - offset, y: 43)
private let right = CGPoint(x: size.width / 2 + offset, y: 43)

private func thickness(_ model: LiquidMotion, _ i: Int) -> Double {
    let point = model.profile(fraction: 0.5)[i]
    return point.bottom - point.top
}

private func testTouch(hz: Int) {
    var motion = LiquidMotion()
    let dt = 1.0 / Double(hz)
    let rest = motion.profile(fraction: 0.5)
    let baseline = thickness(motion, 4)
    for _ in 0..<hz {
        motion.advance(by: dt, current: 0, next: 0)
    }
    precondition(motion.atRest && motion.profile(fraction: 0.5) == rest)

    // A very quick tap remains visible even if no frame saw the touch-down.
    motion.touch([left], in: size, fraction: 0.5)
    motion.touch([], in: size, fraction: 0.5)
    motion.advance(by: dt, current: 0, next: 0)
    precondition(thickness(motion, 4) < baseline - 1)
    precondition(thickness(motion, 16) > baseline)

    // Re-grab before the return has finished, then add and remove a finger.
    motion.touch([left], in: size, fraction: 0.5)
    for _ in 0..<hz { motion.advance(by: dt, current: 0, next: 0) }
    precondition(motion.light < 0.35)
    let held = motion.profile(fraction: 0.5)
    motion.touch([left, right], in: size, fraction: 0.5)
    precondition(motion.profile(fraction: 0.5) == held)
    for _ in 0..<hz { motion.advance(by: dt, current: 0, next: 0) }
    precondition(abs(motion.light - 0.5) < 0.001)
    for i in [4, 16] { precondition(thickness(motion, i) < baseline - 5) }
    motion.touch([right], in: size, fraction: 0.5)
    for _ in 0..<hz { motion.advance(by: dt, current: 0, next: 0) }
    precondition(motion.light > 0.65 && thickness(motion, 4) > baseline)

    // A single, small overshoot. No second oscillation or moving idle contour.
    let before = thickness(motion, 16)
    motion.touch([], in: size, fraction: 0.5)
    precondition(thickness(motion, 16) == before)
    var peak = 0.0
    var returning = false
    for frame in 1...hz {
        motion.advance(by: dt, current: 0, next: 0)
        let difference = thickness(motion, 16) - baseline
        if difference > 0 { returning = true }
        if returning { precondition(difference >= -1e-8) }
        peak = max(peak, difference)
        if Double(frame) * dt >= 0.301 { precondition(abs(difference) < 1e-8) }
    }
    precondition(peak > 0.05 * (baseline - before) && peak <= 0.101 * (baseline - before))
    precondition(motion.atRest && motion.profile(fraction: 0.5) == rest)
}

private func testTransfer() {
    var motion = LiquidMotion()
    let rest = thickness(motion, 4)
    for _ in 0..<60 { motion.advance(by: 1.0 / 60, current: 0.35, next: 0, progress: 0) }
    precondition(thickness(motion, 4) > rest && thickness(motion, 4) < rest + 3.2)
    for i in 1...120 {
        let p = Double(i) / 120
        let previous = motion.light
        motion.advance(by: 1.0 / 60, current: 0.35 * (1 - p), next: 0.35 * p, progress: p)
        precondition(motion.light >= previous)
    }
    precondition(motion.light > 0.75 && thickness(motion, 16) > thickness(motion, 4))
    motion.advance(by: 2, current: 0, next: 0)
    precondition(motion.atRest)
}

@main
struct LiquidMotionTests {
    static func main() {
        for hz in [30, 60, 120] { testTouch(hz: hz) }
        testTransfer()
        var motion = LiquidMotion()
        for i in 0..<12000 {
            let f = Double(i % 1200 + 1) / 1200
            let bounds = CGSize(width: i.isMultiple(of: 2) ? 265 : 710, height: 86)
            let lens = LiquidMotion.Lens(size: bounds, fraction: f)
            precondition(abs(lens.width / bounds.width - (0.54 + 0.46 * f)) < 1e-9)
            if i % 7 == 0 { motion.touch([CGPoint(x: bounds.width * f, y: 43)], in: bounds, fraction: f) }
            if i % 11 == 0 { motion.touch([], in: bounds, fraction: f) }
            motion.advance(by: i % 63 == 0 ? 2 : 1.0 / 120, current: f, next: 1 - f)
            for slice in motion.profile(fraction: f) {
                precondition(slice.top >= 0 && slice.bottom <= 90 && slice.bottom - slice.top >= 8)
                precondition(abs(slice.top + slice.bottom - 90) < 1e-9)
            }
        }
        print("Liquid motion tests OK")
    }
}
