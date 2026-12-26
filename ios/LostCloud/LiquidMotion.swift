import Foundation

/// The lens width is always the value selected by the user. Only the local
/// thickness and the reflection move after the gesture ends.
struct LiquidMotion {
    private struct Sample {
        var offset = 0.0
        var target = 0.0
    }

    private var samples = Array(repeating: Sample(), count: 21)
    private var release = 1.0
    private var left = 0.0
    private var right = 0.0
    private var touchLight = 0.5
    private static let restingLight = 0.36
    private(set) var light = restingLight
    private(set) var contactCount = 0

    /// The curved caps belong to the end samples. Hit testing and drawing
    /// share this geometry so the depression stays under the fingertip.
    struct Lens {
        let width: CGFloat
        let cap: CGFloat

        init(size: CGSize, fraction: Double) {
            width = size.width * (0.54 + 0.46 * CGFloat(fraction))
            cap = min(width * 0.14, size.height * 0.27)
        }
    }

    var atRest: Bool {
        contactCount == 0 && release == 1 && left == 0 && right == 0 && light == Self.restingLight
    }

    /// One smooth return with a small overshoot. Evaluating it in elapsed
    /// time keeps the same timing even if the display skips frames.
    private var pressureScale: Double {
        func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        if contactCount > 0 { return 1 }
        if release == 1 { return 0 }
        if release < 0.55 { return 1 - 1.1 * ease(release / 0.55) }
        return -0.1 * (1 - ease((release - 0.55) / 0.45))
    }

    mutating func touch(_ points: [CGPoint], in size: CGSize, fraction: Double) {
        guard !points.isEmpty, size.width > 0 else {
            if contactCount > 0 { release = 0 }
            contactCount = 0
            return
        }

        let scale = pressureScale
        let first = contactCount == 0
        contactCount = points.count
        let lens = Lens(size: size, fraction: fraction)
        let contacts = points.map { point in
            let x = (point.x - size.width / 2) / (lens.width / 2 - lens.cap)
            return Double(min(1, max(-1, x)))
        }
        let midpoint = contacts.reduce(0, +) / Double(contacts.count)
        touchLight = 0.5 + Double((lens.width / 2 - lens.cap) / size.width) * midpoint

        let last = Double(samples.count - 1)
        for i in samples.indices {
            let x = 2 * Double(i) / last - 1
            // Take the nearest finger so a tight pinch can't double the pressure.
            let distance = contacts.reduce(2.0) { min($0, abs(x - $1)) }
            let target = 1.6 - 6.8 * exp(-distance * distance / 0.17)
            if first {
                // Capture even a tap that begins and ends between two frames.
                samples[i].offset = 0.6 * scale * samples[i].offset + 0.4 * target
            }
            samples[i].target = target
        }
    }

    mutating func advance(by elapsed: Double, current: Double, next: Double, progress: Double? = nil) {
        guard elapsed > 0 else { return }
        func follow(_ value: Double, _ target: Double, rate: Double) -> Double {
            let residual = (value - target) * exp(-rate * elapsed)
            return abs(residual) < 0.0005 ? target : target + residual
        }
        // Smooth both decks independently. Music only lifts the shoulders
        // slightly; the reflection tracks the actual crossfade.
        left = follow(left, min(1, max(0, current * 3)), rate: 10)
        right = follow(right, min(1, max(0, next * 3)), rate: 10)
        if contactCount > 0 {
            light = follow(light, touchLight, rate: 42)
            let amount = 1 - exp(-42 * elapsed)
            for i in samples.indices {
                let sample = samples[i]
                samples[i].offset += (sample.target - sample.offset) * amount
            }
        } else {
            release = min(1, release + elapsed / 0.30)
            let reflection = progress.map { 0.2 + 0.6 * $0 } ?? Self.restingLight
            light = follow(light, reflection, rate: 22)
        }
    }

    struct Slice: Equatable {
        let top: Double
        let bottom: Double
    }

    func profile(fraction: Double) -> [Slice] {
        let scale = pressureScale
        let last = Double(samples.count - 1)
        return samples.indices.map { i in
            let u = Double(i) / last
            let x = 2 * u - 1
            let neck = exp(-x * x / 0.26)
            let energy = left * (1 - u) + right * u
            let base = 24.5 - 2 * fraction - (12.4 - 5 * fraction) * neck
            let radius = base + 1.6 * energy * (1 - neck) + scale * samples[i].offset
            return Slice(top: 45 - radius, bottom: 45 + radius)
        }
    }
}
