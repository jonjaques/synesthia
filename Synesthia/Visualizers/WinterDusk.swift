import Foundation
import simd

/// The light over Murmuration: how late in the evening it is, where the sun has gone down, and what color the sky
/// has.
///
/// The evening is a line from 0, with the rim of the sun still on the horizon, to 3, when only a strip of light is
/// left and the first stars are out. Sections go back and forth on it, so whatever lies between two of them is an
/// evening as well, and no change ever passes through a gray.
nonisolated struct WinterDusk {
    /// What the shaders get. Mirrored by `StarlingLight` in Murmuration.metal. The colors are amounts of light.
    struct Light: Equatable {
        /// The light around the place where the sun is, and how much more of it the beat makes.
        var glow = SIMD4<Float>(repeating: 0)
        /// The sky from the horizon up.
        var horizon = SIMD4<Float>(repeating: 0)
        var low = SIMD4<Float>(repeating: 0)
        var middle = SIMD4<Float>(repeating: 0)
        var zenith = SIMD4<Float>(repeating: 0)
        /// Clouds that the sun still reaches from below, and the others.
        var lit = SIMD4<Float>(repeating: 0)
        var shade = SIMD4<Float>(repeating: 0)
        /// Everything that stands against the light.
        var ink = SIMD4<Float>(repeating: 0)
        /// Where the sun is on the horizon, and how far below it.
        var sun: Float = 0.3
        var depth: Float = 0.05
        /// How far the clouds have moved, and the waves.
        var drift: Float = 0
        var waves: Float = 0
        /// How far the light of a Drop has run up the sky, and how much of it is left.
        var flushAt: Float = 0
        var flush: Float = 0
        /// How many stars are out, 0 to 1.
        var stars: Float = 0
        /// How much the water glitters.
        var glitter: Float = 0
    }

    /// One moment of the evening.
    struct Hour: Equatable {
        /// The sky from the horizon up, then clouds in the light and out of it. As they are to look on the display,
        /// and `light(shown:)` says how much light that takes.
        var colors: [SIMD3<Float>]
        var depth, stars: Float
    }
    enum Tone {
        static let horizon = 0
        static let low = 1
        static let middle = 2
        static let zenith = 3
        static let lit = 4
        static let shade = 5
    }

    /// In the visualizer's own colors. All of them are about equally bright, or the picture would be brighter in some
    /// Sections than in others.
    static let hours = [
        Hour(
            colors: [
                [1.00, 0.70, 0.25], [0.80, 0.44, 0.27], [0.30, 0.35, 0.44], [0.05, 0.15, 0.30],
                [0.97, 0.60, 0.38],
                [0.32, 0.31, 0.39],
            ], depth: 0.012, stars: 0),
        Hour(
            colors: [
                [1.00, 0.57, 0.16], [0.87, 0.37, 0.25], [0.44, 0.28, 0.43], [0.10, 0.14, 0.34],
                [1.00, 0.46, 0.31],
                [0.35, 0.23, 0.35],
            ], depth: 0.045, stars: 0),
        Hour(
            colors: [
                [1.00, 0.56, 0.37], [0.84, 0.40, 0.47], [0.47, 0.32, 0.57], [0.14, 0.16, 0.39],
                [0.98, 0.50, 0.55],
                [0.38, 0.27, 0.44],
            ], depth: 0.075, stars: 0.25),
        Hour(
            colors: [
                [1.00, 0.62, 0.36], [0.67, 0.51, 0.58], [0.31, 0.42, 0.62], [0.08, 0.17, 0.37],
                [0.83, 0.54, 0.60],
                [0.26, 0.29, 0.41],
            ], depth: 0.11, stars: 1),
    ]

    /// Where in a palette each of the six is, as a way from its brightest color.
    private static let ways: [Float] = [0, 0.09, 0.27, 0.42, 0.05, 0.33]

    static func luminance(_ linear: SIMD3<Float>) -> Float { simd_dot(linear, SIMD3(0.2126, 0.7152, 0.0722)) }

    /// The hour in the colors of a palette. Each of the six is as bright as the visualizer's own, so an evening is as
    /// bright in one palette as in any other.
    static func painted(_ hour: Hour, _ wave: PaletteWave, at time: Float) -> Hour {
        func paint(_ t: Float) -> SIMD3<Float> {
            // Where a palette is nearly black it has no color to speak of, and borrows some.
            let color = simd_clamp(wave.color(t), SIMD3(repeating: 0), SIMD3(repeating: 1))
            return OKLab.linear(color) + 0.02
                * OKLab.linear(simd_clamp(wave.middle, SIMD3(repeating: 0.02), SIMD3(repeating: 1)))
        }
        let samples = 48
        let bright = (0..<samples).map { luminance(paint(Float($0) / Float(samples))) }
        let top = Float(bright.indices.max { bright[$0] < bright[$1] } ?? 0) / Float(samples)
        // The way up is the one with more color in it.
        func color(_ way: Float) -> Float {
            [Float(0.12), 0.27, 0.42].reduce(0) { sum, t in
                let paint = paint(top + way * t)
                return sum + (paint.max() - paint.min()) / max(paint.max(), 1e-4)
            }
        }
        let way: Float = color(1) >= color(-1) ? 1 : -1
        var hour = hour
        for index in hour.colors.indices {
            let paint = paint(top + way * (Self.ways[index] + 0.045 * (time - 1)))
            let wanted = luminance(OKLab.linear(hour.colors[index]))
            var color = paint * (wanted / max(luminance(paint), 1e-4))
            // What no display can show gets paler and not darker.
            let most = color.max()
            if most > 0.95, wanted < 0.95 {
                color = simd_mix(
                    SIMD3(repeating: wanted), color, SIMD3(repeating: (0.95 - wanted) / (most - wanted)))
            }
            hour.colors[index] = crimson(pale(OKLab.encoded(color), index))
        }
        return hour
    }

    /// No evening has a green horizon. Where a palette is green there, that is as pale as the last light in a clear
    /// sky.
    private static func pale(_ color: SIMD3<Float>, _ tone: Int) -> SIMD3<Float> {
        guard tone == Tone.horizon || tone == Tone.low || tone == Tone.lit else { return color }
        let green = max(color.y - max(color.x, color.z), 0) / max(color.y, 1e-3)
        let light = OKLab.linear(color), gray = luminance(light) * SIMD3<Float>(1.12, 0.97, 0.93)
        return OKLab.encoded(simd_mix(light, gray, SIMD3(repeating: min(1.1 * green, 0.72))))
    }

    /// `mildRed` makes an orange of any pure red, and a sky in Ember would be all orange. So such a red is taken a
    /// little toward blue here, before that can happen.
    private static func crimson(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let rest = SIMD2(color.y, color.z)
        let missing = 0.33 * color.x * color.x - simd_dot(rest, rest)
        guard missing > 0 else { return color }
        let way = simd_normalize(SIMD2<Float>(0.45, 1))
        let there = simd_dot(rest, way)
        let to = rest + way * ((there * there + missing).squareRoot() - there)
        return SIMD3(color.x, to.x, to.y)
    }

    /// The light that `HDRFinish` turns into this color: the inverse of `filmed` and `encoded` in Shared.h.
    static func light(shown color: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ y: Float) -> Float {
            let (a, b, c) = (2.51 - 2.43 * y, 0.03 - 0.59 * y, -0.14 * y)
            return (-b + (b * b - 4 * a * c).squareRoot()) / (2 * a)
        }
        let y = OKLab.linear(simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 0.985)))
        return SIMD3(one(y.x), one(y.y), one(y.z))
    }

    static func hour(_ at: Float) -> Hour {
        let at = min(max(at, 0), Float(hours.count - 1))
        let first = min(Int(at), hours.count - 2)
        let (a, b, t) = (hours[first], hours[first + 1], at - Float(first))
        return Hour(
            colors: zip(a.colors, b.colors).map { simd_mix($0, $1, SIMD3(repeating: t)) },
            depth: a.depth + (b.depth - a.depth) * t, stars: a.stars + (b.stars - a.stars) * t)
    }

    /// Where the evening is in each Section, and where the sun has gone down.
    static let sections: [(time: Float, sun: Float)] = [(1.0, 0.30), (2.1, -0.24), (0.3, 0.12), (2.6, 0.36)]

    /// The time when the light is blue and the clouds are pale.
    static let blue: Float = 2.9

    /// How much of each tone is gone when a Build that somebody knows the end of gets there.
    private static let nights: [Float] = [0.06, 0.22, 0.40, 0.50, 0.32, 0.38]

    /// The clouds are other ones all evening long, and on every visit.
    private var drift = 0.0
    private var waves = 0.0
    private var time: Float?
    /// Where the sun has gone down, or is on its way to.
    private(set) var sun: Float = 0.3
    private var hurry: Float = 0
    private var sinceFlush: Float = 100
    private var flushed: Float = 0
    private var glitter: Float = 0
    private var colors: [SIMD3<Float>] = []

    /// What a Build and a Drop do to the light goes by what they have done to the flock, so that both are of one
    /// mind: also where nobody knows of a Drop, and `StarlingFlight` has only heard one.
    mutating func advance(_ u: VizUniforms, _ wave: PaletteWave, _ flock: StarlingFlight.Mood) -> Light {
        let dt = min(max(u.dt, 0), 0.1)
        var light = Light()
        let isCalm = u.reduceMotion > 0.5
        let count = Self.sections.count
        let section = Self.sections[((Int(u.section) % count) + count) % count]
        // Its ends are the same in every Section: the last of the sun, and the blue hour.
        let hour = min(max(u.p1, -1), 1)
        let to = section.time + (hour < 0 ? section.time * hour : (Self.blue - section.time) * hour)
        if flock.parted > 0 { (sinceFlush, flushed, hurry) = (0, flock.parted, flock.parted) }
        sinceFlush = min(sinceFlush + dt, 100)
        hurry *= exp(-dt / 1.5)
        // The sun takes its time, and a little less of it after a Drop.
        let glide = 1 - exp(-dt / (1.6 - hurry))
        if let time {
            self.time = time + (to - time) * glide
        } else {
            var dice = WinterShore.Dice(visit: u)
            (time, sun, drift) = (to, section.sun, Double(dice.next() * 200))
        }
        sun += (section.sun - sun) * glide

        var now = Self.hour(time ?? to)
        if Int(u.palette + 0.5) != Palettes.own { now = Self.painted(now, wave, at: time ?? to) }
        // Another palette or another cover fades in as well.
        if colors.isEmpty { colors = now.colors }
        let fade = 1 - exp(-dt / 0.2)
        colors = zip(colors, now.colors).map { simd_mix($0, $1, SIMD3(repeating: fade)) }
        // A Build takes some of the light. If it goes on, night comes down from the top of the sky, and what is left
        // is behind the coil.
        let dim = 1 - 0.30 * flock.tight
        func amount(_ tone: Int) -> SIMD4<Float> {
            SIMD4(Self.light(shown: colors[tone]) * dim * (1 - Self.nights[tone] * flock.wound), 0)
        }
        light.horizon = amount(Tone.horizon)
        light.low = amount(Tone.low)
        light.middle = amount(Tone.middle)
        light.zenith = amount(Tone.zenith)
        light.lit = amount(Tone.lit)
        light.shade = amount(Tone.shade)
        // Next to the sun it is a little warmer than anywhere on the horizon.
        let warm = Int(u.palette + 0.5) == Palettes.own ? SIMD3<Float>(1.0, 0.9, 0.7) : SIMD3(repeating: 0.9)
        light.glow = SIMD4(Self.light(shown: colors[Tone.horizon]) * warm * dim, u.beat)
        light.ink = SIMD4(Self.light(shown: colors[Tone.zenith] * 0.40), 0)
        light.sun = sun
        light.depth = now.depth + 0.05 * flock.tight
        light.stars = now.stars
        drift += Double(dt * 0.010 * u.speed)
        waves += Double(dt * u.speed)
        // Whatever moves with them in the shader has come round by then.
        light.drift = Float(drift.truncatingRemainder(dividingBy: 200))
        light.waves = Float(waves.truncatingRemainder(dividingBy: 100))
        light.flushAt = 0.05 + 0.62 * sinceFlush
        light.flush = flushed * (isCalm ? 0.25 : 0.8) * exp(-sinceFlush / 0.9) * (1 - exp(-sinceFlush / 0.08))
        let treble = StarlingFlight.lifted(HorizonFlight.heard(u.treble, u), 0.10)
        glitter += (treble - glitter) * (1 - exp(-dt / (treble > glitter ? 0.03 : 0.18)))
        light.glitter = glitter
        return light
    }
}
