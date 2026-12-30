import SwiftUI
import UIKit

struct MonthlyRecapPresentation: Identifiable, Equatable {
    let id = UUID()
    let initialMonth: String
}

private struct ShareImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

@MainActor
struct StatisticsMonthlyRecapSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @ObservedObject var store: LibraryStore
    @ObservedObject var offline: OfflineAudioStore
    let listening: ListeningTracker
    let timeZoneID: String
    let initialMonth: String
    let availableMonths: [String]

    @State private var selectedMonth: String
    @State private var loadedMonthKey: StatisticsCacheKey?
    @State private var response: ListeningStatisticsResponse?
    @State private var loading = false
    @State private var error: String?
    @State private var requestID = UUID()
    @State private var shareItem: ShareImageItem?
    @State private var initialServer: URL

    init(
        store: LibraryStore,
        offline: OfflineAudioStore,
        listening: ListeningTracker,
        timeZoneID: String,
        initialMonth: String,
        availableMonths: [String]
    ) {
        _store = ObservedObject(wrappedValue: store)
        _offline = ObservedObject(wrappedValue: offline)
        self.listening = listening
        self.timeZoneID = timeZoneID
        self.initialMonth = initialMonth
        self.availableMonths = availableMonths
        _selectedMonth = State(initialValue: initialMonth)
        _initialServer = State(initialValue: store.serverURL)
    }

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    private var currentMonthKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: .calendarMonth(selectedMonth), timeZoneID: timeZoneID)
    }

    private var latestAllowedMonth: String {
        availableMonths.first ?? CivilDate.today(in: TimeZone(identifier: timeZoneID) ?? .current).yearMonth
    }

    private var earliestAllowedMonth: String? {
        availableMonths.last
    }

    private var canGoPrevious: Bool {
        guard let prev = CivilDate.adjacentMonth(selectedMonth, delta: -1) else { return false }
        if let earliest = earliestAllowedMonth {
            return prev >= earliest
        }
        return true
    }

    private var canGoNext: Bool {
        guard let next = CivilDate.adjacentMonth(selectedMonth, delta: 1) else { return false }
        return next <= latestAllowedMonth
    }

    private var recap: MonthlyRecapData? {
        guard let response, response.matches(.calendarMonth(selectedMonth)) else { return nil }
        let offlineMap = Dictionary(offline.offlineTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return StatisticsAnalytics.buildMonthlyRecap(
            month: selectedMonth,
            response: response,
            libraryLookup: { store.track(withID: $0) },
            offlineLookup: { offlineMap[$0] }
        )
    }

    var body: some View {
        NavigationView {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    monthNavigator

                    if loading && response == nil {
                        HStack {
                            Spacer()
                            ProgressView("Готовим карточку месяца…")
                                .font(.subheadline)
                                .foregroundColor(palette.secondaryText)
                            Spacer()
                        }
                        .padding(.vertical, 56)
                    } else if let error = error, response == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error)
                                .font(.subheadline)
                                .foregroundColor(.red)
                            Button("Повторить") {
                                Task {
                                    await listening.flush()
                                    await loadMonth(for: currentMonthKey, showBlockingError: true)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    } else if let response = response, !response.matches(.calendarMonth(selectedMonth)) {
                        Text("Этот сервер не поддерживает итоги по календарному месяцу. Обновите сервер, чтобы сформировать карточку месяца.")
                            .font(.subheadline)
                            .foregroundColor(palette.secondaryText)
                            .padding(.vertical, 24)
                    } else if let recap = recap {
                        if let error = error {
                            HStack {
                                Text(error).font(.footnote).foregroundColor(.red)
                                Spacer()
                                Button("Повторить") {
                                    Task {
                                        await listening.flush()
                                        await loadMonth(for: currentMonthKey, showBlockingError: true)
                                    }
                                }
                                .font(.footnote.weight(.semibold))
                            }
                        }

                        StatisticsMonthlyRecapPreviewCard(recap: recap)

                        if recap.isEmpty {
                            Text("В этом месяце нет прослушиваний — карточка для отправки недоступна.")
                                .font(.footnote)
                                .foregroundColor(palette.secondaryText)
                        } else {
                            Button {
                                let rendered = StatisticsShareCardRenderer.render(
                                    recap: recap,
                                    dark: palette.dark,
                                    accent: AppAccent.currentUIColor
                                )
                                shareItem = ShareImageItem(image: rendered)
                            } label: {
                                Label("Поделиться карточкой", systemImage: "square.and.arrow.up")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .fill(libraryAccent)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .screenCanvas()
            .navigationTitle("Итоги месяца")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await listening.flush()
                await loadMonth(for: currentMonthKey, showBlockingError: true)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if #unavailable(iOS 16) {
                        Button {
                            Task {
                                await listening.flush()
                                await loadMonth(for: currentMonthKey, showBlockingError: true)
                            }
                        } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onChange(of: store.serverURL) { next in
            if next != initialServer {
                dismiss()
            }
        }
        .task(id: currentMonthKey) {
            let key = currentMonthKey
            let cached = await StatisticsDiskCache.shared.load(for: key)
            guard !Task.isCancelled, key == currentMonthKey else { return }

            if let cached {
                loadedMonthKey = key
                response = cached
                error = nil
                guard key.selection.needsBackgroundRevalidation(timeZoneID: key.timeZoneID) else { return }
                await listening.flush()
                guard !Task.isCancelled, key == currentMonthKey else { return }
                await loadMonth(for: key, showBlockingError: false)
                return
            }

            loadedMonthKey = nil
            response = nil
            await listening.flush()
            guard !Task.isCancelled, key == currentMonthKey else { return }
            await loadMonth(for: key, showBlockingError: true)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.image])
        }
    }

    private var monthNavigator: some View {
        HStack(spacing: 12) {
            Button {
                if let prev = CivilDate.adjacentMonth(selectedMonth, delta: -1) {
                    selectedMonth = prev
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(!canGoPrevious)
            .accessibilityLabel("Предыдущий месяц")

            Spacer(minLength: 4)

            Menu {
                ForEach(availableMonths.isEmpty ? [selectedMonth] : availableMonths, id: \.self) { ym in
                    Button {
                        selectedMonth = ym
                    } label: {
                        if ym == selectedMonth {
                            Label(StatisticsFormatting.monthTitle(ym), systemImage: "checkmark")
                        } else {
                            Text(StatisticsFormatting.monthTitle(ym))
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(StatisticsFormatting.monthTitle(selectedMonth))
                        .font(.headline)
                        .foregroundColor(palette.primaryText)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(palette.secondaryText)
                }
            }
            .accessibilityLabel("Выбрать месяц: \(StatisticsFormatting.monthTitle(selectedMonth))")

            Spacer(minLength: 4)

            Button {
                if let next = CivilDate.adjacentMonth(selectedMonth, delta: 1) {
                    selectedMonth = next
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(!canGoNext)
            .accessibilityLabel("Следующий месяц")
        }
    }

    private func loadMonth(for key: StatisticsCacheKey, showBlockingError: Bool) async {
        let id = UUID()
        requestID = id
        loading = true
        if showBlockingError { error = nil }
        defer {
            if requestID == id { loading = false }
        }
        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let fetched: ListeningStatisticsResponse = try await store.request(path)
            guard requestID == id, key == currentMonthKey, !Task.isCancelled else { return }
            if fetched.matches(key.selection) {
                await StatisticsDiskCache.shared.store(fetched, for: key)
            }
            loadedMonthKey = key
            response = fetched
            error = nil
        } catch {
            guard requestID == id, key == currentMonthKey, !isCancellationError(error), !Task.isCancelled else { return }
            if loadedMonthKey != key {
                response = nil
            }
            if showBlockingError || response == nil {
                self.error = "Не удалось загрузить итоги месяца: \(statisticsErrorMessage(error))"
            }
        }
    }
}

private struct StatisticsMonthlyRecapPreviewCard: View {
    let recap: MonthlyRecapData
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("LOSTCLOUD")
                    .font(.caption2.weight(.bold))
                    .tracking(1.5)
                    .foregroundColor(libraryAccent)
                Spacer()
                Text(recap.timezone)
                    .font(.caption2)
                    .foregroundColor(palette.previewSecondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(recap.monthTitle)
                    .font(.title2.weight(.bold))
                    .foregroundColor(palette.previewPrimary)
                Text(StatisticsFormatting.compactDuration(recap.totalSeconds))
                    .font(.system(size: 40, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundColor(palette.previewPrimary)
                Text("время прослушивания")
                    .font(.caption)
                    .foregroundColor(palette.previewSecondary)
            }

            let bestText = recap.bestDay.map {
                "\(StatisticsFormatting.dayShort($0.date)) · \(StatisticsFormatting.compactDuration($0.seconds))"
            } ?? "—"

            if sizeCategory.isAccessibilityCategory {
                VStack(spacing: 8) {
                    previewStat(title: "Активные дни", value: "\(recap.activeDays) из \(recap.daysInMonth)")
                    previewStat(title: "Лучший день", value: bestText)
                }
            } else {
                HStack(spacing: 10) {
                    previewStat(title: "Активные дни", value: "\(recap.activeDays) из \(recap.daysInMonth)")
                    previewStat(title: "Лучший день", value: bestText)
                }
            }

            if !recap.topTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("ТОП-3 ТРЕКА")
                        .font(.caption2.weight(.bold))
                        .tracking(1.1)
                        .foregroundColor(palette.previewSecondary)
                    ForEach(recap.topTracks) { track in
                        HStack(spacing: 10) {
                            Text("\(track.rank)")
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundColor(track.rank == 1 ? libraryAccent : palette.previewSecondary)
                                .frame(width: 18, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(palette.previewPrimary)
                                    .lineLimit(2)
                                if !track.artist.isEmpty {
                                    Text(track.artist)
                                        .font(.caption)
                                        .foregroundColor(palette.previewSecondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 6)
                            Text(StatisticsFormatting.compactDuration(track.seconds))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(palette.previewSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.previewTileFill)
                        )
                    }
                }
            }

            if let topArtist = recap.topArtist {
                HStack(spacing: 8) {
                    Text("Главный исполнитель:")
                        .font(.caption)
                        .foregroundColor(palette.previewSecondary)
                    Text(topArtist.artist)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(palette.previewPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(StatisticsFormatting.compactDuration(topArtist.seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(libraryAccent)
                }
                .padding(.top, 2)
            }
        }
        .padding(20)
        .background(
            ZStack {
                LinearGradient(
                    colors: palette.dark
                        ? [Color(red: 22/255, green: 20/255, blue: 24/255), Color(red: 11/255, green: 11/255, blue: 13/255)]
                        : [Color(red: 255/255, green: 251/255, blue: 248/255), Color(red: 245/255, green: 244/255, blue: 247/255)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [libraryAccent.opacity(palette.dark ? 0.24 : 0.14), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 240
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(palette.dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 1)
        )
    }

    private func previewStat(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundColor(palette.previewSecondary)
            Text(value)
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundColor(palette.previewPrimary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.previewTileFill)
        )
    }
}
