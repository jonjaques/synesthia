import simd

/// What Pulsar draws with: one color for all of the lines, and an accent for each of the three arrangements of the
/// spectrum. Light, and not yet sRGB.
///
/// Its own were picked by eye. In any other Palette the lines get what all of its colors come to, but pale, and the
/// accents the three that are furthest from that and from each other. A fixed place in every Palette doesn't do. One
/// that is orange in one of them is the color of the lines in the next, and then nobody finds the ridge of a Drop.
nonisolated struct PulsarColors: Equatable {
    var paper: SIMD3<Float>
    var accents: [SIMD3<Float>]
    /// How many times as thick the lines in an accent are.
    var bold: Float

    static let own = PulsarColors(
        paper: [0.80, 0.90, 1.00] * 0.99,
        accents: [[1.00, 0.26, 0.05], [0.20, 0.56, 1.00], [1.00, 0.14, 0.42]], bold: 1.2)

    /// The luminance that an accent may have. The lines have twice as much, so it is the color that one sees.
    private static let accent: ClosedRange<Float> = 0.26...0.42
    /// Places in the Palette that are looked at.
    private static let places = 36

    private init(paper: SIMD3<Float>, accents: [SIMD3<Float>], bold: Float) {
        (self.paper, self.accents, self.bold) = (paper, accents, bold)
    }

    init(_ palette: PaletteWave) {
        // A Palette can go below zero.
        let colors = (0..<Self.places).map {
            simd_max(palette.color(Float($0) / Float(Self.places)), SIMD3())
        }
        let sum = colors.reduce(SIMD3<Float>()) { $0 + $1 * $1.max() * $1.max() }
        let pale = simd_mix(
            Self.full(sum / max(sum.max(), 1e-3)), SIMD3(repeating: 1), SIMD3(repeating: 0.45))

        // What is nearly black has a color in the numbers only.
        let vivid = colors.map { (color: Self.vivid($0), weight: simd_smoothstep(0.10, 0.45, $0.max())) }
        let far = vivid.map { Self.distance($0.color, pale) * $0.weight }
        let most = far.max() ?? 0
        var chosen: [Int] = []
        for _ in 0..<3 {
            let next = far.indices.filter { far[$0] >= 0.62 * most }.max { a, b in
                func worth(_ i: Int) -> Float {
                    chosen.map { Self.distance(vivid[i].color, vivid[$0].color) }.min() ?? far[i]
                }
                return worth(a) < worth(b)
            }
            chosen.append(next ?? 0)
        }

        // Where there is only one color, or none as in Mono, one knows the lines of a bar by how thick they are,
        // and at the back by their light. They can't be the white ones, because thick white lines flash on half of a
        // small window, and with the others darker instead the front was gray.
        let differs = simd_smoothstep(0.12, 0.40, most)
        bold = simd_mix(1.4, 1.2, differs)
        paper = Self.light(pale, of: 0...simd_mix(0.72, 0.88, differs))
        let white = Self.light(pale, of: 0.58...0.60)
        accents = chosen.map {
            simd_mix(white, Self.light(vivid[$0].color, of: Self.accent), SIMD3(repeating: differs))
        }
    }

    static func luminance(_ c: SIMD3<Float>) -> Float { simd_dot(c, [0.2126, 0.7152, 0.0722]) }

    /// How far apart two colors look, however bright they are: from 0 for two grays to 1.6 or so.
    static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        func hue(_ c: SIMD3<Float>) -> SIMD3<Float> { full(c) - full(c).sum() / 3 }
        return simd_length(hue(a) - hue(b))
    }

    /// As much light as the strongest channel can give.
    private static func full(_ c: SIMD3<Float>) -> SIMD3<Float> { c / max(c.max(), 0.2) }

    /// The same with most of its gray taken out, if it has a color at all. It has to do for a line two pixels
    /// wide.
    private static func vivid(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let c = full(c)
        let gray = c.min() * 0.65 * simd_smoothstep(0.04, 0.25, c.max() - c.min())
        return full(c - gray)
    }

    /// With white until it has enough light, and darker until it has no more than that.
    private static func light(_ c: SIMD3<Float>, of range: ClosedRange<Float>) -> SIMD3<Float> {
        let before = luminance(c)
        let white = max(range.lowerBound - before, 0) / max(1 - before, 1e-3)
        let c = simd_mix(c, SIMD3(repeating: 1), SIMD3(repeating: min(white, 1)))
        return c * min(1, range.upperBound / max(luminance(c), 1e-3))
    }
}
