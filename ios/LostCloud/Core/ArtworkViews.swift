import SwiftUI
import UIKit

private struct ArtworkRequest: Hashable {
    let identity: String
    let local: URL?
    let remote: URL?
    let pixels: Int

    func sameSource(as other: ArtworkRequest) -> Bool {
        identity == other.identity && local == other.local && remote == other.remote
    }
}

private struct ArtworkImage<Placeholder: View>: View {
    let request: ArtworkRequest
    let placeholder: Placeholder
    @State private var displayed: (request: ArtworkRequest, image: UIImage)?

    var body: some View {
        Group {
            if let displayed, displayed.request.sameSource(as: request) {
                Image(uiImage: displayed.image).resizable().scaledToFill()
            } else if let image = request.local.flatMap({ ArtworkPipeline.cachedOrDiskThumbnail(for: $0, pixels: request.pixels) })
                        ?? request.remote.flatMap({ ArtworkPipeline.cachedOrDiskThumbnail(for: $0, pixels: request.pixels) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: request) {
            if request.local == nil && request.remote == nil {
                displayed = nil
                return
            }
            if let local = request.local, let image = ArtworkPipeline.cached(for: local, pixels: request.pixels) {
                if displayed?.request != request || displayed?.image !== image {
                    displayed = (request, image)
                }
                return
            }
            if request.local == nil, let remote = request.remote, let image = ArtworkPipeline.cached(for: remote, pixels: request.pixels) {
                if displayed?.request != request || displayed?.image !== image {
                    displayed = (request, image)
                }
                return
            }
            var image: UIImage?
            if let local = request.local {
                image = await ArtworkPipeline.shared.image(for: local, pixels: request.pixels)
            }
            if image == nil, !Task.isCancelled, let remote = request.remote {
                image = await ArtworkPipeline.shared.image(for: remote, pixels: request.pixels)
            }
            guard !Task.isCancelled else { return }
            if let image {
                displayed = (request, image)
            } else if displayed?.request.sameSource(as: request) == false {
                displayed = nil
            }
        }
    }
}

/// Stateless artwork view driven purely by resolved URLs (no ObservableObject overhead in scrolling lists).
struct DirectTrackArtwork: View, Equatable {
    let trackID: String
    let local: URL?
    let remote: URL?
    var size: CGFloat = 56
    var corner: CGFloat = 10
    var preferredPixels: Int? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trackID == rhs.trackID && lhs.local == rhs.local && lhs.remote == rhs.remote &&
            lhs.size == rhs.size && lhs.corner == rhs.corner && lhs.preferredPixels == rhs.preferredPixels
    }

    var body: some View {
        ArtworkImage(
            request: ArtworkRequest(
                identity: trackID,
                local: local,
                remote: remote,
                pixels: preferredPixels ?? (size <= 72 ? 192 : (size <= 160 ? 384 : 1024))
            ),
            placeholder:
                ZStack {
                    LinearGradient(
                        colors: [libraryAccent.opacity(0.65), Color(red: 0.20, green: 0.13, blue: 0.25)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.28, weight: .semibold))
                        .foregroundColor(.white.opacity(0.8))
                }
        )
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Convenience artwork view that resolves URLs without observing full LibraryStore or PlayerStore churn.
struct TrackArtwork: View {
    let track: Track
    let library: LibraryStore
    let player: PlayerStore
    var size: CGFloat = 56
    var corner: CGFloat = 10
    var preferredPixels: Int? = nil

    var body: some View {
        let urls = ArtworkLoader.urls(for: track, library: library, player: player)
        DirectTrackArtwork(
            trackID: track.id,
            local: urls.local,
            remote: urls.remote,
            size: size,
            corner: corner,
            preferredPixels: preferredPixels
        )
    }
}

struct ArtistAvatar: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        ArtworkImage(
            request: ArtworkRequest(
                identity: url?.absoluteString ?? "",
                local: url?.isFileURL == true ? url : nil,
                remote: url?.isFileURL == true ? nil : url,
                pixels: size <= 72 ? 192 : (size <= 160 ? 384 : 1024)
            ),
            placeholder:
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.42))
                        .foregroundColor(.secondary)
                }
        )
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
