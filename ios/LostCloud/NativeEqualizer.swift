import SwiftUI

extension Notification.Name {
    static let lostCloudEqualizerChanged = Notification.Name("LostCloudEqualizerChanged")
}

enum SoundPage: Int, Identifiable {
    case equalizer, transitions
    var id: Int { rawValue }
}

struct EqualizerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let player: PlayerStore
    let library: LibraryStore
    @AppStorage("lostcloud.eq.enabled") private var enabled = false
    @State private var settings: EqualizerSettings

    @State private var page: SoundPage

    init(player: PlayerStore, library: LibraryStore, initialPage: SoundPage = .equalizer) {
        _page = State(initialValue: initialPage)
        self.player = player
        self.library = library
        let defaults = UserDefaults.standard
        _settings = State(initialValue: EqualizerSettings(
            saved: defaults.string(forKey: "lostcloud.eq.gains") ?? "",
            savedCustom: defaults.string(forKey: "lostcloud.eq.custom") ?? "",
            selected: defaults.string(forKey: "lostcloud.eq.preset") ?? ""
        ))
    }

    var body: some View {
        Form {
            if page == .equalizer {
                equalizerSection
            } else {
                TransitionControl(player: player, showsHeader: false)
            }
        }
        .screenCanvas()
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Звук", selection: $page) {
                Text("Эквалайзер").tag(SoundPage.equalizer)
                Text("Переходы").tag(SoundPage.transitions)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .background(Color(uiColor: .lostCloudCanvas))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SoundPreviewBar(player: player, library: library)
        }
        .navigationTitle("Звук")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") { dismiss() }
            }
        }
        .tint(.blue)
    }

    private var equalizerSection: some View {
        Section {
            Toggle("Эквалайзер", isOn: $enabled)
                .toggleStyle(SwitchToggleStyle(tint: Color(uiColor: .systemGreen)))
                .onChange(of: enabled) { _ in notifyPlayer() }
            Picker("Пресет", selection: Binding(get: { settings.preset }, set: { preset in
                settings.select(preset)
                persist()
            })) {
                ForEach(SoundPreset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .disabled(!enabled)
            if typeSize >= .xxxLarge {
                accessibleSliders.disabled(!enabled)
            } else {
                EqualizerGraph(gains: settings.gains, tint: enabled ? .blue : .secondary, change: edit)
                    .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 12))
                    .disabled(!enabled)
                    .allowsHitTesting(enabled)
                    .opacity(enabled ? 1 : 0.55)
            }
            Button("Сбросить частоты") {
                settings.select(.flat)
                persist()
            }
            .disabled(!enabled || settings.gains.allSatisfy { $0 == 0 })
        }
    }

    private var accessibleSliders: some View {
        ForEach(settings.gains.indices, id: \.self) { index in
            VStack(alignment: .leading) {
                Text("\(EqualizerSettings.frequencies[index]) · \(gainText(settings.gains[index])) дБ")
                Slider(value: Binding(get: { Double(settings.gains[index]) },
                                      set: { edit(index, Int($0)) }), in: -12...12, step: 1)
                    .accessibilityLabel(EqualizerSettings.frequencies[index])
                    .accessibilityValue("\(settings.gains[index]) дБ")
            }
        }
    }

    private func edit(_ index: Int, _ value: Int) {
        guard settings.gains[index] != value else { return }
        settings.set(value, at: index)
        persist()
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(settings.gains.map(String.init).joined(separator: ","), forKey: "lostcloud.eq.gains")
        defaults.set(settings.custom.map(String.init).joined(separator: ","), forKey: "lostcloud.eq.custom")
        defaults.set(settings.preset.rawValue, forKey: "lostcloud.eq.preset")
        notifyPlayer()
    }

    private func notifyPlayer() {
        NotificationCenter.default.post(name: .lostCloudEqualizerChanged, object: nil)
    }
}

private func gainText(_ gain: Int) -> String {
    gain > 0 ? "+\(gain)" : String(gain)
}

/// Horizontal tangents prevent overshoot between adjacent bands.
private struct GainCurve: Shape {
    let gains: [Int]

