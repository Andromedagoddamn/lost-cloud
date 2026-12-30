import SwiftUI
import UIKit

struct LibraryRowItem: Identifiable, Sendable {
    let track: Track
    let remoteArtwork: URL?
    var id: String { track.id }
}

enum LibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "Все"
    case offline = "На устройстве"
    case pinned = "Закреплённые"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "music.note.list"
        case .offline: return "arrow.down.circle"
        case .pinned: return "pin"
        }
    }

    var sectionTitle: String {
        switch self {
        case .all: return "Все треки"
        case .offline: return "На устройстве"
        case .pinned: return "Закреплённые"
        }
    }
}

enum LibraryPins {
    private static func key(for server: URL) -> String {
        "lostcloud.pinned." + server.absoluteString
    }

    static func load(for server: URL) -> [String] {
        UserDefaults.standard.stringArray(forKey: key(for: server)) ?? []
    }

    static func save(_ ids: [String], for server: URL) {
        UserDefaults.standard.set(ids, forKey: key(for: server))
    }
}

/// Tracks currently visible row IDs without publishing so 120 Hz scrolling never
/// invalidates `LibraryScreen`.
final class VisibleRowsTracker {
    private var visibleIDs: Set<String> = []

    func insert(_ id: String) { visibleIDs.insert(id) }
    func remove(_ id: String) { visibleIDs.remove(id) }
    func clear() { visibleIDs.removeAll() }

    func topTrackID(in indexMap: [String: Int]) -> String? {
        visibleIDs.compactMap { id -> (String, Int)? in
            guard let index = indexMap[id] else { return nil }
            return (id, index)
        }
        .min { $0.1 < $1.1 }?.0
    }
}

struct SavedLibrarySnapshot {
    let filter: LibraryFilter
    let query: String
    let sort: TrackSort
    let anchorTrackID: String?
}

enum RevealPrompt: Equatable {
    case filteredOut(Track)
    case notInArchive(Track)
}

struct BatchDeleteReport: Equatable {
    let succeeded: Int
    let failed: [Track]
}

struct LibrarySyncIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SyncSymbol(rotating: !reduceMotion && scenePhase == .active)
            .frame(width: 32, height: 32)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Идёт синхронизация")
    }
}

private struct SyncSymbol: UIViewRepresentable {
    let rotating: Bool

    func makeUIView(context: Context) -> SyncSymbolView { SyncSymbolView(frame: .zero) }
    func updateUIView(_ view: SyncSymbolView, context: Context) { view.rotating = rotating }
}

private final class SyncSymbolView: UIView {
    private let symbol = UIImageView()
    private let rotationKey = "sync.rotation"
    var rotating = false {
        didSet { updateRotation() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        symbol.image = UIImage(systemName: "arrow.triangle.2.circlepath", withConfiguration: config)
        symbol.tintColor = .systemGray
        symbol.contentMode = .center
        symbol.frame = bounds
        symbol.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(symbol)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateRotation()
    }

    private func updateRotation() {
        let layer = symbol.layer
        guard rotating, window != nil else {
            layer.removeAnimation(forKey: rotationKey)
            return
        }
        guard layer.animation(forKey: rotationKey) == nil else { return }

        let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        turn.values = (0...60).map { step -> NSNumber in
            let angle = Double(step) * (2 * Double.pi / 60)
            return NSNumber(value: angle - 0.25 * sin(angle))
        }
        turn.calculationMode = .linear
        turn.duration = 2
        turn.repeatCount = .infinity
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        turn.beginTime = now - now.truncatingRemainder(dividingBy: turn.duration)
        layer.add(turn, forKey: rotationKey)
    }
}
