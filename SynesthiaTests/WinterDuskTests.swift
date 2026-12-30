import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the light over Murmuration and for what stands against it.
@MainActor @Suite(.takesTurns)
struct WinterDuskTests {

    /// A song that says what it does, frame by frame.
    private struct Song {
        var u = VizUniforms()
        var dusk = WinterDusk()
        /// What the flock does. It parts in the next frame, and in none after that.
        var flock = StarlingFlight.Mood()
        private(set) var light = WinterDusk.Light()

        init(palette: Int = Palettes.own, at time: Float = 0) {
            u.time = time
            (u.speed, u.sensitivity, u.palette, u.dt) = (1, 1, Float(palette), 1.0 / 60)
            (u.sinceDrop, u.toDrop) = (VizUniforms.farAway, VizUniforms.farAway)
            u.cover = CoverColors([0.9, 0.3, 0.2], [0.2, 0.5, 0.8], [0.8, 0.8, 0.6], [0.1, 0.1, 0.3])
        }

        mutating func go(_ seconds: Float) {
            for _ in 0..<Int((seconds * 60).rounded()) {
                light = dusk.advance(u, u.paletteWave, flock)
                flock.parted = 0
            }
        }
    }

    @Test func theLightIsLaidOutLikeTheShaders() throws {
        try LaidOut.check(WinterDusk.Light(), "StarlingLight", 160, in: "Murmuration.metal")
        try LaidOut.check(
            WinterShore.Stroke(from: .zero, to: .zero, widths: .zero, side: 0), "StarlingStroke", 48,
            in: "Murmuration.metal")
    }

    /// The colors of the evening are written down as they are to look. The film curve and the display undo what
    /// `light(shown:)` does.
    @Test func aColorLooksAsItIsWritten() throws {
        let colors = WinterDusk.hours.flatMap(\.colors)
        var questions: [(u: VizUniforms, x: Float)] = []
        for color in colors {
            let light = WinterDusk.light(shown: color)
            var u = VizUniforms()
            (u.p0, u.p1, u.p2) = (light.x, light.y, light.z)
            questions.append((u, 0))
        }
        let answers = try SharedShader.answers(
            "float4(encoded(filmed(float3(u.p[0], u.p[1], u.p[2]))), 0.0)", questions)
        for (color, answer) in zip(colors, answers) {
            let wanted = simd_min(color, SIMD3(repeating: 0.985))
            #expect(simd_distance(SIMD3(answer.x, answer.y, answer.z), wanted) < 0.01, "\(color): \(answer)")
        }
    }

    /// How bright the sky is, about as an eye takes it.
    private func brightness(_ hour: WinterDusk.Hour) -> Float {
        let share: [Float] = [0.18, 0.27, 0.30, 0.25]
        return zip(share, hour.colors).reduce(0) { sum, tone in
            sum + tone.0 * WinterDusk.luminance(OKLab.linear(tone.1)).squareRoot()
        }
    }

    /// Sections go from one hour to another, and none of them may be much brighter than the rest. The palettes are no
    /// brighter or darker than the visualizer's own colors.
    @Test func everyHourIsAboutAsBright() {
        let usual = brightness(WinterDusk.hour(1))
        for step in 0...12 {
            let time = Float(step) / 4
            let hour = WinterDusk.hour(time)
            #expect(abs(brightness(hour) / usual - 1) < 0.12, "at \(time): \(brightness(hour) / usual)")
            for palette in 0..<5 {
                let painted = WinterDusk.painted(hour, Palettes.wave(palette), at: time)
                let ratio = brightness(painted) / brightness(hour)
                #expect(abs(ratio - 1) < 0.12, "\(Palettes.names[palette]) at \(time): \(ratio)")
            }
        }
    }

    /// `mildRed` would turn such a one into an orange, and a sky in Ember was all orange.
    @Test func noPaletteAsksForAPureRed() {
        for palette in 0..<5 {
            for step in 0...12 {
                let hour = WinterDusk.painted(
                    WinterDusk.hour(Float(step) / 4), Palettes.wave(palette), at: Float(step) / 4)
                for color in hour.colors {
                    let others = color.y * color.y + color.z * color.z
                    #expect(others >= 0.31 * color.x * color.x, "\(Palettes.names[palette]): \(color)")
                    #expect(color.min() >= 0 && color.max() <= 1.0001, "\(Palettes.names[palette]): \(color)")
                }
            }
        }
    }

