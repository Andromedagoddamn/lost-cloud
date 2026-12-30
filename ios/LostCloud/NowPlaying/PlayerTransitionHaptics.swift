import Combine
import CoreHaptics
import UIKit

/// Runs all CoreHaptics engine setup and XPC calls off the main thread so tapping
/// or dragging the mini-player never stalls a 120 Hz ProMotion animation frame.
final class PlayerTransitionHaptics: ObservableObject, @unchecked Sendable {
    private let queue = DispatchQueue(label: "LostCloud.haptics", qos: .userInteractive)
    private var engine: CHHapticEngine?
    private var player: CHHapticPatternPlayer?
    private var dragging = false
    private var dragStartedExpanded = false
    private var usingDragFallback = false
    private var lastFraction: Float = -1

    func beginDrag(expanded: Bool = false) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopPlayerLocked()
            self.dragging = true
            self.dragStartedExpanded = expanded
            self.usingDragFallback = false
            self.lastFraction = -1
        }
    }

    /// Absolute expansion fraction: zero for the mini-player, one for full screen.
    func updateDrag(progress: CGFloat) {
        guard progress.isFinite else { return }
        let fraction = Float(min(max(progress, 0), 1))
        queue.async { [weak self] in
            guard let self, self.dragging else { return }
            if self.lastFraction >= 0, abs(fraction - self.lastFraction) < 0.025 { return }
            self.lastFraction = fraction
            if self.player == nil, fraction > 0, !self.usingDragFallback {
                do {
                    let engine = try self.activeEngineLocked()
                    let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                        .init(parameterID: .hapticIntensity, value: 0.62),
                        .init(parameterID: .hapticSharpness, value: 0.3)
                    ], relativeTime: 0, duration: 1)
                    let pattern = try CHHapticPattern(events: [event], parameters: [])
                    let loop = try engine.makeAdvancedPlayer(with: pattern)
                    loop.loopEnabled = true
                    self.player = loop
                    try loop.sendParameters([self.gain(fraction)], atTime: 0)
                    try loop.start(atTime: 0)
                } catch {
                    self.stopPlayerLocked()
                    self.usingDragFallback = true
                }
            } else if let player = self.player {
                do {
                    try player.sendParameters([self.gain(fraction)], atTime: 0)
                } catch {
                    self.stopPlayerLocked()
                    self.usingDragFallback = true
                }
            }
            let crossedFallbackThreshold = self.dragStartedExpanded ? (fraction <= 0.25) : (fraction >= 0.75)
            if self.usingDragFallback, crossedFallbackThreshold {
                self.dragging = false
                DispatchQueue.main.async {
                    AppHaptics.lightImpact()
                }
            }
        }
    }

    func endDrag() {
        queue.async { [weak self] in
            guard let self else { return }
            self.dragging = false
            self.usingDragFallback = false
            self.lastFraction = -1
            self.stopPlayerLocked()
        }
    }

    func playOpen() { playTap(opening: true) }
    func playClose() { playTap(opening: false) }

    private func gain(_ fraction: Float) -> CHHapticDynamicParameter {
        .init(parameterID: .hapticIntensityControl, value: fraction, relativeTime: 0)
    }

    private func stopPlayerLocked() {
        try? player?.stop(atTime: 0)
        player = nil
    }

    private func playTap(opening: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.dragging = false
            self.usingDragFallback = false
            self.stopPlayerLocked()
            let levels: [Float] = opening ? [0.25, 0.53, 0.85] : [0.85, 0.53, 0.25]
            let events = levels.enumerated().map { index, level in
                CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: level),
                    .init(parameterID: .hapticSharpness, value: level)
                ], relativeTime: Double(index) * 0.055)
            }
            do {
                let engine = try self.activeEngineLocked()
                self.player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                try self.player?.start(atTime: 0)
            } catch {
                self.stopPlayerLocked()
                DispatchQueue.main.async {
                    UIImpactFeedbackGenerator(style: opening ? .medium : .light).impactOccurred()
                }
            }
        }
    }

    private func activeEngineLocked() throws -> CHHapticEngine {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            throw HapticError.unsupported
        }
        if let engine {
            try engine.start()
            return engine
        }
        let newEngine = try CHHapticEngine()
        newEngine.playsHapticsOnly = true
        newEngine.isAutoShutdownEnabled = true
        let q = queue
        let invalidate: @Sendable () -> Void = { [weak self, weak newEngine] in
            q.async {
                guard let self, let newEngine, self.engine === newEngine else { return }
                self.dragging = false
                self.usingDragFallback = false
                self.stopPlayerLocked()
                self.engine = nil
            }
        }
        newEngine.resetHandler = invalidate
        newEngine.stoppedHandler = { _ in invalidate() }
        try newEngine.start()
        engine = newEngine
        return newEngine
    }

    private enum HapticError: Error { case unsupported }
}
