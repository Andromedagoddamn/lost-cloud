import SwiftUI

private struct StatisticsNumericTransition: ViewModifier {
    let reduceMotion: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.0, *), !reduceMotion {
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

    @StateObject private var statsStore = StatisticsStore()
    @StateObject private var network = StatisticsNetworkMonitor()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sizeCategory) private var sizeCategory

    @State private var selection: StatisticsSelection = .rolling(.all)
    @State private var timeZoneID: String = TimeZone.current.identifier
    @State private var showAdditions = false

    @State private var selectedHour: Int?
    @State private var showAllTopTracks = false
    @State private var showAllTopArtists = false
    @State private var listeningChartResetNonce = 0

    @State private var offlineTracksByID: [String: Track] = [:]
    @State private var artistSheetTrack: Track?
    @State private var monthlyRecapSheet: MonthlyRecapPresentation?

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    private var currentKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: selection, timeZoneID: timeZoneID)
    }

    private var allKey: StatisticsCacheKey {
        StatisticsCacheKey(server: store.serverURL, selection: .rolling(.all), timeZoneID: timeZoneID)
    }

    private var effectiveAllStatistics: ListeningStatisticsResponse? {
        statsStore.effectiveAllStatistics(for: currentKey, allKey: allKey)
    }

    private var availableMonths: [String] {
        let statistics = statsStore.statistics
        let tz = TimeZone(identifier: statistics?.resolvedTimeZoneID ?? timeZoneID) ?? .current
        let today = statistics.map { StatisticsAnalytics.effectiveToday(for: $0) }
            ?? effectiveAllStatistics.map { StatisticsAnalytics.effectiveToday(for: $0) }
            ?? CivilDate.today(in: tz)
        let first = statistics.flatMap {
            StatisticsAnalytics.historyStartDate(
                primary: $0,
                allStats: effectiveAllStatistics,
                primaryIsAll: selection == .rolling(.all)
            )
        } ?? effectiveAllStatistics.flatMap {
            StatisticsAnalytics.historyStartDate(primary: $0, allStats: $0, primaryIsAll: true)
        }
        return CivilDate.monthsDescending(from: first ?? today, through: today)
    }

    private var defaultRecapMonth: String {
        if let activeMonth = selection.monthString {
            return activeMonth
        }
        return availableMonths.first ?? CivilDate.today(in: TimeZone(identifier: timeZoneID) ?? .current).yearMonth
    }

    private var additionsTrigger: String {
        showAdditions ? "\(store.serverURL.absoluteString)|\(store.catalogRevision)" : ""
    }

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
        .onAppear {
            syncOfflineTracks(player.offline.offlineTracks)
        }
        .onReceive(player.offline.$offlineTracks) { tracks in
            syncOfflineTracks(tracks)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            let currentTZ = TimeZone.current.identifier
            if currentTZ != timeZoneID {
                timeZoneID = currentTZ
            }
        }
        .onChange(of: store.serverURL) { _ in
            resetStateForServerChange()
        }
        .onChange(of: additionsTrigger) { trigger in
            guard !trigger.isEmpty else { return }
            statsStore.computeAdditionsIfNeeded(
                tracks: store.tracks,
                serverURL: store.serverURL,
                catalogRevision: store.catalogRevision
            )
        }
        .onChange(of: showAdditions) { shown in
            if shown {
                statsStore.computeAdditionsIfNeeded(
                    tracks: store.tracks,
                    serverURL: store.serverURL,
                    catalogRevision: store.catalogRevision
                )
            }
        }
        .onChange(of: selection) { _ in
            selectedHour = nil
            showAllTopTracks = false
            showAllTopArtists = false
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
        .task(id: currentKey) {
            let switched = await statsStore.activate(key: currentKey, library: store, listening: listening)
            if switched {
                listeningChartResetNonce &+= 1
                selectedHour = nil
            }
        }
        .sheet(item: $artistSheetTrack) { track in
            NavigationView {
                ArtistScreen(track: track, library: store, player: player)
            }
            .navigationViewStyle(.stack)
        }
        .sheet(item: $monthlyRecapSheet) { presentation in
            StatisticsMonthlyRecapSheet(
                store: store,
                offline: player.offline,
                listening: listening,
                timeZoneID: timeZoneID,
                initialMonth: presentation.initialMonth,
                availableMonths: availableMonths
            )
        }
    }

    private func syncOfflineTracks(_ tracks: [Track]) {
        offlineTracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func resetStateForServerChange() {
        statsStore.resetForServerChange()
        listeningChartResetNonce &+= 1
        selectedHour = nil
        showAllTopTracks = false
        showAllTopArtists = false
        artistSheetTrack = nil
        monthlyRecapSheet = nil
    }

    // MARK: - Top Switcher & Period Picker

    private var tabSwitcher: some View {
        Picker("Раздел статистики", selection: $showAdditions) {
            Text("Прослушивания").tag(false)
            Text("Добавления").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    private var periodControlsRow: some View {
        Group {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 10) {
                    periodMenu
                    monthlyRecapButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    periodMenu
                    Spacer(minLength: 8)
                    monthlyRecapButton
                }
            }
        }
    }

    private var periodMenu: some View {
        Menu {
            Section("Периоды") {
                ForEach(StatisticsRollingPeriod.allCases.reversed()) { value in
                    Button {
                        selection = .rolling(value)
                    } label: {
                        if selection == .rolling(value) {
                            Label(value.label, systemImage: "checkmark")
                        } else {
                            Text(value.label)
                        }
                    }
                }
            }
            if !availableMonths.isEmpty {
                Section("Календарный месяц") {
                    ForEach(availableMonths.prefix(12), id: \.self) { ym in
                        Button {
                            selection = .calendarMonth(ym)
                        } label: {
                            if selection == .calendarMonth(ym) {
                                Label(StatisticsFormatting.monthTitle(ym), systemImage: "checkmark")
                            } else {
                                Text(StatisticsFormatting.monthTitle(ym))
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(selection.displaySubtitle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .opacity(0.75)
            }
            .font(.subheadline)
            .foregroundColor(palette.secondaryText)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Период: \(selection.displaySubtitle)")
    }

    private var monthlyRecapButton: some View {
        Button {
            monthlyRecapSheet = MonthlyRecapPresentation(initialMonth: defaultRecapMonth)
        } label: {
            Label("Итоги месяца", systemImage: "square.and.arrow.up")
                .font(.caption.weight(.semibold))
                .foregroundColor(libraryAccent)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(libraryAccent.opacity(palette.dark ? 0.16 : 0.12))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Открыть итоги месяца и экспорт карточки")
    }

    // MARK: - Listening Content

    @ViewBuilder
    private var listeningContent: some View {
        if statsStore.loading && statsStore.statistics == nil {
            VStack(alignment: .leading, spacing: 18) {
                periodControlsRow
                HStack {
                    Spacer()
                    ProgressView("Загружаем статистику…")
                        .font(.subheadline)
                        .foregroundColor(palette.secondaryText)
                    Spacer()
                }
                .padding(.vertical, 48)
            }
        } else if let error = statsStore.error, statsStore.statistics == nil {
            VStack(alignment: .leading, spacing: 14) {
                periodControlsRow
                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.red)
                Button("Повторить") {
                    Task { await retryCurrent() }
                }
                .font(.subheadline.weight(.medium))
            }
        } else if let statistics = statsStore.statistics {
            if let error = statsStore.error {
                HStack(alignment: .top, spacing: 10) {
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.red)
                    Spacer(minLength: 8)
                    Button("Повторить") {
                        Task { await retryCurrent() }
                    }
                    .font(.footnote.weight(.semibold))
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.red.opacity(palette.dark ? 0.14 : 0.08))
                )
            }

            if !statistics.matches(selection) {
                VStack(alignment: .leading, spacing: 10) {
                    periodControlsRow
                    Text("Этот сервер не поддерживает запрос по календарному месяцу. Обновите сервер или выберите период в днях.")
                        .font(.subheadline)
                        .foregroundColor(palette.secondaryText)
                    Button("Вернуться к «Всё время»") {
                        selection = .rolling(.all)
                    }
                    .font(.subheadline.weight(.medium))
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.cardBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(palette.cardBorder, lineWidth: 1)
                )
            } else if statistics.totals.count == 0 && statistics.totals.seconds == 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text("0 с")
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .foregroundColor(palette.primaryText)
                    periodControlsRow
                    Text(
                        selection.monthString != nil
                            ? "В выбранном месяце нет записей прослушиваний."
                            : "Здесь появятся треки, которые ты послушаешь в LostCloud."
                    )
                    .font(.subheadline)
                    .foregroundColor(palette.secondaryText)
                    .padding(.top, 8)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(StatisticsFormatting.compactDuration(statistics.totals.seconds))
                        .font(.system(size: 44, weight: .bold))
                        .tracking(-1.4)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundColor(palette.primaryText)
                        .modifier(StatisticsNumericTransition(reduceMotion: reduceMotion))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: statistics.totals.seconds)
                    periodControlsRow
                    HStack(spacing: 8) {
                        Text(StatisticsFormatting.intervalsCount(statistics.totals.count))
                        Text("·")
                        Text(statistics.resolvedTimeZoneID)
                    }
                    .font(.caption)
                    .foregroundColor(palette.secondaryText)
                }

                if !statistics.daily.isEmpty {
                    let listeningResetToken = "\(currentKey.storageString)|\(statistics.daily.count)|\(statistics.daily.last?.date ?? "")|\(listeningChartResetNonce)"
                    StatisticsAreaChart(
                        days: statistics.daily,
                        resetToken: listeningResetToken,
                        additions: false,
                        height: 230
                    )
                }

                if !statistics.topTracks.isEmpty {
                    StatisticsTopTracksSection(
                        items: statistics.topTracks,
                        showAll: $showAllTopTracks,
                        store: store,
                        player: player,
                        rowState: player.rowState,
                        offlineTracksByID: offlineTracksByID,
                        isOnline: network.isOnline
                    )
                }

                if let topArtists = statistics.topArtists,
                   !topArtists.isEmpty || (statistics.unmatchedArtists?.seconds ?? 0) > 0 {
                    StatisticsTopArtistsSection(
                        artists: topArtists,
                        unmatched: statistics.unmatchedArtists,
                        showAll: $showAllTopArtists,
                        store: store,
                        onOpenArtist: { track in artistSheetTrack = track }
                    )
                }

                if let hourly = statistics.hourly, hourly.contains(where: { $0.seconds > 0 }) {
                    StatisticsHourlySection(
                        hourly: hourly,
                        timezoneLabel: statistics.resolvedTimeZoneID,
                        selectedHour: $selectedHour
                    )
                }
            }
        }
    }

    // MARK: - Additions Content

    @ViewBuilder
    private var additionsContent: some View {
        if statsStore.additions.isEmpty {
            Text("Пока нет треков с датой добавления.")
                .font(.subheadline)
                .foregroundColor(palette.secondaryText)
                .padding(.top, 8)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("За всё время")
                        .font(.subheadline)
                        .foregroundColor(palette.secondaryText)
                    Spacer()
                    if !store.tracks.isEmpty {
                        Text(StatisticsFormatting.tracksCount(store.tracks.count))
                            .font(.footnote.monospacedDigit())
                            .foregroundColor(palette.secondaryText.opacity(0.8))
                    }
                }
                let additionsResetToken = "\(store.serverURL.absoluteString)|\(store.catalogRevision)|\(statsStore.additions.count)|\(statsStore.additions.last?.date ?? "")"
                StatisticsAreaChart(
                    days: statsStore.additions,
                    resetToken: additionsResetToken,
                    additions: true,
                    height: 310
                )
            }
        }
    }

    // MARK: - Refresh & Retry

    private func refreshVisibleTab() async {
        if showAdditions {
            await store.refresh()
        } else {
            let key = currentKey
            let updated = await statsStore.refresh(key: key, library: store, listening: listening)
            if updated, key == currentKey {
                listeningChartResetNonce &+= 1
            }
        }
    }

    private func retryCurrent() async {
        let key = currentKey
        let updated = await statsStore.refresh(key: key, library: store, listening: listening)
        if updated, key == currentKey {
            listeningChartResetNonce &+= 1
        }
    }
}
