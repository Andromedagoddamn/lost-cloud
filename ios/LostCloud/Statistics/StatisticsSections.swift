import SwiftUI

/// Rows beyond the first five come in one after another when a top is expanded.
private func topRowTransition(_ index: Int, reduceMotion: Bool) -> AnyTransition {
    guard !reduceMotion else { return .identity }
    let order = Double(min(max(0, index - 5), 12))
    return .asymmetric(
        insertion: .rise(10).animation(AppMotion.standard.delay(order * 0.025)),
        removal: .opacity.animation(AppMotion.press)
    )
}

// MARK: - Top Tracks Section

@MainActor
struct StatisticsTopTracksSection: View {
    let items: [ListeningTrackItem]
    @Binding var showAll: Bool
    @ObservedObject var store: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    let offlineTracksByID: [String: Track]
    let isOnline: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    private var resolved: ResolvedTopTracksSelection {
        StatisticsAnalytics.resolveTopTracks(
            items,
            limit: showAll ? nil : 5,
            libraryLookup: { store.track(withID: $0) },
            offlineLookup: { offlineTracksByID[$0] },
            offlineIDs: rowState.offlineIDs,
            isOnline: isOnline
        )
    }

    var body: some View {
        let selection = resolved
        let queue = selection.playableQueue

        VStack(alignment: .leading, spacing: 10) {
            if sizeCategory.isAccessibilityCategory {
                VStack(alignment: .leading, spacing: 8) {
                    headerLabels(selection: selection)
                    actionButtons(queue: queue)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    headerLabels(selection: selection)
                    Spacer(minLength: 8)
                    playTopButton(queue: queue)
                }
            }

            VStack(spacing: 2) {
                ForEach(Array(selection.rows.enumerated()), id: \.element.id) { index, row in
                    StatisticsTopTrackRow(
                        row: row,
                        queue: queue,
                        store: store,
                        player: player,
                        rowState: rowState
                    )
                    .transition(topRowTransition(index, reduceMotion: reduceMotion))
                }
            }

            if !sizeCategory.isAccessibilityCategory && items.count > 5 {
                showAllButton
            }
        }
        .padding(.top, 4)
    }

    private func headerLabels(selection: ResolvedTopTracksSelection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Топ \(selection.totalCount)")
                .rollingNumber()
                .font(.headline)
                .foregroundColor(palette.primaryText)
            Text(selection.availabilityLabel(isOnline: isOnline))
                .rollingNumber()
                .font(.caption)
                .foregroundColor(selection.availableCount == 0 ? .red : palette.secondaryText)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func actionButtons(queue: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            playTopButton(queue: queue)
            if items.count > 5 {
                showAllButton
            }
        }
    }

