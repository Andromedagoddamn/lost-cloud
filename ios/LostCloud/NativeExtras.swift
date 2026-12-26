import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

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

private struct ExtrasStatus: Decodable {
    let profileURL: String
    let canLike: Bool?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ExtrasKey.self)
        profileURL = try values.field(String.self, "profileUrl", "profile_url")
        canLike = try values.optionalField(Bool.self, "canLike", "can_like")
    }
}

private struct ExtrasSettingsUpdate: Encodable {
    let profileURL: String
    let oauthToken: String?
    let datadomeCookie: String?

    enum CodingKeys: String, CodingKey {
        case profileURL = "profile_url"
        case oauthToken = "oauth_token"
        case datadomeCookie = "datadome_cookie"
    }
}

private struct ExtrasSettingsResponse: Decodable {
    let profileURL: String

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ExtrasKey.self)
        profileURL = try values.field(String.self, "profileUrl", "profile_url")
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
    @State private var confirmClear = false
    @ObservedObject var store: LibraryStore

    @State private var serverText = ""
    @State private var serverMessage: String?
    @State private var serverError: String?
    @State private var profile = ""
    @State private var token = ""
    @State private var cookie = ""
    @State private var canLike: Bool?
    @State private var statusLoaded = false
    @State private var loadingStatus = false
    @State private var saving = false
    @State private var settingsError: String?
    @State private var settingsMessage: String?
    @State private var statusRequestID = UUID()

    var body: some View {
        Form {
            Section(header: Text("Оформление")) {
                Picker("Тема", selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Тема оформления")
            }

            Section(header: Text("Сервер"), footer: Text("Укажите корневой адрес сервера, например https://example.com:8765.")) {
                TextField("Адрес сервера", text: $serverText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Адрес сервера")
                Button("Подключить сервер", action: changeServer)
                    .disabled(saving || serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let serverError = serverError {
                    Text(serverError).foregroundColor(.red)
                }
                if let serverMessage = serverMessage {
                    Text(serverMessage).foregroundColor(.secondary)
                }
            }

            TransitionControl(player: player)

            Section {
                Toggle("Предзагрузка следующих треков", isOn: $player.preloadEnabled)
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

            Section(header: Text("SoundCloud"), footer: Text("Оставьте токен и cookie пустыми, чтобы сохранить текущие значения.")) {
                if loadingStatus && !statusLoaded {
                    ProgressView("Загружаем настройки…")
                }
                if let settingsError = settingsError {
                    Text(settingsError).foregroundColor(.red)
                    if !statusLoaded {
                        Button("Повторить загрузку") { Task { await loadStatus() } }
                    }
                }
                Group {
                    TextField("https://soundcloud.com/username", text: $profile)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Ссылка на профиль SoundCloud")
                    if let canLike = canLike, statusLoaded {
                        Text(canLike ? "Токен сохранён на сервере" : "Токен ещё не задан")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    SecureField("Новый OAuth-токен", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Новый OAuth-токен SoundCloud")
                    SecureField("Новый DataDome cookie", text: $cookie)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Новый DataDome cookie")
                    Button(saving ? "Сохраняем…" : "Сохранить SoundCloud") {
                        Task { await saveSettings() }
                    }
                    .disabled(extrasNonempty(profile) == nil)
                }
                .disabled(!statusLoaded || saving)
                if let settingsMessage = settingsMessage {
                    Text(settingsMessage).foregroundColor(.secondary)
                }
            }
        }
        .screenCanvas()
        .navigationTitle("Настройки")
        .task(id: store.serverURL) {
            serverText = store.serverURL.absoluteString
            profile = ""
            token = ""
            cookie = ""
            canLike = nil
            statusLoaded = false
            settingsMessage = nil
            await loadStatus()
        }
    }

    private func changeServer() {
        do {
            let oldURL = store.serverURL
            try store.setServer(serverText.trimmingCharacters(in: .whitespacesAndNewlines))
            serverText = store.serverURL.absoluteString
            serverError = nil
            serverMessage = "Адрес сервера сохранён."
            if oldURL != store.serverURL {
                // Clear unsaved secrets immediately, before the new server's task starts.
                profile = ""
                token = ""
                cookie = ""
                canLike = nil
                statusLoaded = false
                settingsMessage = nil
                settingsError = nil
            }
            Task { await store.refresh() }
        } catch {
            serverMessage = nil
            serverError = "Не удалось изменить адрес: \(extrasError(error))"
        }
    }

    private func loadStatus() async {
        let requestID = UUID()
        let server = store.serverURL
        statusRequestID = requestID
        loadingStatus = true
        settingsError = nil
        defer {
            if statusRequestID == requestID { loadingStatus = false }
        }
        do {
            let response: ExtrasStatus = try await store.request("/api/status")
            guard statusRequestID == requestID, server == store.serverURL, !Task.isCancelled else { return }
            profile = response.profileURL
            canLike = response.canLike
            statusLoaded = true
        } catch {
            guard statusRequestID == requestID, server == store.serverURL, !Task.isCancelled else { return }
            settingsError = "Не удалось загрузить настройки: \(extrasError(error))"
        }
    }

    private func saveSettings() async {
        guard !saving, statusLoaded, let profileURL = extrasNonempty(profile) else { return }
        let server = store.serverURL
        saving = true
        settingsError = nil
        settingsMessage = nil
        defer { saving = false }
        do {
            let update = ExtrasSettingsUpdate(
                profileURL: profileURL,
                oauthToken: extrasNonempty(token),
                datadomeCookie: extrasNonempty(cookie)
            )
            let body = try JSONEncoder().encode(update)
            let response: ExtrasSettingsResponse = try await store.request("/api/settings", method: "PUT", body: body)
            guard server == store.serverURL, !Task.isCancelled else { return }
            profile = response.profileURL
            // Never retain an entered secret after a successful update.
            let tokenWasUpdated = extrasNonempty(token) != nil
            token = ""
            cookie = ""
            if tokenWasUpdated { canLike = true }
            settingsMessage = "Настройки сохранены."
            await store.refresh()
        } catch {
            guard server == store.serverURL, !Task.isCancelled else { return }
            settingsError = "Не удалось сохранить настройки: \(extrasError(error))"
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

private enum ExtrasListeningPeriod: String, CaseIterable, Identifiable {
    case week = "7", month = "30", quarter = "90", all = "all"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .week: return "7 дней"
        case .month: return "30 дней"
        case .quarter: return "90 дней"
        case .all: return "Всё время"
        }
    }
    var subtitle: String {
        switch self {
        case .week: return "За 7 дней"
        case .month: return "За 30 дней"
        case .quarter: return "За 90 дней"
        case .all: return "За всё время"
        }
    }
}

private struct ExtrasStatisticsKey: Equatable, Hashable {
    let server: URL
    let period: ExtrasListeningPeriod
}

private struct ExtrasListeningStatistics: Codable, Sendable {
    let totals: ExtrasListeningTotals
    let daily: [ExtrasListeningDay]
    let topTracks: [ExtrasListeningTrack]

    enum CodingKeys: String, CodingKey {
        case totals, daily
        case topTracks = "top_tracks"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ExtrasKey.self)
        totals = try values.decode(ExtrasListeningTotals.self, forKey: ExtrasKey("totals"))
        daily = try values.decode([ExtrasListeningDay].self, forKey: ExtrasKey("daily"))
        topTracks = try values.field([ExtrasListeningTrack].self, "topTracks", "top_tracks")
    }
}

private struct ExtrasListeningTotals: Codable, Sendable {
    let count: Int
    let seconds: Int
}

private struct ExtrasListeningDay: Codable, Sendable {
    let date: String
    let count: Int
    let seconds: Int
}

private struct ExtrasListeningTrack: Codable, Identifiable, Sendable {
    let trackID: String
    let count: Int
    let seconds: Int
    var id: String { trackID }

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case count, seconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: ExtrasKey.self)
        trackID = try values.field(String.self, "trackId", "track_id")
        count = try values.decode(Int.self, forKey: ExtrasKey("count"))
        seconds = try values.decode(Int.self, forKey: ExtrasKey("seconds"))
    }
}

/// Caches statistics per (server, period) in memory and on disk so switching tabs
/// or reopening the app never forces a reload unless the user pulls to refresh.
@MainActor
private final class StatisticsCache {
    static let shared = StatisticsCache()
    private var memory: [ExtrasStatisticsKey: ExtrasListeningStatistics] = [:]
    private let folder: URL

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("LostCloudStats", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var excluded = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
    }

    private func fileURL(for key: ExtrasStatisticsKey) -> URL {
        var hash: UInt64 = 14695981039346656037
        for byte in "\(key.server.absoluteString)|\(key.period.rawValue)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return folder.appendingPathComponent(String(format: "%016llx.json", hash))
    }

    func cached(for key: ExtrasStatisticsKey) -> ExtrasListeningStatistics? {
        if let hit = memory[key] { return hit }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ExtrasListeningStatistics.self, from: data) else { return nil }
        memory[key] = decoded
        return decoded
    }

    private let memoryQueue = DispatchQueue(label: "LostCloud.stats.disk", qos: .utility)

    func store(_ stats: ExtrasListeningStatistics, for key: ExtrasStatisticsKey) {
        memory[key] = stats
        let url = fileURL(for: key)
        memoryQueue.async {
            if let data = try? JSONEncoder().encode(stats) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}

private func extrasCompactDuration(_ seconds: Int) -> String {
    let value = max(0, seconds)
    if value < 60 { return "\(value) с" }
    let minutes = value / 60
    if minutes < 60 { return "\(minutes) мин" }
    return "\(minutes / 60) ч \(minutes % 60) мин"
}

private let extrasIntegerFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.numberStyle = .decimal
    return formatter
}()

private func extrasTracksCount(_ value: Int) -> String {
    let count = max(0, value)
    let formatted = extrasIntegerFormatter.string(from: NSNumber(value: count)) ?? String(count)
    let mod10 = count % 10
    let mod100 = count % 100
    let word: String
    if mod10 == 1 && mod100 != 11 {
        word = "трек"
    } else if (2...4).contains(mod10) && !(12...14).contains(mod100) {
        word = "трека"
    } else {
        word = "треков"
    }
    return "\(formatted) \(word)"
}

private let extrasDayParser: DateFormatter = {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    return parser
}()

private let extrasDayShortFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "d MMM"
    return formatter
}()

private let extrasDayFullFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ru_RU")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "d MMMM"
    return formatter
}()

private func extrasDayShort(_ value: String) -> String {
    guard let date = extrasDayParser.date(from: value) else { return value }
    return extrasDayShortFormatter.string(from: date)
}

private func extrasDayFull(_ value: String) -> String {
    guard let date = extrasDayParser.date(from: value) else { return value }
    return extrasDayFullFormatter.string(from: date)
}

private struct NumericTextTransition: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

@MainActor
struct StatisticsScreen: View {
    @EnvironmentObject private var listening: ListeningTracker
    @ObservedObject var store: LibraryStore
    let player: PlayerStore

    @Environment(\.colorScheme) private var scheme
    @Namespace private var tabNamespace

    @State private var period: ExtrasListeningPeriod = .all
    @State private var showAdditions = false
    @State private var selectedAddition = 0
    @State private var inspectingAdditions = false
    @State private var additions: [ExtrasListeningDay] = []
    @State private var loadedKey: ExtrasStatisticsKey?
    @State private var statistics: ExtrasListeningStatistics?
    @State private var selectedDay = 0
    @State private var inspectingListening = false
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                tabSwitcher
                if showAdditions {
                    additionsContent
                } else {
                    listeningContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .screenCanvas()
        .navigationTitle("Статистика")
        .task(id: store.tracks) {
            let tracks = store.tracks
            let server = store.serverURL
            let work = Task.detached(priority: .userInitiated) { Self.makeAdditions(tracks) }
            let days = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, store.serverURL == server else { return }
            additions = days
            selectedAddition = max(0, days.count - 1)
            inspectingAdditions = false
        }
        .onChange(of: showAdditions) { shown in
            if shown {
                selectedAddition = max(0, additions.count - 1)
                inspectingAdditions = false
            } else {
                inspectingListening = false
            }
        }
        .onChange(of: period) { _ in
            inspectingListening = false
        }
        .refreshable { await refreshVisibleTab() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if #unavailable(iOS 16) {
                    Button { Task { await refreshVisibleTab() } } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .task(id: ExtrasStatisticsKey(server: store.serverURL, period: period)) {
            let key = ExtrasStatisticsKey(server: store.serverURL, period: period)
            if loadedKey == key, statistics != nil {
                return
            }
            if let cached = StatisticsCache.shared.cached(for: key) {
                loadedKey = key
                statistics = cached
                selectedDay = max(0, cached.daily.count - 1)
                inspectingListening = false
                error = nil
                return
            }
            loadedKey = nil
            statistics = nil
            selectedDay = 0
            inspectingListening = false
            await load()
        }
    }

    private var tabSwitcher: some View {
        HStack(spacing: 0) {
            tabButton(title: "Прослушивания", selected: !showAdditions) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    showAdditions = false
                }
            }
            tabButton(title: "Добавления", selected: showAdditions) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    showAdditions = true
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Раздел статистики")
    }

    private func tabButton(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .medium : .regular))
                .foregroundColor(selected ? primaryText : (dark ? Color(white: 0.60) : .secondary))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(dark ? Color(red: 43/255, green: 43/255, blue: 43/255) : Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: dark ? .clear : Color.black.opacity(0.06), radius: 3, y: 1)
                            .matchedGeometryEffect(id: "statsActiveTab", in: tabNamespace)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var periodMenu: some View {
        Menu {
            ForEach(ExtrasListeningPeriod.allCases.reversed()) { value in
                Button {
                    period = value
                } label: {
                    if period == value {
                        Label(value.label, systemImage: "checkmark")
                    } else {
                        Text(value.label)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(period.subtitle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.75)
            }
            .font(.subheadline)
            .foregroundColor(secondaryText)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Период: \(period.subtitle)")
    }

    @ViewBuilder
    private var listeningContent: some View {
        if loading && statistics == nil {
            VStack(alignment: .leading, spacing: 18) {
                periodMenu
                HStack {
                    Spacer()
                    ProgressView("Загружаем статистику…")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                    Spacer()
                }
                .padding(.vertical, 48)
            }
        } else if let error = error, statistics == nil {
            VStack(alignment: .leading, spacing: 14) {
                periodMenu
                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.red)
                Button("Повторить") { Task { await load() } }
                    .font(.subheadline.weight(.medium))
            }
        } else if let statistics = statistics {
            if let error = error {
                HStack(spacing: 10) {
                    Text(error).font(.footnote).foregroundColor(.red)
                    Spacer()
                    Button("Повторить") { Task { await load() } }.font(.footnote.weight(.medium))
                }
            }
            if statistics.totals.count == 0 && statistics.totals.seconds == 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text("0 с")
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .foregroundColor(primaryText)
                    periodMenu
                    Text("Здесь появятся треки, которые ты послушаешь в LostCloud.")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                        .padding(.top, 12)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(extrasCompactDuration(statistics.totals.seconds))
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .foregroundColor(primaryText)
                        .modifier(NumericTextTransition())
                        .animation(.easeOut(duration: 0.2), value: statistics.totals.seconds)
                    periodMenu
                }
                if !statistics.daily.isEmpty {
                    StatisticsAreaChart(
                        days: statistics.daily,
                        selectedIndex: $selectedDay,
                        inspecting: $inspectingListening,
                        additions: false,
                        height: 250
                    )
                }
                let top = Array(statistics.topTracks.prefix(5))
                if !top.isEmpty {
                    let queue = top.compactMap { store.track(withID: $0.trackID) }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Топ 5")
                            .font(.headline)
                            .foregroundColor(primaryText)
                        VStack(spacing: 2) {
                            ForEach(top) { item in
                                StatisticsTopTrackRow(
                                    item: item,
                                    track: store.track(withID: item.trackID),
                                    queue: queue,
                                    store: store,
                                    player: player,
                                    rowState: player.rowState
                                )
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var additionsContent: some View {
        if additions.isEmpty {
            Text("Пока нет треков с датой добавления.")
                .font(.subheadline)
                .foregroundColor(secondaryText)
                .padding(.top, 8)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("За всё время")
                        .font(.subheadline)
                        .foregroundColor(secondaryText)
                    Spacer()
                    if !store.tracks.isEmpty {
                        Text(extrasTracksCount(store.tracks.count))
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(secondaryText.opacity(0.8))
                    }
                }
                StatisticsAreaChart(
                    days: additions,
                    selectedIndex: $selectedAddition,
                    inspecting: $inspectingAdditions,
                    additions: true,
                    height: 310
                )
            }
        }
    }

    private func refreshVisibleTab() async {
        if showAdditions {
            await store.refresh()
        } else {
            let key = ExtrasStatisticsKey(server: store.serverURL, period: period)
            await listening.flush()
            guard !Task.isCancelled, !showAdditions, key.server == store.serverURL, key.period == period else { return }
            await load()
        }
    }

    nonisolated private static func makeAdditions(_ tracks: [Track]) -> [ExtrasListeningDay] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date()
        var counts: [Date: Int] = [:]
        for track in tracks {
            if Task.isCancelled { return [] }
            guard let text = track.addedAt, let date = iso.date(from: text) ?? plain.date(from: text), date <= now else { continue }
            counts[calendar.startOfDay(for: date), default: 0] += 1
        }
        guard let first = counts.keys.min() else { return [] }
        let today = calendar.startOfDay(for: now)
        let number = min(36_525, max(1, (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        var days: [ExtrasListeningDay] = []
        days.reserveCapacity(number)
        // Keep the most recent dates when the input spans more than a century.
        for offset in (1 - number)...0 {
            if Task.isCancelled { return [] }
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let day = calendar.startOfDay(for: date)
            days.append(ExtrasListeningDay(date: format.string(from: day), count: 0, seconds: counts[day] ?? 0))
        }
        return days
    }

    private func load() async {
        let currentID = UUID()
        let server = store.serverURL
        let requestedPeriod = period
        requestID = currentID
        loading = true
        error = nil
        defer {
            if requestID == currentID { loading = false }
        }
        do {
            let response: ExtrasListeningStatistics = try await store.request("/api/listening/statistics?days=\(requestedPeriod.rawValue)")
            guard requestID == currentID, server == store.serverURL, requestedPeriod == period, !Task.isCancelled else { return }
            let key = ExtrasStatisticsKey(server: server, period: requestedPeriod)
            StatisticsCache.shared.store(response, for: key)
            loadedKey = key
            statistics = response
            selectedDay = max(0, response.daily.count - 1)
            inspectingListening = false
        } catch {
            guard requestID == currentID, server == store.serverURL, requestedPeriod == period, !Task.isCancelled else { return }
            self.error = "Не удалось загрузить статистику: \(extrasError(error))"
        }
    }
}

private struct StatisticsTopTrackRow: View {
    let item: ExtrasListeningTrack
    let track: Track?
    let queue: [Track]
    let store: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }

    var body: some View {
        let isCurrent = track.map { rowState.currentID == $0.id } ?? false
        let isPlaying = isCurrent && rowState.isPlaying
        Button {
            guard let track else { return }
            if isCurrent {
                player.toggle()
            } else {
                player.play(track, within: queue, using: store)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isPlaying ? "pause" : "play")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(isCurrent ? .accentColor : (dark ? Color(red: 190/255, green: 191/255, blue: 196/255) : .secondary))
                    .frame(width: 22, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "Трек недоступен")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isCurrent ? .accentColor : primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let artist = track?.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.caption)
                            .foregroundColor(secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(extrasCompactDuration(item.seconds))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(secondaryText)
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? Color.primary.opacity(dark ? 0.08 : 0.05) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .disabled(track == nil)
        .opacity(track == nil ? 0.55 : 1)
    }
}

private struct StatisticsAreaChart: View {
    let days: [ExtrasListeningDay]
    @Binding var selectedIndex: Int
    @Binding var inspecting: Bool
    var additions = false
    var height: CGFloat = 250

    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var safeIndex: Int { min(max(0, selectedIndex), max(0, days.count - 1)) }
    private var selected: ExtrasListeningDay { days[safeIndex] }
    private var peak: Int { max(1, days.map(\.seconds).max() ?? 0) }

    private var gridColor: Color { dark ? Color(red: 41/255, green: 41/255, blue: 45/255) : Color.primary.opacity(0.10) }
    private var areaFill: Color { dark ? Color(red: 36/255, green: 36/255, blue: 40/255) : Color.primary.opacity(0.08) }
    private var strokeColor: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    private var crosshairColor: Color { dark ? Color(red: 138/255, green: 139/255, blue: 144/255) : Color.secondary.opacity(0.6) }
    private var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    private var tooltipFill: Color { dark ? Color(red: 18/255, green: 18/255, blue: 20/255) : Color(uiColor: .secondarySystemGroupedBackground) }
    private var tooltipBorder: Color { dark ? Color(red: 51/255, green: 52/255, blue: 56/255) : Color.primary.opacity(0.12) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let size = geometry.size
                let points = graphPoints(in: size)
                let selectedX = xPosition(for: safeIndex, width: size.width)
                let tooltipWidth: CGFloat = 132
                let preferredRight = selectedX + 10
                let tooltipX = preferredRight + tooltipWidth <= size.width
                    ? preferredRight
                    : max(0, selectedX - 10 - tooltipWidth)

                ZStack(alignment: .topLeading) {
                    // Horizontal grid lines at 0%, 50%, 100%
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
                    .stroke(gridColor, lineWidth: 1)

                    // Filled area polygon
                    Path { path in
                        guard let first = points.first, let last = points.last else { return }
                        path.move(to: CGPoint(x: first.x, y: size.height))
                        for point in points { path.addLine(to: point) }
                        path.addLine(to: CGPoint(x: last.x, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(areaFill)

                    // Polyline stroke
                    Path { path in
                        guard let first = points.first else { return }
                        path.move(to: first)
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                    // Vertical crosshair
                    if inspecting {
                        Path { path in
                            path.move(to: CGPoint(x: selectedX, y: 0))
                            path.addLine(to: CGPoint(x: selectedX, y: size.height))
                        }
                        .stroke(crosshairColor, lineWidth: 1)

                        tooltipView(width: tooltipWidth)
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
            }
            .frame(height: height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(additions ? "График добавлений" : "График прослушиваний")
            .accessibilityValue(selectedDescription)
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
                Text(extrasDayShort(days[0].date))
                Spacer()
                Text(extrasDayShort(days[days.count - 1].date))
            }
            .font(.caption)
            .foregroundColor(secondaryText)
            .padding(.horizontal, 14)

            if !additions {
                Text(selectedDescription)
                    .font(.subheadline)
                    .foregroundColor(secondaryText)
                    .monospacedDigit()
            }
        }
    }

    private func tooltipView(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(extrasDayFull(selected.date))
                .font(.caption)
                .foregroundColor(secondaryText)
                .lineLimit(1)
            Text(additions ? extrasTracksCount(selected.seconds) : extrasCompactDuration(selected.seconds))
                .font(.subheadline.weight(.semibold))
                .foregroundColor(strokeColor)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tooltipFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(tooltipBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(dark ? 0.55 : 0.12), radius: 8, y: 4)
    }

    private var selectedDescription: String {
        let day = extrasDayShort(selected.date)
        return additions
            ? "\(day) · добавлено: \(extrasTracksCount(selected.seconds))"
            : "\(day) · \(extrasCompactDuration(selected.seconds))"
    }

    private func xPosition(for index: Int, width: CGFloat) -> CGFloat {
        guard days.count > 1 else { return width * 0.5 }
        return width * CGFloat(index) / CGFloat(days.count - 1)
    }

    private func graphPoints(in size: CGSize) -> [CGPoint] {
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
        // Preserve peaks for multi-year histories while keeping drawing lightweight.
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
