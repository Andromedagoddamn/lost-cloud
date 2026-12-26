import Foundation

/// Pure timing and displacement math matching the web PlayerTitle marquee behavior:
/// holds at the leading edge for reading, slowly scrolls to reveal the clipped tail,
/// pauses at the end, and glides back to the start.
enum PlayerMarqueeMath {
    static let defaultTrailingPadding: CGFloat = 24
    static let overflowThreshold: CGFloat = 1.5

    static func cycleDuration(overflow: CGFloat) -> TimeInterval {
        guard overflow > overflowThreshold else { return 0 }
        return max(8.0, Double(overflow) / 24.0 + 4.0)
    }

    static func offset(
        elapsed: TimeInterval,
        overflow: CGFloat,
        trailingPadding: CGFloat = defaultTrailingPadding
    ) -> CGFloat {
        guard overflow > overflowThreshold else { return 0 }
        let duration = cycleDuration(overflow: overflow)
        guard duration > 0, elapsed.isFinite, elapsed > 0 else { return 0 }
        let phase = elapsed.truncatingRemainder(dividingBy: duration) / duration
        let distance = overflow + trailingPadding
        switch phase {
        case ..<0.12:
            return 0
        case ..<0.45:
            let t = (phase - 0.12) / 0.33
            return -distance * CGFloat(t)
        case ..<0.60:
            return -distance
        case ..<0.94:
            let t = (phase - 0.60) / 0.34
            return -distance * CGFloat(1.0 - t)
        default:
            return 0
        }
    }
}

/// Computes non-overlapping geometry for portrait, compact iPhone SE, landscape, and iPad
/// while shrinking the artwork first when space is tight or Dynamic Type grows.
struct PlayerExpandedLayout {
    let wide: Bool
    let compactTransport: Bool
    let topBarY: CGFloat
    let topBarWidth: CGFloat
    let artSize: CGFloat
    let artX: CGFloat
    let artY: CGFloat
    let detailWidth: CGFloat
    let detailX: CGFloat
    let titleY: CGFloat
    let errorY: CGFloat
    let progressY: CGFloat
    let transportY: CGFloat
    let extrasY: CGFloat

