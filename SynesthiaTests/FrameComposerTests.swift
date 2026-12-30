import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the per-frame state every visualizer is handed.
///
/// `VizUniformsTests` pins the byte *layout*; this pins the *values*. Nothing
/// did before, because all of it lived in private methods on a `Coordinator`
/// whose only initializer wanted a live `MTLDevice` and the `AppState`
/// singleton — which builds four audio engines and starts notification
/// observers. Taking the clock as an argument is what made it reachable.
@MainActor
struct FrameComposerTests {

    private let descriptor = BarsVisualizer.descriptor

    /// `kick` is the Analyzer's bass Envelope, and `moment` what the clock says.
    private func compose(
        _ composer: inout FrameComposer,
        kick: Float = 0,
        trebleBeat: Float = 0,
        level: Float = 0,
        moment: SongMoment = SongMoment(),
        dt: Float = 1.0 / 60,
        sinceBuild: Float = 10,
        speed: Double = 1.0,
        reduceMotion: Bool = false,
        tuning: VisualizerTuning? = nil
    ) -> VizUniforms {
        var snapshot = AudioSnapshot()
        snapshot.beat = kick
        snapshot.trebleBeat = trebleBeat
        snapshot.level = level
        snapshot.bass = level
        snapshot.mid = level
        snapshot.treble = level
        var settings = tuning ?? VisualizerTuning()
        if tuning == nil { settings.speed = speed }
        composer.advance(
            snapshot: snapshot, moment: moment, time: 1, dt: dt, reduceMotion: reduceMotion,
            music: nil)
        return composer.uniforms(
            tuning: settings,
            descriptor: descriptor,
            resolution: SIMD2(1920, 1200),
            sinceBuild: sinceBuild)
    }

    // MARK: - Hits

    /// The whole reason the host derives hits: the envelope decays smoothly,
    /// so a shader sees "loud-ish" for thirty frames after one kick. An
    /// impulse has to land on exactly one of them.
    @Test func aSustainedEnvelopeFiresExactlyOneHit() {
        var composer = FrameComposer()
        var hits = 0
        let envelope = [Float(0)] + stride(from: Float(0.9), to: 0.3, by: -0.02).map { $0 }
        for value in envelope {
            let uniforms = compose(&composer, kick: value)
            #expect(uniforms.kick == value)
            if uniforms.kickHit == 1 { hits += 1 }
        }
        #expect(hits == 1)
    }

    /// The envelopes wobble while decaying; the +0.25 threshold exists for
    /// exactly this, and a bare `>` would fire on the wobble.
    @Test func wobbleBelowTheThresholdDoesNotFire() {
        var composer = FrameComposer()
        _ = compose(&composer, kick: 0.5)
        #expect(compose(&composer, kick: 0.6).kickHit == 0)
        #expect(compose(&composer, kick: 0.9).kickHit == 1)
    }

    /// Treble has its own, higher bar than bass — 0.30 against 0.25 — so a
    /// jump can be a kick without being a hi-hat.
    @Test func trebleHasItsOwnHigherThreshold() {
        var composer = FrameComposer()
        let both = compose(&composer, kick: 0.28, trebleBeat: 0.28)
        #expect(both.kickHit == 1)
        #expect(both.trebleHit == 0)

        var other = FrameComposer()
        #expect(compose(&other, trebleBeat: 0.31).trebleHit == 1)
    }

