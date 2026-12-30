import SwiftUI
import UIKit

@MainActor
final class AppFeedback: ObservableObject {
    struct Notice: Identifiable {
        let id = UUID()
        let text: String
        let action: String?
        let perform: (() -> Void)?
    }

    @Published private(set) var notice: Notice?
    @Published private(set) var removing: [String: Track] = [:]
    private var expiration: Task<Void, Never>?
    private var removal: Task<Void, Never>?
    private var removalGeneration: UInt64 = 0

    func show(_ text: String, action: String? = nil, perform: (() -> Void)? = nil) {
        expiration?.cancel()
        if action == nil {
            AppHaptics.selection()
        }
        let created = Notice(text: text, action: action, perform: perform)
        let noticeID = created.id
        notice = created
        UIAccessibility.post(notification: .announcement, argument: text)
        expiration = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: action == nil ? 3_000_000_000 : 6_000_000_000) }
            catch { return }
            guard !Task.isCancelled, let self, self.notice?.id == noticeID else { return }
            self.notice = nil
        }
    }

    func dismiss() {
        expiration?.cancel()
        notice = nil
    }

    func scheduleRemoval(_ tracks: [Track], player: PlayerStore) {
        let local = tracks.filter { player.isOffline($0) }
        guard !local.isEmpty else { return }
        removal?.cancel()
        removalGeneration &+= 1
        let generation = removalGeneration
        removing.merge(local.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        UIAccessibility.post(notification: .announcement, argument: "Удаление с устройства можно отменить")
        removal = Task { [weak self, weak player] in
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            guard !Task.isCancelled, let self, self.removalGeneration == generation, let player else { return }
            let tracks = self.removing
            self.removing.removeAll()
            for item in tracks.values { player.removeOffline(item) }
        }
    }

    func undoRemoval() {
        removalGeneration &+= 1
        removal?.cancel()
        removing.removeAll()
    }
}

extension PlayerStore {
    func requestRemoval(_ track: Track) {
        feedback.scheduleRemoval([track], player: self)
    }
}

struct FeedbackOverlay: View {
    @ObservedObject var feedback: AppFeedback
    let anchor: CGRect
    var expanded: Bool = false

    var body: some View {
        if feedback.notice != nil || !feedback.removing.isEmpty {
            GeometryReader { proxy in
                let bottom: CGFloat = expanded
                    ? 12
                    : (anchor.isEmpty ? 60 : max(0, proxy.frame(in: .global).maxY - anchor.minY))
                FeedbackBanner(feedback: feedback)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, bottom + 6)
            }
            .allowsHitTesting(!feedback.removing.isEmpty || feedback.notice?.action != nil)
        }
    }
}

private struct FeedbackBanner: View {
    @ObservedObject var feedback: AppFeedback

    var body: some View {
        if !feedback.removing.isEmpty {
            banner("Удаление с устройства · \(feedback.removing.count)", action: "Отменить") {
                feedback.undoRemoval()
                AppHaptics.selection()
            }
        } else if let notice = feedback.notice {
            banner(notice.text, action: notice.action) {
                feedback.dismiss()
                notice.perform?()
            }
        }
    }

    private func banner(_ text: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(text).font(.subheadline).allowsHitTesting(false)
            if let action {
                Button(action, action: perform).font(.subheadline.bold()).frame(minHeight: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, action == nil ? 12 : 2)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 12)
    }
}