    init(size: CGSize, titleSize: CGFloat, artistSize: CGFloat, hasError: Bool, twoLines: Bool = false) {
        let isWide = size.width > 520 && size.width > size.height * 1.15
        self.wide = isWide
        let titleBlockHeight = titleSize * 1.24 * (twoLines && !isWide ? 2 : 1) + 4 + artistSize * 1.32

        if isWide {
            let barY: CGFloat = 24
            let contentTop = barY + 26
            let contentBottom = max(contentTop + 160, size.height - 12)
            let contentHeight = contentBottom - contentTop
            let gapX: CGFloat = min(44, max(22, size.width * 0.04))
            let resolvedArt = max(80, min(380, contentHeight - 16, size.width * 0.36))
            let resolvedDetail = min(400, max(220, size.width - resolvedArt - gapX - 48))
            let left = max(20, (size.width - (resolvedArt + gapX + resolvedDetail)) / 2)

            let extrasH: CGFloat = 44
            let isCompactTransport = contentHeight < 320 || resolvedDetail < 240
            let transportH: CGFloat = isCompactTransport ? 54 : 64
            let progressH: CGFloat = 46
            let errorH: CGFloat = hasError ? 44 : 0
            let baseStack = titleBlockHeight + errorH + progressH + transportH + extrasH
            let gapCount: CGFloat = hasError ? 4 : 3
            let preferredGap: CGFloat = isCompactTransport ? 7 : 12
            let gapY = max(4, min(preferredGap, (contentHeight - baseStack) / gapCount))
            let totalStack = baseStack + gapY * gapCount
            let stackTop = max(contentTop, contentTop + (contentHeight - totalStack) / 2)

            let tY = stackTop + titleBlockHeight / 2
            let eY = tY + titleBlockHeight / 2 + gapY + errorH / 2
            let afterError = hasError ? (eY + errorH / 2) : (tY + titleBlockHeight / 2)
            let pY = afterError + gapY + progressH / 2
            let trY = pY + progressH / 2 + gapY + transportH / 2
            let exY = trY + transportH / 2 + gapY + extrasH / 2

            self.compactTransport = isCompactTransport
            self.topBarY = barY
            self.topBarWidth = min(size.width - 28, resolvedArt + gapX + resolvedDetail + 16)
            self.artSize = resolvedArt
            self.artX = left + resolvedArt / 2
            self.artY = contentTop + contentHeight / 2
            self.detailWidth = resolvedDetail
            self.detailX = left + resolvedArt + gapX + resolvedDetail / 2
            self.titleY = tY
            self.errorY = eY
            self.progressY = pY
            self.transportY = trY
            self.extrasY = exY
        } else {
            let isCompact = size.height < 640
            let barY: CGFloat = 26
            let barBottom = barY + 24
            let extrasH: CGFloat = 44
            let transportH: CGFloat = isCompact ? 54 : 64
            let progressH: CGFloat = 48
            let errorH: CGFloat = hasError ? 44 : 0
            let gapY: CGFloat = isCompact ? 8 : 12

            let exY = size.height - 14 - extrasH / 2
            let trY = exY - extrasH / 2 - gapY - transportH / 2
            let pY = trY - transportH / 2 - gapY - progressH / 2
            let aboveProgress = pY - progressH / 2
            let eY = aboveProgress - (hasError ? gapY * 0.65 + errorH / 2 : 0)
            let aboveError = hasError ? (eY - errorH / 2) : aboveProgress
            let tY = aboveError - gapY - titleBlockHeight / 2

            let artTop = barBottom + 8
            let artBottom = tY - titleBlockHeight / 2 - (isCompact ? 12 : 16)
            let availableArtHeight = max(80, artBottom - artTop)
            let resolvedArt = max(80, min(340, size.width - 56, availableArtHeight))
            let resolvedDetail = min(520, max(220, size.width - 50))

            self.compactTransport = isCompact
            self.topBarY = barY
            self.topBarWidth = min(size.width - 24, resolvedDetail + 12)
            self.artSize = resolvedArt
            self.artX = size.width / 2
            self.artY = artTop + availableArtHeight / 2
            self.detailWidth = resolvedDetail
            self.detailX = size.width / 2
            self.titleY = tY
            self.errorY = eY
            self.progressY = pY
            self.transportY = trY
            self.extrasY = exY
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Slowly scrolls only a clipped single-line title while playback is active.
/// Static when the title fits, when paused, or when Reduce Motion is enabled.
/// Always exposes the full untruncated title to VoiceOver.
struct PlayerMarqueeText: View {
    let text: String
    let trackID: String
    let font: Font
    let active: Bool
    var lineLimitWhenStatic: Int = 1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var startDate = Date()

    private var overflow: CGFloat {
        guard containerWidth > 0, textWidth > 0 else { return 0 }
        return max(0, textWidth - containerWidth)
    }

    private var isOverflowing: Bool {
        overflow > PlayerMarqueeMath.overflowThreshold
    }

    private var shouldScroll: Bool {
        active && isOverflowing && !reduceMotion
    }

    private struct ResetToken: Equatable {
        let trackID: String
        let text: String
        let shouldScroll: Bool
    }

    private var resetToken: ResetToken {
        ResetToken(trackID: trackID, text: text, shouldScroll: shouldScroll)
    }

    var body: some View {
        let multiLineStatic = !shouldScroll && lineLimitWhenStatic > 1
        Group {
            if multiLineStatic {
                Text(text)
                    .font(font)
                    .lineLimit(lineLimitWhenStatic)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Hidden sizer locks exact single-line height and available width without layout loops.
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .opacity(0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if shouldScroll {
                            TimelineView(.animation) { context in
                                let elapsed = max(0, context.date.timeIntervalSince(startDate))
                                let x = PlayerMarqueeMath.offset(
                                    elapsed: elapsed,
                                    overflow: overflow
                                )
                                Text(text)
                                    .font(font)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .offset(x: x)
                            }
                        } else if isOverflowing {
                            Text(text)
                                .font(font)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text(text)
                                .font(font)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .clipped()
                    .modifier(MarqueeEdgeFade(active: isOverflowing, fadeLeading: shouldScroll))
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: MarqueeContainerWidthKey.self, value: proxy.size.width)
            }
        )
        .background(
            Text(text)
                .font(font)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: MarqueeContentWidthKey.self, value: proxy.size.width)
                    }
                )
        )
        .onPreferenceChange(MarqueeContainerWidthKey.self) { width in
            if abs(containerWidth - width) > 0.5 {
                containerWidth = width
            }
        }
        .onPreferenceChange(MarqueeContentWidthKey.self) { width in
            if abs(textWidth - width) > 0.5 {
                textWidth = width
            }
        }
        .onChange(of: resetToken) { _ in
            startDate = Date()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

private struct MarqueeEdgeFade: ViewModifier {
    let active: Bool
    let fadeLeading: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.mask {
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width)
                    let trail = min(0.18, 22 / width)
                    let lead = fadeLeading ? min(0.08, 10 / width) : 0
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(lead > 0 ? 0.15 : 1), location: 0),
                            .init(color: .white, location: lead),
                            .init(color: .white, location: max(lead, 1 - trail)),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            }
        } else {
            content
        }
    }
}

private struct MarqueeContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct MarqueeContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#endif
