import SwiftUI

@MainActor
struct SelectionShareMenu: View {
    let tracks: [Track]
    let player: PlayerStore
    let library: LibraryStore

    private struct Payload: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    @State private var payload: Payload?
    @State private var temporaryFiles: [URL] = []
    @State private var preparation: Task<Void, Never>?
    @State private var progress = ""
    @State private var failure: String?

    var body: some View {
        ZStack {
            if preparation != nil {
                Button {
                    preparation?.cancel()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "xmark.circle")
                        Text(progress)
                            .font(.caption2.monospacedDigit())
                            .rollingNumber()
                            .motion(value: progress)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .transition(.glyph)
                .accessibilityLabel("Отменить подготовку файлов")
                .accessibilityValue(progress)
            } else {
                Menu {
                    Button(action: shareFiles) {
                        Label(tracks.count == 1 ? "Отправить файл" : "Отправить файлы", systemImage: "waveform")
                    }
                    Button(action: shareLinks) {
                        Label(tracks.count == 1 ? "Отправить ссылку" : "Отправить ссылки", systemImage: "link")
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "square.and.arrow.up").font(.body)
                        Text("Поделиться").font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(tracks.isEmpty)
                .accessibilityLabel("Поделиться выбранными треками")
                .transition(.glyph)
            }
        }
        .motion(value: preparation != nil)
        .sheet(item: $payload, onDismiss: clearTemporaryFiles) { value in
            ShareSheet(items: value.items)
        }
        .alert("Не удалось поделиться", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) { failure = nil }
        } message: { Text(failure ?? "") }
        .onDisappear {
            preparation?.cancel()
            clearTemporaryFiles()
        }
    }

    private func shareLinks() {
        var links: [URL] = []
        for track in tracks {
            guard let url = track.shareLink(stored: library.track(withID: track.id)) else {
                failure = "У трека «\(track.title)» нет ссылки SoundCloud. Можно отправить аудиофайлы."
                return
            }
            links.append(url)
        }
        guard let first = links.first else { return }
        // Many messaging apps only accept one text attachment.
        if links.count == 1 {
            payload = Payload(items: [first])
        } else {
            payload = Payload(items: [links.map(\.absoluteString).joined(separator: "\n")])
        }
    }

    private func shareFiles() {
        guard preparation == nil, !tracks.isEmpty else { return }
        let server = library.serverURL
        let batch = tracks
        progress = "0 / \(batch.count)"
        preparation = Task { @MainActor in
            var files: [URL] = []
            defer {
                AudioShareExporter.removeExportedDirectories(for: files)
                preparation = nil
            }
            for track in batch {
                guard !Task.isCancelled, library.serverURL == server else { return }
                do {
                    let file = try await player.shareAudioFile(track, using: library)
                    files.append(file)
                    progress = "\(files.count) / \(batch.count)"
                } catch {
                    if !Task.isCancelled && library.serverURL == server {
                        failure = "Не удалось подготовить «\(track.title)». " + error.localizedDescription
                    }
                    return
                }
            }
            guard !Task.isCancelled, library.serverURL == server else { return }
            clearTemporaryFiles()
            temporaryFiles = files
            payload = Payload(items: files)
            files = []
        }
    }

    private func clearTemporaryFiles() {
        guard !temporaryFiles.isEmpty else { return }
        AudioShareExporter.removeExportedDirectories(for: temporaryFiles)
        temporaryFiles = []
    }
}

/// Observes `PlaybackRowState` directly so Download / Remove-from-device buttons
/// update live during multi-select without making `LibraryScreen` observe `PlayerStore`.
struct LibrarySelectionActionBar: View {
    let targets: [Track]
    let library: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    let isSyncRunning: Bool
    let batchDeleteRunning: Bool
    let onDownload: ([Track]) -> Void
    let onRemoveOffline: ([Track]) -> Void
    let onRequestDelete: ([Track]) -> Void

