import SwiftUI
import simd

/// The color schemes. Five are *cosine palettes* (Íñigo Quílez's technique):
/// color(t) = a + b·cos(2π(t + d)) per RGB channel, which turns a single scalar t
/// into a smooth, endlessly cyclable gradient from three coefficient vectors, without
/// a texture or a lookup table.
///
/// The other two aren't the same everywhere. **Own** is the colors a visualizer was
/// designed with. Its shaders know them best (see `tint` in Shared.h), and whatever has only
/// `t` to go by runs through four colors of its swatch. **Cover** runs through the four
/// colors of the cover that is showing.
nonisolated enum Palettes {
    /// Settings store the index, so a new one goes at the end.
    static let names = ["Prism", "Ember", "Ocean", "Violet", "Mono", "Own", "Cover"]
    static let prism = 0
    static let own = 5
    static let cover = 6

    /// Whether this build gets covers from the Players. The App Store build asks none of them for
    /// anything, so it only offers the palette while a file with a cover is open.
    static let hasCovers: Bool = {
        #if MUSIC_APP_SOURCE
        true
        #else
        false
        #endif
    }()

    /// The stops of `neon` in Shared.h, for the swatches of a visualizer that uses it.
    static let neon: [SIMD3<Float>] = [
        [0.02, 0.55, 1.00], [0.45, 0.12, 1.00], [1.00, 0.06, 0.55], [1.00, 0.42, 0.06], [0.02, 0.55, 1.00],
    ]

    /// The CPU's `paletteWave`, for the palette swatches in the options UI, the artwork
    /// tile and every color that a visualizer works out before it draws. A test runs the
    /// shader's and compares.
    ///
    /// `four` are the colors of the last two palettes, the visualizer's own or the cover's.
    /// Nobody asks for one of those without them: see `palette(for:cover:)` in
    /// `VisualizerDescriptor`.
    static func wave(_ palette: Int, through four: CoverColors? = nil) -> PaletteWave {
        if palette >= own, let four { return .through(four) }
        return switch palette {
        case 1: .cosine([0.55, 0.25, 0.12], [0.45, 0.35, 0.20], [0.00, 0.12, 0.25])
        case 2: .cosine([0.10, 0.35, 0.45], [0.25, 0.35, 0.45], [0.00, 0.10, 0.20])
        case 3: .cosine([0.40, 0.20, 0.50], [0.50, 0.30, 0.50], [0.80, 0.90, 0.30])
        case 4: .cosine([0.60, 0.60, 0.60], [0.40, 0.40, 0.40], [0.00, 0.00, 0.00])
        default: .cosine([0.50, 0.50, 0.50], [0.50, 0.50, 0.50], [0.00, 0.33, 0.67])
        }
    }
}

/// What a palette looks like off the canvas: in the options and on the artwork tile.
nonisolated struct PaletteSwatch: Equatable {
    var palette: Int
    /// The colors that a visualizer names for Own.
    var own: [SIMD3<Float>] = []
    var cover: CoverColors?

    /// The color at `t`, from 0 to 1. Clamped, because a palette overshoots 0…1 at some
    /// phases and `Color` does not fold that back for you.
    func color(_ t: Float) -> Color {
        let c = simd_clamp(rgb(t), SIMD3(repeating: 0), SIMD3(repeating: 1))
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }

    /// The whole of it, as the colors of a gradient.
    var stops: [Color] { (0...8).map { color(Float($0) / 8) } }

    func rgb(_ t: Float) -> SIMD3<Float> {
        guard palette == Palettes.own, let last = own.last else {
            return Palettes.wave(palette, through: cover).color(t)
        }
        let place = simd_clamp(t, 0, 1) * Float(own.count - 1)
        let index = Int(place)
        guard index + 1 < own.count else { return last }
        return simd_mix(own[index], own[index + 1], SIMD3(repeating: place - Float(index)))
    }
}

/// A palette as both sides work it out:
/// middle + cosine·cos(2πt) + sine·sin(2πt) + twice·cos(4πt), per channel.
///
/// The five cosine palettes need no more than the first three. With the fourth such a
/// curve goes through any four colors, a quarter turn apart, without a corner or a
/// seam. So the palette of a cover is the same few multiplications as the others, and nothing
/// in a shader has to ask which kind it has. Straight lines from color to color would
/// need that, and have a kink at each.
nonisolated struct PaletteWave: Equatable {
    var middle: SIMD3<Float>
    var cosine: SIMD3<Float>
    var sine: SIMD3<Float>
    var twice = SIMD3<Float>(repeating: 0)

    /// a + b·cos(2π(t + d)).
    static func cosine(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ d: SIMD3<Float>) -> PaletteWave {
        let angle = 2 * Float.pi * d
        return PaletteWave(
            middle: a, cosine: b * SIMD3(cos(angle.x), cos(angle.y), cos(angle.z)),
            sine: -b * SIMD3(sin(angle.x), sin(angle.y), sin(angle.z)))
    }

    static func through(_ cover: CoverColors) -> PaletteWave {
        let (a, b, c, d) = (cover[0], cover[1], cover[2], cover[3])
        return PaletteWave(
            middle: (a + b + c + d) / 4, cosine: (a - c) / 2, sine: (b - d) / 2, twice: (a - b + c - d) / 4)
    }

    func color(_ t: Float) -> SIMD3<Float> {
        let (c, s) = (cos(2 * Float.pi * t), sin(2 * Float.pi * t))
        return middle + cosine * c + sine * s + twice * (2 * c * c - 1)
    }
}