    /// The picture waits for the sound, and what there was fades. It is back when the sound is, and nothing has been hit.
    /// What comes in while it waits is one hit and not one in every frame.
    @Test func whatComesBackIsNotAHit() {
        var composer = FrameComposer()
        func hits(_ envelope: Float, waiting: Bool) -> [Float] {
            var snapshot = AudioSnapshot()
            (snapshot.beat, snapshot.trebleBeat, snapshot.isWaiting) = (envelope, envelope, waiting)
            composer.advance(
                snapshot: snapshot, moment: SongMoment(), time: 1, dt: 1 / 60, reduceMotion: false, music: nil
            )
            let uniforms = composer.uniforms(
                tuning: VisualizerTuning(), descriptor: descriptor, resolution: SIMD2(1920, 1200),
                sinceBuild: 1)
            return [uniforms.kickHit, uniforms.trebleHit]
        }
        #expect(hits(0.8, waiting: false) == [1, 1])
        for faded in [0.8, 0.5, 0.2, 0] as [Float] { #expect(hits(faded, waiting: true) == [0, 0]) }
        #expect(hits(0.8, waiting: false) == [0, 0])
        #expect(hits(0.4, waiting: false) == [0, 0])
        #expect(hits(1, waiting: true) == [1, 1])
        for faded in [1, 0.6, 0.1] as [Float] { #expect(hits(faded, waiting: true) == [0, 0]) }
        #expect(hits(0.9, waiting: false) == [0, 0])
        #expect(hits(0.3, waiting: false) == [0, 0] && hits(1, waiting: false) == [1, 1])
    }

    /// The Pulse is the clock's business alone. Whether a Hit sets one off depends on what `SongClock` makes of it, so
    /// here one goes by without the other. `FrameClockTests` has the two together, in whole songs.
    @Test func aHitIsNotAPulse() {
        var composer = FrameComposer()
        let hit = compose(&composer, kick: 1)
        #expect(hit.kickHit == 1 && hit.beatHit == 0 && hit.beat == 0 && hit.beatCount == 0)
        var moment = SongMoment()
        (moment.pulses, moment.sincePulse, moment.pulseStrength) = (1, 0.01, 0.5)
        let pulse = compose(&composer, kick: 0.9, moment: moment)
        #expect(pulse.kickHit == 0 && pulse.beatHit == 1 && pulse.beatCount == 1)
        #expect(abs(pulse.beat - 0.5 * exp(-0.07)) < 1e-6)
    }

    // MARK: - The clock

    @Test func whatTheClockSaysReachesTheUniforms() {
        var composer = FrameComposer()
        var moment = SongMoment()
        (moment.beats, moment.beatInBar, moment.beatsPerBar, moment.bar) = (101.25, 2, 3, 40)
        (moment.section, moment.period, moment.strength) = (5, 0.4, 0.5)
        (moment.hasGrid, moment.confidence) = (true, 0.75)
        let u = compose(&composer, moment: moment)
        #expect(u.beats == 101.25 && u.beatPhase == 0.25)
        #expect(u.beatInBar == 2 && u.beatsPerBar == 3 && u.bar == 40 && u.barPhase == 0.75)
        #expect(u.section == 5 && u.bpm == 150 && u.clockConfidence == 0.75 && u.beatStrength == 0.5)
    }

    /// The clock has no confidence when it has just begun and after every Reading that misses, and runs all the same. A
    /// visualizer that took this for no clock at all would lose the beat for two seconds and more. But a clock is worth
    /// nothing to it as long as the Count has no beat there, nor when the grid is gone and the last beat isn't over yet.
    @Test func onlyWithoutABeatIsThereNoConfidence() {
        var composer = FrameComposer()
        func confidence(_ hasGrid: Bool, _ confidence: Double, strength: Double = 0.2) -> Float {
            var moment = SongMoment()
            (moment.hasGrid, moment.confidence, moment.strength) = (hasGrid, confidence, strength)
            return compose(&composer, moment: moment).clockConfidence
        }
        #expect(confidence(false, 0) == 0 && confidence(false, 0, strength: 0) == 0)
        #expect(confidence(true, 1, strength: 0) == 0)
        #expect(confidence(true, 0) == VizUniforms.leastConfidence)
        #expect(confidence(true, 1.0 / 3) == Float(1.0 / 3))
        #expect(confidence(true, 1) == 1)
    }

    /// After hours the Count is too large for a Float to say where between two beats it is. The phase says it anyway.
    @Test func thePhaseStaysExactForDays() {
        var composer = FrameComposer()
        var moment = SongMoment()
        moment.beats = 1_000_000.3
        #expect(abs(compose(&composer, moment: moment).beatPhase - 0.3) < 1e-6)
    }

    /// Just before a beat a Float rounds the Count up to it, a few minutes into the music already. Whatever goes by the
    /// Count and its phase would be a whole beat ahead for one frame, and then go back.
    @Test func theCountAndItsPhaseAreInTheSameBeat() {
        var composer = FrameComposer()
        var moment = SongMoment()
        for beat in [0.0, 7, 1_410, 15_424, 1_048_575] {
            for phase in [0, 1e-9, 0.3, 0.999, 0.99999, 1 - 1e-9] {
                moment.beats = beat + phase
                let u = compose(&composer, moment: moment)
                #expect(u.beats.rounded(.down) == Float(beat), "\(beat) + \(phase)")
                #expect(u.beatPhase < 1 && abs(Double(u.beatPhase) - phase) < 1e-6, "\(beat) + \(phase)")
            }
        }
    }

    /// A window that opens in the middle of a song, or one that hasn't drawn for a while, sees at most one Pulse
    /// begin.
    @Test func thePulsesBeforeTheFirstFrameDontCount() {
        var composer = FrameComposer()
        var moment = SongMoment()
        moment.pulses = 500
        #expect(compose(&composer, moment: moment).beatHit == 0)
        moment.pulses = 507
        let u = compose(&composer, moment: moment)
        #expect(u.beatHit == 1 && u.beatCount == 1)
    }

    // MARK: - The song

    /// Nobody knows any of it yet, and what isn't known is far away.
    @Test func theSongIsAtRestUntilSomebodyKnows() {
        var composer = FrameComposer()
        let u = compose(&composer)
        #expect(u.toDrop == 1000 && u.sinceDrop == 1000 && u.drop == 0)
        #expect(
            [u.energy, u.build, u.sectionPhase, u.vocal, u.drum, u.bassLine, u.other].allSatisfy { $0 == 0 })
    }

    /// How far away a Drop is counts in beats. `drop` itself fades in seconds, to a third in 1.2 whatever the tempo.
    @Test func whatTheSongDoesReachesTheUniforms() {
        var composer = FrameComposer()
        var moment = SongMoment()
        moment.period = 0.4
        (moment.energy, moment.build, moment.sectionPhase) = (0.7, 0.5, 0.25)
        (moment.vocal, moment.drum, moment.bassLine, moment.other) = (0.1, 0.2, 0.3, 0.4)
        (moment.sinceDrop, moment.toDrop) = (3, 20)
        let u = compose(&composer, moment: moment)
        #expect(u.energy == 0.7 && u.build == 0.5 && u.sectionPhase == 0.25)
        #expect(u.vocal == 0.1 && u.drum == 0.2 && u.bassLine == 0.3 && u.other == 0.4)
        #expect(u.sinceDrop == 3 && u.toDrop == 20)
        #expect(abs(u.drop - 1 / 3) < 0.01)
        moment.sinceDrop = 0
        #expect(compose(&composer, moment: moment).drop == 1)
    }

    // MARK: - Counters

    /// Both counters wrap well inside 2^24, where a Float still counts whole
    /// numbers exactly — past that a long session would start skipping values
    /// and anything stepping per beat would stutter.
    @Test func countersWrapInsideExactFloatIntegers() {
        #expect(FrameComposer.next(0) == 1)
        #expect(FrameComposer.next(1_048_574) == 1_048_575)
        #expect(FrameComposer.next(1_048_575) == 0)
        #expect(Float(1_048_576) < Float(sign: .plus, exponent: 24, significand: 1))
    }

    @Test func everyPulseIsCounted() {
        var composer = FrameComposer()
        var moment = SongMoment()
        #expect(compose(&composer, moment: moment).beatCount == 0)
        for count in 1...3 {
            moment.pulses += 1
            #expect(compose(&composer, moment: moment).beatCount == Float(count))
            #expect(compose(&composer, moment: moment).beatCount == Float(count))
        }
    }

    @Test func theFrameCounterAdvancesEveryFrame() {
        var composer = FrameComposer()
        #expect(compose(&composer).frame == 1)
        #expect(compose(&composer).frame == 2)
    }

    // MARK: - Intro ramp

    @Test func introRampsZeroToOneAcrossTheBuildWindow() {
        var composer = FrameComposer()
        #expect(compose(&composer, sinceBuild: 0).intro == 0)
        #expect(
            abs(compose(&composer, sinceBuild: FrameComposer.introDuration / 2).intro - 0.5) < 0.001)
        #expect(compose(&composer, sinceBuild: FrameComposer.introDuration).intro == 1)
        // Clamped: a visualizer that has been up for an hour is not at 5000.
        #expect(compose(&composer, sinceBuild: 3600).intro == 1)
    }

