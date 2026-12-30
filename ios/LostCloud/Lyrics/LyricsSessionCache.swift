import Foundation

enum LyricsResult {
    case found(LyricsDocument), missing, failed
}

/// Keeps recently fetched lyrics and preferred provider choices in memory and on disk
/// so reopening lyrics (even after app restart or offline) is instantaneous.
@MainActor
final class LyricsSessionCache {
    static let shared = LyricsSessionCache()

    struct Entry {
        var results: [LyricsProvider: LyricsResult]
        var selected: LyricsProvider?
        var automatic: LyricsProvider?
        var automaticRank: Int
        var searchedPrimary: Bool
        var searchedAll: Bool
    }

    private struct PersistedKey: Equatable {
        let provider: LyricsProvider
        let document: LyricsDocument
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var lastPersisted: [String: PersistedKey] = [:]
    private let capacity = 24
    private let disk: LyricsDiskStore

    private init() {
        let folder = CacheStorage.applicationSupportDirectory(subpath: "LostCloudLyrics")
        disk = LyricsDiskStore(directory: folder, maxEntries: 200)
    }

    func loadEntry(for trackID: String) async -> Entry? {
        if let cached = entries[trackID] {
            promote(trackID)
            return cached
        }
        guard let saved = await disk.loadAsync(for: trackID),
              let provider = LyricsProvider(rawValue: saved.providerID) else { return nil }
        if let cached = entries[trackID] {
            promote(trackID)
            return cached
        }
        let hydrated = Entry(
            results: [provider: .found(saved.document)],
            selected: provider,
            automatic: provider,
            automaticRank: saved.document.qualityRank,
            searchedPrimary: true,
            searchedAll: false
        )
        remember(hydrated, for: trackID)
        lastPersisted[trackID] = PersistedKey(provider: provider, document: saved.document)
        return hydrated
    }

    private func promote(_ trackID: String) {
        order.removeAll { $0 == trackID }
        order.append(trackID)
    }

    private func remember(_ entry: Entry, for trackID: String) {
        entries[trackID] = entry
        promote(trackID)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
            lastPersisted.removeValue(forKey: evicted)
        }
    }

    func store(_ entry: Entry, for trackID: String) {
        remember(entry, for: trackID)
        guard let active = entry.selected ?? entry.automatic,
              case .found(let document) = entry.results[active] else { return }
        let key = PersistedKey(provider: active, document: document)
        guard lastPersisted[trackID] != key else { return }
        lastPersisted[trackID] = key
        disk.save(CachedTrackLyrics(providerID: active.rawValue, document: document, savedAt: Date()), for: trackID)
    }
}
