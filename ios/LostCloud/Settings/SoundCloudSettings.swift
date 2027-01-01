import AuthenticationServices
import SafariServices
import SwiftUI
import UIKit

private struct PublicProfile: Decodable {
    let url: String
    let name: String
    let avatar: URL?
}

/// A browser session belongs to SoundCloud. Only the server can confirm authorization.
@MainActor
private final class AccountAuthorization: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var busy = false
    @Published var error: String?
    private var session: ASWebAuthenticationSession?
    private weak var window: UIWindow?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    func cancel() {
        session?.cancel()
        session = nil
        busy = false
    }

    func start(_ store: LibraryStore) {
        guard !busy else { return }
        guard let active = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: { $0.isKeyWindow }) else {
            withMotion { error = "Не удалось открыть окно авторизации." }
            return
        }
        window = active
        let server = store.serverURL
        let auth = ASWebAuthenticationSession(
            url: store.url("/api/soundcloud/connect?ios=1"),
            callbackURLScheme: "lostcloud-auth"
        ) { [weak self] url, problem in
            Task { @MainActor in
                guard let self else { return }
                self.session = nil
                defer { withMotion { self.busy = false } }
                guard server == store.serverURL else { return }
                if (problem as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    || url?.path == "/cancelled" { return }
                guard url?.host == "soundcloud", url?.path == "/complete" else {
                    withMotion { self.error = "SoundCloud не подтвердил вход. Повторите попытку." }
                    return
                }
                await store.refresh()
                if server == store.serverURL && store.status?.soundcloudAuth != "connected" {
                    withMotion { self.error = "Не удалось подтвердить подключение на сервере." }
                }
            }
        }
        auth.presentationContextProvider = self
        session = auth
        let started = auth.start()
        if !started { session = nil }
        withMotion {
            busy = started
            error = started ? nil : "Не удалось запустить авторизацию SoundCloud."
        }
    }
}

private struct SharedPage: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

private final class OpenInLostCloud: UIActivity {
    let action: () -> Void
    init(action: @escaping () -> Void) {
        self.action = action
        super.init()
    }

    override var activityType: UIActivity.ActivityType? { UIActivity.ActivityType("lostcloud.open") }
    override var activityTitle: String? { "Открыть в LostCloud" }
    override var activityImage: UIImage? { UIImage(systemName: "waveform") }
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool { true }
    override func perform() {
        activityDidFinish(true)
        action()
    }
}

private struct PhoneSoundCloud: UIViewControllerRepresentable {
    let selected: (SharedPage) -> Void

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let selected: (SharedPage) -> Void
        init(_ selected: @escaping (SharedPage) -> Void) { self.selected = selected }

        func safariViewController(
            _ controller: SFSafariViewController,
            activityItemsFor url: URL,
            title: String?
        ) -> [UIActivity] {
            guard url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  ["soundcloud.com", "m.soundcloud.com", "on.soundcloud.com", "www.soundcloud.com"].contains(host),
                  url.user == nil, url.password == nil, url.port == nil,
                  url.pathComponents.count >= 2 else { return [] }
            let page = SharedPage(url: url, title: title ?? "SoundCloud")
            return [OpenInLostCloud { [weak self] in self?.selected(page) }]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selected) }

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let view = SFSafariViewController(url: URL(string: "https://soundcloud.com/discover")!)
        view.delegate = context.coordinator
        view.dismissButtonStyle = .done
        view.preferredControlTintColor = AppAccent.currentUIColor
        return view
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

@MainActor
struct SoundCloudSettings: View {
    @ObservedObject var store: LibraryStore
    let player: PlayerStore
    @StateObject private var authorization = AccountAuthorization()
    @State private var pendingPage: SharedPage?
    @State private var selectedPage: SharedPage?
    @State private var details: PublicProfile?
    @State private var draft = ""
    @State private var editing = false
    @State private var showingPhone = false
    @State private var busy = false
    @State private var confirmDisconnect = false
    @State private var failure: String?

    private var status: ServerStatus? { store.status }
    private var profileURL: String { status?.profileURL ?? "" }
    private var account: Bool { status?.soundcloudAuth == "connected" }
    private var expired: Bool { status?.soundcloudAuth == "expired" }
    private var supportsAuth: Bool {
        status?.soundcloudConfigured == true && status?.soundcloudSource == "oauth"
    }

    private var handle: String {
        SoundCloudURL.profileSlug(from: profileURL) ?? ""
    }

    private var displayName: String {
        details?.name ?? (handle.isEmpty ? "Выбрать профиль" : handle)
    }

    private var normalizedAddress: String? {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.contains("://") {
            return SoundCloudURL.validated(value)?.absoluteString ?? value
        }
        let lowered = value.lowercased()
        if lowered.hasPrefix("soundcloud.com/") || lowered.hasPrefix("www.soundcloud.com/") || lowered.hasPrefix("m.soundcloud.com/") {
            return "https://" + value
        }
        let slug = value.trimmingCharacters(in: CharacterSet(charactersIn: "@/"))
        guard !slug.isEmpty else { return nil }
        return "https://soundcloud.com/" + slug
    }