    // MARK: - Reduce Motion

    /// Damping the inputs is what makes Reduce Motion work without any
    /// cooperation from a shader, and the transients are the flash source, so
    /// they are damped hardest.
    @Test func reduceMotionDampsTheTransientsAndHalvesSpeed() {
        var plainComposer = FrameComposer()
        var calmComposer = FrameComposer()
        var moment = SongMoment()
        (moment.strength, moment.sincePulse, moment.pulseStrength) = (1, 0.02, 1)
        moment.sinceDrop = 0.2
        let plain = compose(&plainComposer, kick: 0.8, moment: moment)
        let calm = compose(&calmComposer, kick: 0.8, moment: moment, reduceMotion: true)

        #expect(calm.speed == plain.speed * 0.5)
        #expect(calm.sensitivity == plain.sensitivity * 0.75)
        for transient in [\VizUniforms.beat, \.beatStrength, \.kick, \.drop] {
            #expect(plain[keyPath: transient] > 0.7)
            #expect(calm[keyPath: transient] == plain[keyPath: transient] * 0.25)
        }
        // Where the music is stays what it is, or nothing would be in time any more.
        #expect(calm.beats == plain.beats && calm.bpm == plain.bpm && calm.sinceDrop == plain.sinceDrop)
        #expect(calm.reduceMotion == 1)
        #expect(plain.reduceMotion == 0)
    }

