import Combine
import SwiftUI

/// Samples `player.displayPosition` at 10 Hz only while synchronized lyrics are playing,
/// and publishes ONLY when the active line index or interlude slot actually changes (every ~3-5 s).
@MainActor
private final class LyricsStageTracker: ObservableObject {
    @Published private(set) var activeIndex: Int?
    @Published private(set) var interludeBeforeIndex: Int?

    private var document: LyricsDocument?
    private weak var player: PlayerStore?
    private var clockCancellable: AnyCancellable?
    private var playingCancellable: AnyCancellable?
    private var tickTask: Task<Void, Never>?
    private var attached = false

    init(document: LyricsDocument, player: PlayerStore) {
        self.document = document
        self.player = player
        if document.synchronized {
            let position = player.displayPosition
            self.activeIndex = document.activeIndex(at: position)
            self.interludeBeforeIndex = document.interlude(at: position)?.beforeIndex
        }
    }

    deinit {
        tickTask?.cancel()
    }

    func attach(document: LyricsDocument, player: PlayerStore) {
        let samePlayer = self.player === player
        self.document = document
        self.player = player
        self.attached = true

        if !samePlayer || clockCancellable == nil {
            clockCancellable = player.clock.$elapsed
                .dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.sampleNow()
                }
            playingCancellable = player.$isPlaying
                .dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] playing in
                    self?.updateTimer(isPlaying: playing)
                    self?.sampleNow()
                }
        }
        sampleNow()
        updateTimer(isPlaying: player.isPlaying)
    }

    func detach() {
        attached = false
        tickTask?.cancel()
        tickTask = nil
        clockCancellable?.cancel()
        clockCancellable = nil
        playingCancellable?.cancel()
        playingCancellable = nil
    }

    func sampleNow() {
        guard let player else { return }
        sample(at: player.displayPosition)
    }

    func sample(at position: Double) {
        guard let document, document.synchronized else {
            if activeIndex != nil { activeIndex = nil }
            if interludeBeforeIndex != nil { interludeBeforeIndex = nil }
            return
        }
        let nextActive = document.activeIndex(at: position)
        let nextInterlude = document.interlude(at: position)?.beforeIndex
        if activeIndex != nextActive {
            activeIndex = nextActive
        }
        if interludeBeforeIndex != nextInterlude {
            interludeBeforeIndex = nextInterlude
        }
    }

    private func updateTimer(isPlaying: Bool) {
        let shouldTick = attached && (document?.synchronized == true) && isPlaying
        if shouldTick {
            guard tickTask == nil else { return }
            tickTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard !Task.isCancelled, let self else { break }
                    self.sampleNow()
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }
}

@MainActor
struct LyricsStageView: View {
    let document: LyricsDocument
    let source: LyricsProvider
    let player: PlayerStore
    @Binding var follow: Bool

    @StateObject private var tracker: LyricsStageTracker
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(document: LyricsDocument, source: LyricsProvider, player: PlayerStore, follow: Binding<Bool>) {
        self.document = document
        self.source = source
        self.player = player
        self._follow = follow
        self._tracker = StateObject(wrappedValue: LyricsStageTracker(document: document, player: player))
    }

