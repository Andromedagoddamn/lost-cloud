import SwiftUI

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

            Section {
                VStack(spacing: 6) {
                    HStack {
                        Text("Переход между треками")
                        Spacer()
                        Text(player.crossfadeSeconds == 0 ? "Бесшовно" : "\(Int(player.crossfadeSeconds)) с")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $player.crossfadeSeconds, in: 0...PlaybackSettings.maxCrossfade, step: 1)
                        .accessibilityLabel("Кроссфейд")
                        .accessibilityValue(player.crossfadeSeconds == 0 ? "Бесшовно, без наложения" : "\(Int(player.crossfadeSeconds)) секунд")
                }
                .padding(.vertical, 2)

                Toggle("Предзагрузка следующих треков", isOn: $player.preloadEnabled)
            } header: {
                Text("Воспроизведение")
            } footer: {
                Text("При 0 с треки идут бесшовно без пауз. При 1–12 с конец композиции плавно перетекает в следующую. Предзагрузка заранее подготавливает 3 следующих трека в очереди и их обложки для мгновенного переключения.")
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

private func extrasDuration(_ seconds: Int) -> String {
    let value = max(0, seconds)
    let hours = value / 3600
    let minutes = (value % 3600) / 60
    if hours > 0 { return "\(hours) ч \(minutes) мин" }
    if minutes > 0 { return "\(minutes) мин \(value % 60) с" }
    return "\(value) с"
}

private let extrasDayParser: DateFormatter = {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    return parser
}()

private let extrasDayDisplay: DateFormatter = {
    let formatter = DateFormatter()
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateStyle = .medium
    return formatter
}()

private func extrasDay(_ value: String) -> String {
    guard let date = extrasDayParser.date(from: value) else { return value }
    return extrasDayDisplay.string(from: date)
}

@MainActor
struct StatisticsScreen: View {
    @ObservedObject var store: LibraryStore

    @State private var period: ExtrasListeningPeriod = .month
    @State private var showAdditions = false
    @State private var selectedAddition: Double = 0
    @State private var additions: [ExtrasListeningDay] = []
    @State private var loadedKey: ExtrasStatisticsKey?
    @State private var statistics: ExtrasListeningStatistics?
    @State private var selectedDay: Double = 0
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()

    var body: some View {
        List {
            Section {
                Picker("Раздел", selection: $showAdditions) {
                    Text("Прослушивания").tag(false)
                    Text("Добавления").tag(true)
                }.pickerStyle(.segmented)
            }
            if showAdditions {
                Section(header: Text("Добавления в медиатеку")) {
                    if additions.isEmpty {
                        Text("Пока нет треков с датой добавления.").foregroundColor(.secondary)
                    } else {
                        LabeledContentCompat(label: "Всего треков", value: String(store.tracks.count))
                        ExtrasListeningChart(days: additions, selectedDay: $selectedAddition, additions: true)
                    }
                }
            } else {
                Section {
                    Picker("Период", selection: $period) {
                        ForEach(ExtrasListeningPeriod.allCases) { value in
                            Text(value.label).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if loading && statistics == nil {
                    ProgressView("Загружаем статистику…")
                }
                if let error = error {
                    Section {
                        Text(error).foregroundColor(.red)
                        Button("Повторить") { Task { await load() } }
                    }
                }
                if let statistics = statistics {
                    Section(header: Text("Прослушивание")) {
                        LabeledContentCompat(label: "Время", value: extrasDuration(statistics.totals.seconds))
                        LabeledContentCompat(label: "События прослушивания", value: String(statistics.totals.count))
                        if statistics.totals.count == 0 {
                            Text("Здесь появятся записи о прослушиваниях в LostCloud.")
                                .font(.footnote).foregroundColor(.secondary)
                        }
                    }
                    if !statistics.daily.isEmpty {
                        Section(header: Text("По дням (UTC)")) {
                            ExtrasListeningChart(days: statistics.daily, selectedDay: $selectedDay)
                        }
                    }
                    if !statistics.topTracks.isEmpty {
                        Section(header: Text("Популярные треки"), footer: Text("Порядок зависит от общего времени прослушивания.")) {
                            ForEach(statistics.topTracks) { item in
                                topTrack(item)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Статистика")
        .onAppear {
            if additions.isEmpty && !store.tracks.isEmpty {
                additions = makeAdditions()
                selectedAddition = Double(max(0, additions.count - 1))
            }
        }
        .onChange(of: store.tracks) { _ in
            additions = makeAdditions()
            selectedAddition = Double(max(0, additions.count - 1))
        }
        .onChange(of: showAdditions) { shown in
            if shown { selectedAddition = Double(max(0, additions.count - 1)) }
        }
        .refreshable { await load() }
        .task(id: ExtrasStatisticsKey(server: store.serverURL, period: period)) {
            let key = ExtrasStatisticsKey(server: store.serverURL, period: period)
            if loadedKey == key, statistics != nil {
                return
            }
            if let cached = StatisticsCache.shared.cached(for: key) {
                loadedKey = key
                statistics = cached
                selectedDay = Double(max(0, cached.daily.count - 1))
                error = nil
                return
            }
            loadedKey = nil
            statistics = nil
            selectedDay = 0
            await load()
        }
    }

    private func makeAdditions() -> [ExtrasListeningDay] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        let calendar = Calendar.current
        var counts: [Date: Int] = [:]
        for track in store.tracks {
            guard let text = track.addedAt, let date = iso.date(from: text) ?? plain.date(from: text), date <= Date() else { continue }
            counts[calendar.startOfDay(for: date), default: 0] += 1
        }
        guard let first = counts.keys.min() else { return [] }
        let today = calendar.startOfDay(for: Date())
        let number = min(36_525, max(1, (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyy-MM-dd"
        return (0..<number).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: first) else { return nil }
            // The chart formatter uses UTC; use local date components to preserve the displayed day.
            let components = calendar.dateComponents([.year, .month, .day], from: day)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let utcDay = utc.date(from: components) else { return nil }
            return ExtrasListeningDay(date: format.string(from: utcDay), count: 0, seconds: counts[day] ?? 0)
        }
    }

    @ViewBuilder
    private func topTrack(_ item: ExtrasListeningTrack) -> some View {
        let track = store.track(withID: item.trackID)
        VStack(alignment: .leading, spacing: 3) {
            Text(track?.title ?? "Трек недоступен")
            if let artist = track?.artist, !artist.isEmpty {
                Text(artist).font(.footnote).foregroundColor(.secondary)
            }
            Text("\(extrasDuration(item.seconds)) · событий: \(item.count)")
                .font(.footnote).foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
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
            selectedDay = Double(max(0, response.daily.count - 1))
        } catch {
            guard requestID == currentID, server == store.serverURL, requestedPeriod == period, !Task.isCancelled else { return }
            self.error = "Не удалось загрузить статистику: \(extrasError(error))"
        }
    }
}

// LabeledContent itself is iOS 16+, so use a simple row on iOS 15.4.
private struct LabeledContentCompat: View {
    let label: String
    let value: String
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ExtrasListeningChart: View {
    let days: [ExtrasListeningDay]
    @Binding var selectedDay: Double
    var additions = false

    private var index: Int {
        min(max(0, Int(selectedDay.rounded())), days.count - 1)
    }
    private var selected: ExtrasListeningDay { days[index] }
    private var peak: Int { max(1, days.map(\.seconds).max() ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geometry in
                let points = graphPoints(in: geometry.size)
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            .frame(height: 110)
            .accessibilityHidden(true)
            HStack {
                Text(extrasDay(days[0].date))
                Spacer()
                Text(extrasDay(days[days.count - 1].date))
            }
            .font(.caption).foregroundColor(.secondary)
            if days.count > 1 {
                Slider(value: $selectedDay, in: 0...Double(days.count - 1), step: 1)
                    .accessibilityLabel(additions ? "День добавления" : "День прослушивания")
                    .accessibilityValue(selectedDescription)
            }
            Text(selectedDescription)
                .font(.footnote)
                .accessibilityElement(children: .combine)
        }
        .padding(.vertical, 4)
    }

    private var selectedDescription: String {
        additions ? "\(extrasDay(selected.date)) · добавлено: \(selected.seconds)" : "\(extrasDay(selected.date)) · \(extrasDuration(selected.seconds)) · событий: \(selected.count)"
    }

    private func graphPoints(in size: CGSize) -> [CGPoint] {
        // Preserve the peak of each bucket while bounding drawing work for long histories.
        let buckets = min(days.count, 240)
        let maximum = peak
        guard buckets > 1 else {
            let y = size.height * (1 - CGFloat(max(0, days[0].seconds)) / CGFloat(maximum))
            return [CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]
        }
        return (0..<buckets).map { bucket in
            let start = bucket * days.count / buckets
            let end = (bucket + 1) * days.count / buckets
            let seconds = days[start..<end].map(\.seconds).max() ?? 0
            return CGPoint(
                x: size.width * CGFloat(bucket) / CGFloat(buckets - 1),
                y: size.height * (1 - CGFloat(max(0, seconds)) / CGFloat(maximum))
            )
        }
    }
}