    /// One-pole smoothing over the same wall time must land in the same place
    /// at 60 and 120 fps — the reason it is written as `1 - exp(-dt / 0.4)`
    /// rather than a fixed per-frame fraction.
    @Test func reduceMotionSmoothingIsFrameRateIndependent() {
        var slow = FrameComposer()
        var fast = FrameComposer()
        var slowLevel: Float = 0
        var fastLevel: Float = 0
        for _ in 0..<60 {
            slowLevel = compose(&slow, level: 1, dt: 1.0 / 60, reduceMotion: true).level
        }
        for _ in 0..<120 {
            fastLevel = compose(&fast, level: 1, dt: 1.0 / 120, reduceMotion: true).level
        }
        #expect(abs(slowLevel - fastLevel) < 0.01)
        // …and it is actually smoothing, not passing the level through.
        #expect(slowLevel < 0.95)
    }

    /// Where nobody knows of a Drop, the bass that comes back stands for one. With Reduce Motion the bass in the uniforms
    /// takes a second to come up, and in that no visualizer has ever heard it.
    @Test(arguments: [false, true]) func theBassThatComesBackIsHeardOnce(reduceMotion: Bool) {
        func rises(hasGrid: Bool) -> [VizUniforms] {
            var (composer, moment) = (FrameComposer(), SongMoment())
            moment.hasGrid = hasGrid
            return (0..<900).map { frame in
                moment.energy = frame < 600 ? 0.2 : 0.9
                return compose(
                    &composer, level: frame < 600 ? 0.1 : 0.8, moment: moment, reduceMotion: reduceMotion)
            }
        }
        let frames = rises(hasGrid: false), hits = frames.indices.filter { frames[$0].riseHit > 0.5 }
        #expect(hits.count == 1 && (600..<630).contains(hits.first ?? 0), "\(hits)")
        #expect(frames[..<600].allSatisfy { $0.sinceRise == VizUniforms.farAway })
        if let hit = hits.first {
            #expect(frames[hit].sinceRise == 0)
            #expect(abs(frames[hit + 120].sinceRise - 2) < 0.01, "in seconds")
        }
        #expect(rises(hasGrid: true).allSatisfy { $0.riseHit == 0 && $0.sinceRise == VizUniforms.farAway })
    }

