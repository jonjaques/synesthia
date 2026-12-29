import simd

/// The colors of Kaleido, as light. Every Palette has five for it, and a Section decides which figure gets
/// which.
nonisolated enum KaleidoColors {
    /// Azure, violet, magenta, gold, teal. Gold and teal are no brighter than they are because they would
    /// flash.
    static let own: [SIMD3<Float>] = [
        [0.02, 0.26, 1.00], [0.42, 0.10, 1.00], [1.00, 0.05, 0.42], [1.00, 0.40, 0.03], [0.00, 0.62, 0.52],
    ]

    /// Where on the other Palettes the five are, and how bright each is. Most of them have a stretch that is
    /// gray or beige, and fifths of the circle always hit it. Where there are few hues, one is told from the
    /// next by its lightness.
    private static let places: [[(place: Float, light: Float)]] = [
        [(0.00, 1), (0.20, 1), (0.40, 1), (0.60, 1), (0.80, 1)],  // Prism
        [(0.98, 1), (0.12, 1), (0.22, 0.9), (0.36, 0.7), (0.46, 0.8)],  // Ember
        [(0.96, 0.9), (0.78, 1), (0.66, 0.9), (0.54, 0.75), (0.08, 0.75)],  // Ocean
        [(0.40, 0.9), (0.46, 0.9), (0.52, 0.9), (0.66, 1), (0.82, 1)],  // Violet
        [(0.00, 0.72), (0.00, 0.5), (0.00, 0.3), (0.00, 0.4), (0.00, 0.62)],  // Mono
    ]

    /// What the shader gets: the colors of the bass, the middle, the middle far from the heart, the treble
    /// and the heart. Each is there twice, the second one for where there is little of that light.
    ///
    /// With large petals in gold a Section would be half as bright again as with blue ones, so each of the
    /// sets has as much light as the five have on the average.
    static func lights(_ five: [SIMD3<Float>], first: Int) -> [SIMD4<Float>] {
        let even = even(five, first: first)
        return order.flatMap { step -> [SIMD4<Float>] in
            let index = (first + step) % 5
            return [SIMD4(five[index] * even, 0), SIMD4(dim(five[index]) * even, 0)]
        }
    }

    /// What to multiply the colors of a set with, so that it has as much light as the five have on the
    /// average.
    private static func even(_ five: [SIMD3<Float>], first: Int) -> Float {
        func lightness(_ first: Int) -> Float {
            zip(order, shares).reduce(0) { $0 + Self.lightness(five[(first + $1.0) % 5]) * $1.1 }
        }
        return (0..<5).reduce(0) { $0 + lightness($1) } / 5 / max(lightness(first), 1e-3)
    }

    /// How much of its light the middle keeps in a Build. Nearly all of the picture is made of it then, so
    /// the Build of a set with teal and gold there was twice as bright as that of one with azure, and
    /// brighter than the Drop after it.
    static func buildShare(_ five: [SIMD3<Float>], first: Int) -> Float {
        let lightness = zip(order[1...2], [0.4, 0.6] as [Float]).reduce(0) {
            $0 + Self.lightness(five[(first + $1.0) % 5]) * $1.1
        }
        // The shader squares the light.
        return min(0.17 / max(lightness * even(five, first: first), 1e-3), 1).squareRoot()
    }

    /// Which of the five each of them gets, counted from the first one of the Section, and how much of the
    /// light in the picture it has. That is measured, in the thirty Looks of `KaleidoScope`.
    private static let order = [3, 0, 4, 2, 1]
    private static let shares: [Float] = [0.5, 0.2, 0.2, 0.1, 0]

    /// The five of the Palette that is on.
    @MainActor static func five(_ u: VizUniforms) -> [SIMD3<Float>] {
        let (palette, wave) = (Int(u.palette + 0.5), u.paletteWave)
        if palette == Palettes.own { return own }
        guard places.indices.contains(palette) else {
            return (0..<5).map { index in
                let color = simd_max(wave.color(Float(index) / 5), .zero)
                // The dark side of a cover says little about it, or something wrong once it is lifted. So it
                // leans on the color that is in the middle.
                return light(
                    simd_mix(wave.middle, color, .init(repeating: simd_smoothstep(0.25, 0.65, color.max()))))
            }
        }
        return places[palette].map { light(simd_max(wave.color($0.place), .zero)) * $0.light }
    }

    /// A color of a Palette as light, and with about as much of it as our own have: white would flash where
    /// pink doesn't, and pure blue is hardly there.
    private static func light(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let pure = color / max(color.max(), 0.25)
        let c = SIMD3(powf(pure.x, 1.7), powf(pure.y, 1.7), powf(pure.z, 1.7))
        let lightness = lightness(c)
        return (c + max(0.17 - lightness, 0)) * min(1, 0.40 / max(lightness, 0.17))
    }

    /// What a color turns into where there is little of it: a darker and a cooler one, as in a painter's
    /// shadows. Gold gets to a dark wine there, magenta to plum and teal to deep blue. With only less light
    /// in it gold is brown and teal is gray, and the more a red has, the browner it is after `mildRed`. A
    /// gray has no hue to lose and only gets darker.
    static func dim(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let most = max(color.max(), 1e-3)
        let cool = SIMD3(
            0.42 * color.x * color.x / most, 0.2 * color.y * color.y / most, 0.18 * most + 0.5 * color.z)
        return simd_mix(0.4 * color, cool, .init(repeating: 1 - color.min() / most))
    }

    static func lightness(_ color: SIMD3<Float>) -> Float { simd_dot(color, [0.2126, 0.7152, 0.0722]) }
}
