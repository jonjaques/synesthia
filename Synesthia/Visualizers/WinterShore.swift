import Foundation
import simd

/// What stands against the light in Murmuration: bare trees on the far shore of a pond, and the reeds on the near
/// one.
///
/// All of it is lines, thousands of them, and they are made once. A line says which side of the picture it belongs
/// to, so the reeds stay in the corners of any window and nothing has to be made anew when that changes.
nonisolated struct WinterShore {
    /// A line that is as wide as its ends say. Mirrored by `StarlingStroke` in Murmuration.metal.
    struct Stroke: Equatable {
        /// In heights of the picture, from the horizon and from the side that `side` names.
        var from: SIMD2<Float>
        var to: SIMD2<Float>
        var widths: SIMD2<Float>
        /// How far the wind takes either end.
        var sways: SIMD2<Float> = SIMD2(0, 0)
        /// -1 is the left edge of the picture, 0 its middle and 1 the right edge.
        var side: Float
        /// When the wind gets to it.
        var phase: Float = 0
        /// How dark it is. The last twigs of a tree get lost in the haze.
        var dark: Float = 1
    }

    private(set) var trees: [Stroke] = []
    private(set) var reeds: [Stroke] = []

    init() {
        var random = Dice(seed: 11)
        // A group to the left of the light, one that stands alone, and some that only a wide window shows.
        let places: [(side: Float, x: Float, high: Float)] = [
            (-1, 0.205, 0.105), (-1, 0.262, 0.080), (-1, 0.150, 0.072), (-1, 0.310, 0.050),
            (1, -0.120, 0.060),
            (1, -0.085, 0.082), (0, 1.25, 0.070), (0, -1.10, 0.075), (0, 1.60, 0.055), (0, -1.45, 0.050),
        ]
        for place in places {
            tree(
                from: SIMD2(place.x, 0), angle: .pi / 2 + random.about(0.06), length: place.high * 0.27,
                width: place.high * 0.066, side: place.side,
                left: place.high > 0.07 ? 7 : 6, &random)
        }
        for side in [Float(-1), 1] {
            for _ in 0..<210 {
                // Many at the edge, and fewer and lower ones toward the middle.
                let far = pow(random.next(), 1.7) * 0.62
                let tall = (0.215 * exp(-far * 4.4) + 0.035) * (0.55 + 0.6 * random.next())
                reed(x: -side * (far - 0.03), tall: tall, side: side, &random)
            }
        }
    }

    private mutating func tree(
        from: SIMD2<Float>, angle: Float, length: Float, width: Float, side: Float, left: Int,
        _ random: inout Dice
    ) {
        // Two pieces, so that no branch is a straight line.
        let bend = random.about(0.22)
        let middle = from + SIMD2(cos(angle), sin(angle)) * length * 0.5
        let to = middle + SIMD2(cos(angle + bend), sin(angle + bend)) * length * 0.5
        let dark: Float = left > 1 ? 1 : 0.7
        for piece in [
            Stroke(from: from, to: middle, widths: SIMD2(width, width * 0.86), side: side, dark: dark),
            Stroke(from: middle, to: to, widths: SIMD2(width * 0.86, width * 0.74), side: side, dark: dark),
        ] { trees.append(piece) }
        guard left > 0 else { return }
        let count = left > 5 || random.next() < 0.35 ? 3 : 2
        for index in 0..<count {
            let spread =
                (Float(index) - Float(count - 1) / 2) * (0.62 + random.about(0.2)) + random.about(0.24)
            // Twigs turn up toward the light.
            var next = angle + bend + spread
            next += (.pi / 2 - next) * 0.10
            tree(
                from: to, angle: next, length: length * (0.80 + random.about(0.14)),
                width: width * (count == 3 ? 0.62 : 0.70), side: side, left: left - 1, &random)
        }
    }

    private mutating func reed(x: Float, tall: Float, side: Float, _ random: inout Dice) {
        let foot = SIMD2(x, -0.235)
        let lean = random.about(0.20) + 0.10
        let phase = x * 9 + random.next() * 1.4
        func at(_ way: Float) -> SIMD2<Float> { foot + SIMD2(lean * way * way * tall, way * (tall + 0.01)) }
        func sway(_ way: Float) -> Float { way * way * tall }
        let width: Float = 0.0011 + 0.0008 * random.next()
        for piece in 0..<5 {
            let (a, b) = (Float(piece) / 5, Float(piece + 1) / 5)
            reeds.append(
                Stroke(
                    from: at(a), to: at(b), widths: SIMD2(width * (1.2 - 0.6 * a), width * (1.2 - 0.6 * b)),
                    sways: SIMD2(sway(a), sway(b)), side: side, phase: phase))
        }
        if random.next() < 0.62 {
            // A plume, bent over to one side.
            let top = at(1)
            let hang = SIMD2(0.35 + random.about(0.3), 1)
            for piece in 0..<13 {
                let a = Float(piece) / 13
                let root = top + hang * tall * 0.19 * a
                let out = SIMD2(0.55 + random.about(0.5), 0.80 - a * 0.4 + random.about(0.3)) * tall * 0.095
                reeds.append(
                    Stroke(
                        from: root, to: root + out * (1.1 - 0.75 * a),
                        widths: SIMD2(width * 1.5, width * 0.35),
                        sways: SIMD2(sway(1 + 0.1 * a), sway(1.1 + 0.1 * a)), side: side, phase: phase))
            }
        }
        // Leaves that rise and hang over.
        for _ in 0..<(random.next() < 0.5 ? 1 : 2) {
            let root = 0.25 + 0.45 * random.next()
            let from = at(root)
            let way: Float = random.next() < 0.35 ? -1 : 1
            let (out, up) = ((0.22 + 0.16 * random.next()) * tall, (0.38 + 0.2 * random.next()) * tall)
            let hang = (0.45 + 0.35 * random.next()) * tall
            func leaf(_ t: Float) -> SIMD2<Float> { from + SIMD2(way * out * t, up * t - hang * t * t) }
            let pieces = 6
            for piece in 0..<pieces {
                let (a, b) = (Float(piece) / Float(pieces), Float(piece + 1) / Float(pieces))
                func wide(_ t: Float) -> Float {
                    width * (0.5 + 2.2 * t * (1 - t) * (1.6 - t)) * (1.02 - t * 0.8) * 1.6
                }
                reeds.append(
                    Stroke(
                        from: leaf(a), to: leaf(b), widths: SIMD2(wide(a), wide(b)),
                        sways: SIMD2(sway(root + 0.3 * a), sway(root + 0.3 * b)), side: side, phase: phase))
            }
        }
    }

    /// Always the same numbers for a seed, so the trees are the same ones each time.
    struct Dice {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

        /// For what is to differ from one visit to the next. It goes by the moment at which the first frame is drawn,
        /// or `make visualizers` couldn't compare two runs.
        init(visit u: VizUniforms) {
            self.init(seed: UInt64(max(u.time, 0) * 60) << 24 ^ UInt64(max(u.beats, 0) * 16) + 1)
        }

        /// S. Vigna's SplitMix64. 0 to 1.
        mutating func next() -> Float {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24)
        }

        mutating func about(_ width: Float) -> Float { (next() * 2 - 1) * width }
    }
}
