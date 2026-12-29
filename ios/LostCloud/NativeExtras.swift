import AuthenticationServices
import SafariServices
import SwiftUI
import UIKit

// These response types accept both a plain JSONDecoder and one configured with
// convertFromSnakeCase by LibraryStore.
private struct ExtrasKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private extension KeyedDecodingContainer where Key == ExtrasKey {
    func field<T: Decodable>(_ type: T.Type, _ camel: String, _ snake: String) throws -> T {
        let camelKey = ExtrasKey(camel)
        return try contains(camelKey) ? decode(type, forKey: camelKey) : decode(type, forKey: ExtrasKey(snake))
    }

    func optionalField<T: Decodable>(_ type: T.Type, _ camel: String, _ snake: String) throws -> T? {
        let camelKey = ExtrasKey(camel)
        return try contains(camelKey) ? decodeIfPresent(type, forKey: camelKey) : decodeIfPresent(type, forKey: ExtrasKey(snake))
    }
}

private func extrasNonempty(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}

private func extrasError(_ error: Error) -> String {
    if error is DecodingError {
        return "Сервер вернул данные в неожиданном формате."
    }
    let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? "Неизвестная ошибка." : description
}

@MainActor
struct SettingsScreen: View {
    @ObservedObject var player: PlayerStore
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage(AppAccent.key) private var accentRGB = AppAccent.initial
    @State private var confirmClear = false
    @ObservedObject var store: LibraryStore

    @State private var serverText = ""
    @State private var serverMessage: String?
    @State private var serverError: String?

    var body: some View {
        Form {
            Section(header: Text("Оформление")) {
                HStack(spacing: 8) {
                    Picker("Тема", selection: $appearanceRaw) {
                        ForEach(AppAppearance.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Тема оформления")

                    ColorPicker("Акцентный цвет", selection: Binding(
                        get: { AppAccent.color(accentRGB) },
                        set: { if let rgb = AppAccent.rgb($0) { accentRGB = rgb } }
                    ), supportsOpacity: false)
                    .labelsHidden()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Акцентный цвет")
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 6))
            }

            Section(header: Text("Сервер"), footer: Text("Укажите корневой адрес сервера, например https://example.com:8765.")) {
                TextField("Адрес сервера", text: $serverText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Адрес сервера")
                Button("Подключить сервер", action: changeServer)
                    .disabled(serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let serverError = serverError {
                    Text(serverError).foregroundColor(.red)
                }
                if let serverMessage = serverMessage {
                    Text(serverMessage).foregroundColor(.secondary)
                }
            }

            SoundCloudSettings(store: store, player: player)
                .id(store.serverURL)

            TransitionControl(player: player)

            Section {
                VStack(spacing: 8) {
                    HStack {
                        Text("Предзагрузка треков")
                        Spacer()
                        Text(player.preloadCount == 0 ? "Выкл." : String(player.preloadCount))
                            .monospacedDigit().foregroundColor(AppAccent.color(accentRGB))
                    }
                    Slider(value: Binding(
                        get: { Double(player.preloadCount) },
                        set: { player.preloadCount = Int($0.rounded()) }
                    ), in: 0...Double(PlaybackSettings.maxPreloadCount), step: 1) {
                        Text("Предзагрузка следующих треков")
                    } minimumValueLabel: {
                        Text("0")
                    } maximumValueLabel: {
                        Text(String(PlaybackSettings.maxPreloadCount))
                    }
                    .tint(AppAccent.color(accentRGB))
                    .accessibilityValue(player.preloadCount == 0 ? "Выключено" : String(player.preloadCount))
                }
                .padding(.vertical, 4)
            } header: {
                Text("Воспроизведение")
            } footer: {
                Text("Сколько треков и обложек загружать заранее. При 0 предзагрузка отключена.")
            }

            Section {
                HStack {
                    Text("Прослушанные треки")
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: player.automaticBytes, countStyle: .binary))
                        .foregroundColor(.secondary)
                }
                Button("Очистить автосохранённые треки", role: .destructive) { confirmClear = true }
                    .disabled(player.automaticBytes == 0)
                    .confirmationDialog("Удалить автосохранённые треки с устройства?", isPresented: $confirmClear) {
                        Button("Удалить", role: .destructive) { player.clearAutomatic() }
                    }
            } footer: {
                Text("До 2 ГБ для прослушанных треков. Старые копии удаляются первыми. Чтобы оставить трек, выберите «Хранить постоянно» в его меню. Сохранённые вручную треки остаются после очистки.")
            }
        }
        .screenCanvas()
        .navigationTitle("Настройки")
        .task(id: store.serverURL) {
            serverText = store.serverURL.absoluteString
        }
    }

    private func changeServer() {
        do {
            try store.setServer(serverText.trimmingCharacters(in: .whitespacesAndNewlines))
            serverText = store.serverURL.absoluteString
            serverError = nil
            serverMessage = "Адрес сервера сохранён."
            Task { await store.refresh() }
        } catch {
            serverMessage = nil
            serverError = "Не удалось изменить адрес: \(extrasError(error))"
        }
    }
}

private struct ExtrasHistoryPage: Decodable {
    let items: [ExtrasHistoryRun]
}

private struct ExtrasHistoryRun: Decodable, Identifiable {
    let id: Int
    let startedAt: String
    let finishedAt: String?
    let status: String
    let error: String?
    let trackCount: Int
    let newTracks: Int

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ExtrasKey.self)
        id = try values.decode(Int.self, forKey: ExtrasKey("id"))
        startedAt = try values.field(String.self, "startedAt", "started_at")
        finishedAt = try values.optionalField(String.self, "finishedAt", "finished_at")
        status = try values.decode(String.self, forKey: ExtrasKey("status"))
        error = try values.decodeIfPresent(String.self, forKey: ExtrasKey("error"))
        trackCount = try values.field(Int.self, "trackCount", "track_count")
        newTracks = try values.field(Int.self, "newTracks", "new_tracks")
    }
}

