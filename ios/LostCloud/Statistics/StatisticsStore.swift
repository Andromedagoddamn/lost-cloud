import Foundation
import Network
import SwiftUI
import UIKit

func statisticsErrorMessage(_ error: Error) -> String {
    if error is DecodingError {
        return "Сервер вернул данные в неожиданном формате."
    }
    let description = localizedAPIError(error).trimmingCharacters(in: .whitespacesAndNewlines)
    return description.isEmpty ? "Неизвестная ошибка." : description
}

/// Shared visual palette for all Statistics views so light/dark tokens stay consistent.
struct StatisticsPalette: Equatable {
    let dark: Bool

    init(scheme: ColorScheme) {
        self.dark = scheme == .dark
    }

    var primaryText: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    var secondaryText: Color { dark ? Color(red: 176/255, green: 177/255, blue: 182/255) : .secondary }
    var cardBackground: Color {
        dark ? Color(red: 24/255, green: 24/255, blue: 27/255) : Color(uiColor: .secondarySystemGroupedBackground)
    }
    var cardBorder: Color {
        dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }
    var gridColor: Color { dark ? Color(red: 41/255, green: 41/255, blue: 45/255) : Color.primary.opacity(0.10) }
    var areaFill: Color { dark ? Color(red: 36/255, green: 36/255, blue: 40/255) : Color.primary.opacity(0.08) }
    var strokeColor: Color { dark ? Color(red: 240/255, green: 240/255, blue: 242/255) : .primary }
    var crosshairColor: Color { dark ? Color(red: 138/255, green: 139/255, blue: 144/255) : Color.secondary.opacity(0.6) }
    var tooltipFill: Color { dark ? Color(red: 18/255, green: 18/255, blue: 20/255) : Color(uiColor: .secondarySystemGroupedBackground) }
    var tooltipBorder: Color { dark ? Color(red: 51/255, green: 52/255, blue: 56/255) : Color.primary.opacity(0.12) }
    var previewPrimary: Color { dark ? Color(red: 245/255, green: 245/255, blue: 247/255) : Color(red: 20/255, green: 20/255, blue: 24/255) }
    var previewSecondary: Color { dark ? Color(red: 176/255, green: 177/255, blue: 184/255) : Color(red: 92/255, green: 94/255, blue: 102/255) }
    var previewTileFill: Color { dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04) }
}

/// Observes device network reachability so offline playback availability considers
/// local cached copies without waiting for a failed request.
@MainActor
final class StatisticsNetworkMonitor: ObservableObject {
    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "LostCloud.stats.network", qos: .utility)

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isOnline != online else { return }
                self.isOnline = online
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}

/// Actor-isolated disk + memory LRU cache so statistics I/O and JSON decoding never block `@MainActor`.
actor StatisticsDiskCache {
    static let shared = StatisticsDiskCache()

    private var memory: [StatisticsCacheKey: ListeningStatisticsResponse] = [:]
    private var memoryOrder: [StatisticsCacheKey] = []
    private let memoryCapacity = 32
    private let diskCapacity = 64
    private let folder: URL

    private init() {
        folder = CacheStorage.applicationSupportDirectory(subpath: "LostCloudStatsV2")
    }

    private func fileURL(for key: StatisticsCacheKey) -> URL {
        folder.appendingPathComponent(key.diskFilename)
    }

    private func promoteInMemory(_ key: StatisticsCacheKey, value: ListeningStatisticsResponse) {
        memory[key] = value
        memoryOrder.removeAll { $0 == key }
        memoryOrder.append(key)
        while memoryOrder.count > memoryCapacity {
            let evicted = memoryOrder.removeFirst()
            memory.removeValue(forKey: evicted)
        }
    }

    func load(for key: StatisticsCacheKey) -> ListeningStatisticsResponse? {
        if let hit = memory[key] {
            promoteInMemory(key, value: hit)
            return hit
        }
        let url = fileURL(for: key)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ListeningStatisticsResponse.self, from: data) else {
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        promoteInMemory(key, value: decoded)
        return decoded
    }

    func store(_ stats: ListeningStatisticsResponse, for key: StatisticsCacheKey) {
        promoteInMemory(key, value: stats)
        let url = fileURL(for: key)
        guard let data = try? JSONEncoder().encode(stats) else { return }
        try? CacheStorage.writeProtectedAtomic(data, to: url)
        trimDiskIfNeeded(keeping: url)
    }

    private func trimDiskIfNeeded(keeping protectedURL: URL) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles
        ), files.count > diskCapacity else { return }

        let sorted = files
            .filter { $0 != protectedURL }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                return d0 < d1
            }
        for file in sorted.prefix(files.count - diskCapacity) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Manages statistics state, stale-while-revalidate refreshes, and lazy additions computation.
