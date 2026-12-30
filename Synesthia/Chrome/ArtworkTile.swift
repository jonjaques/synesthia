import SwiftUI

/// The square at the leading edge of the pod.
///
/// Real cover art when there is any: that of a file, and that of a Player that is connected and hands
/// it over. When there isn't — which is so for every Player in the Mac App Store build, and for
/// Spotify in every build that ships — this is a gradient sampled
/// from the current visualizer's palette at an offset derived from the album
/// name, with the reporting player's icon in the corner.
///
/// That is a design decision, not a placeholder. Nobody puts image bytes in a
/// distributed notification, so the alternative was either a grey square with a
/// music note in it, or a network round-trip per track to look art up. The tile
/// costs nothing, is stable per record (so it reads as *this album's* colour
/// rather than noise), sits in the same palette as the canvas, and the player
/// icon answers the question the artwork would have: where is this coming from?
struct ArtworkTile: View {
    let info: NowPlayingInfo
    let palette: PaletteSwatch
    let size: CGFloat
    let cornerRadius: CGFloat

    /// The corner icon, sized so it reads at a glance without eating the tile.
    private var badgeSize: CGFloat { max(14, size * 0.36) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            gradient
            if let artwork = info.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .transition(.opacity)
            } else {
                // A soft highlight off the top-leading corner keeps the flat
                // gradient from looking like a swatch.
                LinearGradient(
                    colors: [.white.opacity(0.22), .clear],
                    startPoint: .topLeading, endPoint: .center)
                if info.player == nil {
                    Image(systemName: info.symbol)
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .frame(width: size, height: size)
                }
            }
            if let icon = info.playerIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: badgeSize, height: badgeSize)
                    // A dark scrim under the icon: app icons are drawn to sit
                    // on a Dock, not on an arbitrary bright gradient.
                    .background(
                        Circle().fill(.black.opacity(0.35)).blur(radius: 2).padding(-1)
                    )
                    .padding(3)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        }
        .animation(.easeInOut(duration: 0.3), value: info.artwork)
    }

    private var gradient: LinearGradient {
        let t = Self.paletteOffset(for: info.seed)
        return LinearGradient(
            colors: [palette.color(t), palette.color(Self.wrap(t + 0.42))],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Where in the palette an album sits: deterministic, evenly spread, and
    /// stable across launches.
    ///
    /// This is FNV-1a rather than `String.hashValue` on purpose. Swift seeds
    /// its hasher per process, so `hashValue` would give the same album a
    /// different colour every time the app started — the one property the tile
    /// most needs is that it doesn't.
    static func paletteOffset(for seed: String) -> Float {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Float(hash % 1000) / 1000
    }

    private static func wrap(_ t: Float) -> Float {
        t.truncatingRemainder(dividingBy: 1)
    }
}
