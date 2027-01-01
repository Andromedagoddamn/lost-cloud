import SwiftUI

@MainActor
struct SettingsScreen: View {
    @ObservedObject var player: PlayerStore
    @ObservedObject var store: LibraryStore
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage(AppAccent.key) private var accentRGB = AppAccent.initial

    @State private var serverText = ""
    @State private var serverMessage: String?
    @State private var serverError: String?
    @State private var connectingServer = false
    @State private var connectTask: Task<Void, Never>?

    /// Anything that adds, removes or rewrites rows of the server and SoundCloud sections.
    private struct LayoutKey: Equatable {
        let connecting: Bool
        let message: String?
        let error: String?
        let auth: String?
        let username: String?
        let profile: String?
    }

    private var layoutKey: LayoutKey {
        LayoutKey(
            connecting: connectingServer,
            message: serverMessage,
            error: serverError,
            auth: store.status?.soundcloudAuth,
            username: store.status?.soundcloudUsername,
            profile: store.status?.profileURL
        )
    }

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

            Section(
                header: Text("Сервер"),
                footer: Text("Укажите корневой адрес сервера, например https://example.com:8765.")
            ) {
                TextField("Адрес сервера", text: $serverText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Адрес сервера")
                Button(action: changeServer) {
                    Crossfade(id: connectingServer, alignment: .leading) {
                        Text(connectingServer ? "Подключаем…" : "Подключить сервер")
                    }
                }
                .disabled(connectingServer || serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let serverError {
                    Crossfade(id: serverError, alignment: .leading) {
                        Text(serverError).font(.footnote).foregroundColor(.red)
                    }
                }
                if let serverMessage {
                    Crossfade(id: serverMessage, alignment: .leading) {
                        Text(serverMessage).font(.footnote).foregroundColor(.secondary)
                    }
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
                            .monospacedDigit()
                            .foregroundColor(AppAccent.color(accentRGB))
                    }
                    Slider(
                        value: Binding(
                            get: { Double(player.preloadCount) },
                            set: { player.preloadCount = Int($0.rounded()) }
                        ),
                        in: 0...Double(PlaybackSettings.maxPreloadCount),
                        step: 1
                    ) {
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

            AutomaticCacheSection(
                offline: player.offline,
                onClearAutomatic: { player.clearAutomatic() }
            )
        }
        .motion(value: layoutKey)
        .screenCanvas()
        .navigationTitle("Настройки")
        .task(id: store.serverURL) {
            serverText = store.serverURL.absoluteString
        }
        .onDisappear {
            connectTask?.cancel()
            connectTask = nil
        }
    }

    private func changeServer() {
        do {
            try store.setServer(serverText.trimmingCharacters(in: .whitespacesAndNewlines))
            let target = store.serverURL
            serverText = target.absoluteString
            serverError = nil
            serverMessage = "Адрес сервера сохранён. Проверяем подключение…"
            connectingServer = true
            connectTask?.cancel()
            connectTask = Task {
                defer {
                    if store.serverURL == target { connectingServer = false }
                }
                let ok = await store.refresh()
                guard !Task.isCancelled, store.serverURL == target else { return }
                if ok {
                    serverError = nil
                    serverMessage = "Сервер подключён."
                } else {
                    serverMessage = nil
                    serverError = store.errorMessage ?? "Адрес сохранён, но подключиться к серверу не удалось."
                }
            }
        } catch {
            serverMessage = nil
            serverError = "Не удалось изменить адрес: \(localizedAPIError(error))"
        }
    }
}

private struct AutomaticCacheSection: View {
    @ObservedObject var offline: OfflineAudioStore
    let onClearAutomatic: () -> Void
    @State private var confirmClear = false

    var body: some View {
        Section {
            HStack {
                Text("Прослушанные треки")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: offline.automaticBytes, countStyle: .binary))
                    .foregroundColor(.secondary)
            }
            Button("Очистить автосохранённые треки", role: .destructive) { confirmClear = true }
                .disabled(offline.automaticBytes == 0)
                .confirmationDialog("Удалить автосохранённые треки с устройства?", isPresented: $confirmClear) {
                    Button("Удалить", role: .destructive, action: onClearAutomatic)
                }
        } footer: {
            Text("До 2 ГБ для прослушанных треков. Старые копии удаляются первыми. Чтобы оставить трек, выберите «Хранить постоянно» в его меню. Сохранённые вручную треки остаются после очистки.")
        }
    }
}
