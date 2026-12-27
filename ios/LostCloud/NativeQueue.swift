import SwiftUI
import UIKit

/// Standalone navigation sheet displaying the current track, manual "Up Next" queue,
/// shuffled/sequential remaining source queue, history, and sleep timer controls.
struct NativeQueue: View {
    @ObservedObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive
    @State private var showHistory = false

    private var hasEditableEntries: Bool {
        !player.manualQueueEntries.isEmpty || !player.upcomingSourceEntries.isEmpty
    }

    private var isEditing: Bool {
        editMode == .active
    }

    init(player: PlayerStore) {
        self.player = player
    }

    var body: some View {
        NavigationView {
            List {
                nowPlayingSection
                manualSection
                sourceSection
                if !player.historyEntries.isEmpty {
                    historySection
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.editMode, $editMode)
            .screenCanvas()
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if hasEditableEntries || isEditing {
                        Button(isEditing ? "Завершить" : "Править") {
                            triggerLightHaptic()
                            withAnimation {
                                editMode = isEditing ? .inactive : .active
                            }
                        }
                        .accessibilityLabel(isEditing ? "Завершить редактирование очереди" : "Редактировать очередь")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                }
            }
            .onChange(of: hasEditableEntries) { editable in
                if !editable && isEditing {
                    editMode = .inactive
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(AppAccentModifier())
    }

    // MARK: - Sections

    private var nowPlayingSection: some View {
        Section {
            if let track = player.current {
                Button {
                    triggerLightHaptic()
                    player.activateCurrent()
                } label: {
                    CurrentQueueRow(
                        track: track,
                        phase: player.phase,
                        showsLoadingIndicator: player.showsLoadingIndicator,
                        isOffline: player.isOffline(track),
                        artwork: player.artworkURLs(for: track)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(track.title), \(track.artist)")
                .accessibilityValue(currentPhaseAccessibilityValue)
                .accessibilityHint(currentPhaseAccessibilityHint)
                .accessibilityAddTraits(.isButton)

                if player.phase == .failed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(player.errorMessage ?? "Не удалось воспроизвести трек.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                        Button {
                            triggerLightHaptic()
                            player.retryCurrent()
                        } label: {
                            Label("Повторить", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                        }
                        .tint(libraryAccent)
                    }
                    .padding(.vertical, 4)
                }

                if let statusCaption = automaticStatusCaption {
                    Label(statusCaption.text, systemImage: statusCaption.icon)
                        .font(.footnote.weight(.medium))
                        .foregroundColor(statusCaption.highlighted ? libraryAccent : .secondary)
                        .accessibilityElement(children: .combine)
                }

                queueControlsRow
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Сейчас ничего не играет")
                        .font(.headline)
                    Text("Выберите трек в медиатеке или поиске, либо откройте меню трека и нажмите «Воспроизвести следующим».")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 8)
            }
        } header: {
            Text("Сейчас играет")
                .textCase(nil)
        }
    }

    private var queueControlsRow: some View {
        HStack(spacing: 10) {
            Button {
                triggerLightHaptic()
                player.shuffle.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(player.shuffle ? .white : .primary)
                    .frame(minWidth: 44, minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(player.shuffle ? libraryAccent : Color.secondary.opacity(0.14))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Перемешивание")
            .accessibilityValue(player.shuffle ? "Включено" : "Выключено")

            Button {
                triggerLightHaptic()
                cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(player.repeatMode == .off ? .primary : .white)
                    .frame(minWidth: 44, minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(player.repeatMode == .off ? Color.secondary.opacity(0.14) : libraryAccent)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повтор")
            .accessibilityValue(repeatAccessibilityValue)

            Spacer(minLength: 4)

            Menu {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    let option = SleepTimerOption.minutes(minutes)
                    Button {
                        triggerLightHaptic()
                        player.setSleepTimer(option)
                    } label: {
                        if player.sleepTimerOption == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
                Button {
                    triggerLightHaptic()
                    player.setSleepTimer(.endOfTrack)
                } label: {
                    if player.sleepTimerOption == .endOfTrack {
                        Label(SleepTimerOption.endOfTrack.title, systemImage: "checkmark")
                    } else {
                        Text(SleepTimerOption.endOfTrack.title)
                    }
                }
                .disabled(player.current == nil)

                Divider()

                Button(role: .destructive) {
                    triggerLightHaptic()
                    player.setSleepTimer(.off)
                } label: {
                    if player.sleepTimerOption == .off {
                        Label(SleepTimerOption.off.title, systemImage: "checkmark")
                    } else {
                        Text(SleepTimerOption.off.title)
                    }
                }
                .disabled(!player.isSleepTimerActive)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: player.isSleepTimerActive ? "moon.fill" : "moon")
                        .font(.system(size: 14, weight: .semibold))
                    Text(player.sleepTimerLabel ?? "Таймер сна")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .foregroundColor(player.isSleepTimerActive ? .white : .primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(player.isSleepTimerActive ? libraryAccent : Color.secondary.opacity(0.14))
                )
            }
            .accessibilityLabel("Таймер сна")
            .accessibilityValue(player.sleepTimerLabel ?? "Выключен")
        }
        .padding(.vertical, 2)
    }

    private var manualSection: some View {
        let entries = player.manualQueueEntries
        return Section {
            if entries.isEmpty {
                Text("Пока пусто. Откройте меню любого трека и выберите «Воспроизвести следующим», чтобы поставить его сюда.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(entries.enumerated()), id: \.element.entryID) { index, entry in
                    futureRow(
                        entry: entry,
                        index: index,
                        total: entries.count,
                        moveUp: {
                            triggerLightHaptic()
                            player.moveManualQueue(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                        },
                        moveDown: {
                            triggerLightHaptic()
                            player.moveManualQueue(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                        },
                        remove: {
                            triggerLightHaptic()
                            player.removeManualQueue(entryID: entry.entryID)
                        }
                    )
                }
                .onMove { source, destination in
                    player.moveManualQueue(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    player.removeManualQueue(atOffsets: offsets)
                }
            }
        } header: {
            HStack {
                Text("Далее")
                if !entries.isEmpty {
                    Text("\(entries.count)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
                Spacer()
                if !entries.isEmpty {
                    Button("Очистить далее") {
                        triggerLightHaptic()
                        player.clearManualQueue()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(libraryAccent)
                    .accessibilityLabel("Очистить далее")
                }
            }
            .textCase(nil)
        }
    }

    private var sourceSection: some View {
        let entries = player.upcomingSourceEntries
        return Section {
            if entries.isEmpty {
                Text(emptySourceExplanation)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(Array(entries.enumerated()), id: \.element.entryID) { index, entry in
                    futureRow(
                        entry: entry,
                        index: index,
                        total: entries.count,
                        moveUp: {
                            triggerLightHaptic()
                            player.moveUpcomingSource(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
                        },
                        moveDown: {
                            triggerLightHaptic()
                            player.moveUpcomingSource(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
                        },
                        remove: {
                            triggerLightHaptic()
                            player.removeUpcomingSource(entryID: entry.entryID)
                        }
                    )
                }
                .onMove { source, destination in
                    player.moveUpcomingSource(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    player.removeUpcomingSource(atOffsets: offsets)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Text("Из списка")
                if player.shuffle {
                    Image(systemName: "shuffle")
                        .font(.caption)
                        .foregroundColor(libraryAccent)
                        .accessibilityLabel("Перемешивание включено")
                }
                Spacer()
                if !entries.isEmpty {
                    Text("\(entries.count)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }
            .textCase(nil)
        } footer: {
            if player.isShowingNextCycleInUpcoming {
                Text("Новый цикл исходной подборки (повтор всех).")
            } else if player.repeatMode == .all && !entries.isEmpty {
                Text("После окончания подборки воспроизведение начнётся заново.")
            }
        }
    }

    private var historySection: some View {
        let recentFirst = Array(player.historyEntries.reversed())
        return Section {
            DisclosureGroup("История (\(recentFirst.count))", isExpanded: $showHistory) {
                ForEach(Array(recentFirst.enumerated()), id: \.offset) { _, entry in
                    QueueTrackRowContent(
                        track: entry.item,
                        isOffline: player.isOffline(entry.item),
                        artwork: player.artworkURLs(for: entry.item),
                        dimmed: true
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(entry.item.title), \(entry.item.artist)")
                    .accessibilityValue("Уже воспроизведено")
                }
            }
        }
    }

    // MARK: - Row Builders & Helpers

    private func futureRow(
        entry: QueueEntry<Track>,
        index: Int,
        total: Int,
        moveUp: @escaping () -> Void,
        moveDown: @escaping () -> Void,
        remove: @escaping () -> Void
    ) -> some View {
        let track = entry.item
        return Button {
            guard !isEditing else { return }
            triggerLightHaptic()
            player.jumpToQueueEntry(entry.entryID)
        } label: {
            QueueTrackRowContent(
                track: track,
                isOffline: player.isOffline(track),
                artwork: player.artworkURLs(for: track),
                dimmed: false
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                triggerLightHaptic()
                player.jumpToQueueEntry(entry.entryID)
            } label: {
                Label("Воспроизвести сейчас", systemImage: "play")
            }
            if index > 0 {
                Button(action: moveUp) {
                    Label("Переместить выше", systemImage: "arrow.up")
                }
            }
            if index + 1 < total {
                Button(action: moveDown) {
                    Label("Переместить ниже", systemImage: "arrow.down")
                }
            }
            Button(role: .destructive, action: remove) {
                Label("Удалить из очереди", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(track.title), \(track.artist)")
        .accessibilityValue("Позиция \(index + 1) из \(total)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Воспроизвести")) {
            player.jumpToQueueEntry(entry.entryID)
        }
        .modifier(OptionalAccessibilityAction(enabled: index > 0, name: "Переместить выше", action: moveUp))
        .modifier(OptionalAccessibilityAction(enabled: index + 1 < total, name: "Переместить ниже", action: moveDown))
        .accessibilityAction(named: Text("Удалить из очереди")) {
            remove()
        }
    }

    private var emptySourceExplanation: String {
        if player.current != nil {
            return "В исходной подборке больше нет следующих треков. Добавьте трек через «Воспроизвести следующим» или включите повтор."
        }
        return "Выберите трек в медиатеке или поиске, чтобы сформировать очередь."
    }

    private var automaticStatusCaption: (text: String, icon: String, highlighted: Bool)? {
        if player.sleepTimerOption == .endOfTrack {
            return ("Таймер сна: пауза после этого трека", "moon.fill", true)
        }
        if player.repeatMode == .one {
            return ("Повтор трека включён", "repeat.1", true)
        }
        if let label = player.sleepTimerLabel {
            return ("Таймер сна: \(label)", "moon.fill", false)
        }
        return nil
    }

    private var currentPhaseAccessibilityValue: String {
        switch player.phase {
        case .playing: return "Играет"
        case .paused: return "На паузе"
        case .loading: return "Загрузка"
        case .failed: return "Ошибка воспроизведения"
        case .idle: return "Остановлено"
        }
    }

    private var currentPhaseAccessibilityHint: String {
        switch player.phase {
        case .playing: return "Нажмите, чтобы поставить на паузу"
        case .paused: return "Нажмите, чтобы продолжить воспроизведение"
        case .loading: return "Нажмите, чтобы остановить ожидание"
        case .failed: return "Нажмите, чтобы повторить запуск"
        case .idle: return ""
        }
    }

    private var repeatAccessibilityValue: String {
        switch player.repeatMode {
        case .off: return "Выключен"
        case .all: return "Повтор всех"
        case .one: return "Повтор одного"
        }
    }

    private func cycleRepeatMode() {
        switch player.repeatMode {
        case .off: player.repeatMode = .all
        case .all: player.repeatMode = .one
        case .one: player.repeatMode = .off
        }
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

private struct CurrentQueueRow: View {
    let track: Track
    let phase: PlaybackPhase
    let showsLoadingIndicator: Bool
    let isOffline: Bool
    let artwork: (local: URL?, remote: URL?)

    var body: some View {
        HStack(spacing: 12) {
            DirectTrackArtwork(
                trackID: track.id,
                local: artwork.local,
                remote: artwork.remote,
                size: 48,
                corner: 9
            )
            .equatable()

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(.semibold))
                    .foregroundColor(libraryAccent)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(track.artist)
                        .lineLimit(1)
                    if isOffline {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .accessibilityLabel("На устройстве")
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)
            }

            Spacer(minLength: 6)

            statusGlyph
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch phase {
        case .loading:
            if showsLoadingIndicator {
                ProgressView()
                    .frame(width: 24, height: 24)
            } else {
                Color.clear
                    .frame(width: 24, height: 24)
            }
        case .playing:
            Image(systemName: "waveform")
                .font(.body.weight(.semibold))
                .foregroundColor(libraryAccent)
                .frame(width: 24, height: 24)
        case .paused:
            Image(systemName: "pause.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 24, height: 24)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.body)
                .foregroundColor(.red)
                .frame(width: 24, height: 24)
        case .idle:
            if let duration = track.duration, duration > 0 {
                Text(timeString(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
    }
}

private struct QueueTrackRowContent: View {
    let track: Track
    let isOffline: Bool
    let artwork: (local: URL?, remote: URL?)
    let dimmed: Bool

    var body: some View {
        HStack(spacing: 12) {
            DirectTrackArtwork(
                trackID: track.id,
                local: artwork.local,
                remote: artwork.remote,
                size: 44,
                corner: 8
            )
            .equatable()

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.body.weight(.medium))
                    .foregroundColor(dimmed ? .secondary : .primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(track.artist)
                        .lineLimit(1)
                    if isOffline {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption2)
                            .accessibilityLabel("На устройстве")
                    }
                }
                .font(.subheadline)
                .foregroundColor(.secondary)
            }

            Spacer(minLength: 6)

            if let duration = track.duration, duration > 0 {
                Text(timeString(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

private struct OptionalAccessibilityAction: ViewModifier {
    let enabled: Bool
    let name: String
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text(name), action)
        } else {
            content
        }
    }
}
