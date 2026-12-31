import AVFoundation
import Combine
import Foundation

/// Isolated offline audio cache & manual download manager.
/// Publishes download/cache changes independently of `PlayerStore` so background
/// auto-caching does not re-render Now Playing, Queue, or Lyrics.
@MainActor
final class OfflineAudioStore: ObservableObject {
    struct Entry: Codable, Sendable {
        let id: String
        let audioFile: String
        let artworkFile: String?
        let track: Track?
        var automatic: Bool? = nil
    }

    enum OfflineError: LocalizedError {
        case badResponse(Int?)
        case emptyFile
        case unsupportedAudio

        var errorDescription: String? {
            switch self {
            case .badResponse(let status):
                return status.map { "сервер ответил HTTP \($0)" } ?? "некорректный ответ сервера"
            case .emptyFile:
                return "пустой аудиофайл"
            case .unsupportedAudio:
                return "формат аудио не поддерживается устройством"
            }
        }
    }

    private struct DownloadJob {
        let id: UUID
        let task: Task<Void, Never>
    }

    private struct ScannedIndex: Sendable {
        let entries: [String: Entry]
        let audioURLs: [String: URL]
        let artworkURLs: [String: URL]
        let lyricsURLs: [String: URL]
        let automaticSizes: [String: Int64]
        let lastUse: [String: Date]
    }

    static let audioLimit: Int64 = 2 * 1024 * 1024 * 1024

    @Published private(set) var offlineIDs: Set<String> = []
    @Published private(set) var offlineTracks: [Track] = []
    @Published private(set) var downloadingIDs: Set<String> = []
    @Published private(set) var automaticBytes: Int64 = 0

    private var entries: [String: Entry] = [:]
    private var audioURLs: [String: URL] = [:]
    private var artworkURLs: [String: URL] = [:]
    private var lyricsURLs: [String: URL] = [:]
    private var automaticSizes: [String: Int64] = [:]
    private var lastUse: [String: Date] = [:]
    private var downloads: [String: DownloadJob] = [:]
    private(set) var pinnedStreams: [String: AudioStream] = [:]
    private(set) var pendingPins: Set<String> = []

    private(set) var serverURL: URL
    private var offlineDirectory: URL
    private var loadTask: Task<Void, Never>?
    private let ioQueue = DispatchQueue(label: "LostCloud.offline.io", qos: .utility)

    var onStateSync: ((Set<String>, Set<String>) -> Void)?
    var onTrackBecameOffline: ((String) -> Void)?
    var onTrackRemoved: ((String) -> Void)?
    var onError: ((String?) -> Void)?
    var protectedTrackIDs: (() -> Set<String>)?

    init(server: URL) {
        let defaults = UserDefaults.standard
        let key = "lostcloud.offline.originalServer"
        if defaults.string(forKey: key) == nil {
            defaults.set(server.absoluteString, forKey: key)
        }
        serverURL = server
        offlineDirectory = Self.directory(for: server)
        loadIndex()
    }

    deinit {
        loadTask?.cancel()
        for job in downloads.values { job.task.cancel() }
    }

    func reset(for server: URL) {
        loadTask?.cancel()
        for job in downloads.values { job.task.cancel() }
        LyricsSessionCache.shared.cancelAllPrefetches()
        downloads.removeAll()
        pinnedStreams.removeAll()
        pendingPins.removeAll()
        entries.removeAll()
        audioURLs.removeAll()
        artworkURLs.removeAll()
        lyricsURLs.removeAll()
        automaticSizes.removeAll()
        lastUse.removeAll()
        offlineIDs.removeAll()
        offlineTracks.removeAll()
        downloadingIDs.removeAll()
        automaticBytes = 0
        serverURL = server
        offlineDirectory = Self.directory(for: server)
        notifyRowState()
        loadIndex()
    }

    func awaitIndexLoad() async {
        await loadTask?.value
    }

    func isOffline(_ track: Track) -> Bool { offlineIDs.contains(track.id) }
    func isOffline(id: String) -> Bool { offlineIDs.contains(id) }
    func isDownloading(id: String) -> Bool { downloads[id] != nil || downloadingIDs.contains(id) }
    func isAutomatic(_ track: Track) -> Bool { automaticSizes[track.id] != nil }
    func offlineArtworkURL(for track: Track) -> URL? { artworkURLs[track.id] }
    func offlineAudioURL(for id: String) -> URL? { audioURLs[id] }
    func offlineLyricsURL(for id: String) -> URL? { lyricsURLs[id] }

