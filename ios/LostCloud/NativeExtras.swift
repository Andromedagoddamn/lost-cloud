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

            Section {
                Link(destination: URL(string: "https://soundcloud.com/signin")!) {
                    Label("Войти в SoundCloud через Google", systemImage: "person.crop.circle")
                }
                Link(destination: URL(string: "https://soundcloud.com/discover")!) {
                    Label("Мои рекомендации", systemImage: "arrow.up.right.square")
                }
            } header: {
                Text("SoundCloud на iPhone")
            } footer: {
                Text("На странице входа выберите «Continue with Google». Личные миксы откроются в SoundCloud. Вход на телефоне не подключает аккаунт к серверу.")
            }

            if let status = store.status {
                SoundCloudSettings(store: store, status: status)
                    .id(store.serverURL)
            }

            TransitionControl(player: player)

            Section {
                Toggle("Предзагрузка следующих треков", isOn: $player.preloadEnabled)
                    .tint(AppAccent.color(accentRGB))
            } header: {
                Text("Воспроизведение")
            } footer: {
                Text("Предзагрузка заранее подготавливает 3 следующих трека в очереди и их обложки для мгновенного переключения.")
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

@MainActor
private struct SoundCloudSettings: View {
    @ObservedObject var store: LibraryStore
    let status: ServerStatus
    @State private var profile = ""
    @State private var pendingLogin = false
    @State private var busy = false
    @State private var confirmDisconnect = false
    @State private var failure: String?
    @Environment(\.openURL) private var openURL

    private struct Reply: Decodable {}
    private var connected: Bool { status.soundcloudAuth == "connected" }
    private var expired: Bool { status.soundcloudAuth == "expired" }
    private var address: String { profile.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            if status.soundcloudAuth != nil {
                HStack {
                    Circle().fill(connected ? Color.green : expired ? Color.orange : Color.gray)
                        .frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(connected ? "Подключён" : expired ? "Сессия истекла" : "Публичный доступ")
                    Spacer()
                    if connected, let name = status.soundcloudUsername {
                        Text(name).foregroundColor(.secondary).lineLimit(1)
                    }
                }
            }
            TextField("https://soundcloud.com/username", text: $profile)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Профиль SoundCloud")
            if address != status.profileURL {
                Button("Сохранить профиль") { perform("/api/settings", profileURL: address) }
                    .disabled(address.isEmpty || status.syncRunning)
            }
            if status.soundcloudConfigured == true && !connected {
                Button {
                    failure = nil
                    pendingLogin = true
                    openURL(store.url("/api/soundcloud/connect")) { opened in
                        if !opened {
                            pendingLogin = false
                            failure = "Не удалось открыть браузер."
                        }
                    }
                } label: {
                    Label(status.soundcloudSource == "desktop" ? "Как подключить компьютер" : "Подключить аккаунт к серверу", systemImage: "desktopcomputer")
                }
            }
            if connected || expired {
                Button("Обновить сессию") { perform("/api/soundcloud/refresh-session") }
                Button("Отключить аккаунт", role: .destructive) { confirmDisconnect = true }
                    .confirmationDialog("Отключить SoundCloud на этом сервере для всех устройств?",
                                        isPresented: $confirmDisconnect, titleVisibility: .visible) {
                        Button("Отключить", role: .destructive) { perform("/api/soundcloud/disconnect") }
                    }
            }
            if busy { ProgressView() }
            if let failure = failure { Text(failure).foregroundColor(.red) }
        } header: {
            Text("Профиль на сервере")
        } footer: {
            if status.soundcloudSource == "desktop" && !connected {
                Text("Для архива и похожих треков достаточно публичного профиля. Подключение на компьютере необязательно.")
            } else if status.soundcloudConfigured == true && !connected {
                Text("В браузере выберите Google, если SoundCloud предложит этот способ. После входа вернитесь в приложение.")
            } else if !connected {
                Text("Для публичных лайков достаточно ссылки на профиль. Вход в SoundCloud настраивается на сервере.")
            }
        }
        .disabled(busy)
        .onAppear { profile = status.profileURL }
        .onChange(of: status.profileURL) { profile = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard pendingLogin else { return }
            pendingLogin = false
            perform(nil)
        }
    }

    private func perform(_ path: String?, profileURL: String? = nil) {
        guard !busy else { return }
        busy = true
        failure = nil
        let server = store.serverURL
        Task {
            defer { busy = false }
            guard server == store.serverURL else { return }
            do {
                if let path = path {
                    let body = try profileURL.map { try JSONEncoder().encode(["profile_url": $0]) }
                    let _: Reply = try await store.request(path, method: body == nil ? "POST" : "PUT", body: body)
                }
            } catch {
                failure = extrasError(error)
            }
            guard server == store.serverURL else { return }
            if !(await store.refresh()), failure == nil { failure = store.errorMessage }
            if profileURL != nil && failure == nil { profile = store.status?.profileURL ?? profile }
        }
    }
}
