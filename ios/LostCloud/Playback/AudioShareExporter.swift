import AVFoundation
import Foundation

/// Exports shareable audio files strictly off `@MainActor` without modifying the offline library.
enum AudioShareExporter {
    static func export(
        track: Track,
        localAudioURL: URL?,
        audioEndpoint: URL
    ) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LostCloud-share-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let source: URL
            let fileExtension: String
            let shouldMove: Bool
            if let localAudioURL {
                source = localAudioURL
                fileExtension = localAudioURL.pathExtension
                shouldMove = false
            } else {
                let (temporary, response) = try await URLSession.shared.download(
                    from: OfflineAudioStore.audioURL(track.id, endpoint: audioEndpoint)
                )
                guard OfflineAudioStore.goodResponse(response) else {
                    try? FileManager.default.removeItem(at: temporary)
                    throw OfflineAudioStore.OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode)
                }
                guard OfflineAudioStore.fileSize(temporary) > 0 else {
                    try? FileManager.default.removeItem(at: temporary)
                    throw OfflineAudioStore.OfflineError.emptyFile
                }
                source = temporary
                fileExtension = OfflineAudioStore.audioExtension(response)
                shouldMove = true
            }

            try Task.checkCancellation()
            let safeName = String((track.artist + " - " + track.title).map { "/\\:\n\r".contains($0) ? "_" : $0 }.prefix(120))
            let base = safeName.isEmpty ? "LostCloud" : safeName
            let destination = directory
                .appendingPathComponent(base)
                .appendingPathExtension(fileExtension.isEmpty ? "audio" : fileExtension)

            try await Task.detached(priority: .userInitiated) {
                let manager = FileManager.default
                if shouldMove {
                    try manager.moveItem(at: source, to: destination)
                } else {
                    try manager.copyItem(at: source, to: destination)
                }
            }.value

            guard try await AVURLAsset(url: destination).load(.isPlayable) else {
                throw OfflineAudioStore.OfflineError.unsupportedAudio
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func removeExportedDirectories(for files: [URL]) {
        guard !files.isEmpty else { return }
        let dirs = Set(files.map { $0.deletingLastPathComponent() })
        DispatchQueue.global(qos: .utility).async {
            for dir in dirs {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }
}
