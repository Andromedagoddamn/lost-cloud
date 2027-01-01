import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct TransitionControl: View {
    @ObservedObject var player: PlayerStore
    var showsHeader = true
    @Environment(\.colorScheme) private var scheme
    @AppStorage(AppAccent.key) private var accentRGB = AppAccent.initial
    @State private var center = 160.0
    @State private var draft: FadeEdit?
    @State private var editing = false
    @State private var input = ""
    /// Mirrors `currentHint` inside an animated transaction, because the footer row belongs to the list.
    @State private var hint: String?
    @FocusState private var focused: Bool

    private var dark: Bool { scheme == .dark }
    private var value: FadeEdit {
        draft ?? FadeEdit(seconds: player.crossfadeSeconds, curves: player.fadeCurves, center: center)
    }
    private var entered: Double? {
        PlaybackSettings.parseCrossfade(input, allowZero: true)
    }
    private var canReset: Bool {
        player.fadeCurves != FadeCurves() || player.crossfadeSeconds != PlaybackSettings.defaultCrossfade
    }
    private var currentHint: String? {
        if editing && entered == nil { return "От 0 до 12 секунд, до двух знаков после запятой." }
        return value.seconds == 0 ? "Без наложения. Сдвиньте дорожки друг к другу." : nil
    }

    var body: some View {
        Section {
            VStack(spacing: 4) {
                MorphingFadeGraph(
                    value: value,
                    dark: dark,
                    accentRGB: accentRGB,
                    accent: UIColor(AppAccent.color(accentRGB)),
                    update: { draft = $0 },
                    finish: { result in
                        draft = nil
                        if let result {
                            center = result.center
                            player.fadeCurves = result.curves
                            player.crossfadeSeconds = PlaybackSettings.clampCrossfade(result.seconds)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(320.0 / 208.0, contentMode: .fit)
                .allowsHitTesting(!editing)
                .accessibilityLabel("Длительность кроссфейда")
                .accessibilityValue(PlaybackSettings.crossfadeLabel(value.seconds))
                .accessibilityAdjustableAction { direction in
                    player.crossfadeSeconds = PlaybackSettings.clampCrossfade(
                        value.seconds + (direction == .increment ? 0.01 : -0.01)
                    )
                }

                ZStack {
                    if editing {
                        manualEntry.transition(.opacity)
                    } else {
                        summary.transition(.opacity)
                    }
                }
                .frame(minHeight: 44)
                .buttonStyle(.borderless)
                .padding(.leading, 14).padding(.trailing, 7)
                .background(dark ? Color(white: 0.09) : Color(uiColor: .systemGroupedBackground), in: Capsule())
            }
            .padding(.vertical, 6)
            .onChange(of: player.crossfadeSeconds) { center = FadeEdit.settled(center, seconds: $0) }
            .onAppear { hint = currentHint }
            .onChange(of: currentHint) { next in withMotion { hint = next } }
            .listRowBackground(dark ? Color.black : Color.white)
        } header: {
            if showsHeader { Text("Переходы") }
        } footer: {
            if let hint {
                Crossfade(id: hint, alignment: .leading) { Text(hint) }
            }
        }
    }

    private var manualEntry: some View {
        HStack(spacing: 8) {
            Button("Отмена") { stopEditing() }
            TextField("0–12 с", text: $input)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .focused($focused)
                .onAppear { focused = true }
            Button("Готово") {
                let seconds = entered
                stopEditing()
                guard let seconds else { return }
                withMotion {
                    // Both move in one step, otherwise the late correction would cut the morph short.
                    center = FadeEdit.settled(center, seconds: seconds)
                    player.crossfadeSeconds = seconds
                }
            }
            .disabled(entered == nil)
        }
    }

    private var summary: some View {
        HStack(spacing: 8) {
            Text("Кроссфейд").font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
            if canReset {
                Button {
                    withMotion {
                        center = 160
                        player.fadeCurves = FadeCurves()
                        player.crossfadeSeconds = PlaybackSettings.defaultCrossfade
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 38, height: 44)
                }
                .accessibilityLabel("Сбросить кривые и время")
                .transition(.glyph)
            }
            Button {
                input = PlaybackSettings.crossfadeNumber(value.seconds)
                withMotion { editing = true }
            } label: {
                Text(PlaybackSettings.crossfadeLabel(value.seconds)).monospacedDigit()
                    .rollingNumber()
                    .font(.subheadline.weight(.semibold)).foregroundColor(AppAccent.color(accentRGB))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(dark ? Color(white: 0.17) : Color.white, in: Capsule())
                    .frame(minHeight: 44)
            }
        }
        .motion(value: canReset)
    }

    private func stopEditing() {
        // The outgoing field stays on screen for a moment, so the keyboard has to be released explicitly.
        focused = false
        withMotion { editing = false }
    }
}

private struct FadeEdit: Equatable {
    var seconds: Double
    var curves: FadeCurves
    var center = 160.0
    var start: Double { center - seconds * 9 }
    var end: Double { center + seconds * 9 }

    mutating func slide(_ dx: Double, incoming: Bool) {
        let old = seconds
        seconds = min(12, max(0, seconds + (incoming ? -dx : dx) / 18))
        center = Self.settled(center + (seconds - old) * (incoming ? -9 : 9), seconds: seconds)
    }

    /// Keeps the overlap of the given length inside the drawing.
    static func settled(_ center: Double, seconds: Double) -> Double {
        let half = seconds * 9
        return min(min(296 - half, 240 + half), max(max(24 + half, 80 - half), center))
    }

    var vector: AnimatableVector {
        get {
            AnimatableVector(values: [
                seconds, center,
                curves.outgoing.position, curves.outgoing.power,
                curves.incoming.position, curves.incoming.power,
            ])
        }
        set {
            let values = newValue.values
            guard values.count == 6 else { return }
            seconds = values[0]
            center = values[1]
            curves.outgoing = FadeShape(position: values[2], power: values[3])
            curves.incoming = FadeShape(position: values[4], power: values[5])
        }
    }

    func point(_ t: Double, _ incoming: Bool) -> CGPoint {
        let shape = incoming ? curves.incoming : curves.outgoing
        return CGPoint(x: start + t * seconds * 18, y: (incoming ? 180.0 : 80.0) - 58 * shape.gain(t, incoming: incoming))
    }

    func knob(_ incoming: Bool) -> CGPoint {
        let p = point(incoming ? curves.incoming.position : curves.outgoing.position, incoming)
        let x = incoming ? max(p.x + 6, start + 36) : min(p.x - 6, end - 36)
        return CGPoint(x: x, y: p.y + 16)
    }
}

/// Hands the UIKit drawing every intermediate value while a reset or a typed time is animated.
private struct MorphingFadeGraph: View, Animatable {
    var value: FadeEdit
    let dark: Bool
    let accentRGB: Int
    let accent: UIColor
    let update: (FadeEdit) -> Void
    let finish: (FadeEdit?) -> Void

    var animatableData: AnimatableVector {
        get { value.vector }
        set { value.vector = newValue }
    }

    var body: some View {
        FadeGraph(
            value: value,
            dark: dark,
            accentRGB: accentRGB,
            accent: accent,
            update: update,
            finish: finish
        )
    }
}

private struct FadeGraph: UIViewRepresentable {
    let value: FadeEdit
    let dark: Bool
    let accentRGB: Int
    let accent: UIColor
    let update: (FadeEdit) -> Void
    let finish: (FadeEdit?) -> Void

    func makeUIView(context: Context) -> FadeView { FadeView(frame: .zero) }
    func updateUIView(_ view: FadeView, context: Context) {
        let needsRedraw = view.lastValue != value || view.lastDark != dark || view.lastAccentRGB != accentRGB
        view.graph = self
        if needsRedraw {
            view.lastValue = value
            view.lastDark = dark
            view.lastAccentRGB = accentRGB
            view.setNeedsDisplay()
        }
    }
}

private final class FadeView: UIView {
    var graph: FadeGraph?
    var lastValue: FadeEdit?
    var lastDark: Bool?
    var lastAccentRGB: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isMultipleTouchEnabled = true
        addGestureRecognizer(FadeGesture(target: nil, action: nil))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let graph, bounds.width > 0, bounds.height > 0,
              let context = UIGraphicsGetCurrentContext() else { return }
        context.scaleBy(x: bounds.width / 320, y: bounds.height / 208)
        let edit = graph.value
        let paper: UIColor = graph.dark ? .black : .white
        for incoming in [false, true] {
            let ink: UIColor = incoming ? graph.accent : UIColor(white: graph.dark ? 0.94 : 0.17, alpha: 1)
            let left = incoming ? edit.start : 6
            let right = incoming ? 314 : edit.end
            let mid = incoming ? 152.0 : 52.0
            let edge = incoming ? left : right
            func line(_ p: CGPoint, _ q: CGPoint, _ width: CGFloat, _ opacity: CGFloat) {
                let path = UIBezierPath()
                path.move(to: p)
                path.addLine(to: q)
                path.lineWidth = width
                path.lineCapStyle = .round
                ink.withAlphaComponent(opacity).setStroke()
                path.stroke()
            }
            line(CGPoint(x: 6, y: mid), CGPoint(x: 314, y: mid), 1, 0.07)
            let wave = UIBezierPath()
            let count = max(2, Int((right - left) / 3))
            for i in 0...count {
                let x = left + (right - left) * Double(i) / Double(count)
                let phase = (x - edge) * 0.15 + (incoming ? 2 : 0)
                let amplitude = 12 + 5 * sin(phase) + 3 * cos(phase * 2.3) + 2 * sin(phase * 4.1)
                let p = CGPoint(x: x, y: mid - amplitude)
                if i == 0 { wave.move(to: p) } else { wave.addLine(to: p) }
            }
            let lower = UIBezierPath(cgPath: wave.cgPath)
            lower.apply(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: mid * 2))
            ink.withAlphaComponent(0.39).setStroke()
            wave.stroke()
            lower.stroke()
            let fill = UIBezierPath(cgPath: lower.cgPath)
            fill.addLine(to: CGPoint(x: right, y: mid))
            fill.addLine(to: CGPoint(x: left, y: mid))
            ink.withAlphaComponent(0.075).setFill()
            fill.fill()
            fill.apply(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: mid * 2))
            fill.fill()
            line(CGPoint(x: edge, y: mid - 30), CGPoint(x: edge, y: mid + 30), 2.5, 1)
            let y = mid - 30
            line(CGPoint(x: incoming ? edit.end : left, y: y), CGPoint(x: incoming ? right : edit.start, y: y), 1.5, 0.7)
            guard edit.seconds > 0 else { continue }
            let curve = UIBezierPath()
            curve.move(to: edit.point(0, incoming))
            for i in 1...64 { curve.addLine(to: edit.point(Double(i) / 64, incoming)) }
            paper.setStroke()
            curve.lineWidth = 3.8
            curve.stroke()
            ink.setStroke()
            curve.lineWidth = 1.85
            curve.stroke()
            curve.addLine(to: CGPoint(x: edit.end, y: mid + 28))
            curve.addLine(to: CGPoint(x: edit.start, y: mid + 28))
            ink.withAlphaComponent(0.055).setFill()
            curve.fill()
            let shape = incoming ? edit.curves.incoming : edit.curves.outgoing
            let anchor = edit.point(shape.position, incoming)
            let knob = edit.knob(incoming)
            line(anchor, knob, 1.7, 1)
            func ring(_ p: CGPoint, radius: CGFloat, color: UIColor) {
                let path = UIBezierPath(arcCenter: p, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
                color.setFill()
                path.fill()
                path.lineWidth = 1.7
                ink.setStroke()
                path.stroke()
            }
            ring(anchor, radius: 3, color: paper)
            ring(knob, radius: 6.5, color: paper)
            ring(knob, radius: 1.4, color: ink)
        }
    }
}

private final class FadeGesture: UIGestureRecognizer {
    private struct Contact {
        let incoming: Bool
        let bend: Bool
        var last: CGPoint
    }

    private var contacts: [UITouch: Contact] = [:]
    private var edit: FadeEdit?
    private var graph: FadeGraph? { (view as? FadeView)?.graph }

    private func point(_ touch: UITouch) -> CGPoint {
        let p = touch.location(in: view)
        let size = view?.bounds.size ?? .zero
        return CGPoint(x: p.x * 320 / max(1, size.width), y: p.y * 208 / max(1, size.height))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if edit == nil { edit = graph?.value }
        guard let edit else { state = .failed; return }
        for touch in touches {
            let p = point(touch)
            let incoming = p.y >= 102
            guard !contacts.values.contains(where: { $0.incoming == incoming }) else {
                ignore(touch, for: event)
                continue
            }
            let k = edit.knob(incoming)
            let bend = edit.seconds > 0 && hypot(p.x - k.x, p.y - k.y) <= 22
            contacts[touch] = Contact(incoming: incoming, bend: bend, last: p)
        }
        if state == .possible && (contacts.count == 2 || contacts.values.contains(where: { $0.bend })) {
            state = .began
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard var value = edit else { return }
        for touch in touches {
            guard let c = contacts[touch] else { continue }
            let p = point(touch)
            let dx = p.x - c.last.x
            let dy = p.y - c.last.y
            if state == .possible {
                guard max(abs(dx), abs(dy)) >= 3 else { continue }
                guard abs(dx) > abs(dy) else { state = .failed; return }
                state = .began
            }
            if c.bend {
                let delta = dx / max(44, value.seconds * 18)
                if c.incoming { value.curves.incoming.bend(dx: delta, dy: dy / 58, incoming: true) }
                else { value.curves.outgoing.bend(dx: delta, dy: dy / 58, incoming: false) }
            } else {
                value.slide(dx, incoming: c.incoming)
            }
            contacts[touch]?.last = p
        }
        guard state == .began || state == .changed else { return }
        edit = value
        state = .changed
        graph?.update(value)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { contacts.removeValue(forKey: touch) }
        guard contacts.isEmpty else { return }
        if state == .possible { state = .failed; return }
        graph?.finish(edit)
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        graph?.finish(nil)
        state = .cancelled
    }

    override func reset() {
        contacts.removeAll()
        edit = nil
        super.reset()
    }
}