    func saveOfflineLyrics(_ lyrics: CachedTrackLyrics, for trackID: String, expectedServer: URL? = nil) {
        if let expectedServer, serverURL != expectedServer { return }
        guard isOffline(id: trackID), !lyrics.document.lines.isEmpty else { return }
        let folder = offlineDirectory.appendingPathComponent(Self.fileKey(trackID), isDirectory: true)
        let url = folder.appendingPathComponent("lyrics.json")
        lyricsURLs[trackID] = url
        ioQueue.async {
            guard FileManager.default.fileExists(atPath: folder.path) else { return }
            _ = LyricsDiskStore.write(lyrics, to: url)
        }
    }

    func ensureLyrics(for track: Track) {
        guard isOffline(track), lyricsURLs[track.id] == nil else { return }
        let targetServer = serverURL
        let trackID = track.id
        LyricsSessionCache.shared.prefetch(for: track, hasOfflineLyrics: false) { [weak self] saved in
            self?.saveOfflineLyrics(saved, for: trackID, expectedServer: targetServer)
        }
    }

    func touchAutomaticUse(trackID: String, audioURL: URL) {
        guard automaticSizes[trackID] != nil else { return }
        lastUse[trackID] = Date()
        let folderPath = audioURL.deletingLastPathComponent().path
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folderPath)
        }
    }

    func registerPinnedStream(_ stream: AudioStream, for trackID: String) {
        pinnedStreams[trackID] = stream
        pendingPins.insert(trackID)
        downloadingIDs.insert(trackID)
        notifyRowState()
    }

    func clearPinnedStreamIfMatching(_ stream: AudioStream, for trackID: String) -> Bool {
        guard pinnedStreams[trackID] === stream else { return false }
        pinnedStreams.removeValue(forKey: trackID)
        return true
    }

    func requestPinWhileDownloading(_ trackID: String) async -> Bool {
        guard let job = downloads[trackID] else { return false }
        pendingPins.insert(trackID)
        downloadingIDs.insert(trackID)
        notifyRowState()
        await job.task.value
        return true
    }

    func cancelDownload(_ track: Track) {
        if cancelDownload(for: track.id) { notifyRowState() }
    }

    private func cancelDownload(for id: String) -> Bool {
        downloads.removeValue(forKey: id)?.task.cancel()
        LyricsSessionCache.shared.cancelPrefetch(for: id)
        pinnedStreams.removeValue(forKey: id)
        pendingPins.remove(id)
        return downloadingIDs.remove(id) != nil
    }

    func save(
        _ track: Track,
        endpoint: URL,
        server: URL,
        received: (URL, HTTPURLResponse)?,
        automaticOverride: Bool? = nil
    ) async {
        defer { if let received { try? FileManager.default.removeItem(at: received.0) } }
        if isOffline(track) || serverURL != server { return }
        if let job = downloads[track.id] {
            await job.task.value
            return
        }
        let automatic = automaticOverride ?? (received != nil)
        if !automatic { onError?(nil) }

        let jobID = UUID()
        let source = Self.audioURL(track.id, endpoint: endpoint)
        let cover = APIQueryBuilder.resolveRemoteURL(track.artworkURL, relativeTo: server)
        let directory = offlineDirectory
        let id = track.id
        let showSpinner = !automatic || pendingPins.contains(id)
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LostCloud-download-\(UUID().uuidString)", isDirectory: true
        )

        let task = Task { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stage)
                if let self, self.downloads[id]?.id == jobID {
                    self.pendingPins.remove(id)
                    self.downloads.removeValue(forKey: id)
                    if self.downloadingIDs.remove(id) != nil { self.notifyRowState() }
                }
            }
            do {
                await self?.loadTask?.value
                try Task.checkCancellation()
                if self?.isOffline(track) == true {
                    if !automatic || self?.pendingPins.contains(id) == true { self?.pin(track) }
                    self?.ensureLyrics(for: track)
                    return
                }
                var entry = try await Self.prepareDownload(
                    track: track, source: source, cover: cover, stage: stage, received: received
                )
                try Task.checkCancellation()
                guard let self, self.downloads[id]?.id == jobID else { return }

                let destination = directory.appendingPathComponent(Self.fileKey(id), isDirectory: true)
                let markAutomatic = automatic && !self.pendingPins.contains(id)
                let limit = Self.audioLimit
                let committed: (size: Int64, audioURL: URL, artworkURL: URL?) = try await Task.detached(priority: .utility) { [entry] in
                    let stagedAudio = stage.appendingPathComponent(entry.audioFile)
                    let size = Int64(Self.fileSize(stagedAudio))
                    if markAutomatic {
                        guard size <= limit else { throw CancellationError() }
                        var autoEntry = entry
                        autoEntry.automatic = true
                        try JSONEncoder().encode(autoEntry).write(
                            to: stage.appendingPathComponent("manifest.json"), options: .atomic
                        )
                    }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.moveItem(at: stage, to: destination)
                    return (size, destination.appendingPathComponent(entry.audioFile), Self.cachedArtworkURL(entry, folder: destination))
                }.value

                try Task.checkCancellation()
                guard self.downloads[id]?.id == jobID else { return }
                if markAutomatic { entry.automatic = true }
                self.entries[id] = entry
                self.audioURLs[id] = committed.audioURL
                self.artworkURLs[id] = committed.artworkURL
                if entry.automatic == true {
                    self.automaticSizes[id] = committed.size
                    self.lastUse[id] = Date()
                    if self.pendingPins.contains(id) { self.pin(track) }
                    self.trimAutomatic(keeping: id)
                }
                self.offlineIDs.insert(id)
                self.updateOfflineTracks()
                self.notifyRowState()
                self.onTrackBecameOffline?(id)
                self.ensureLyrics(for: track)
            } catch is CancellationError {
                // Cancelling a download is not an error.
            } catch {
                guard let self, self.downloads[id]?.id == jobID, !Task.isCancelled else { return }
                if automatic && !self.pendingPins.contains(id) { return }
                self.onError?("Не удалось сохранить трек: \(error.localizedDescription)")
            }
        }
        downloads[track.id] = DownloadJob(id: jobID, task: task)
        if showSpinner {
            downloadingIDs.insert(track.id)
            notifyRowState()
        }
        await task.value
    }

    func pin(_ track: Track) {
        ensureLyrics(for: track)
        guard var entry = entries[track.id], entry.automatic == true else { return }
        entry.automatic = nil
        entries[track.id] = entry
        automaticSizes.removeValue(forKey: track.id)
        lastUse.removeValue(forKey: track.id)
        automaticBytes = automaticSizes.values.reduce(0, +)
        let manifestURL = offlineDirectory
            .appendingPathComponent(Self.fileKey(track.id), isDirectory: true)
            .appendingPathComponent("manifest.json")
        ioQueue.async {
            if let data = try? JSONEncoder().encode(entry) {
                try? CacheStorage.writeProtectedAtomic(data, to: manifestURL)
            }
        }
    }

    /// Both save and loadIndex publish the sorted tracks and row state once after trimming.
    private func trimAutomatic(keeping id: String?) {
        var total = automaticSizes.values.reduce(0, +)
        if total > Self.audioLimit {
            var protectedIDs = protectedTrackIDs?() ?? []
            if let id { protectedIDs.insert(id) }
            var remainingIDs = offlineIDs
            for (key, _) in lastUse.sorted(by: { $0.value < $1.value }) where !protectedIDs.contains(key) {
                guard let size = automaticSizes[key], let track = entries[key]?.track else { continue }
                removeOfflineEntry(track)
                remainingIDs.remove(key)
                total -= size
                if total <= Self.audioLimit { break }
            }
            if remainingIDs != offlineIDs { offlineIDs = remainingIDs }
        }
        automaticBytes = total
    }

    func clearAutomatic(protecting activeTrackID: String?) {
        let protected = activeTrackID.map { Set([$0]) } ?? []
        let targets = Array(automaticSizes.keys).filter { !protected.contains($0) }
        guard !targets.isEmpty else { return }

        var foldersToDelete: [URL] = []
        for id in targets {
            LyricsSessionCache.shared.cancelPrefetch(for: id)
            foldersToDelete.append(offlineDirectory.appendingPathComponent(Self.fileKey(id), isDirectory: true))
            automaticSizes.removeValue(forKey: id)
            lastUse.removeValue(forKey: id)
            entries.removeValue(forKey: id)
            audioURLs.removeValue(forKey: id)
            artworkURLs.removeValue(forKey: id)
            lyricsURLs.removeValue(forKey: id)
            onTrackRemoved?(id)
        }
        automaticBytes = automaticSizes.values.reduce(0, +)
        offlineIDs = Set(entries.keys)
        updateOfflineTracks()
        notifyRowState()

        ioQueue.async {
            for folder in foldersToDelete {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    func removeOffline(_ track: Track) {
        let bytes = automaticSizes[track.id]
        removeOfflineEntry(track)
        if let bytes { automaticBytes = max(0, automaticBytes - bytes) }
        offlineIDs.remove(track.id)
        updateOfflineTracks()
        notifyRowState()
    }

    private func removeOfflineEntry(_ track: Track) {
        _ = cancelDownload(for: track.id)
        onTrackRemoved?(track.id)
        let directory = offlineDirectory.appendingPathComponent(Self.fileKey(track.id), isDirectory: true)
        automaticSizes.removeValue(forKey: track.id)
        lastUse.removeValue(forKey: track.id)
        entries.removeValue(forKey: track.id)
        audioURLs.removeValue(forKey: track.id)
        artworkURLs.removeValue(forKey: track.id)
        lyricsURLs.removeValue(forKey: track.id)
        onError?(nil)

        ioQueue.async {
            if FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }

    // MARK: - Index Loading & File Helpers

    private func loadIndex() {
        loadTask?.cancel()
        let directory = offlineDirectory
        let targetServer = serverURL
        loadTask = Task { [weak self] in
            let scanned: ScannedIndex? = await Task.detached(priority: .userInitiated) {
                let manager = FileManager.default
                do {
                    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                    var dir = directory
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try? dir.setResourceValues(values)
                    let folders = try manager.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
                    )
                    var entries: [String: Entry] = [:]
                    var audioURLs: [String: URL] = [:]
                    var artworkURLs: [String: URL] = [:]
                    var lyricsURLs: [String: URL] = [:]
                    var autoSizes: [String: Int64] = [:]
                    var used: [String: Date] = [:]
                    let decoder = JSONDecoder()
                    for folder in folders where !folder.lastPathComponent.hasPrefix(".") {
                        if Task.isCancelled { return nil }
                        let manifest = folder.appendingPathComponent("manifest.json")
                        guard let data = try? Data(contentsOf: manifest),
                              let entry = try? decoder.decode(Entry.self, from: data),
                              folder.lastPathComponent == Self.fileKey(entry.id),
                              entry.track.map({ $0.id == entry.id }) ?? true,
                              Self.safeFilename(entry.audioFile, prefix: "audio"),
                              entry.artworkFile.map({ Self.safeFilename($0, prefix: "artwork") }) ?? true else { continue }
                        let audioURL = folder.appendingPathComponent(entry.audioFile)
                        let audioSize = Self.fileSize(audioURL)
                        guard audioSize > 0 else { continue }
                        if entry.automatic == true {
                            autoSizes[entry.id] = Int64(audioSize)
                            used[entry.id] = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                        }
                        entries[entry.id] = entry
                        audioURLs[entry.id] = audioURL
                        artworkURLs[entry.id] = Self.cachedArtworkURL(entry, folder: folder)
                        let lyricsFile = folder.appendingPathComponent("lyrics.json")
                        if Self.fileSize(lyricsFile) > 0 {
                            lyricsURLs[entry.id] = lyricsFile
                        }
                    }
                    return ScannedIndex(
                        entries: entries,
                        audioURLs: audioURLs,
                        artworkURLs: artworkURLs,
                        lyricsURLs: lyricsURLs,
                        automaticSizes: autoSizes,
                        lastUse: used
                    )
                } catch {
                    return nil
                }
            }.value

            guard !Task.isCancelled, let self, self.serverURL == targetServer, let scanned else { return }
            for (id, entry) in scanned.entries where self.entries[id] == nil {
                self.entries[id] = entry
                if let audio = scanned.audioURLs[id] { self.audioURLs[id] = audio }
                if let art = scanned.artworkURLs[id] { self.artworkURLs[id] = art }
                if let lyrics = scanned.lyricsURLs[id] { self.lyricsURLs[id] = lyrics }
                if let sz = scanned.automaticSizes[id] { self.automaticSizes[id] = sz }
                if let dt = scanned.lastUse[id] { self.lastUse[id] = dt }
            }
            self.trimAutomatic(keeping: nil)
            self.offlineIDs = Set(self.entries.keys)
            self.updateOfflineTracks()
            self.notifyRowState()
        }
    }

    private func updateOfflineTracks() {
        offlineTracks = entries.values.compactMap(\.track).sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private func notifyRowState() {
        onStateSync?(offlineIDs, downloadingIDs)
    }

    private static func directory(for server: URL) -> URL {
        let base = CacheStorage.applicationSupportDirectory(excludeFromBackup: true)
        if UserDefaults.standard.string(forKey: "lostcloud.offline.originalServer") == server.absoluteString {
            return base.appendingPathComponent("LostCloudOffline", isDirectory: true)
        }
        return base.appendingPathComponent("LostCloudOffline-" + fileKey(server.absoluteString), isDirectory: true)
    }

    /// Runs all download staging, audio validation, artwork save, and file protection strictly off `@MainActor`.
    nonisolated private static func prepareDownload(
        track: Track,
        source: URL,
        cover: URL?,
        stage: URL,
        received: (URL, HTTPURLResponse)?
    ) async throws -> Entry {
        let manager = FileManager.default
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        let temporary: URL
        let response: URLResponse
        if let received {
            (temporary, response) = received
        } else {
            (temporary, response) = try await URLSession.shared.download(from: source)
            guard goodResponse(response) else {
                throw OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode)
            }
        }
        try Task.checkCancellation()
        guard fileSize(temporary) > 0 else { throw OfflineError.emptyFile }
        let suffix = audioExtension(response)
        let audioFile = suffix.isEmpty ? "audio" : "audio.\(suffix)"
        let audio = stage.appendingPathComponent(audioFile)
        try manager.moveItem(at: temporary, to: audio)
        let asset = AVURLAsset(url: audio)
        guard try await asset.load(.isPlayable) else { throw OfflineError.unsupportedAudio }
        try Task.checkCancellation()

        var coverFile: String?
        if let cover, let bytes = await ArtworkLoader.bytes(for: cover, localOnly: received != nil),
           bytes.count <= 8_000_000 {
            do {
                try bytes.write(to: stage.appendingPathComponent("artwork"), options: .atomic)
                coverFile = "artwork"
            } catch { /* Audio remains usable without cover art. */ }
        }
        try Task.checkCancellation()
        let entry = Entry(id: track.id, audioFile: audioFile, artworkFile: coverFile, track: track)
        try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: stage.path)
        for file in try manager.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil) {
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        }
        return entry
    }

    nonisolated static func fileKey(_ id: String) -> String {
        CacheStorage.sha256Hex(id)
    }

    nonisolated static func safeFilename(_ filename: String, prefix: String) -> Bool {
        !filename.isEmpty && (filename == prefix || filename.hasPrefix(prefix + ".")) &&
            filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\")) == nil &&
            filename != "." && filename != ".."
    }

    nonisolated static func fileSize(_ url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    nonisolated static func cachedArtworkURL(_ entry: Entry, folder: URL) -> URL? {
        guard let filename = entry.artworkFile else { return nil }
        let file = folder.appendingPathComponent(filename)
        guard fileSize(file) > 0, var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = UUID().uuidString
        return components.url
    }

    nonisolated static func goodResponse(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    nonisolated static func audioExtension(_ response: URLResponse) -> String {
        let nameExtension = (response.suggestedFilename as NSString?)?.pathExtension.lowercased() ?? ""
        let allowed = ["mp3", "m4a", "m4b", "mp4", "aac", "wav", "wave", "aif", "aiff", "caf", "flac", "ogg", "opus", "webm"]
        if allowed.contains(nameExtension) { return nameExtension }
        switch response.mimeType?.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "video/mp4": return "mp4"
        case "audio/aac", "audio/aacp": return "aac"
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/x-caf": return "caf"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/webm", "video/webm": return "webm"
        default: return ""
        }
    }

    nonisolated static func audioURL(_ id: String, endpoint: URL) -> URL {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return endpoint }
        let encodedID = APIQueryBuilder.encodePathSegment(id) ?? ""
        components.percentEncodedPath = "/" + components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + encodedID
        return components.url ?? endpoint
    }
}
