import SwiftUI

struct LibraryBannerSections: View {
    let library: LibraryStore
    let player: PlayerStore
    let displayed: [Track]
    let temporaryRevealActive: Bool
    let revealPrompt: RevealPrompt?
    let batchDeleteRunning: Bool
    let batchDeleteReport: BatchDeleteReport?
    let stationLoading: Bool
    let playerError: String?
    let isSyncRunning: Bool
    let onRestoreSavedView: () -> Void
    let onShowTemporarily: (Track) -> Void
    let onDismissRevealPrompt: () -> Void
    let onRetryBatchDelete: ([Track]) -> Void
    let onDismissBatchDeleteReport: () -> Void
    let onCancelStation: () -> Void

    var body: some View {
        if temporaryRevealActive {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "eye")
                        .foregroundColor(libraryAccent)
                    Text("Временный просмотр всей медиатеки")
                        .font(.footnote)
                    Spacer(minLength: 8)
                    Button("Вернуться к выдаче", action: onRestoreSavedView)
                        .font(.footnote.weight(.semibold))
                        .tint(libraryAccent)
                }
            }
        }

        if let prompt = revealPrompt {
            Section {
                RevealPromptBanner(
                    prompt: prompt,
                    library: library,
                    archiveStore: library.archiveStore,
                    onShowTemporarily: onShowTemporarily,
                    onDismiss: onDismissRevealPrompt
                )
            }
        }

        if batchDeleteRunning {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Удаляем треки из архива…")
                        .font(.footnote)
                    Spacer()
                }
            }
        }

        if let report = batchDeleteReport {
            Section {
                BatchDeleteReportBanner(
                    report: report,
                    disabled: isSyncRunning || batchDeleteRunning,
                    onRetry: { onRetryBatchDelete(report.failed) },
                    onDismiss: onDismissBatchDeleteReport
                )
            }
        }

        if stationLoading {
            Section {
                HStack {
                    ProgressView()
                    Text("Создаём станцию…")
                    Spacer()
                    Button("Отмена") {
                        AppHaptics.selection()
                        onCancelStation()
                    }
                }
                .font(.footnote)
            }
        }

        if let error = library.errorMessage, !error.isEmpty, !library.tracks.isEmpty {
            Section {
                InlineErrorRow(
                    message: error,
                    icon: "wifi.exclamationmark",
                    tint: .secondary
                ) {
                    AppHaptics.selection()
                    Task { await library.refresh() }
                }
                .tint(libraryAccent)
            }
        }

        if let error = playerError, !error.isEmpty {
            Section {
                InlineErrorRow(
                    message: error,
                    icon: "exclamationmark.triangle",
                    tint: .secondary,
                    onAction: player.current.map { current in
                        {
                            AppHaptics.selection()
                            player.activate(current, within: displayed, using: library)
                        }
                    }
                )
                .tint(libraryAccent)
            }
        }
    }
}

private struct RevealPromptBanner: View {
    let prompt: RevealPrompt
    let library: LibraryStore
    @ObservedObject var archiveStore: ArchiveStateStore
    let onShowTemporarily: (Track) -> Void
    let onDismiss: () -> Void

