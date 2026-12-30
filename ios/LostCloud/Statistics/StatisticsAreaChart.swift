import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct StatisticsAreaChart: View {
    let days: [ListeningDay]
    let resetToken: String
    var additions = false
    var height: CGFloat = 250

    @Environment(\.colorScheme) private var scheme
    @State private var selectedIndex: Int
    @State private var inspecting = false
    @State private var measuredTooltipWidth: CGFloat = 148

    init(
        days: [ListeningDay],
        resetToken: String,
        additions: Bool = false,
        height: CGFloat = 250
    ) {
        self.days = days
        self.resetToken = resetToken
        self.additions = additions
        self.height = height
        self._selectedIndex = State(initialValue: max(0, days.count - 1))
    }

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }
    private var safeIndex: Int { min(max(0, selectedIndex), max(0, days.count - 1)) }

    var body: some View {
        Group {
            if days.isEmpty {
                EmptyView()
            } else {
                let selected = days[safeIndex]
                let description = selectedDescription(for: selected)

                VStack(alignment: .leading, spacing: 10) {
                    GeometryReader { geometry in
                        let size = geometry.size
                        let selectedX = xPosition(for: safeIndex, width: size.width)
                        let maxTooltipWidth = max(124, size.width - 16)
                        let effectiveTooltipWidth = min(maxTooltipWidth, max(124, measuredTooltipWidth))
                        let preferredRight = selectedX + 10
                        let tooltipX = preferredRight + effectiveTooltipWidth <= size.width
                            ? preferredRight
                            : max(0, selectedX - 10 - effectiveTooltipWidth)

                        ZStack(alignment: .topLeading) {
                            StatisticsChartPlot(days: days, size: size, palette: palette)
                                .equatable()

                            if inspecting {
                                Path { path in
                                    path.move(to: CGPoint(x: selectedX, y: 0))
                                    path.addLine(to: CGPoint(x: selectedX, y: size.height))
                                }
                                .stroke(palette.crosshairColor, lineWidth: 1)

                                tooltipView(for: selected, maxWidth: maxTooltipWidth)
                                    .background(
                                        GeometryReader { proxy in
                                            Color.clear.preference(
                                                key: TooltipWidthPreferenceKey.self,
                                                value: proxy.size.width
                                            )
                                        }
                                    )
                                    .offset(x: tooltipX, y: 8)
                                    .allowsHitTesting(false)
                            }

                            ChartScrubOverlay(
                                dayCount: days.count,
                                inspecting: inspecting
                            ) { index in
                                selectedIndex = index
                                if !inspecting { inspecting = true }
                            }
                        }
                        .onPreferenceChange(TooltipWidthPreferenceKey.self) { width in
                            if width > 0 { measuredTooltipWidth = width }
                        }
                    }
                    .frame(height: height)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(additions ? "График добавлений" : "График прослушиваний")
                    .accessibilityValue(description)
                    .accessibilityAdjustableAction { direction in
                        inspecting = true
                        switch direction {
                        case .increment:
                            selectedIndex = min(days.count - 1, safeIndex + 1)
                        case .decrement:
                            selectedIndex = max(0, safeIndex - 1)
                        @unknown default:
                            break
                        }
                    }

                    HStack {
                        Text(StatisticsFormatting.dayShort(days[0].date))
                        Spacer()
                        Text(StatisticsFormatting.dayShort(days[days.count - 1].date))
                    }
                    .font(.caption)
                    .foregroundColor(palette.secondaryText)
                    .padding(.horizontal, 14)

                    if !additions {
                        Text(description)
                            .font(.subheadline)
                            .foregroundColor(palette.secondaryText)
                            .monospacedDigit()
                    }
                }
            }
        }
        .onChange(of: resetToken) { _ in
            selectedIndex = max(0, days.count - 1)
            inspecting = false
        }
    }

    private func tooltipView(for day: ListeningDay, maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(StatisticsFormatting.dayFull(day.date))
                .font(.caption)
                .foregroundColor(palette.secondaryText)
                .lineLimit(1)
            Text(additions ? StatisticsFormatting.tracksCount(day.seconds) : StatisticsFormatting.compactDuration(day.seconds))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(palette.strokeColor)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(minWidth: 124, maxWidth: maxWidth, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.tooltipFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(palette.tooltipBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(palette.dark ? 0.55 : 0.12), radius: 8, y: 4)
    }

    private func selectedDescription(for day: ListeningDay) -> String {
        let label = StatisticsFormatting.dayShort(day.date)
        return additions
            ? "\(label) · добавлено: \(StatisticsFormatting.tracksCount(day.seconds))"
            : "\(label) · \(StatisticsFormatting.compactDuration(day.seconds))"
    }

    private func xPosition(for index: Int, width: CGFloat) -> CGFloat {
        guard days.count > 1 else { return width * 0.5 }
        return width * CGFloat(index) / CGFloat(days.count - 1)
    }
}