    private func playTopButton(queue: [Track]) -> some View {
        Button {
            guard let first = queue.first else { return }
            player.play(first, within: queue, using: store)
        } label: {
            Label("Слушать топ", systemImage: "play.fill")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule(style: .continuous)
                        .fill(queue.isEmpty ? Color.secondary.opacity(0.35) : libraryAccent)
                )
        }
        .buttonStyle(.plain)
        .disabled(queue.isEmpty)
        .accessibilityHint(
            queue.isEmpty
                ? "Нет доступных треков для воспроизведения"
                : "Создаёт новую очередь из \(StatisticsFormatting.tracksCount(queue.count))"
        )
    }

    private var showAllButton: some View {
        let title = showAll ? "Свернуть до 5" : "Показать все (\(items.count))"
        return Button {
            withMotion { showAll.toggle() }
        } label: {
            Crossfade(id: title, alignment: .leading) { Text(title) }
                .font(.subheadline.weight(.medium))
                .foregroundColor(libraryAccent)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}

@MainActor
private struct StatisticsTopTrackRow: View {
    let row: ResolvedTopTrack
    let queue: [Track]
    let store: LibraryStore
    let player: PlayerStore
    @ObservedObject var rowState: PlaybackRowState
    @Environment(\.colorScheme) private var scheme

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    private enum Status: Equatable { case blocked, loading, failed, playing, paused, idle }

    private func status(isCurrent: Bool, phase: PlaybackPhase) -> Status {
        if !row.isPlayable { return .blocked }
        guard isCurrent else { return .idle }
        switch phase {
        case .loading: return rowState.showsLoadingIndicator ? .loading : .idle
        case .failed: return .failed
        case .playing: return .playing
        case .paused: return .paused
        default: return .idle
        }
    }

    var body: some View {
        let track = row.track
        let isCurrent = track.map {
            rowState.currentID == $0.id && (rowState.currentServer == nil || rowState.currentServer == store.serverURL)
        } ?? false
        let phase = isCurrent ? rowState.phase : .idle
        let isPlaying = isCurrent && (phase == .playing || rowState.isPlaying)
        let status = status(isCurrent: isCurrent, phase: phase)

        Button {
            guard let track, row.isPlayable else { return }
            player.activate(track, within: queue, using: store)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    switch status {
                    case .blocked: Image(systemName: "slash.circle").transition(.glyph)
                    case .loading: ProgressView().scaleEffect(0.75).transition(.glyph)
                    case .failed: Image(systemName: "arrow.clockwise").transition(.glyph)
                    case .playing: Image(systemName: "waveform").transition(.glyph)
                    case .paused: Image(systemName: "pause").transition(.glyph)
                    case .idle: Image(systemName: "play").transition(.glyph)
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(
                    isCurrent ? libraryAccent : (palette.dark ? Color(red: 190/255, green: 191/255, blue: 196/255) : .secondary)
                )
                .frame(width: 22, alignment: .center)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track?.title ?? "Трек недоступен")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(isCurrent ? libraryAccent : palette.primaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        if let artist = track?.artist, !artist.isEmpty {
                            Text(artist)
                                .lineLimit(1)
                        }
                        if row.isOffline {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption2)
                                .accessibilityLabel("На устройстве")
                        }
                        if let issue = row.issue {
                            Text("· \(issue.label)")
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .foregroundColor(palette.secondaryText)
                }

                Spacer(minLength: 8)

                Text(StatisticsFormatting.compactDuration(row.item.seconds))
                    .rollingNumber()
                    .font(.caption.monospacedDigit())
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
            .frame(minHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? Color.primary.opacity(palette.dark ? 0.08 : 0.05) : .clear)
            )
            .motion(value: isCurrent)
            .motion(value: status)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -10)
        .disabled(!row.isPlayable)
        .opacity(row.isPlayable ? 1 : 0.52)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabelText(isPlaying: isPlaying))
    }

    private func accessibilityLabelText(isPlaying: Bool) -> String {
        let title = row.track?.title ?? "Трек недоступен"
        let artist = row.track?.artist ?? ""
        let duration = StatisticsFormatting.compactDuration(row.item.seconds)
        if !row.isPlayable {
            let reason = row.issue?.label ?? "Недоступен"
            return [title, artist, reason, duration].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let state = isPlaying ? "Воспроизводится" : "Воспроизвести"
        return [state, title, artist, duration].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: - Top Artists Section

@MainActor
struct StatisticsTopArtistsSection: View {
    let artists: [ListeningArtistItem]
    let unmatched: ListeningUnmatchedArtists?
    @Binding var showAll: Bool
    @ObservedObject var store: LibraryStore
    let onOpenArtist: (Track) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    private var visibleArtists: [ListeningArtistItem] {
        showAll ? artists : Array(artists.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Топ исполнителей")
                    .font(.headline)
                    .foregroundColor(palette.primaryText)
                Spacer()
                if artists.count > 5 {
                    let title = showAll ? "Свернуть" : "Все (\(artists.count))"
                    Button {
                        withMotion { showAll.toggle() }
                    } label: {
                        Crossfade(id: title, alignment: .trailing) { Text(title) }
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(libraryAccent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 2) {
                ForEach(Array(visibleArtists.enumerated()), id: \.element.id) { index, item in
                    let sampleTrack = item.sampleTrackID.flatMap { store.track(withID: $0) }
                    artistRow(rank: index + 1, item: item, sampleTrack: sampleTrack)
                        .transition(topRowTransition(index, reduceMotion: reduceMotion))
                }
            }

            if let unmatched = unmatched, unmatched.seconds > 0 || unmatched.count > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "questionmark.circle")
                        .font(.caption)
                        .foregroundColor(palette.secondaryText)
                    Text("Неопознанные записи: \(StatisticsFormatting.tracksCount(unmatched.trackCount))")
                        .font(.caption)
                        .foregroundColor(palette.secondaryText)
                    Spacer(minLength: 4)
                    Text(StatisticsFormatting.compactDuration(unmatched.seconds))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(palette.secondaryText)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func artistRow(rank: Int, item: ListeningArtistItem, sampleTrack: Track?) -> some View {
        let content = HStack(spacing: 12) {
            Text("\(rank)")
                .rollingNumber()
                .font(.caption.weight(.bold))
                .monospacedDigit()
                .foregroundColor(rank == 1 ? libraryAccent : palette.secondaryText)
                .frame(width: 22, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.artist)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(StatisticsFormatting.tracksCount(item.trackCount))
                    .rollingNumber()
                    .font(.caption)
                    .foregroundColor(palette.secondaryText)
            }
            Spacer(minLength: 8)
            Text(StatisticsFormatting.compactDuration(item.seconds))
                .rollingNumber()
                .font(.caption.monospacedDigit())
                .foregroundColor(palette.secondaryText)
            if sampleTrack != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(palette.secondaryText.opacity(0.65))
            }
        }
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        if let sampleTrack {
            Button {
                onOpenArtist(sampleTrack)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(rank). \(item.artist), \(StatisticsFormatting.tracksCount(item.trackCount)), \(StatisticsFormatting.compactDuration(item.seconds))")
            .accessibilityHint("Открыть страницу исполнителя")
        } else {
            content
                .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Hourly Activity Chart

struct StatisticsHourlySection: View {
    let hourly: [ListeningHour]
    let timezoneLabel: String
    @Binding var selectedHour: Int?

    @Environment(\.colorScheme) private var scheme

    private var palette: StatisticsPalette { StatisticsPalette(scheme: scheme) }

    var body: some View {
        let hours = Self.normalize(hourly)
        let peakItem = hours.max { a, b in
            if a.seconds != b.seconds { return a.seconds < b.seconds }
            return a.hour > b.hour
        } ?? ListeningHour(hour: 0, count: 0, seconds: 0)
        let peakSeconds = max(1, peakItem.seconds)
        let inspected: ListeningHour = {
            if let chosen = selectedHour, (0..<24).contains(chosen) {
                return hours[chosen]
            }
            return peakItem
        }()

        VStack(alignment: .leading, spacing: 10) {
            Text("Активность по часам")
                .font(.headline)
                .foregroundColor(palette.primaryText)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(StatisticsFormatting.hourRange(inspected.hour))
                        .rollingNumber()
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(palette.primaryText)
                    Spacer(minLength: 8)
                    Text("\(StatisticsFormatting.compactDuration(inspected.seconds)) · \(StatisticsFormatting.intervalsCount(inspected.count))")
                        .rollingNumber()
                        .font(.caption.monospacedDigit())
                        .foregroundColor(palette.secondaryText)
                }

                GeometryReader { geo in
                    let barAreaHeight = max(20, geo.size.height - 4)
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(hours) { item in
                            let ratio = CGFloat(item.seconds) / CGFloat(peakSeconds)
                            let barHeight = item.seconds > 0 ? max(4, barAreaHeight * ratio) : 2
                            let isInspected = item.hour == inspected.hour
                            let isPeak = item.hour == peakItem.hour && item.seconds > 0
                            Button {
                                selectedHour = item.hour
                            } label: {
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                        .fill(
                                            isInspected
                                                ? libraryAccent
                                                : (isPeak
                                                    ? libraryAccent.opacity(0.75)
                                                    : (item.seconds > 0
                                                        ? palette.primaryText.opacity(palette.dark ? 0.42 : 0.32)
                                                        : Color.primary.opacity(palette.dark ? 0.10 : 0.08)))
                                        )
                                        .frame(height: barHeight)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 88)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("График активности по часам")
                .accessibilityValue(
                    "\(StatisticsFormatting.hourRange(inspected.hour)), \(StatisticsFormatting.compactDuration(inspected.seconds)), \(StatisticsFormatting.intervalsCount(inspected.count))"
                )
                .accessibilityAdjustableAction { direction in
                    let current = selectedHour ?? peakItem.hour
                    switch direction {
                    case .increment:
                        selectedHour = min(23, current + 1)
                    case .decrement:
                        selectedHour = max(0, current - 1)
                    @unknown default:
                        break
                    }
                }

                HStack {
                    Text("00")
                    Spacer()
                    Text("06")
                    Spacer()
                    Text("12")
                    Spacer()
                    Text("18")
                    Spacer()
                    Text("23")
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(palette.secondaryText)
                .accessibilityHidden(true)

                Text("Способ подсчёта: по часу начала интервала (\(timezoneLabel)). Вся длительность относится к часу старта без разбивки на границе часов.")
                    .font(.caption2)
                    .foregroundColor(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .motion(AppMotion.fade, value: inspected.hour)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(palette.cardBorder, lineWidth: 1)
            )
        }
    }

    private static func normalize(_ hourly: [ListeningHour]) -> [ListeningHour] {
        var map: [Int: ListeningHour] = [:]
        map.reserveCapacity(24)
        for item in hourly where (0..<24).contains(item.hour) {
            map[item.hour] = item
        }
        return (0..<24).map { hour in
            map[hour] ?? ListeningHour(hour: hour, count: 0, seconds: 0)
        }
    }
}
