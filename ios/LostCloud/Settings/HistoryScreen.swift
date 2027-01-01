import SwiftUI

private func syncRunStatusLabel(_ status: String) -> String {
    switch status {
    case "running": return "В процессе"
    case "completed": return "Завершено"
    case "failed": return "Ошибка"
    case "interrupted": return "Прервано"
    default: return status
    }
}

private func syncTrackStatusLabel(_ status: String) -> String {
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

private func nonEmptyTrimmed(_ text: String?) -> String? {
    guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
    return value
}

@MainActor
struct HistoryScreen: View {
    @Environment(\.dismiss) private var dismiss
    let store: LibraryStore

    @State private var runs: [SyncHistoryRun] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var requestID = UUID()

    private struct LayoutKey: Equatable {
        let loading: Bool
        let loaded: Bool
        let error: String?
        let runs: [String]
    }

    private var layoutKey: LayoutKey {
        LayoutKey(
            loading: loading,
            loaded: loaded,
            error: error,
            runs: runs.map { "\($0.id)-\($0.status)" }
        )
    }

    var body: some View {
        List {
            if loading && !loaded {
                ProgressView("Загружаем историю…")
            }
            if let error {
                Section {
                    InlineErrorRow(message: error, tint: .red) {
                        Task { await load() }
                    }
                }
            }
            if loaded && runs.isEmpty && error == nil {
                Section {
                    Text("Пока нет синхронизаций")
                    Text("Здесь появятся результаты после первой синхронизации.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            ForEach(runs) { run in
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(DateFormatting.syncMediumDateTime(run.startedAt)).font(.headline)
                        Text(syncRunStatusLabel(run.status)).foregroundColor(.secondary)
                        if let finished = run.finishedAt {
                            Text("Завершено: \(DateFormatting.syncMediumDateTime(finished))")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                        Text("Скачано новых треков: \(run.newTracks)").font(.subheadline)
                        if let runError = nonEmptyTrimmed(run.error) {
                            Text(runError).font(.footnote).foregroundColor(.red)
                        }
                    }
                    if run.trackCount > 0 {
                        SyncRunTracksDisclosure(store: store, run: run)
                            .id("\(store.serverURL.absoluteString)-\(run.id)-\(run.status)-\(run.trackCount)")
                    }
                }
            }
        }
        .motion(value: layoutKey)
        .listStyle(.insetGrouped)
        .screenCanvas()
        .navigationTitle("История")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") { dismiss() }
            }
        }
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
            let response: SyncHistoryPage = try await store.request("/api/sync/history?include_tracks=false")
            guard requestID == currentID, server == store.serverURL, !Task.isCancelled else { return }
            runs = response.items
            loaded = true
        } catch {
            guard requestID == currentID, server == store.serverURL, !Task.isCancelled, !isCancellationError(error) else { return }
            self.error = "Не удалось загрузить историю: \(localizedAPIError(error))"
        }
    }
}

@MainActor
private struct SyncRunTracksDisclosure: View {
    let store: LibraryStore
    let run: SyncHistoryRun

    @State private var expanded = false
    @State private var tracks: [SyncRunTrack]?
    @State private var loading = false
    @State private var error: String?
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        DisclosureGroup("Треки в синхронизации (\(run.trackCount))", isExpanded: $expanded) {
            if loading { ProgressView("Загружаем треки…") }
            if let error {
                InlineErrorRow(message: error, tint: .red) { startLoad() }
            }
            if let tracks {
                if tracks.isEmpty {
                    Text("Нет сохранённых подробностей.").foregroundColor(.secondary)
                }
                ForEach(tracks) { track in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title.isEmpty ? "Без названия" : track.title)
                        if !track.artist.isEmpty {
                            Text(track.artist).font(.footnote).foregroundColor(.secondary)
                        }
                        Text([syncTrackStatusLabel(track.status), nonEmptyTrimmed(track.error)]
                            .compactMap { $0 }.joined(separator: ": "))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .onChange(of: expanded) { isExpanded in
            if isExpanded && tracks == nil && !loading {
                startLoad()
            }
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private func startLoad() {
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    private func load() async {
        guard !loading else { return }
        let server = store.serverURL
        withMotion {
            loading = true
            error = nil
        }
        defer { withMotion { loading = false } }
        do {
            let response: SyncRunTracks = try await store.request("/api/sync/history/\(run.id)/tracks")
            guard server == store.serverURL, !Task.isCancelled else { return }
            withMotion { tracks = response.items }
        } catch {
            guard server == store.serverURL, !Task.isCancelled, !isCancellationError(error) else { return }
            withMotion { self.error = "Не удалось загрузить треки: \(localizedAPIError(error))" }
        }
    }
}