@MainActor
final class StatisticsStore: ObservableObject {
    @Published private(set) var statistics: ListeningStatisticsResponse?
    @Published private(set) var allStatistics: ListeningStatisticsResponse?
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var loadedKey: StatisticsCacheKey?
    @Published private(set) var loadedAllKey: StatisticsCacheKey?
    /// `nil` until the first calculation finishes, so that "nothing yet" is never shown as "nothing at all".
    @Published private(set) var additions: [ListeningDay]?

    private var quickMemory: [StatisticsCacheKey: ListeningStatisticsResponse] = [:]
    private var activeRequestID = UUID()
    private var activeCompanionID = UUID()
    private var additionsSignature: String?
    private var additionsTask: Task<Void, Never>?

    deinit {
        additionsTask?.cancel()
    }

    func effectiveAllStatistics(for currentKey: StatisticsCacheKey, allKey: StatisticsCacheKey) -> ListeningStatisticsResponse? {
        if currentKey.selection == .rolling(.all), loadedKey == currentKey, let statistics {
            return statistics
        }
        if loadedAllKey == allKey {
            return allStatistics
        }
        return nil
    }

    func resetForServerChange() {
        activeRequestID = UUID()
        activeCompanionID = UUID()
        additionsTask?.cancel()
        additionsTask = nil
        additionsSignature = nil
        loadedKey = nil
        statistics = nil
        loading = false
        error = nil
        loadedAllKey = nil
        allStatistics = nil
        additions = nil
    }

    /// Hydrates cached data immediately and revalidates in the background when needed.
    func activate(
        key: StatisticsCacheKey,
        library: LibraryStore,
        listening: ListeningTracker
    ) async -> Bool {
        let companionAllKey = StatisticsCacheKey(server: key.server, selection: .rolling(.all), timeZoneID: key.timeZoneID)
        if loadedAllKey != companionAllKey {
            if let memAll = quickMemory[companionAllKey] {
                loadedAllKey = companionAllKey
                allStatistics = memAll
            } else if let diskAll = await StatisticsDiskCache.shared.load(for: companionAllKey) {
                guard !Task.isCancelled else { return false }
                quickMemory[companionAllKey] = diskAll
                loadedAllKey = companionAllKey
                allStatistics = diskAll
            } else {
                loadedAllKey = nil
                allStatistics = nil
            }
        }

        var hadCached = false
        var switchedData = false
        if loadedKey == key, statistics != nil {
            hadCached = true
        } else if let memHit = quickMemory[key] {
            loadedKey = key
            statistics = memHit
            error = nil
            hadCached = true
            switchedData = true
            if key.selection == .rolling(.all) {
                loadedAllKey = companionAllKey
                allStatistics = memHit
            }
        } else if let diskHit = await StatisticsDiskCache.shared.load(for: key) {
            guard !Task.isCancelled else { return false }
            quickMemory[key] = diskHit
            loadedKey = key
            statistics = diskHit
            error = nil
            hadCached = true
            switchedData = true
            if key.selection == .rolling(.all) {
                loadedAllKey = companionAllKey
                allStatistics = diskHit
            }
        } else {
            loadedKey = nil
            statistics = nil
            switchedData = true
        }

        let shouldRevalidate = !hadCached || key.selection.needsBackgroundRevalidation(timeZoneID: key.timeZoneID)
        if shouldRevalidate {
            let fetched = await flushAndFetch(
                key: key, library: library, listening: listening, showBlockingError: !hadCached
            )
            if fetched { switchedData = true }
        } else if needsLegacyAllCompanion(for: key, companionAllKey: companionAllKey) {
            await fetchAllCompanion(for: companionAllKey, library: library)
        }
        return switchedData
    }