    /// The same color for the horizon and for the top of the sky would be no evening at all.
    @Test func theTopOfTheSkyIsDarkerThanTheHorizon() {
        for hour in WinterDusk.hours {
            let bright = hour.colors.prefix(4).map { WinterDusk.luminance(OKLab.linear($0)) }
            for index in 1..<4 { #expect(bright[index] < bright[index - 1]) }
        }
    }

    /// Another Section moves the sun, and nobody sees it jump.
    @Test func theSunGlides() {
        var song = Song()
        song.go(5)
        let start = song.light
        #expect(start.sun == WinterDusk.sections[0].sun)
        song.u.section = 1
        var last = start
        for _ in 0..<600 {
            song.go(1.0 / 60)
            #expect(abs(song.light.sun - last.sun) < 0.01)
            #expect(simd_reduce_max(simd_abs(song.light.low - last.low)) < 0.02)
            last = song.light
        }
        #expect(abs(last.sun - WinterDusk.sections[1].sun) < 0.01)
        #expect(simd_distance(last.zenith, start.zenith) > 0.005)
    }

    /// A Build takes some of the light away, and the longer it goes on the more: first of all the light high up. The
    /// Drop gives it back and sends more up the clouds. If there never is a Drop, it comes back as well.
    @Test func aBuildIsDarkerAndADropIsNot() {
        var song = Song()
        song.go(5)
        let usual = song.light
        song.flock.tight = 1
        song.go(1)
        let half = song.light
        #expect(half.low.x < 0.8 * usual.low.x && half.depth > usual.depth)
        song.flock.wound = 1
        song.go(1)
        let end = song.light
        #expect(end.zenith.x < 0.6 * half.zenith.x && end.low.x < 0.85 * half.low.x)
        #expect(end.horizon.x > 0.9 * half.horizon.x)
        var other = song

        song.flock = StarlingFlight.Mood(parted: 1)
        song.go(0.2)
        #expect(song.light.flush > 0.4 && song.light.flushAt < 0.4)
        song.go(1)
        let later = song.light
        #expect(later.flushAt > 0.7 && later.flush < 0.4 && later.low.x > 0.95 * usual.low.x)
        song.go(4)
        #expect(song.light.flush < 0.01)

        other.flock = StarlingFlight.Mood()
        other.go(1)
        #expect(other.light.flush < 0.001 && other.light.low.x > 0.95 * usual.low.x)
    }

    /// Where nobody knows of a Drop the flock parts when it has heard one, and the clouds light up with it. It may
    /// have been none, so there is less of it.
    @Test func aDropThatIsOnlyHeardHasLightAsWell() {
        func flush(_ parted: Float) -> Float {
            var song = Song()
            song.go(2)
            song.flock.parted = parted
            song.go(0.2)
            return song.light.flush
        }
        #expect(flush(0) == 0 && flush(0.6) > 0.2 && flush(0.6) < 0.7 * flush(1))
    }

    /// The clouds move, and they are other ones on every visit. The waves move as well.
    @Test func theCloudsDriftAndDiffer() {
        func drift(_ start: Float) -> Float {
            var song = Song(at: start)
            song.go(1.0 / 60)
            return song.light.drift
        }
        let visits = [Float(0), 12.25, 40, 40.5, 97.3].map(drift)
        #expect(drift(40.5) == visits[3])
        for one in visits.indices {
            for other in visits.indices where other > one { #expect(abs(visits[one] - visits[other]) > 1) }
        }
        var song = Song()
        song.go(1)
        let before = song.light
        song.go(10)
        #expect(song.light.drift > before.drift + 0.05 && song.light.waves > before.waves + 5)
    }

    /// The first stars come with the third hour, and by the last one all of them are out.
    @Test func theStarsComeOut() {
        func stars(_ section: Float) -> Float {
            var song = Song()
            song.u.section = section
            song.go(1)
            return song.light.stars
        }
        #expect(stars(2) == 0 && stars(1) > 0.1 && stars(3) > 2 * stars(1))
    }

    /// The Option goes both ways from the hour that the Section has. At its left end the sun is still on the horizon
    /// and at its right end it is the blue hour, in every Section.
    @Test func theOptionIsAnHour() {
        func zenith(_ hour: Float, _ section: Float) -> SIMD4<Float> {
            var song = Song()
            (song.u.p1, song.u.section) = (hour, section)
            song.go(1)
            return song.light.zenith
        }
        let (early, blue) = (WinterDusk.hour(0), WinterDusk.hour(WinterDusk.blue))
        for section in 0..<4 {
            for (hour, end) in [(Float(-1), early), (1, blue)] {
                let light = SIMD4(WinterDusk.light(shown: end.colors[WinterDusk.Tone.zenith]), 0)
                #expect(simd_distance(zenith(hour, Float(section)), light) < 1e-3, "\(hour) in \(section)")
            }
            let way = [-1, -0.5, 0, 0.5, 1].map { zenith($0, Float(section)) }
            for (one, next) in zip(way, way.dropFirst()) { #expect(simd_distance(one, next) > 1e-4) }
        }
    }

    /// No evening has a green horizon. Of the palettes Prism has a lime there, and a cover can have anything.
    @Test func theHorizonIsNeverGreen() {
        let cover = CoverColors([0.2, 0.9, 0.1], [0.1, 0.7, 0.3], [0.5, 1.0, 0.2], [0.0, 0.4, 0.1])
        let waves = (0..<5).map { Palettes.wave($0) } + [PaletteWave.through(cover)]
        for (index, wave) in waves.enumerated() {
            for step in 0...12 {
                let time = Float(step) / 4
                let hour = WinterDusk.painted(WinterDusk.hour(time), wave, at: time)
                for tone in [WinterDusk.Tone.horizon, WinterDusk.Tone.low, WinterDusk.Tone.lit] {
                    let color = hour.colors[tone]
                    #expect(color.y - max(color.x, color.z) < 0.2, "\(index) at \(time): \(color)")
                }
            }
        }
    }

    // MARK: - What the music does with it

    /// The treble has the water glitter, and at 0.1, as in many songs, one sees that already.
    @Test func theTrebleIsOnTheWater() {
        func glitter(_ treble: Float) -> Float {
            var song = Song()
            song.u.treble = treble
            song.go(1)
            return song.light.glitter
        }
        #expect(glitter(0) == 0 && glitter(0.1) > 0.4 && glitter(0.5) > 1.4 * glitter(0.1))
    }

    /// The light around the sun swells on a Pulse, and nothing else in the sky does.
    @Test func thePulseIsAroundTheSun() {
        var song = Song()
        song.go(2)
        let before = song.light
        song.u.beat = 1
        song.go(1.0 / 60)
        #expect(before.glow.w == 0 && song.light.glow.w == 1)
        #expect(song.light.low == before.low && song.light.horizon == before.horizon)
        #expect(song.light.lit == before.lit && song.light.zenith == before.zenith)
    }

    /// With Reduce Motion a Drop sends less light up the clouds.
    @Test func aDropIsCalmerWithReduceMotion() {
        func flush(_ isCalm: Bool) -> Float {
            var song = Song()
            song.u.reduceMotion = isCalm ? 1 : 0
            song.go(2)
            song.flock.parted = 1
            song.go(0.2)
            return song.light.flush
        }
        #expect(flush(false) > 0.4 && flush(true) > 0 && flush(true) < 0.4 * flush(false))
    }

    // MARK: - The shore

    /// The trees are the same ones each time, and all of it is on the shore that it belongs to.
    @Test func theShoreIsAlwaysTheSame() {
        let (shore, again) = (WinterShore(), WinterShore())
        #expect(shore.trees == again.trees && shore.reeds == again.reeds)
        #expect(shore.trees.count > 2000 && shore.trees.count < 20_000, "\(shore.trees.count)")
        #expect(shore.reeds.count > 2000 && shore.reeds.count < 20_000)
        // The last twigs are lost in the haze, and nothing else is.
        #expect(Set(shore.trees.map(\.dark)) == [0.7, 1] && shore.reeds.allSatisfy { $0.dark == 1 })
        for stroke in shore.trees {
            #expect(stroke.from.y >= 0 && max(stroke.from.y, stroke.to.y) < 0.16)
            #expect(stroke.widths.max() < 0.01 && stroke.widths.min() > 0)
        }
        for stroke in shore.reeds {
            // Below the lowest place that the flock has.
            #expect(max(stroke.from.y, stroke.to.y) < 0.12)
            #expect(stroke.side == (stroke.from.x > 0 ? -1 : 1) || abs(stroke.from.x) < 0.12)
        }
    }
}