    var body: some View {
        Section {
            Button {
                draft = profileURL
                failure = nil
                editing = true
            } label: {
                HStack(spacing: 14) {
                    ArtistAvatar(url: details?.avatar, size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Crossfade(id: displayName, alignment: .leading) {
                            Text(displayName)
                                .font(.headline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        Crossfade(id: handle, alignment: .leading) {
                            Text(handle.isEmpty ? "Имя или ссылка" : "@" + handle)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "pencil").foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Изменить профиль для синхронизации лайков")

            if account {
                Label(status?.soundcloudUsername ?? "Аккаунт подключён", systemImage: "checkmark.circle.fill")
                Button("Обновить сессию") { perform("/api/soundcloud/refresh-session") }
            } else if supportsAuth {
                Button { authorization.start(store) } label: {
                    Label(expired ? "Войти повторно" : "Войти в SoundCloud", systemImage: "person.crop.circle.badge.plus")
                }
            } else {
                Button { showingPhone = true } label: {
                    Label("SoundCloud на iPhone", systemImage: "person.crop.circle")
                }
            }

            if account || expired {
                Button("Отключить аккаунт", role: .destructive) { confirmDisconnect = true }
                    .confirmationDialog(
                        "Отключить SoundCloud для всех устройств сервера?",
                        isPresented: $confirmDisconnect,
                        titleVisibility: .visible
                    ) {
                        Button("Отключить", role: .destructive) { perform("/api/soundcloud/disconnect") }
                    }
            }

            if busy || authorization.busy { ProgressView() }
            if let message = failure ?? authorization.error {
                Text(message).font(.footnote).foregroundColor(.red)
            }
        } header: {
            Text("SoundCloud")
        } footer: {
            if !account {
                if supportsAuth {
                    Text("Выберите Google в окне SoundCloud и подтвердите подключение к серверу.")
                } else {
                    Text("Вход через Google действует в окне SoundCloud. Чтобы перенести публичный трек или плейлист, выберите «Поделиться» → «Открыть в LostCloud».")
                }
            }
        }
        .disabled(busy || authorization.busy)
        .onDisappear { authorization.cancel() }
        .sheet(isPresented: $showingPhone, onDismiss: {
            selectedPage = pendingPage
            pendingPage = nil
        }) {
            PhoneSoundCloud { page in
                pendingPage = page
                showingPhone = false
            }
            .ignoresSafeArea()
        }
        .sheet(item: $selectedPage) { page in
            NavigationView {
                AccountDestination(title: page.title, url: page.url.absoluteString, library: store, player: player)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { selectedPage = nil }
                        }
                    }
            }
            .navigationViewStyle(.stack)
        }
        .sheet(isPresented: $editing) { editor }
        .task(id: profileURL) {
            details = nil
            guard !profileURL.isEmpty else { return }
            let info: PublicProfile? = try? await store.request("/api/discovery/profile")
            if !Task.isCancelled, info?.url == profileURL { withMotion { details = info } }
        }
    }

    private var editor: some View {
        NavigationView {
            Form {
                Section(
                    header: Text("Профиль для синхронизации"),
                    footer: Text("Смена профиля меняет источник лайков для всех устройств. Скачанные треки останутся в архиве.")
                ) {
                    TextField("@имя или ссылка на SoundCloud", text: $draft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if status?.syncRunning == true { Text("Дождитесь окончания синхронизации.") }
                }
                if busy { ProgressView() }
                if let failure { Text(failure).foregroundColor(.red) }
            }
            .navigationTitle("Профиль")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { editing = false; failure = nil }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        if let address = normalizedAddress {
                            perform("/api/settings", profileURL: address)
                        }
                    }
                    .disabled(busy || normalizedAddress == nil || normalizedAddress == profileURL || status?.syncRunning == true)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(busy)
    }

    private func perform(_ path: String, profileURL: String? = nil) {
        guard !busy else { return }
        withMotion {
            busy = true
            failure = nil
            authorization.error = nil
        }
        let server = store.serverURL
        Task {
            defer { if server == store.serverURL { withMotion { busy = false } } }
            guard server == store.serverURL else { return }
            do {
                let body = try profileURL.map { try JSONEncoder().encode(["profile_url": $0]) }
                let _: EmptyAPIResponse = try await store.request(path, method: body == nil ? "POST" : "PUT", body: body)
                guard server == store.serverURL else { return }
                editing = false
            } catch {
                guard server == store.serverURL, !isCancellationError(error) else { return }
                withMotion { failure = localizedAPIError(error) }
            }
            guard server == store.serverURL else { return }
            if !(await store.refresh()), failure == nil { withMotion { failure = store.errorMessage } }
        }
    }
}
