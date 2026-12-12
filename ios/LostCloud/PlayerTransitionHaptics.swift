import CoreHaptics
import UIKit

@MainActor
final class PlayerTransitionHaptics {
    private var engine: CHHapticEngine?
    private var player: CHHapticPatternPlayer?
    private var dragging = false
    private var usingDragFallback = false

    func beginDrag() {
        endDrag()
        dragging = true
    }

    /// Absolute expansion fraction: zero for the mini-player, one for full screen.
    func updateDrag(progress: CGFloat) {
        guard dragging, progress.isFinite else { return }
        let fraction = Float(min(max(progress, 0), 1))
        if player == nil, fraction > 0, !usingDragFallback {
            do {
                let engine = try activeEngine()
                let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                    .init(parameterID: .hapticIntensity, value: 0.62),
                    .init(parameterID: .hapticSharpness, value: 0.3)
                ], relativeTime: 0, duration: 1)
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let loop = try engine.makeAdvancedPlayer(with: pattern)
                loop.loopEnabled = true
                player = loop
                try loop.sendParameters([gain(fraction)], atTime: 0)
                try loop.start(atTime: 0)
            } catch {
                stopPlayer()
                usingDragFallback = true
            }
        } else if let player {
            do {
                try player.sendParameters([gain(fraction)], atTime: 0)
            } catch {
                stopPlayer()
                usingDragFallback = true
            }
        }
        if usingDragFallback, fraction >= 0.75 {
            dragging = false
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    func endDrag() {
        dragging = false
        usingDragFallback = false
        stopPlayer()
    }

    func playOpen() { playTap(opening: true) }
    func playClose() { playTap(opening: false) }

    private func gain(_ fraction: Float) -> CHHapticDynamicParameter {
        .init(parameterID: .hapticIntensityControl, value: fraction, relativeTime: 0)
    }

    private func stopPlayer() {
        try? player?.stop(atTime: 0)
        player = nil
    }

    private func playTap(opening: Bool) {
        endDrag()
        let levels: [Float] = opening ? [0.25, 0.53, 0.85] : [0.85, 0.53, 0.25]
        let events = levels.enumerated().map { index, level in
            CHHapticEvent(eventType: .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: level),
                .init(parameterID: .hapticSharpness, value: level)
            ], relativeTime: Double(index) * 0.055)
        }
        do {
            let engine = try activeEngine()
            player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
            try player?.start(atTime: 0)
        } catch {
            stopPlayer()
            UIImpactFeedbackGenerator(style: opening ? .medium : .light).impactOccurred()
        }
    }

    private func activeEngine() throws -> CHHapticEngine {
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
        let invalidate: @Sendable () -> Void = { [weak self, weak newEngine] in
            Task { @MainActor in
                guard let self, let newEngine, self.engine === newEngine else { return }
                self.endDrag()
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