    func refresh(
        key: StatisticsCacheKey,
        library: LibraryStore,
        listening: ListeningTracker
    ) async -> Bool {
        await flushAndFetch(key: key, library: library, listening: listening, showBlockingError: true)
    }

    func computeAdditionsIfNeeded(tracks: [Track], serverURL: URL, catalogRevision: UInt64) {
        let signature = "\(serverURL.absoluteString)|\(catalogRevision)"
        guard additionsSignature != signature else { return }
        additionsTask?.cancel()
        additionsTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                StatisticsAnalytics.buildAdditions(tracks)
            }
            let days = await withTaskCancellationHandler(
                operation: { await work.value },
                onCancel: { work.cancel() }
            )
            guard !Task.isCancelled, let self else { return }
            self.additionsSignature = signature
            self.additions = days
        }
    }

    private func needsLegacyAllCompanion(for key: StatisticsCacheKey, companionAllKey: StatisticsCacheKey) -> Bool {
        guard key.selection != .rolling(.all) else { return false }
        if statistics?.firstEventDate != nil { return false }
        return effectiveAllStatistics(for: key, allKey: companionAllKey) == nil
    }

    /// Sending the queued listens can take a while, so the indicator covers that wait as well.
    private func flushAndFetch(
        key: StatisticsCacheKey,
        library: LibraryStore,
        listening: ListeningTracker,
        showBlockingError: Bool
    ) async -> Bool {
        let requestID = UUID()
        activeRequestID = requestID
        loading = true
        await listening.flush()
        guard activeRequestID == requestID else { return false }
        guard !Task.isCancelled else {
            loading = false
            return false
        }
        return await fetch(key: key, library: library, showBlockingError: showBlockingError)
    }

    private func fetch(
        key: StatisticsCacheKey,
        library: LibraryStore,
        showBlockingError: Bool
    ) async -> Bool {
        let currentID = UUID()
        activeRequestID = currentID
        loading = true
        if showBlockingError { error = nil }
        defer {
            if activeRequestID == currentID { loading = false }
        }

        let companionKey = StatisticsCacheKey(server: key.server, selection: .rolling(.all), timeZoneID: key.timeZoneID)

        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let response: ListeningStatisticsResponse = try await library.request(path)
            guard activeRequestID == currentID, !Task.isCancelled, library.serverURL == key.server else {
                return false
            }
            if response.matches(key.selection) {
                quickMemory[key] = response
                await StatisticsDiskCache.shared.store(response, for: key)
            }
            loadedKey = key
            statistics = response
            error = nil
            if key.selection == .rolling(.all) {
                loadedAllKey = companionKey
                allStatistics = response
            } else if response.firstEventDate == nil && effectiveAllStatistics(for: key, allKey: companionKey) == nil {
                // Only hit `days=all` on legacy servers that omit `first_event_date`.
                await fetchAllCompanion(for: companionKey, library: library)
            }
            return true
        } catch {
            guard activeRequestID == currentID, !isCancellationError(error), !Task.isCancelled, library.serverURL == key.server else {
                return false
            }
            if loadedKey != key {
                statistics = nil
            }
            if showBlockingError || statistics == nil {
                self.error = "Не удалось загрузить статистику: \(statisticsErrorMessage(error))"
            }
            return false
        }
    }

    private func fetchAllCompanion(for key: StatisticsCacheKey, library: LibraryStore) async {
        let id = UUID()
        activeCompanionID = id
        do {
            let path = key.selection.requestPath(timeZoneID: key.timeZoneID)
            let response: ListeningStatisticsResponse = try await library.request(path)
            guard activeCompanionID == id, !Task.isCancelled, library.serverURL == key.server else {
                return
            }
            quickMemory[key] = response
            await StatisticsDiskCache.shared.store(response, for: key)
            loadedAllKey = key
            allStatistics = response
        } catch {
            // Companion fetch is optional (used only to compute available months on legacy servers).
        }
    }
}