    var body: some View {
        let active = tracker.activeIndex
        let interludeBeforeIndex = tracker.interludeBeforeIndex
        let isInMidInterlude = interludeBeforeIndex != nil && interludeBeforeIndex != document.firstTimedIndex
        let focusedIndex = isInMidInterlude ? nil : active
        let scrollTarget: String? = {
            if let interludeBeforeIndex { return "interlude-\(interludeBeforeIndex)" }
            if let active { return "line-\(active)" }
            return nil
        }()

        GeometryReader { geo in
            let topInset = max(24, geo.size.height * 0.14)
            let bottomInset = max(140, geo.size.height * 0.48)
            let isRegularWidth = geo.size.width > 640

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: document.synchronized ? 20 : 14) {
                        ForEach(document.lines.indices, id: \.self) { index in
                            let line = document.lines[index]

                            if let interludeBeforeIndex, interludeBeforeIndex == index {
                                InterludeDotsView(document: document, beforeIndex: index, player: player)
                                    .id("interlude-\(index)")
                                    .padding(.top, index == 0 ? 4 : 10)
                                    .padding(.bottom, 6)
                                    .transition(.opacity)
                            }

                            let row = LyricRowView(
                                line: line,
                                index: index,
                                focusedIndex: focusedIndex,
                                activeIndex: active,
                                player: player,
                                synchronized: document.synchronized,
                                following: follow,
                                isRegularWidth: isRegularWidth,
                                reduceMotion: reduceMotion
                            )
                            .equatable()

                            Group {
                                if let time = line.time {
                                    Button {
                                        AppHaptics.lightImpact()
                                        follow = true
                                        player.seek(time)
                                        tracker.sample(at: time)
                                        scrollTo("line-\(index)", with: proxy, animated: !reduceMotion)
                                    } label: {
                                        row
                                    }
                                    .buttonStyle(LyricLineTapStyle())
                                } else {
                                    row
                                }
                            }
                            .id("line-\(index)")
                            .padding(.top, line.startsStanza && index > 0 ? (document.synchronized ? 12 : 16) : 0)
                        }

                        Text("Источник: \(source.rawValue)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.30))
                            .padding(.top, 28)
                    }
                    // Same spring as the scroll below, so the gap opens while the list moves.
                    .motion(.spring(response: 0.56, dampingFraction: 0.88), value: interludeBeforeIndex)
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, isRegularWidth ? 44 : 28)
                    .padding(.top, topInset)
                    .padding(.bottom, bottomInset)
                    .frame(maxWidth: .infinity)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 10).onChanged { _ in
                        if document.synchronized && follow {
                            follow = false
                        }
                    }
                )
                .onAppear {
                    tracker.attach(document: document, player: player)
                    if follow, let target = scrollTarget {
                        scrollTo(target, with: proxy, animated: false)
                    }
                }
                .onDisappear {
                    tracker.detach()
                }
                .onChange(of: document) { updated in
                    tracker.attach(document: updated, player: player)
                }
                .onChange(of: scrollTarget) { target in
                    guard follow, let target else { return }
                    scrollTo(target, with: proxy, animated: !reduceMotion)
                }
                .onChange(of: follow) { enabled in
                    guard enabled, let target = scrollTarget else { return }
                    scrollTo(target, with: proxy, animated: !reduceMotion)
                }
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .white, location: 0.07),
                        .init(color: .white, location: 0.87),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    private func scrollTo(_ id: String, with proxy: ScrollViewProxy, animated: Bool) {
        let anchor = UnitPoint(x: 0.5, y: 0.30)
        if animated {
            withAnimation(.spring(response: 0.56, dampingFraction: 0.88)) {
                proxy.scrollTo(id, anchor: anchor)
            }
        } else {
            proxy.scrollTo(id, anchor: anchor)
        }
    }
}