    var body: some View {
        let downloadableCount = targets.filter {
            !rowState.offlineIDs.contains($0.id) && !rowState.downloadingIDs.contains($0.id)
        }.count
        let offlineCount = targets.filter { rowState.offlineIDs.contains($0.id) }.count

        VStack(spacing: 6) {
            if isSyncRunning {
                Text("Удаление из архива недоступно во время синхронизации")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .transition(.opacity)
            }
            HStack(spacing: 8) {
                Button {
                    onDownload(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.down.circle")
                            .font(.body)
                        Text("Скачать")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(downloadableCount == 0)
                .accessibilityLabel("Сохранить выбранные на устройство")

                Button {
                    onRemoveOffline(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "minus.circle")
                            .font(.body)
                        Text("С устройства")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(offlineCount == 0)
                .accessibilityLabel("Убрать выбранные с устройства")

                SelectionShareMenu(tracks: targets, player: player, library: library)
                    .id(library.serverURL)

                Button(role: .destructive) {
                    AppHaptics.selection()
                    onRequestDelete(targets)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "trash")
                            .font(.body)
                        Text("Из архива")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(targets.isEmpty || isSyncRunning || batchDeleteRunning)
                .accessibilityLabel("Удалить выбранные из архива")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .overlay(Divider(), alignment: .top)
        .motion(value: isSyncRunning)
    }
}

struct LibraryToolbarModifier<LeadingMenu: View, TrailingMenu: View>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isSelecting: Bool
    let selectedCount: Int
    let isAllSelected: Bool
    let isDisplayedEmpty: Bool
    let isSyncRunning: Bool
    let onToggleSelectAll: () -> Void
    let onExitSelection: () -> Void
    @ViewBuilder let leadingMenu: () -> LeadingMenu
    @ViewBuilder let trailingMenu: () -> TrailingMenu
    /// Follows `isSyncRunning` inside an animated transaction, which a toolbar item cannot ask for itself.
    @State private var showsSync = false

    private var animation: Animation? { reduceMotion ? nil : SelectionMotion.animation }

    private var title: some View {
        Text(isSelecting ? "Выбрано: \(selectedCount)" : "Медиатека")
            .font(.headline)
            .monospacedDigit()
            .rollingNumber()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityAddTraits(.isHeader)
            .id(isSelecting)
            .transition(.opacity)
    }

    private var leading: some View {
        Group {
            if isSelecting {
                Button(action: onToggleSelectAll) {
                    Crossfade(id: isAllSelected, alignment: .leading) {
                        Text(isAllSelected ? "Снять всё" : "Выбрать всё")
                    }
                }
                .disabled(isDisplayedEmpty)
            } else {
                leadingMenu()
            }
        }
        .animation(animation, value: isSelecting)
    }

    private var trailing: some View {
        Group {
            if isSelecting {
                Button("Готово", action: onExitSelection)
                    .font(.body.weight(.semibold))
            } else {
                trailingMenu()
            }
        }
        .animation(animation, value: isSelecting)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let titled = content.toolbar {
            ToolbarItem(placement: .principal) {
                ZStack { title }
                    .animation(animation, value: isSelecting)
                    .animation(animation, value: selectedCount)
            }
        }
        .onAppear { showsSync = isSyncRunning }
        .onChange(of: isSyncRunning) { running in
            withMotion(AppMotion.fade) { showsSync = running }
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            titled.toolbar {
                ToolbarItem(placement: .navigationBarLeading) { leading }
                if !isSelecting && showsSync {
                    ToolbarItem(placement: .navigationBarLeading) { LibrarySyncIndicator() }
                        .sharedBackgroundVisibility(.hidden)
                }
                ToolbarItem(placement: .navigationBarTrailing) { trailing }
            }
        } else {
            legacyToolbar(titled)
        }
        #else
        legacyToolbar(titled)
        #endif
    }

    private func legacyToolbar<V: View>(_ content: V) -> some View {
        content.toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                HStack(spacing: 4) {
                    leading
                    if !isSelecting && showsSync {
                        LibrarySyncIndicator().transition(.opacity)
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) { trailing }
        }
    }
}