    var body: some View {
        switch prompt {
        case let .filteredOut(track):
            VStack(alignment: .leading, spacing: 10) {
                Text("«\(track.title)» скрыт текущим фильтром или поиском.")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    Button("Показать временно") { onShowTemporarily(track) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(libraryAccent)
                    Button("Закрыть", action: onDismiss)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 4)

        case let .notInArchive(track):
            let state = archiveStore.states[track.id] ?? library.archiveState(track)
            VStack(alignment: .leading, spacing: 10) {
                Text("«\(track.title)» отсутствует в архиве.")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    switch state {
                    case .saving:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Сохраняем…").font(.footnote).foregroundColor(.secondary)
                        }
                    case .saved:
                        Label("В архиве", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(libraryAccent)
                    case .failed:
                        Button("Повторить") {
                            AppHaptics.selection()
                            Task { await library.save(track) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(libraryAccent)
                    case .idle:
                        Button("Добавить в архив") {
                            AppHaptics.selection()
                            Task { await library.save(track) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(libraryAccent)
                    }
                    Button("Закрыть", action: onDismiss)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct BatchDeleteReportBanner: View {
    let report: BatchDeleteReport
    let disabled: Bool
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(
                report.succeeded > 0
                    ? "Удалено: \(report.succeeded). Не удалось удалить: \(report.failed.count)."
                    : "Не удалось удалить треки: \(report.failed.count).",
                systemImage: "exclamationmark.triangle"
            )
            .font(.subheadline.weight(.medium))
            .foregroundColor(.primary)

            let preview = report.failed.prefix(3).map(\.title).joined(separator: ", ")
            let suffix = report.failed.count > 3 ? " и ещё \(report.failed.count - 3)" : ""
            Text(preview + suffix)
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Button("Повторить (\(report.failed.count))", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(libraryAccent)
                    .disabled(disabled)

                Button("Скрыть", action: onDismiss)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

struct LibraryEmptyState: View {
    let library: LibraryStore
    let effectiveQuery: String
    let effectiveFilter: LibraryFilter
    let hasConfiguredProfile: Bool
    let isSyncRunning: Bool
    let startingSync: Bool
    let onResetFilters: () -> Void
    let onOpenSettings: () -> Void
    let onShowHistory: () -> Void
    let onTriggerSync: () -> Void

    var body: some View {
        if !effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            EmptyLibraryView(
                icon: "magnifyingglass",
                title: "Ничего не найдено",
                message: "Попробуйте изменить запрос или сбросить фильтры.",
                primaryTitle: "Сбросить фильтр",
                primaryDisabled: false,
                primaryAction: onResetFilters
            )
        } else if effectiveFilter == .offline && !library.tracks.isEmpty {
            EmptyLibraryView(
                icon: "arrow.down.circle",
                title: "Здесь будут ваши загрузки",
                message: "Сохраните трек на устройство через меню рядом с ним.",
                primaryTitle: "Показать все треки",
                primaryDisabled: false,
                primaryAction: onResetFilters
            )
        } else if effectiveFilter == .pinned && !library.tracks.isEmpty {
            EmptyLibraryView(
                icon: "pin",
                title: "Нет закреплённых треков",
                message: "Закрепляйте треки вверху списка через контекстное меню строки.",
                primaryTitle: "Показать все треки",
                primaryDisabled: false,
                primaryAction: onResetFilters
            )
        } else if let error = library.errorMessage, !error.isEmpty {
            EmptyLibraryView(
                icon: "wifi.exclamationmark",
                title: "Не удалось загрузить медиатеку",
                message: error,
                primaryTitle: "Повторить",
                primaryDisabled: library.isLoading,
                primaryAction: {
                    AppHaptics.selection()
                    Task { await library.refresh() }
                },
                secondaryTitle: "Настройки подключения",
                secondaryAction: onOpenSettings
            )
        } else if !hasConfiguredProfile {
            EmptyLibraryView(
                icon: "person.crop.circle.badge.plus",
                title: "Подключите профиль",
                message: "Укажите адрес сервера в настройках приложения. Профиль SoundCloud подключается на сервере.",
                primaryTitle: "Открыть настройки",
                primaryDisabled: false,
                primaryAction: onOpenSettings,
                secondaryTitle: library.status == nil ? "Повторить" : nil,
                secondaryAction: library.status == nil ? {
                    AppHaptics.selection()
                    Task { await library.refresh() }
                } : nil
            )
        } else if isSyncRunning {
            EmptyLibraryView(
                icon: "arrow.triangle.2.circlepath",
                title: "Идёт синхронизация",
                message: "Треки появятся здесь по завершении загрузки на сервере.",
                primaryTitle: "История синхронизаций",
                primaryDisabled: false,
                primaryAction: onShowHistory
            )
        } else {
            EmptyLibraryView(
                icon: "music.note.list",
                title: "Медиатека пока пуста",
                message: "Профиль подключён. Запустите синхронизацию, чтобы загрузить коллекцию.",
                primaryTitle: startingSync ? "Запускаем…" : "Синхронизировать",
                primaryDisabled: startingSync || isSyncRunning,
                primaryAction: onTriggerSync
            )
        }
    }
}

struct EmptyLibraryView: View {
    let icon: String
    let title: String
    let message: String
    let primaryTitle: String
    let primaryDisabled: Bool
    let primaryAction: () -> Void
    var secondaryTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 31, weight: .light))
                .foregroundColor(libraryAccent)
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.borderedProminent)
                    .tint(libraryAccent)
                    .disabled(primaryDisabled)
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 24)
    }
}
