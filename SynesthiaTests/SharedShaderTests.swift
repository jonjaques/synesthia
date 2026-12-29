import Foundation
import Testing
import simd

@testable import Synesthia

/// What Shared.h gives every visualizer to know the beat and its colors by. The GPU answers here, so that these are
/// the functions the visualizers call and not a copy.
@MainActor
@Suite(.takesTurns)
struct SharedShaderTests {
    private static let cover = CoverColors(
        [0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])

    // MARK: - Colors

    /// `cosPalette` colors everything but the swatches in the options, the artwork tile and what visualizers work
    /// out on the CPU. Those come from `Palettes`.
    @Test func thePalettesAreTheSameOnBothSides() throws {
        for palette in Palettes.names.indices {
            var u = VizUniforms()
            u.palette = Float(palette)
            u.cover = Self.cover
            let places = (0...64).map { Float($0) / 32 - 0.5 }
            let colors = try SharedShader.answers("float4(cosPalette(x, u), 1)", places.map { (u, $0) })
            for (t, color) in zip(places, colors) {
                let expected = u.paletteWave.color(t)
                #expect(
                    simd_distance(SIMD3(color.x, color.y, color.z), expected) < 1e-3,
                    "\(Palettes.names[palette]) at \(t)")
            }
        }
    }

    @Test func aCoverIsFourColorsAQuarterApart() throws {
        var u = VizUniforms()
        u.palette = Float(Palettes.cover)
        u.cover = Self.cover
        let questions = (0..<4).map { (u: u, x: Float($0)) }
        let colors = try SharedShader.answers("float4(coverColor(u, int(x)), 1)", questions)
        let onTheWay = try SharedShader.answers("float4(cosPalette(x / 4.0, u), 1)", questions)
        for index in 0..<4 {
            #expect(simd_distance(colors[index], SIMD4(Self.cover[index], 1)) < 1e-6)
            #expect(simd_distance(onTheWay[index], SIMD4(Self.cover[index], 1)) < 1e-3)
        }
    }

    /// The color a visualizer was designed with, only where Own is picked.
    @Test func aTintIsThePaletteOrTheVisualizersOwnColor() throws {
        for palette in Palettes.names.indices {
            var u = VizUniforms()
            u.palette = Float(palette)
            u.cover = Self.cover
            let color = try #require(
                try SharedShader.answers("float4(tint(u, x, float3(0.1, 0.2, 0.3)), 1)", [(u, 0.4)]).first)
            let expected = palette == Palettes.own ? SIMD3(0.1, 0.2, 0.3) : u.paletteWave.color(0.4)
            #expect(
                simd_distance(SIMD3(color.x, color.y, color.z), expected) < 1e-3, "\(Palettes.names[palette])"
            )
        }
    }

    /// Mono flashes where the others don't, so it alone takes something away from the beat. The rest look as they did.
    @Test func onlyALightPaletteLeavesLessRoom() throws {
        func answer(
            _ palette: Int, _ cover: CoverColors = Self.cover
        ) throws -> (u: VizUniforms, SIMD4<Float>) {
            var u = VizUniforms()
            u.palette = Float(palette)
            u.cover = cover
            let answers = try SharedShader.answers(
                "float4(paletteLightness(u), paletteRoom(u), 0, 0)", [(u, 0)])
            return (u, try #require(answers.first))
        }
        for palette in 0..<Palettes.own {
            let (u, said) = try answer(palette)
            let lights = (0..<360).map {
                simd_dot(u.paletteWave.color(Float($0) / 360), [0.2126, 0.7152, 0.0722])
            }
            #expect(abs(said.x - lights.max()!) < 1e-3, "\(Palettes.names[palette])")
            #expect(abs(said.y - (Palettes.names[palette] == "Mono" ? 0.512 : 1)) < 1e-3)
        }
        let black = CoverColors(.zero, .zero, .zero, .zero)
        #expect(try answer(Palettes.cover, black).1.y == 1)
    }

    /// Four stops and back to the first, which `Palettes.neon` repeats for the swatches.
    @Test func neonHasTheColorsOfItsSwatch() throws {
        let swatch = PaletteSwatch(palette: Palettes.own, own: Palettes.neon)
        #expect(swatch.stops.count == 9)
        let stops = Palettes.neon.indices.map { Float($0) / Float(Palettes.neon.count - 1) }
        let colors = try SharedShader.answers("float4(neon(x), 1)", stops.map { (VizUniforms(), $0) })
        for (color, stop) in zip(colors, Palettes.neon) {
            #expect(simd_distance(color, SIMD4(stop, 1)) < 1e-5)
        }
    }

    // MARK: - The bands

    /// Above 1 Sensitivity lifts what is quiet and hardly touches what is loud. As a factor it would make every loud note
    /// three times as loud and three times as far to fall, and whatever large follows it would flash.
    @Test func sensitivityLiftsWhatIsQuiet() throws {
        let bands: [Float] = [0, 0.1, 0.3, 0.6, 0.9, 1, 1.4]
        func heard(at sensitivity: Float, _ most: String = "") throws -> [Float] {
            var u = VizUniforms()
            u.sensitivity = sensitivity
            return try SharedShader.answers("float4(heard(u, x\(most)))", bands.map { (u, $0) }).map(\.x)
        }
        let plain = try heard(at: 1)
        #expect(zip(plain, bands).allSatisfy { abs($0 - min($1, 1)) < 1e-5 })
        #expect(try zip(heard(at: 0.5), plain).allSatisfy { abs($0 - $1 / 2) < 1e-5 })

        let loud = try heard(at: 3)
        #expect(loud.allSatisfy { $0 <= 1 } && loud[0] == 0)
        #expect(zip(loud, loud.dropFirst()).allSatisfy { $0 <= $1 })
        let lifted = zip(loud, plain).map { $0 - $1 }
        #expect(lifted[2] > 0.3 && lifted[4] < 0.11)
        // From a quiet note to a loud one it is no farther than it was.
        #expect(loud[4] - loud[2] < plain[4] - plain[2])

        // And no further than `most`.
        #expect(try heard(at: 3, ", 1.3") == heard(at: 1.3))
    }

    // MARK: - The beat

    private func uniforms(
        beats: Float, beatInBar: Float = 0, beatsPerBar: Float = 4, strength: Float = 1, bpm: Float = 120
    ) -> VizUniforms {
        var u = VizUniforms()
        (u.beats, u.beatPhase, u.bpm) = (beats, beats - beats.rounded(.down), bpm)
        (u.beatInBar, u.beatsPerBar, u.beatStrength) = (beatInBar, beatsPerBar, strength)
        return u
    }

    /// Beat 9 is the third of its bar here, so a bar began with beat 7. The Count says nothing about that by itself.
    @Test(arguments: [3, 4, 5, 6, 7])
    func anyBeatKnowsItsPlaceInTheBar(beatsPerBar: Int) throws {
        let u = uniforms(beats: 9.7, beatInBar: 2, beatsPerBar: Float(beatsPerBar))
        let places = try SharedShader.answers("float4(inBar(u, x), 0, 0, 0)", (0...30).map { (u, Float($0)) })
        for (beat, place) in places.enumerated() {
            let expected = ((beat - 7) % beatsPerBar + beatsPerBar) % beatsPerBar
            #expect(abs(place.x - Float(expected)) < 0.001, "beat \(beat)")
        }
        // Between two beats it goes on evenly.
        #expect(
            try abs(
                #require(SharedShader.answers("float4(inBar(u, u.beats), 0, 0, 0)", [(u, 0)]).first).x - 2.7)
                < 0.001)
    }

    /// It never goes back, takes as long as the music for every beat, and is ahead of it in between. Without a beat to
    /// go by it is the Count itself.
    @Test func leapingGetsThereWithTheBeat() throws {
        let beats = (0...400).map { 6 + Float($0) / 100 }
        for strength: Float in [0, 0.25, 0.5, 1] {
            let ahead = try SharedShader.answers(
                "float4(leaps(u), 0, 0, 0)", beats.map { (uniforms(beats: $0, strength: strength), 0) }
            ).map(\.x)
            for (index, beat) in beats.enumerated() {
                let phase = beat - beat.rounded(.down)
                #expect(ahead[index] >= beat - 1e-4 && ahead[index] < beat.rounded(.down) + 1.001)
                if index > 0 { #expect(ahead[index] >= ahead[index - 1] - 1e-4) }
                if strength == 0 { #expect(abs(ahead[index] - beat) < 1e-4) }
                // Most of the way within the first quarter of a beat.
                if strength == 1, abs(phase - 0.25) < 0.001 {
                    #expect(ahead[index] - beat.rounded(.down) > 0.65)
                }
            }
        }
    }

    /// Nor after an hour and after a day of music, in any of a minute's frames. The numbers come from the composer,
    /// because what it makes of a large Count is what this is about. From frame to frame a Float is off by its last
    /// digit, a hundredth of a beat after a day.
    @Test(arguments: [0.0, 1_400, 7_680, 184_320])
    func leapingNeverGoesBack(start: Double) throws {
        var (composer, moment) = (FrameComposer(), SongMoment())
        (moment.strength, moment.period) = (1, 60 / 128)
        let questions = (0..<3_600).map { frame in
            moment.beats = start + Double(frame) / 60 / moment.period
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: 0, dt: 1 / 60, reduceMotion: false,
                music: nil)
            let u = composer.uniforms(
                tuning: VisualizerTuning(), descriptor: BarsVisualizer.descriptor, resolution: .zero,
                sinceBuild: 1)
            return (u: u, x: Float(0))
        }
        let ahead = try SharedShader.answers("float4(leaps(u), inBar(u, u.beats), 0, 0)", questions)
        for (one, other) in zip(ahead, ahead.dropFirst()) {
            #expect(other.x > one.x - 0.02 && other.x < one.x + 0.5)
        }
    }

    @Test func threeOfThemAreInSeconds() throws {
        // 0.4 s a beat.
        let u = uniforms(beats: 9.75, beatInBar: 2, bpm: 150)
        let seconds = try #require(
            try SharedShader.answers("float4(sinceBeat(u), toBeat(u), sinceBar(u), 0)", [(u, 0)]).first)
        #expect(simd_distance(seconds, SIMD4(0.3, 0.1, 1.1, 0)) < 1e-4)
    }

    /// `SongClock` holds the phase at 0.95 where the Hits lead, until the next one comes. What a beat has sent off is
    /// gone by then, or it would stand still on the canvas.
    @Test func whatABeatSentOffIsGoneBeforeTheNext() throws {
        let phases = (0..<100).map { Float($0) / 100 }
        let left = try SharedShader.answers(
            "float4(underway(u), 0, 0, 0)", phases.map { (uniforms(beats: 9 + $0, strength: 0.8), 0) }
        ).map(\.x)
        for (phase, left) in zip(phases, left) {
            if phase <= 0.55 { #expect(abs(left - 0.8) < 1e-3) }
            if phase >= 0.95 { #expect(left < 1e-4) }
        }
        #expect(zip(left, left.dropFirst()).allSatisfy { $1 <= $0 + 1e-6 })
    }
}