private struct TooltipWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// Isolated `Equatable` plot layer so scrubbing the crosshair never recomputes chart geometry or paths.
private struct StatisticsChartPlot: View, Equatable {
    let days: [ListeningDay]
    let size: CGSize
    let palette: StatisticsPalette

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.days == rhs.days && lhs.size == rhs.size && lhs.palette == rhs.palette
    }

    var body: some View {
        let points = Self.graphPoints(days: days, in: size)

        ZStack(alignment: .topLeading) {
            Path { path in
                let w = size.width
                let h = size.height
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: w, y: 0.5))
                path.move(to: CGPoint(x: 0, y: h * 0.5))
                path.addLine(to: CGPoint(x: w, y: h * 0.5))
                path.move(to: CGPoint(x: 0, y: h - 0.5))
                path.addLine(to: CGPoint(x: w, y: h - 0.5))
            }
            .stroke(palette.gridColor, lineWidth: 1)

            Path { path in
                guard let first = points.first, let last = points.last else { return }
                path.move(to: CGPoint(x: first.x, y: size.height))
                for point in points { path.addLine(to: point) }
                path.addLine(to: CGPoint(x: last.x, y: size.height))
                path.closeSubpath()
            }
            .fill(palette.areaFill)

            Path { path in
                guard let first = points.first else { return }
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            .stroke(palette.strokeColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    private static func graphPoints(days: [ListeningDay], in size: CGSize) -> [CGPoint] {
        guard !days.isEmpty, size.width > 0, size.height > 0 else { return [] }
        let peak = max(1, days.map(\.seconds).max() ?? 0)
        let topInset: CGFloat = 1
        let plotHeight = max(1, size.height - 2)
        let maximum = CGFloat(peak)

        if days.count == 1 {
            let y = topInset + plotHeight * (1 - CGFloat(max(0, days[0].seconds)) / maximum)
            return [CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]
        }
        if days.count <= 500 {
            return days.indices.map { i in
                CGPoint(
                    x: size.width * CGFloat(i) / CGFloat(days.count - 1),
                    y: topInset + plotHeight * (1 - CGFloat(max(0, days[i].seconds)) / maximum)
                )
            }
        }
        let buckets = 400
        return (0..<buckets).map { bucket in
            let start = bucket * days.count / buckets
            let end = (bucket + 1) * days.count / buckets
            let seconds = days[start..<end].map(\.seconds).max() ?? 0
            return CGPoint(
                x: size.width * CGFloat(bucket) / CGFloat(buckets - 1),
                y: topInset + plotHeight * (1 - CGFloat(max(0, seconds)) / maximum)
            )
        }
    }
}

private struct ChartScrubOverlay: UIViewRepresentable {
    let dayCount: Int
    let inspecting: Bool
    let onSelect: (Int) -> Void

    func makeUIView(context: Context) -> ChartScrubView {
        ChartScrubView(frame: .zero)
    }

    func updateUIView(_ view: ChartScrubView, context: Context) {
        if view.dayCount != dayCount || !inspecting {
            view.lastReportedIndex = nil
        }
        view.dayCount = dayCount
        view.onSelect = onSelect
    }
}

private final class ChartScrubView: UIView {
    var dayCount = 0
    var lastReportedIndex: Int?
    var onSelect: ((Int) -> Void)?
    private let feedback = UISelectionFeedbackGenerator()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        addGestureRecognizer(ChartScrubGesture(target: nil, action: nil))
    }

    required init?(coder: NSCoder) { nil }

    func prepareHaptics() {
        feedback.prepare()
    }

    func report(x: CGFloat, force: Bool) {
        guard dayCount > 0, bounds.width > 0 else { return }
        let clamped = min(1, max(0, x / bounds.width))
        let index = dayCount > 1
            ? min(dayCount - 1, max(0, Int((Double(clamped) * Double(dayCount - 1)).rounded())))
            : 0
        if force || index != lastReportedIndex {
            if index != lastReportedIndex {
                feedback.selectionChanged()
            }
            lastReportedIndex = index
            onSelect?(index)
        }
    }
}

private final class ChartScrubGesture: UIGestureRecognizer {
    private var activeTouch: UITouch?
    private var startPoint: CGPoint = .zero
    private var scrubView: ChartScrubView? { view as? ChartScrubView }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        startPoint = touch.location(in: view)
        scrubView?.prepareHaptics()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: view)
        let dx = location.x - startPoint.x
        let dy = location.y - startPoint.y
        if state == .possible {
            guard max(abs(dx), abs(dy)) >= 4 else { return }
            guard abs(dx) >= abs(dy) else {
                state = .failed
                return
            }
            state = .began
            scrubView?.report(x: location.x, force: true)
            return
        }
        guard state == .began || state == .changed else { return }
        state = .changed
        scrubView?.report(x: location.x, force: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let location = touch.location(in: view)
        activeTouch = nil
        if state == .possible {
            scrubView?.report(x: location.x, force: true)
            state = .ended
        } else if state == .began || state == .changed {
            scrubView?.report(x: location.x, force: false)
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        activeTouch = nil
        if state == .began || state == .changed {
            state = .cancelled
        } else {
            state = .failed
        }
    }

    override func reset() {
        activeTouch = nil
        super.reset()
    }
}