private struct ExtrasRunTracks: Decodable {
    let items: [ExtrasRunTrack]
}

private struct ExtrasRunTrack: Decodable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let status: String
    let error: String?
}

private func extrasRunStatus(_ status: String) -> String {
    switch status {
    case "running": return "В процессе"
    case "completed": return "Завершено"
    case "failed": return "Ошибка"
    case "interrupted": return "Прервано"
    default: return status
    }
}

private func extrasTrackStatus(_ status: String) -> String {
    switch status {
    case "downloaded": return "Скачан"
    case "existing": return "Уже был на сервере"
    case "failed": return "Ошибка скачивания"
    case "unliked": return "Лайк удалён"
    case "unavailable": return "Недоступен"
    case "unknown": return "Статус неизвестен"
    default: return status
    }
}

private func extrasDateTime(_ value: String) -> String {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = iso.date(from: value)
    if date == nil {
        iso.formatOptions = [.withInternetDateTime]
        date = iso.date(from: value)
    }
    if date == nil {
        // SQLite uses this UTC format for a run interrupted by server restart.
        let sqlite = DateFormatter()
        sqlite.locale = Locale(identifier: "en_US_POSIX")
        sqlite.timeZone = TimeZone(secondsFromGMT: 0)
        sqlite.dateFormat = "yyyy-MM-dd HH:mm:ss"
        date = sqlite.date(from: value)
    }
    guard let parsed = date else { return value }
    let result = DateFormatter()
    result.dateStyle = .medium
    result.timeStyle = .short
    return result.string(from: parsed)
}

@MainActor
struct HistoryScreen: View {
    @ObservedObject var store: LibraryStore

    @State private var runs: [ExtrasHistoryRun] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var requestID = UUID()