private struct LyricRowView: View, Equatable {
    let line: LyricLine
    let index: Int
    let focusedIndex: Int?
    let activeIndex: Int?
    let player: PlayerStore
    let synchronized: Bool
    let following: Bool
    let isRegularWidth: Bool
    let reduceMotion: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line
            && lhs.index == rhs.index
            && lhs.focusedIndex == rhs.focusedIndex
            && lhs.activeIndex == rhs.activeIndex
            && lhs.synchronized == rhs.synchronized
            && lhs.following == rhs.following
            && lhs.isRegularWidth == rhs.isRegularWidth
            && lhs.reduceMotion == rhs.reduceMotion
    }

    private var isFocused: Bool {
        synchronized && focusedIndex == index
    }

    private var distanceFromReference: Int {
        guard let ref = focusedIndex ?? activeIndex else { return index }
        return index - ref
    }

    private var textOpacity: Double {
        if !synchronized { return 0.90 }
        if isFocused { return 1.0 }
        if !following { return 0.78 }
        let dist = distanceFromReference
        if dist < 0 {
            return dist == -1 ? 0.30 : 0.24
        }
        switch dist {
        case 1: return 0.44
        case 2: return 0.34
        default: return 0.26
        }
    }

    private var textScale: CGFloat {
        guard synchronized else { return 1.0 }
        if isFocused { return 1.0 }
        return following ? 0.945 : 0.97
    }

    private var blurRadius: CGFloat {
        guard synchronized, following, !reduceMotion, !isFocused else { return 0 }
        let dist = abs(distanceFromReference)
        switch dist {
        case 0: return 0
        case 1: return distanceFromReference > 0 ? 0.45 : 1.0
        case 2: return 1.35
        default: return 1.9
        }
    }

    var body: some View {
        Group {
            if line.isSectionHeader {
                Text(line.text.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(1.35)
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.top, 4)
                    .padding(.bottom, -4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if isFocused, !line.words.isEmpty {
                ActiveWordTimedLine(words: line.words, player: player, fontSize: isRegularWidth ? 32 : 26)
                    .shadow(color: .white.opacity(0.22), radius: 10, y: 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(line.text)
                    .font(.system(
                        size: synchronized ? (isRegularWidth ? 32 : 26) : (isRegularWidth ? 24 : 21),
                        weight: synchronized ? .bold : .semibold
                    ))
                    .tracking(synchronized ? -0.35 : -0.15)
                    .lineSpacing(synchronized ? 4 : 5)
                    .foregroundColor(.white.opacity(textOpacity))
                    .shadow(color: isFocused ? .white.opacity(0.24) : .clear, radius: 12, y: 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .scaleEffect(textScale, anchor: .leading)
        .blur(radius: blurRadius)
        .animation(reduceMotion ? nil : .spring(response: 0.44, dampingFraction: 0.86), value: isFocused)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: following)
        // Lines that are not gaining or losing focus only shift their brightness and blur.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: distanceFromReference)
        .contentShape(Rectangle())
    }
}

private struct ActiveWordTimedLine: View {
    let words: [LyricWord]
    @ObservedObject var player: PlayerStore
    @ObservedObject private var clock: PlaybackClock
    let fontSize: CGFloat

    init(words: [LyricWord], player: PlayerStore, fontSize: CGFloat) {
        self.words = words
        self.player = player
        self.clock = player.clock
        self.fontSize = fontSize
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.04, paused: !player.isPlaying)) { _ in
            let now = player.displayPosition + 0.08
            words.enumerated().reduce(Text("")) { partial, pair in
                let (idx, word) = pair
                let nextStart = idx + 1 < words.count ? words[idx + 1].start : nil
                let end = word.end ?? nextStart ?? (word.start + 0.35)
                let span = max(0.12, end - word.start)
                let progress = min(1, max(0, (now - word.start) / span))
                let opacity = 0.40 + 0.60 * progress
                return partial + Text(word.text).tracking(-0.35).foregroundColor(.white.opacity(opacity))
            }
            .font(.system(size: fontSize, weight: .bold))
            .lineSpacing(4)
        }
    }
}

struct InterludeDotsView: View {
    let document: LyricsDocument
    let beforeIndex: Int
    @ObservedObject var player: PlayerStore
    @ObservedObject private var clock: PlaybackClock

    init(document: LyricsDocument, beforeIndex: Int, player: PlayerStore) {
        self.document = document
        self.beforeIndex = beforeIndex
        self.player = player
        self.clock = player.clock
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !player.isPlaying)) { _ in
            let progress: Double = {
                if let interlude = document.interlude(at: player.displayPosition),
                   interlude.beforeIndex == beforeIndex {
                    return interlude.progress
                }
                return 0
            }()
            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { index in
                    let sliceStart = Double(index) / 3.0
                    let local = min(1, max(0, (progress - sliceStart) * 3.0))
                    let activeOpacity = 0.24 + 0.72 * local
                    let scale = 0.84 + 0.24 * sin(local * .pi * 0.5)
                    Circle()
                        .fill(Color.white.opacity(activeOpacity))
                        .frame(width: 9, height: 9)
                        .scaleEffect(scale)
                        .shadow(color: .white.opacity(0.28 * local), radius: 6)
                }
            }
            .padding(.vertical, 6)
            .accessibilityLabel("Инструментальный проигрыш")
        }
    }
}

struct LyricsLoadingSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private let widths: [CGFloat] = [0.76, 0.52, 0.86, 0.64, 0.78, 0.44]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(widths.indices, id: \.self) { index in
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(pulse ? 0.17 : 0.08))
                        .frame(width: geo.size.width * widths[index], height: 22)
                }
                .frame(height: 22)
            }

            Text("Ищем текст песни…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.top, 8)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

struct LyricLineTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LyricPressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}