    func path(in rect: CGRect) -> Path {
        let step = rect.width / CGFloat(gains.count - 1)
        func point(_ i: Int) -> CGPoint {
            let gain = CGFloat(gains[i])
            return CGPoint(x: rect.minX + CGFloat(i) * step, y: rect.midY - gain * rect.height / 24)
        }
        var result = Path()
        result.move(to: point(0))
        for i in 1..<gains.count {
            let a = point(i - 1), b = point(i)
            result.addCurve(to: b, control1: CGPoint(x: a.x + step * 0.42, y: a.y),
                            control2: CGPoint(x: b.x - step * 0.42, y: b.y))
        }
        return result
    }
}

private struct EqualizerGraph: View {
    let gains: [Int]
    let tint: Color
    let change: (Int, Int) -> Void
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 180

    var body: some View {
        GeometryReader { geo in
            let plotHeight = min(height, 230)
            let left: CGFloat = 40
            let width = max(8, geo.size.width - left - 23)
            let step = width / 4
            let top: CGFloat = 22
            ZStack(alignment: .topLeading) {
                ForEach(0..<5, id: \.self) { index in
                    let y = top + CGFloat(index) * plotHeight / 4
                    if index.isMultiple(of: 2) {
                        Text(["+12", "0", "−12"][index / 2])
                            .font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                            .frame(width: 29, alignment: .trailing).position(x: 13, y: y)
                    }
                    Rectangle().fill(Color.primary.opacity(index == 2 ? 0.26 : 0.09))
                        .frame(width: width, height: 1).position(x: left + width / 2, y: y)
                }
                GainCurve(gains: gains)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: width, height: plotHeight)
                .position(x: left + width / 2, y: top + plotHeight / 2)
                .allowsHitTesting(false)
                ForEach(gains.indices, id: \.self) { index in
                    let x = left + CGFloat(index) * step
                    let gain = gains[index]
                    VStack(spacing: 4) {
                        Text(gainText(gain) + " дБ").font(.footnote.weight(.medium).monospacedDigit())
                        Text(EqualizerSettings.frequencies[index]).font(.caption).foregroundColor(.secondary)
                    }
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: step - 1)
                    .position(x: x, y: top + plotHeight + 44)
                    .accessibilityHidden(true)
                    BandHandle(gain: gain, frequency: EqualizerSettings.frequencies[index],
                               height: plotHeight) { change(index, $0) }
                        .position(x: x, y: top + plotHeight * CGFloat(12 - gain) / 24)
                }
            }
            .coordinateSpace(name: "EqualizerPlot")
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .frame(height: min(height, 230) + 88)
    }
}

private struct BandHandle: View {
    let gain: Int
    let frequency: String
    let height: CGFloat
    let change: (Int) -> Void
    @State private var origin: Int?
    @GestureState private var dragging = false

    var body: some View {
        Circle().fill(Color.white)
            .frame(width: dragging ? 30 : 25, height: dragging ? 30 : 25)
            .shadow(color: .black.opacity(0.17), radius: 3, y: 1)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("EqualizerPlot"))
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { value in
                    if origin == nil { origin = gain }
                    let shift = Int((24 * value.translation.height / height).rounded())
                    change(min(12, max(-12, (origin ?? gain) - shift)))
                })
            .onChange(of: dragging) { active in if !active { origin = nil } }
            .onTapGesture(count: 2) { change(0) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(frequency)
            .accessibilityValue("\(gain) дБ")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: change(min(12, gain + 1))
                case .decrement: change(max(-12, gain - 1))
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("Сбросить")) { change(0) }
    }
}

private struct SoundPreviewBar: View {
    @ObservedObject var player: PlayerStore
    let library: LibraryStore
    var body: some View {
        if let track = player.current {
            HStack(spacing: 10) {
                TrackArtwork(track: track, library: library, player: player, size: 44, corner: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).font(.subheadline.weight(.semibold))
                    Text(track.artist).font(.caption).foregroundColor(.secondary)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
                Button { player.swipeToNeighbor(forward: true) } label: {
                    Image(systemName: "forward.fill").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("Следующий трек")
                .disabled(player.swipeNeighbor(forward: true) == nil)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }
}