    var body: some View {
        List {
            if loading && !loaded {
                ProgressView("Загружаем историю…")
            }
            if let error = error {
                Section {
                    Text(error).foregroundColor(.red)
                    Button("Повторить") { Task { await load() } }
                }
            }
            if loaded && runs.isEmpty && error == nil {
                Section {
                    Text("Пока нет синхронизаций")
                    Text("Здесь появятся результаты после первой синхронизации.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            ForEach(runs) { run in
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(extrasDateTime(run.startedAt)).font(.headline)
                        Text(extrasRunStatus(run.status)).foregroundColor(.secondary)
                        if let finished = run.finishedAt {
                            Text("Завершено: \(extrasDateTime(finished))")
                                .font(.footnote).foregroundColor(.secondary)
                        }
                        Text("Скачано новых треков: \(run.newTracks)").font(.subheadline)
                        if let runError = extrasNonempty(run.error ?? "") {
                            Text(runError).font(.footnote).foregroundColor(.red)
                        }
                    }
                    if run.trackCount > 0 {
                        ExtrasHistoryTracks(store: store, run: run)
                            .id("\(store.serverURL.absoluteString)-\(run.id)-\(run.status)-\(run.trackCount)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("История")
        .refreshable { await load() }
        .task(id: store.serverURL) {
            runs = []
            loaded = false
            await load()
        }
    }

    private func load() async {
        let currentID = UUID()
        let server = store.serverURL
        requestID = currentID
        loading = true
        error = nil
        defer {
            if requestID == currentID { loading = false }
        }
        do {
            let response: ExtrasHistoryPage = try await store.request("/api/sync/history?include_tracks=false")
            guard requestID == currentID, server == store.serverURL, !Task.isCancelled else { return }
            runs = response.items
            loaded = true
        } catch {
            guard requestID == currentID, server == store.serverURL, !Task.isCancelled else { return }
            self.error = "Не удалось загрузить историю: \(extrasError(error))"
        }
    }
}

@MainActor
private struct ExtrasHistoryTracks: View {
    @ObservedObject var store: LibraryStore
    let run: ExtrasHistoryRun

    @State private var expanded = false
    @State private var tracks: [ExtrasRunTrack]?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        DisclosureGroup("Треки в синхронизации (\(run.trackCount))", isExpanded: $expanded) {
            if loading { ProgressView("Загружаем треки…") }
            if let error = error {
                Text(error).foregroundColor(.red)
                Button("Повторить") { Task { await load() } }
            }
            if let tracks = tracks {
                if tracks.isEmpty {
                    Text("Нет сохранённых подробностей.").foregroundColor(.secondary)
                }
                ForEach(tracks) { track in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title.isEmpty ? "Без названия" : track.title)
                        if !track.artist.isEmpty {
                            Text(track.artist).font(.footnote).foregroundColor(.secondary)
                        }
                        Text([extrasTrackStatus(track.status), extrasNonempty(track.error ?? "")]
                            .compactMap { $0 }.joined(separator: ": "))
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .onChange(of: expanded) { isExpanded in
            if isExpanded && tracks == nil && !loading {
                Task { await load() }
            }
        }
    }

    private func load() async {
        guard !loading else { return }
        let server = store.serverURL
        loading = true
        error = nil
        defer { loading = false }
        do {
            let response: ExtrasRunTracks = try await store.request("/api/sync/history/\(run.id)/tracks")
            guard server == store.serverURL, !Task.isCancelled else { return }
            tracks = response.items
        } catch {
            guard server == store.serverURL, !Task.isCancelled else { return }
            self.error = "Не удалось загрузить треки: \(extrasError(error))"
        }
    }
}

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

    func start(_ store: LibraryStore) {
        guard !busy else { return }
        guard let active = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow }) else {
            error = "Не удалось открыть окно авторизации."
            return
        }
        window = active
        error = nil
        let server = store.serverURL
        let auth = ASWebAuthenticationSession(url: store.url("/api/soundcloud/connect?ios=1"),
                                              callbackURLScheme: "lostcloud-auth") { [weak self] url, problem in
            Task { @MainActor in
                guard let self = self else { return }
                self.session = nil
                defer { self.busy = false }
                guard server == store.serverURL else { return }
                if (problem as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    || url?.path == "/cancelled" { return }
                guard url?.host == "soundcloud", url?.path == "/complete" else {
                    self.error = "SoundCloud не подтвердил вход. Повторите попытку."
                    return
                }
                await store.refresh()
                if server == store.serverURL && store.status?.soundcloudAuth != "connected" {
                    self.error = "Не удалось подтвердить подключение на сервере."
                }
            }
        }
        auth.presentationContextProvider = self
        session = auth
        busy = auth.start()
        if !busy {
            session = nil
            error = "Не удалось запустить авторизацию SoundCloud."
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

        func safariViewController(_ controller: SFSafariViewController, activityItemsFor url: URL,
                                  title: String?) -> [UIActivity] {
            guard url.scheme == "https", let host = url.host?.lowercased(),
                  ["soundcloud.com", "m.soundcloud.com", "www.soundcloud.com"].contains(host),
                  url.user == nil, url.password == nil, url.port == nil,
                  url.pathComponents.count >= 3 else { return [] }
            let page = SharedPage(url: url, title: title ?? "SoundCloud")
            return [OpenInLostCloud { [weak self] in self?.selected(page) }]
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selected) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let view = SFSafariViewController(url: URL(string: "https://soundcloud.com/discover")!)
        view.delegate = context.coordinator
        view.dismissButtonStyle = .done
        view.preferredControlTintColor = UIColor(AppAccent.color(UserDefaults.standard.object(forKey: AppAccent.key) as? Int ?? AppAccent.initial))
        return view
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

@MainActor
private struct SoundCloudSettings: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var player: PlayerStore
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
    private struct Reply: Decodable {}
    private var status: ServerStatus? { store.status }
    private var profileURL: String { status?.profileURL ?? "" }
    private var account: Bool { status?.soundcloudAuth == "connected" }
    private var expired: Bool { status?.soundcloudAuth == "expired" }
    private var supportsAuth: Bool {
        status?.soundcloudConfigured == true && status?.soundcloudSource == "oauth"
    }
    private var handle: String { URL(string: profileURL)?.lastPathComponent ?? "" }
    private var address: String {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains("://") { return value }
        return "https://soundcloud.com/" + value.trimmingCharacters(in: CharacterSet(charactersIn: "@/"))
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
                        Text(details?.name ?? (handle.isEmpty ? "Выбрать профиль" : handle))
                            .font(.headline).foregroundColor(.primary).lineLimit(1)
                        Text(handle.isEmpty ? "Имя или ссылка" : "@" + handle)
                            .font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "pencil").foregroundColor(.secondary)
                }.contentShape(Rectangle())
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
                    .confirmationDialog("Отключить SoundCloud для всех устройств сервера?",
                                        isPresented: $confirmDisconnect, titleVisibility: .visible) {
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
        .sheet(isPresented: $showingPhone, onDismiss: {
            selectedPage = pendingPage
            pendingPage = nil
        }) {
            PhoneSoundCloud { page in
                pendingPage = page
                showingPhone = false
            }.ignoresSafeArea()
        }
        .sheet(item: $selectedPage) { page in
            NavigationView {
                AccountDestination(title: page.title, url: page.url.absoluteString, library: store, player: player)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Готово") { selectedPage = nil }
                        }
                    }
            }.navigationViewStyle(.stack)
        }
        .sheet(isPresented: $editing) { editor }
        .task(id: profileURL) {
            details = nil
            guard !profileURL.isEmpty else { return }
            let info: PublicProfile? = try? await store.request("/api/discovery/profile")
            if !Task.isCancelled, info?.url == profileURL { details = info }
        }
    }

    private var editor: some View {
        NavigationView {
            Form {
                Section(header: Text("Профиль для синхронизации"), footer: Text("Смена профиля меняет источник лайков для всех устройств. Скачанные треки останутся в архиве.")) {
                    TextField("@имя или ссылка на SoundCloud", text: $draft)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if status?.syncRunning == true { Text("Дождитесь окончания синхронизации.") }
                }
                if busy { ProgressView() }
                if let failure = failure { Text(failure).foregroundColor(.red) }
            }
            .navigationTitle("Профиль")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { editing = false; failure = nil }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { perform("/api/settings", profileURL: address) }
                        .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || address == profileURL || status?.syncRunning == true)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(busy)
    }

    private func perform(_ path: String, profileURL: String? = nil) {
        guard !busy else { return }
        busy = true
        failure = nil
        authorization.error = nil
        let server = store.serverURL
        Task {
            defer { busy = false }
            guard server == store.serverURL else { return }
            do {
                let body = try profileURL.map { try JSONEncoder().encode(["profile_url": $0]) }
                let _: Reply = try await store.request(path, method: body == nil ? "POST" : "PUT", body: body)
                editing = false
            } catch {
                failure = extrasError(error)
            }
            guard server == store.serverURL else { return }
            if !(await store.refresh()), failure == nil { failure = store.errorMessage }
        }
    }
}
