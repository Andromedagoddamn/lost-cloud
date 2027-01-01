import CoreImage
import SwiftUI
import UIKit

/// Pre-blurs and color-boosts 192 px lyrics thumbnails once off-main on GPU
/// so the ambient backdrop drifts at 120 FPS without a live full-screen Gaussian blur.
private enum LyricsBackdropBlur {
    private static let cache = MemoryLRU<String, UIImage>(maxEntries: 8)
    private static let context = CIContext(options: [.useSoftwareRenderer: false])
    private static let blurRadius: Double = 16.0

    static func cached(for key: String) -> UIImage? {
        cache.get(key)
    }

    static func render(_ source: UIImage, cacheKey: String) -> UIImage? {
        if let hit = cache.get(cacheKey) { return hit }
        guard let cgSource = source.cgImage else { return nil }
        let input = CIImage(cgImage: cgSource)
        let extent = input.extent
        guard !extent.isEmpty else { return nil }

        var current = input
        if let colorFilter = CIFilter(name: "CIColorControls") {
            colorFilter.setValue(current, forKey: kCIInputImageKey)
            colorFilter.setValue(1.45, forKey: kCIInputSaturationKey)
            colorFilter.setValue(1.06, forKey: kCIInputContrastKey)
            if let adjusted = colorFilter.outputImage {
                current = adjusted
            }
        }

        let clamped = current.clampedToExtent()
        guard let blurFilter = CIFilter(name: "CIGaussianBlur") else { return nil }
        blurFilter.setValue(clamped, forKey: kCIInputImageKey)
        blurFilter.setValue(blurRadius, forKey: kCIInputRadiusKey)
        guard let blurred = blurFilter.outputImage?.cropped(to: extent),
              let cgOutput = context.createCGImage(blurred, from: extent) else {
            return nil
        }

        let result = UIImage(cgImage: cgOutput)
        cache.set(result, for: cacheKey, cost: 1)
        return result
    }
}

struct LyricsBackdrop: View {
    let trackID: String
    let localURL: URL?
    let remoteURL: URL?
    let isPlaying: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loadedImage: UIImage?
    @State private var loadedTrackID: String?
    @State private var drift = false

    private var artworkImage: UIImage? {
        if loadedTrackID == trackID, let loadedImage { return loadedImage }
        return LyricsBackdropBlur.cached(for: loadTaskKey)
    }

    private var loadTaskKey: String {
        "\(trackID)|\(localURL?.path ?? "")|\(remoteURL?.absoluteString ?? "")"
    }

    var body: some View {
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.09, blue: 0.12),
                        Color(red: 0.08, green: 0.08, blue: 0.13),
                        Color(white: 0.04)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if let image = artworkImage {
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill()
                            .frame(width: side * 1.35, height: side * 1.35)
                            .id(trackID)
                            .transition(.opacity)

                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .scaledToFill()
                            .frame(width: side * 1.15, height: side * 1.15)
                            .rotationEffect(.degrees(-150))
                            .opacity(0.45)
                            .blendMode(.plusLighter)
                            .id("layer2-\(trackID)")
                            .transition(.opacity)
                    }
                    .scaleEffect(drift ? 1.12 : 1.02)
                    .rotationEffect(.degrees(drift ? 9 : -5))
                    .offset(x: drift ? 22 : -18, y: drift ? -24 : 18)
                    .transition(.opacity)
                }

                // Scrim guarantees effortless legibility even on pure-white album artwork.
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.44), location: 0.0),
                        .init(color: Color.black.opacity(0.52), location: 0.45),
                        .init(color: Color.black.opacity(0.70), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                RadialGradient(
                    colors: [Color.clear, Color.black.opacity(0.32)],
                    center: .center,
                    startRadius: side * 0.18,
                    endRadius: side * 0.78
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.55), value: trackID)
        .onAppear { updateDrift() }
        .onChange(of: isPlaying) { _ in updateDrift() }
        .onChange(of: reduceMotion) { _ in updateDrift() }
        .task(id: loadTaskKey) {
            let key = loadTaskKey
            if let blurred = LyricsBackdropBlur.cached(for: key) {
                loadedImage = blurred
                loadedTrackID = trackID
                return
            }
            let source: UIImage?
            if let cached = ArtworkLoader.cachedImage(local: localURL, remote: remoteURL, pixels: 192) {
                source = cached
            } else {
                source = await ArtworkLoader.image(local: localURL, remote: remoteURL, pixels: 192)
            }
            guard !Task.isCancelled, let source else { return }
            let blurred = await Task.detached(priority: .userInitiated) {
                LyricsBackdropBlur.render(source, cacheKey: key)
            }.value
            guard !Task.isCancelled, let blurred else { return }
            withMotion(.easeInOut(duration: 0.55)) {
                loadedImage = blurred
                loadedTrackID = trackID
            }
        }
    }

    private func updateDrift() {
        guard !reduceMotion else {
            withAnimation(nil) {
                drift = false
            }
            return
        }
        if isPlaying {
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) {
                drift = true
            }
        } else {
            withAnimation(.easeOut(duration: 1.2)) {
                drift = false
            }
        }
    }
}
