import SwiftUI

struct PlayerAmbientBackground: View {
    let palette: ArtworkPalette?
    let scheme: ColorScheme
    let reduceMotion: Bool

    var body: some View {
        ZStack {
            if let palette {
                let colors = palette.ambientColors(for: scheme)
                let primaryOpacity: Double = scheme == .dark ? 0.78 : 0.18
                let secondaryOpacity: Double = scheme == .dark ? 0.46 : 0.11

                RadialGradient(
                    colors: [colors.primary.opacity(primaryOpacity), .clear],
                    center: UnitPoint(x: 0.5, y: 0.24),
                    startRadius: 20,
                    endRadius: 460
                )

                RadialGradient(
                    colors: [colors.secondary.opacity(secondaryOpacity), .clear],
                    center: UnitPoint(x: 0.22, y: 0.64),
                    startRadius: 10,
                    endRadius: 380
                )
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.40), value: palette)
    }
}

struct PlayerControlGlyph: View {
    let playing: Bool
    let loading: Bool
    let failed: Bool
    let showSpinner: Bool
    let glyphSize: CGFloat

    var body: some View {
        if failed {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: glyphSize * 0.90, weight: .semibold))
                .foregroundColor(libraryAccent)
        } else if loading {
            if showSpinner {
                ProgressView().progressViewStyle(.circular).tint(.secondary)
            } else {
                Color.clear
            }
        } else {
            PlayPauseGlyph(playing: playing)
                .frame(width: glyphSize, height: glyphSize)
        }
    }
}

struct MiniNeighborCard: View {
    let track: Track
    let artworkLocal: URL?
    let artworkRemote: URL?
    let playing: Bool
    let loading: Bool
    let failed: Bool
    let showSpinner: Bool
    let titleSize: CGFloat
    let artistSize: CGFloat
    let lineSpacing: CGFloat
    let playWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            DirectTrackArtwork(
                trackID: track.id,
                local: artworkLocal,
                remote: artworkRemote,
                size: 44,
                corner: 8
            )
            .equatable()
            .padding(.leading, 12)

            VStack(alignment: .leading, spacing: lineSpacing) {
                Text(track.title)
                    .font(.system(size: titleSize, weight: .bold))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: artistSize, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: -1)

            PlayerControlGlyph(
                playing: playing,
                loading: loading,
                failed: failed,
                showSpinner: showSpinner,
                glyphSize: 22
            )
            .frame(width: 60, height: 60)
            .frame(width: playWidth, height: 60, alignment: .trailing)
            .padding(.trailing, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Title and artist of the track that is arriving or leaving, laid out like the current ones.
struct NeighborCaption: View {
    let track: Track
    let titleSize: CGFloat
    let artistSize: CGFloat
    let lineLimit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PlayerMarqueeText(
                text: track.title,
                trackID: track.id,
                font: .system(size: titleSize, weight: .bold),
                active: false,
                lineLimitWhenStatic: lineLimit
            )
            Text(track.artist)
                .font(.system(size: artistSize, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Applies the full-screen horizontal fade mask strictly during active cover paging so
/// open/close springs never incur an offscreen Metal mask render pass.
struct OptionalCoverCurtainMask: ViewModifier {
    let active: Bool
    let center: CGFloat
    let coverWidth: CGFloat
    let fadeWidth: CGFloat
    let viewportWidth: CGFloat
    let strength: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if active && viewportWidth > 0 {
            let start = (center - coverWidth / 2) / viewportWidth
            let end = (center + coverWidth / 2) / viewportWidth
            let fade = fadeWidth / viewportWidth
            content.mask {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(1 - strength), location: max(0, start - fade)),
                        .init(color: .white.opacity(1 - strength * 0.75), location: start - fade * 0.58),
                        .init(color: .white, location: start),
                        .init(color: .white, location: end),
                        .init(color: .white.opacity(1 - strength * 0.75), location: end + fade * 0.58),
                        .init(color: .white.opacity(1 - strength), location: min(1, end + fade))
                    ],
                    startPoint: UnitPoint(x: 0, y: 0.5),
                    endPoint: UnitPoint(x: 1, y: 0.5)
                )
            }
        } else {
            content
        }
    }
}