    /// In a long break the clock can lose the beat and find it again just after the bass is back. Then it hears the Drop
    /// late, here by less than two beats, or as if it were on this very moment. For whoever takes a Rise for a Drop that one has been
    /// already, and for everybody else it comes. A Drop well after a Rise is another one.
    @Test(arguments: [nil, 0.2, 0.8], [0, 0.1, 1.2, 1.9])
    func aDropHasOneBurst(sinceRise: Double?, sinceDrop: Double) {
        var (composer, moment) = (FrameComposer(), SongMoment())
        var before = VizUniforms.farAway
        var (drops, bursts) = (0, 0)
        func show(_ level: Float) -> VizUniforms {
            let u = compose(&composer, level: level, moment: moment)
            drops += SongMoment.isDrop(u.sinceDrop, after: before) ? 1 : 0
            bursts += u.isDrop(after: before) || u.riseHit > 0.5 ? 1 : 0
            before = u.sinceDrop
            return u
        }
        moment.energy = 0.2
        for _ in 0..<600 { #expect(show(0.1).riseHit == 0) }
        moment.energy = 0.9
        if let sinceRise {
            while show(0.8).riseHit < 0.5 {}
            for _ in 0..<Int(sinceRise * 60) { _ = show(0.8) }
        }
        #expect(drops == 0 && bursts == (sinceRise == nil ? 0 : 1))
        (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
        for frame in 0..<240 {
            moment.sinceDrop = sinceDrop + Double(frame) / 60 / moment.period
            let u = show(0.8)
            #expect(u.riseHit == 0 && u.sinceDrop == Float(moment.sinceDrop))
        }
        let isTheSame = sinceRise.map { $0 < max(sinceDrop, 0.5) * moment.period + 0.1 } ?? false
        #expect(drops == 1 && bursts == (sinceRise == nil || isTheSame ? 1 : 2))
        // The next one is one again.
        moment.sinceDrop = 0
        _ = show(0.8)
        #expect(drops == 2 && bursts == (sinceRise == nil || isTheSame ? 2 : 3))
    }

    /// It can be much later than two beats. Then it is no burst for anybody, but its Section begins, and whoever has changed
    /// the scene with the Rise has to know that. A Rise well before the Drop had nothing to do with it.
    @Test(arguments: [3.4, 8, 18], [nil, -0.2, 1])
    func aDropOfARiseCanBeHeardLate(sinceDrop: Double, sooner: Double?) {
        var (composer, moment) = (FrameComposer(), SongMoment())
        moment.energy = 0.2
        for _ in 0..<600 { _ = compose(&composer, level: 0.1, moment: moment) }
        moment.energy = 0.9
        if let sooner {
            while compose(&composer, level: 0.8, moment: moment).riseHit < 0.5 {}
            for _ in 0..<Int((sinceDrop * moment.period + sooner) * 60) {
                _ = compose(&composer, level: 0.8, moment: moment)
            }
        }
        (moment.hasGrid, moment.confidence, moment.sinceDrop) = (true, 1, sinceDrop)
        let u = compose(&composer, level: 0.8, moment: moment)
        #expect(!u.isDrop(after: VizUniforms.farAway))
        #expect(u.isDropOfRise(after: VizUniforms.farAway) == (sooner == -0.2))
        #expect(!u.isDropOfRise(after: Float(sinceDrop)))
    }

    /// The smoother follows the music even while nothing reads it, so turning
    /// Reduce Motion on in a loud passage doesn't black the picture out first.
    @Test func reduceMotionStartsFromTheLevelTheMusicIsAt() {
        var composer = FrameComposer()
        for _ in 0..<240 { _ = compose(&composer, level: 1) }
        #expect(compose(&composer, level: 1, reduceMotion: true).level > 0.95)
    }

    // MARK: - Two visualizers in one frame

    /// During a crossfade both visualizers draw in every frame. They have to see
    /// the same hit, and it has to count once.
    @Test func twoVisualizersInOneFrameSeeTheSameMusic() {
        var composer = FrameComposer()
        func both() -> [VizUniforms] {
            [BarsVisualizer.descriptor, NebulaVisualizer.descriptor].map {
                composer.uniforms(
                    tuning: VisualizerTuning(), descriptor: $0, resolution: SIMD2(1920, 1200), sinceBuild: 1)
            }
        }
        var (snapshot, moment) = (AudioSnapshot(), SongMoment())
        func advance() {
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: 1.0 / 60, reduceMotion: false, music: nil)
        }
        advance()
        snapshot.beat = 1
        moment.pulses = 1
        advance()

        for uniforms in both() {
            #expect(uniforms.beatHit == 1 && uniforms.kickHit == 1)
            #expect(uniforms.beatCount == 1)
            #expect(uniforms.frame == 2)
        }
        advance()
        #expect(both().allSatisfy { $0.beatHit == 0 && $0.kickHit == 0 && $0.beatCount == 1 })
    }

    // MARK: - The cover

    private static let red = CoverColors(
        [0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
    private static let blue = CoverColors(
        [0.2, 0.4, 0.9], [0.3, 0.8, 0.9], [0.5, 0.4, 0.9], [0.8, 0.8, 0.9])

    /// The past belongs to the frame as much as the uniforms do. It used to be a call of its own, which every host had
    /// to remember.
    @Test func thePastMovesOnWithTheFrame() throws {
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var (composer, moment) = (FrameComposer(), SongMoment())
        moment.hasGrid = true
        for frame in 0...8 {
            moment.beats = 10 + Double(frame) / 4
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: 0, dt: 1.0 / 60, reduceMotion: false,
                music: music)
        }
        // The first frame has no other to count from, so it goes by the seconds.
        #expect(abs(music.beats - 2 - 1.0 / 30) < 1e-6)
    }

    /// What every one of the app's visualizers gets in a frame, with the palette Cover picked in all of them.
    private func covered(
        _ composer: inout FrameComposer, _ cover: CoverColors?, dt: Float = 1.0 / 60,
        stored: Int = Palettes.cover
    ) -> [VizUniforms] {
        composer.advance(
            snapshot: AudioSnapshot(), moment: SongMoment(), cover: cover, time: 0, dt: dt,
            reduceMotion: false, music: nil)
        return VisualizerRegistry.shared.all.map {
            composer.uniforms(
                tuning: VisualizerTuning(paletteIndex: stored), descriptor: $0, resolution: SIMD2(1920, 1200),
                sinceBuild: 1)
        }
    }

    @Test func theFourColorsOfTheCoverAreHandedOn() {
        var composer = FrameComposer()
        let all = covered(&composer, Self.red)
        #expect(all.count >= 5)
        for u in all {
            #expect(u.palette == Float(Palettes.cover))
            #expect(u.cover == Self.red)
            #expect([u.cover0, u.cover1, u.cover2] == [0.9, 0.2, 0.2])
            #expect([u.cover9, u.cover10, u.cover11] == [0.9, 0.8, 0.7])
            // The palette runs through them, a quarter apart.
            for index in 0..<4 {
                #expect(simd_distance(u.paletteWave.color(Float(index) / 4), Self.red[index]) < 1e-5)
            }
        }
    }

    /// No shader ever sees Cover without a cover, nor Own where a visualizer has no colors of its own.
    @Test func withoutACoverThereIsTheDefaultPalette() {
        var composer = FrameComposer()
        for (descriptor, u) in zip(VisualizerRegistry.shared.all, covered(&composer, nil)) {
            #expect(u.palette == Float(descriptor.palette))
        }
        for (descriptor, u) in zip(
            VisualizerRegistry.shared.all, covered(&composer, Self.red, stored: Palettes.own))
        {
            #expect(u.palette == Float(descriptor.ownColors.isEmpty ? descriptor.palette : Palettes.own))
        }
        // And when it goes away again.
        #expect(covered(&composer, Self.red).allSatisfy { $0.palette == Float(Palettes.cover) })
        #expect(covered(&composer, nil).allSatisfy { $0.palette != Float(Palettes.cover) })

        let made = VisualizerDescriptor(
            id: "made-up", name: "", tagline: "", palette: 2, ownColors: Palettes.neon, energy: 0...1,
            isBright: false, options: []
        ) { _, _, _ in throw VisualizerError.allocationFailed("not built here") }
        func uniforms(_ stored: Int) -> VizUniforms {
            composer.uniforms(
                tuning: VisualizerTuning(paletteIndex: stored), descriptor: made, resolution: .zero,
                sinceBuild: 1)
        }
        #expect(uniforms(Palettes.cover).palette == 2 && uniforms(4).palette == 4)
        // What has only a place in the palette to go by gets the visualizer's own colors too, and not Prism.
        let own = uniforms(Palettes.own)
        #expect(own.palette == 5)
        for index in 0..<4 {
            #expect(simd_distance(own.paletteWave.color(Float(index) / 4), Palettes.neon[index]) < 1e-5)
        }
    }

    /// The colors of the next song's cover come in over most of a second, in all of the visualizers, on every step of
    /// the way and never after it.
    @Test func whenOneCoverFollowsAnotherAllOfThemChange() {
        var composer = FrameComposer()
        _ = covered(&composer, Self.red)
        let before = covered(&composer, Self.red)
        var last = before
        let frames = Int(FrameComposer.coverDuration * 60)
        for frame in 0...frames + 2 {
            let now = covered(&composer, Self.blue)
            for (one, other) in zip(last, now) {
                // Never a cut.
                for index in 0..<4 { #expect(simd_distance(one.cover[index], other.cover[index]) < 0.05) }
                if frame > 1, frame < frames - 1 { #expect(one.paletteWave != other.paletteWave) }
            }
            last = now
        }
        for (one, other) in zip(before, last) {
            #expect(other.cover == Self.blue)
            #expect(one.paletteWave != other.paletteWave)
        }
        let rested = covered(&composer, Self.blue)
        for (one, other) in zip(last, rested) {
            #expect(one.cover == other.cover && one.paletteWave == other.paletteWave)
        }
    }

    /// Somebody skips through an album. Each cover starts from the colors that are showing.
    @Test func aThirdCoverComesInFromWhereTheSecondOneHadGot() {
        var composer = FrameComposer()
        _ = covered(&composer, Self.red)
        for _ in 0..<20 { _ = covered(&composer, Self.blue) }
        let halfway = covered(&composer, Self.blue)[0].cover
        #expect(halfway != Self.red && halfway != Self.blue)
        let next = covered(&composer, Self.red)[0].cover
        for index in 0..<4 { #expect(simd_distance(halfway[index], next[index]) < 0.05) }
    }

    // MARK: - Options

    /// Guards the descriptor → `p[]` mapping that `VizUniformsTests` can only
    /// pin structurally: the option's *declared* slot is what the value lands
    /// in, not its position in the popover.
    @Test func optionValuesReachTheSlotsTheyDeclare() {
        var composer = FrameComposer()
        var tuning = VisualizerTuning()
        for (index, option) in descriptor.options.enumerated() {
            tuning.options[option.id] = Double(index) + 1
        }
        let uniforms = compose(&composer, tuning: tuning)
        for option in descriptor.options {
            // A choice only has as many values as it has names.
            #expect(uniforms[parameter: option.slot] == Float(tuning.value(for: option)), "\(option.id)")
        }
    }

    /// An option the user hasn't touched arrives at its default, not zero.
    @Test func untouchedOptionsArriveAtTheirDefaults() {
        var composer = FrameComposer()
        let uniforms = compose(&composer, tuning: VisualizerTuning())
        for option in descriptor.options {
            #expect(uniforms[parameter: option.slot] == Float(option.defaultValue), "\(option.id)")
        }
    }
}
