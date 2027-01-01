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

    /// A value snapshot, so a banner that is leaving keeps its text after the store has cleared it.
    private var message: FeedbackBanner.Message? {
        if !feedback.removing.isEmpty {
            return .init(text: "Удаление с устройства · \(feedback.removing.count)", action: "Отменить", noticeID: nil)
        }
        return feedback.notice.map { .init(text: $0.text, action: $0.action, noticeID: $0.id) }
    }

    var body: some View {
        let message = message
        GeometryReader { proxy in
            let bottom: CGFloat = expanded
                ? 12
                : (anchor.isEmpty ? 60 : max(0, proxy.frame(in: .global).maxY - anchor.minY))
            ZStack(alignment: .bottom) {
                if let message {
                    FeedbackBanner(message: message, perform: perform)
                        .transition(.rise(28))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .motion(value: message)
            .padding(.bottom, bottom + 6)
        }
        .allowsHitTesting(message?.action != nil)
    }

    private func perform(_ message: FeedbackBanner.Message) {
        guard message == self.message else { return }
        if message.noticeID == nil {
            feedback.undoRemoval()
            AppHaptics.selection()
        } else {
            let notice = feedback.notice
            feedback.dismiss()
            notice?.perform?()
        }
    }
}

private struct FeedbackBanner: View {
    struct Message: Equatable {
        let text: String
        let action: String?
        let noticeID: UUID?
    }

    let message: Message
    let perform: (Message) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Text(message.text)
                    .font(.subheadline)
                    .id(message.text)
                    .transition(.opacity)
            }
            .allowsHitTesting(false)
            if let action = message.action {
                Button(action) { perform(message) }
                    .font(.subheadline.bold())
                    .frame(minHeight: 44)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, message.action == nil ? 12 : 2)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
                .allowsHitTesting(false)
        )
        .padding(.horizontal, 12)
    }
}
