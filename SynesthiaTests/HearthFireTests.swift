import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for what the fire of Holidays gets to burn, what the lights above it do, and when its logs break. What the gas
/// makes of that is up to the shaders.
@MainActor
@Suite(.takesTurns)
struct HearthFireTests {

    /// An evening by the fire, frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Evening {
        /// The song. `go` moves its Count on, with 120 beats a minute.
        var moment = SongMoment()
        var bands = [Float](repeating: 0.5, count: AudioSnapshot.bandCount)
        var (level, bass, treble): (Float, Float, Float) = (0.5, 0.5, 0.4)
        var isCalm = false
        var sparks: Float = 1
        var height: Float = 1
        var tuning = VisualizerTuning.defaults(for: HolidaysVisualizer.descriptor)
        private(set) var fire = HearthFire()
        /// The steps of the last frame.
        private(set) var steps: [HearthFire.Step] = []
        private(set) var u = VizUniforms()
        private var (composer, follower) = (FrameComposer(), SongFollower())
        private var time = 0.0

        var look: HearthFire.Look { fire.look }

        init() {
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
            (moment.energy, moment.drum) = (0.7, 0.8)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 60) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            (moment.beatInBar, moment.bar) = (Int(beat) % 4, Int(beat) / 4)
            moment.sincePulse += dt
            moment.sinceDrop += dt / moment.period
            if beat > before { (moment.pulses, moment.sincePulse) = (moment.pulses + 1, 0) }
            burn(dt)
        }

        /// So many seconds of it, and what `look` makes of every frame.
        @discardableResult mutating func go<Value>(
            seconds: Double, dt: Double = 1.0 / 60, _ look: (Evening) -> Value
        ) -> [Value] {
            (0..<Int((seconds / dt).rounded())).map { _ in
                go(dt)
                return look(self)
            }
        }

        mutating func go(seconds: Double) { go(seconds: seconds) { _ in } }

        /// The next frame where nobody listens for the beat. `sinceHit` is how long ago the last Hit was, in seconds,
        /// if there was one.
        mutating func roll(sinceHit: Double?, _ dt: Double = 1.0 / 60) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.loudness = 40 * level - 40
            if let sinceHit { snapshot.beat = Float(exp(-8 * sinceHit)) }
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            burn(dt)
        }

        private mutating func burn(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.level, snapshot.bass, snapshot.treble) = (level, bass, treble)
            snapshot.bands = bands
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            u = composer.uniforms(
                tuning: tuning,
                descriptor: HolidaysVisualizer.descriptor,
                resolution: SIMD2(1920, 1200), sinceBuild: 10)
            steps = fire.go(u, snapshot, sparks: sparks, height: height)
        }
    }

    // MARK: - Steps

    /// The shaders read these bytes as structs of their own.
    @Test func theShadersHaveTheSameStructs() {
        #expect(MemoryLayout<HearthFire.Step>.stride == 240)
        #expect(MemoryLayout<HolidaysVisualizer.Frame>.stride == 288)
        #expect(MemoryLayout<HearthRoom.Order>.stride == 48)
    }

    /// The gas always goes the same way in a second, whatever the display does.
    @Test(arguments: [24.0, 30, 60, 120, 144])
    func aSecondIsAsLongAtAnyFrameRate(fps: Double) {
        var evening = Evening()
        let steps = evening.go(seconds: 10, dt: 1 / fps) { $0.steps }.flatMap { $0 }
        #expect(abs(steps.count - 600) <= 1)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $1.number == $0.number + 1 })
        let gas = steps.reduce(0) { $0 + $1.dt }, sparks = steps.reduce(0) { $0 + $1.sparks }
        // At 60 fps.
        #expect(abs(gas - 6.47) < 0.15, "\(gas)")
        #expect(abs(sparks - 251) < 5, "\(sparks)")
    }

    /// No display is a clock. A frame that is a little too short or too long has as many steps as the others, or sparks
    /// and the tips of the flames would stand still and then jump.
    @Test(arguments: [(60.0, 1), (30.0, 2)])
    func aFrameThatIsALittleOffHasItsSteps(fps: Double, count: Int) {
        var evening = Evening()
        /// Up to a millisecond early or late, and never twice alike.
        func seen(_ frame: Int) -> Double { Double(frame) / fps + 0.001 * sin(Double(frame * frame) * 1.7) }
        var counts: Set<Int> = []
        for frame in 1..<3_000 {
            evening.go(seen(frame) - seen(frame - 1))
            counts.insert(evening.steps.count)
            // And after a long one.
            if frame % 500 == 0 { evening.go(0.5) }
        }
        #expect(counts == [count])
    }

    /// After a window has been hidden for a while the fire goes on where it was.
    @Test func aLongFrameIsNotCaughtUpOn() {
        var evening = Evening()
        evening.go(seconds: 1)
        evening.go(3)
        #expect(evening.steps.count <= HearthFire.mostSteps)
        evening.go()
        #expect(evening.steps.count <= 2)
    }

    @Test func theFireBeforeTheFirstFrameIsOneToo() {
        let steps = HearthFire.warm(from: 40, count: 3)
        #expect(steps.map(\.number) == [40, 41, 42])
        let logs = HearthFire().look.logs
        for step in steps {
            #expect((0..<8).allSatisfy { step.logs[$0] == logs[$0] })
            #expect(step.sparks == 0 && step.supply > 0.4)
        }
    }

    // MARK: - What it burns

    /// Every band of the middle has a feed, from left to right, and the bass and the treble have none.
    @Test func aBandFeedsTheFlamesInItsPlace() {
        func feed(_ lit: Int) -> [Float] {
            var evening = Evening()
            evening.bands = (0..<AudioSnapshot.bandCount).map { $0 == lit ? 1 : 0 }
            evening.go(seconds: 1)
            let step = evening.steps.last!
            return (0..<16).map { step.feed[$0] }
        }
        let still = feed(-1)
        /// From 250 Hz to 2 kHz.
        let middle = 21...42
        var places: [Int] = []
        for band in 0..<AudioSnapshot.bandCount {
            let fed = zip(feed(band), still).map { $0 - $1 }
            if middle.contains(band) {
                #expect(fed.max()! > 0.15, "band \(band)")
                places.append(fed.firstIndex(of: fed.max()!)!)
            } else if band < middle.lowerBound - 1 || band > middle.upperBound + 1 {
                #expect(fed.max()! < 0.01, "band \(band)")
            }
        }
        #expect(places == places.sorted())
        #expect(Set(places).count > 12)
    }

    /// Quiet music, small fire. In silence it is smaller still, but it doesn't go out.
    @Test func theFireIsAsLargeAsTheMusicIsLoud() {
        func supply(_ level: Float) -> Float {
            var evening = Evening()
            (evening.level, evening.bass, evening.treble) = (level, level, level)
            evening.moment.energy = Double(level)
            evening.go(seconds: 6)
            return evening.steps.last!.supply
        }
        let (silent, quiet, loud) = (supply(0), supply(0.25), supply(0.9))
        #expect(silent > 0.4 && silent < quiet - 0.05 && quiet < loud - 0.3, "\(silent) \(quiet) \(loud)")
    }

    /// The automatic gain makes every part of a song as loud as the next, so the Energy has to do it alone.
    @Test func theEnergyMakesTheFireLargerByItself() {
        func supply(_ energy: Double) -> Float {
            var evening = Evening()
            evening.moment.energy = energy
            evening.go(seconds: 4)
            return evening.steps.last!.supply
        }
        #expect(supply(1) > 1.4 * supply(0.4))
    }

    @Test func theBassMakesTheCoalsGlowAndTheFireLarger() {
        func evening(_ bass: Float) -> Evening {
            var evening = Evening()
            evening.bass = bass
            evening.go(seconds: 4)
            return evening
        }
        let (without, with) = (evening(0), evening(1))
        #expect(with.look.glow > 4 * without.look.glow)
        #expect(with.steps.last!.supply > without.steps.last!.supply + 0.05)
    }

    /// At either end, and in everything that the sound has a part in.
    @Test func sensitivityReachesTheFireAndTheCandlesAndTheSparks() {
        func evening(_ sensitivity: Double) -> (supply: Float, glow: Float, candles: Float, sparks: Float) {
            var evening = Evening()
            evening.tuning.sensitivity = sensitivity
            let sparks = evening.go(seconds: 10) { $0.steps.reduce(0) { $0 + $1.sparks } }.reduce(0, +)
            return (evening.steps.last!.supply, evening.look.glow, evening.look.candles.max(), sparks)
        }
        let (low, usual, high) = (evening(0.2), evening(1), evening(3))
        for part in [\.supply, \.glow, \.candles, \.sparks]
            as [KeyPath<(supply: Float, glow: Float, candles: Float, sparks: Float), Float>]
        {
            #expect(low[keyPath: part] < 0.92 * usual[keyPath: part])
            #expect(high[keyPath: part] > 1.08 * usual[keyPath: part])
        }
    }

    @Test func speedIsHowFastTheGasGoes() {
        func gas(_ speed: Double) -> Float {
            var evening = Evening()
            evening.tuning.speed = speed
            return evening.go(seconds: 2) { $0.steps.reduce(0) { $0 + $1.dt } }.reduce(0, +)
        }
        #expect(gas(0.4) < 0.7 * gas(1) && gas(2.5) > 1.5 * gas(1))
    }

    /// It takes its time between two beats, and on one it goes nearly twice as fast.
    @Test func theGasHurriesOnABeat() {
        var evening = Evening()
        evening.go(seconds: 2)
        let paces = evening.go(seconds: 2) { $0.steps.last!.dt }
        #expect(paces.max()! > 1.6 * paces.min()!)
    }

    @Test func theSliderMakesTheFlamesHigher() {
        func step(_ height: Float) -> HearthFire.Step {
            var evening = Evening()
            evening.height = height
            evening.go(seconds: 3)
            return evening.steps.last!
        }
        let range = HolidaysVisualizer.descriptor.options[1].range
        let (low, high) = (step(Float(range.lowerBound)), step(Float(range.upperBound)))
        // Faster, and it burns for longer.
        #expect(high.lift > 1.4 * low.lift)
        #expect(high.lift / high.wear > 2.5 * low.lift / low.wear)
        #expect(high.supply > low.supply)
    }

    // MARK: - Build and Drop

    /// Before a Drop the fire burns down and what is left glows. Then a log breaks, sparks fly, and it is up again.
    @Test func aBuildBurnsItDownAndTheDropBreaksALog() {
        var evening = Evening()
        evening.go(seconds: 4)
        let before = evening
        for frame in 0..<480 {
            evening.moment.build = Double(frame) / 480
            evening.moment.toDrop = Double(480 - frame) / 30
            evening.go()
        }
        #expect(evening.steps.last!.supply < 0.35 * before.steps.last!.supply)
        #expect(evening.look.glow > before.look.glow + 0.4)
        #expect((0..<8).allSatisfy { before.look.logs[$0] == evening.look.logs[$0] })

        (evening.moment.build, evening.moment.toDrop) = (0, SongMoment.farAway)
        evening.moment.sinceDrop = -1.0 / 30
        let after = evening.go(seconds: 1) { ($0.steps.last!, $0.steps.reduce(0) { $0 + $1.sparks }) }
        #expect(after[20].0.supply > before.steps.last!.supply)
        #expect(after.prefix(24).reduce(0) { $0 + $1.1 } > 150)
        #expect(after[5].0.isBreak == 1 && after.last!.0.isBreak == 0)
        evening.go(seconds: 1)
        // The two that lie on top have moved, and the others carry them.
        #expect((0..<4).allSatisfy { evening.look.logs[$0] == before.look.logs[$0] })
        #expect((4..<8).allSatisfy { simd_distance(evening.look.logs[$0], before.look.logs[$0]) > 0.04 })
    }

    /// Somebody stops the music in the middle of a Build. Then `build` stays where it is.
    @Test func theFireComesBackWhenTheMusicStopsInABuild() {
        var evening = Evening()
        evening.go(seconds: 3)
        evening.moment.build = 0.8
        evening.go(seconds: 4)
        #expect(evening.fire.hold > 0.9)
        (evening.level, evening.bass, evening.treble) = (0, 0, 0)
        evening.go(seconds: 1)
        #expect(evening.fire.hold > 0.9)
        evening.go(seconds: 3)
        #expect(evening.fire.hold < 0.05)
        #expect(evening.steps.last!.supply > 0.4)
        // The chain slows down as well, to a step for every beat.
        let step = evening.fire.chainStep
        evening.go(seconds: 4)
        #expect(evening.fire.chainStep - step == 8)
    }

    /// Where the logs come to rest there is wood below them, and no wall and no floor in them.
    @Test func everyDropLeavesTheLogsInTheFireplace() {
        var evening = Evening()
        var poses: Set<Float> = []
        for _ in 0..<5 {
            evening.moment.sinceDrop = 0
            evening.go(seconds: 3)
            let logs = evening.look.logs
            poses.insert((logs[4].x * 100).rounded())
            for end in 0..<8 {
                let log = logs[end]
                // As `hearthHalf` in Hearth.h says, less than half of the back wall.
                #expect(abs(log.x) + log.w < 0.43)
                #expect(log.y - log.w > 0.08)
                #expect(log.z + log.w < 0 && log.z - log.w > -0.45)
            }
        }
        #expect(poses.count == 4)
    }

    /// Nobody knows of a Drop where only the Hits lead. There a log breaks when the bass comes back after a quieter
    /// stretch, with as many sparks and less of a flare. The fire never burns down for that.
    @Test func whereOnlyTheHitsLeadALogBreaksWhenTheBassComesBack() {
        var evening = Evening()
        var (breaks, sparks, surge, hold) = ([Double](), Float(0), Float(0), Float(0))
        for step in 0..<(24 * 60) {
            let time = Double(step) / 60, isQuiet = 10..<16 ~= time
            (evening.level, evening.bass) = isQuiet ? (0.2, 0.05) : (0.7, 0.6)
            let before = evening.look.logs[4].x
            evening.roll(sinceHit: isQuiet ? nil : time.truncatingRemainder(dividingBy: 0.5))
            if evening.look.logs[4].x != before, time - (breaks.last ?? -9) > 3 { breaks.append(time) }
            sparks += evening.steps.reduce(0) { $0 + ($1.isBreak > 0 ? $1.sparks : 0) }
            (surge, hold) = (max(surge, evening.fire.surge), max(hold, evening.fire.hold))
        }
        #expect(breaks.count == 1 && 16...17 ~= breaks[0], "\(breaks)")
        #expect(180...300 ~= sparks, "\(sparks)")
        #expect(0.7...0.9 ~= surge && hold == 0)
    }

    // MARK: - The chain

    /// Which of the wires are lit, a moment after each beat.
    private func pattern(_ evening: Evening) -> [Bool] {
        (0..<4).map { evening.look.wires[$0] > 0.6 }
    }

    @Test func everyBeatPassesTheLightOn() {
        var evening = Evening()
        evening.go(seconds: 2)
        let steps = evening.go(seconds: 8) { $0.fire.chainStep }
        #expect(steps.last! - steps.first! == 16)
        // Never later than in the frame with the beat.
        evening.moment.beats = evening.moment.beats.rounded(.up) - 0.01
        let step = evening.fire.chainStep
        evening.go()
        #expect(evening.fire.chainStep == step + 1)
        evening.go(seconds: 0.05)
        #expect(evening.look.wires.max() > 1.2)
    }

    /// Which wires are lit on each beat of the first four bars of a Section.
    private func bars(section: Int) -> [[[Bool]]] {
        var evening = Evening()
        evening.moment.section = section
        // Four bars before those that count, or the first beat would still be to come.
        evening.go(seconds: 8)
        return (0..<4).map { _ in
            (0..<4).map { _ in
                evening.go(seconds: 0.25)
                defer { evening.go(seconds: 0.25) }
                return pattern(evening)
            }
        }
    }

    /// Each bar has a pattern, and none of the next three has the same.
    @Test(arguments: 0..<4)
    func aBarBeginsAnotherPattern(section: Int) {
        let bars = bars(section: section)
        #expect(Set(bars).count == 4)
        for bar in bars { #expect(Set(bar).count > 1) }
    }

    /// The light runs from the middle to both ends on the first beat of a bar and on no other. It takes a third of a
    /// second, so one can follow it, and it isn't dark before it is there.
    @Test func aLightRunsAlongTheChainOnTheFirstBeatOfABar() {
        var evening = Evening()
        evening.go(seconds: 4)
        for _ in 0..<2 {
            let waves = evening.go(seconds: 2) { $0.look.wave }
            #expect(waves[1].y > 0.9 && waves[1].x < 0.2)
            /// The garland ends a meter from the middle.
            let there = waves.dropFirst().firstIndex { $0.x > 1 }!
            #expect(18...24 ~= there && waves[there].y > 0.9)
            // Evenly, as far as one sees it.
            let seen = waves.dropFirst().prefix { $0.y > 0 }
            #expect(zip(seen, seen.dropFirst()).allSatisfy { 0.03...0.07 ~= $1.x - $0.x })
            #expect(waves.dropFirst(40).allSatisfy { $0.y == 0 })
        }
    }

    /// The four wires hold back on the beat with that light, or it would get lost among them.
    @Test func theWiresHoldBackForIt() {
        var evening = Evening()
        evening.go(seconds: 4)
        let brightest = (0..<4).map { _ in
            evening.go(seconds: 0.5) { $0.look.wires.max() }.dropFirst(2).max()!
        }
        #expect(brightest[0] < 0.8 * brightest.dropFirst().min()!, "\(brightest)")
    }

    /// All of it lights up on a Drop. On any other beat some of the wires are dark.
    @Test func aDropLightsAllOfTheChain() {
        var evening = Evening()
        evening.go(seconds: 4)
        let darkest = evening.go(seconds: 2) { $0.look.wires.min() }
        #expect(darkest.dropFirst(6).allSatisfy { $0 < 0.6 })
        evening.moment.sinceDrop = -1.0 / 30
        evening.go(seconds: 0.15)
        #expect(evening.look.wires.min() > 0.75, "\(evening.look.wires)")
        evening.go(seconds: 3)
        #expect(evening.look.wires.min() < 0.3)
    }

    /// For eight beats after it the light sets out from the middle on every one, and then once a bar again.
    @Test func afterADropTheLightRunsOnEveryBeat() {
        var evening = Evening()
        evening.go(seconds: 4)
        evening.moment.sinceDrop = -1.0 / 30
        var (sets, last) = ([Int](), Float.infinity)
        for frame in 0..<(15 * 30) {
            evening.go()
            if evening.look.wave.x < last, evening.look.wave.y > 0.9 { sets.append((frame + 2) / 30) }
            last = evening.look.wave.x
        }
        #expect(sets == [0, 1, 2, 3, 4, 5, 6, 7, 8, 12], "\(sets)")
    }

    @Test func theChainRunsFasterBeforeADrop() {
        var evening = Evening()
        evening.go(seconds: 2)
        func steps(_ build: Double) -> Int {
            evening.moment.build = build
            evening.go(seconds: 1)
            let before = evening.fire.chainStep
            evening.go(seconds: 4)
            return evening.fire.chainStep - before
        }
        #expect(steps(0) == 8)
        #expect(steps(0.25) == 16)
        #expect(steps(0.7) == 32)
        evening.isCalm = true
        #expect(steps(0.7) == 8)
    }

    /// That often a garland that goes dark and bright again would flash.
    @Test func theFasterTheChainRunsTheLessItSwings() {
        var evening = Evening()
        func swing(_ build: Double) -> Float {
            evening.moment.build = build
            evening.go(seconds: 2)
            let wire = evening.go(seconds: 4) { $0.look.wires[0] }
            return wire.max()! - wire.min()!
        }
        let (slow, fast) = (swing(0), swing(0.7))
        #expect(fast > 0.4 && fast < 0.75 * slow, "\(slow) \(fast)")
    }

    /// Without a Clock the Count stops between two Hits that are farther apart than a beat. The light goes on with
    /// each of them, and glides from wire to wire in between.
    @Test(arguments: [1.0, 1.5])
    func itGoesOnWithoutAClock(apart: Double) {
        var evening = Evening()
        let period = Int(apart * 60)
        for frame in 0..<period * 6 { evening.roll(sinceHit: Double(frame % period) / 60) }
        var (stands, longest) = (0, 0)
        var rises = false
        for _ in 0..<5 {
            let step = evening.fire.chainStep
            for frame in 0..<period {
                let before = evening.look.wires
                evening.roll(sinceHit: Double(frame) / 60)
                stands = simd_distance(before, evening.look.wires) < 0.0005 ? stands + 1 : 0
                longest = max(longest, stands)
                // Long after a Hit has gone out one of them gets brighter by itself.
                if frame > 72 { rises = rises || (evening.look.wires - before).max() > 0.002 }
                if frame == 4 { #expect(evening.fire.chainStep > step) }
            }
        }
        #expect(longest < 40, "\(longest) frames")
        #expect(rises == (period > 72))
    }

    /// And when nothing at all is to be heard.
    @Test func itGlidesInSilence() {
        var evening = Evening()
        (evening.level, evening.bass, evening.treble) = (0, 0, 0)
        for _ in 0..<300 { evening.roll(sinceHit: nil) }
        for _ in 0..<10 {
            let before = evening.look.wires
            for _ in 0..<60 { evening.roll(sinceHit: nil) }
            #expect(simd_distance(before, evening.look.wires) > 0.1)
            #expect(evening.look.wires.min() > 0.1 && evening.look.wires.max() < 1.1)
        }
        #expect(evening.look.wave.y < 0.01)
    }

    // MARK: - Sections

    /// Colors, candles and patterns. Each of the three by itself, or two could stand still behind the third.
    @Test func aSectionHasColorsAndCandlesOfItsOwn() {
        var evening = Evening()
        evening.go(seconds: 3)
        #expect(evening.look.turned == 1)
        var (colors, candles): (Set<[Int]>, Set<[Bool]>) = ([], [])
        for section in 1...4 {
            evening.moment.section = section
            let turning = evening.go(seconds: 5) { $0.look.turned }
            #expect(turning.first! < 0.02 && turning.last! == 1)
            #expect(zip(turning, turning.dropFirst()).allSatisfy { $1 >= $0 && $1 < $0 + 0.05 })
            let lit = (0..<4).map { evening.look.candles[$0] > 0.4 }
            #expect(lit.contains(true))
            candles.insert(lit)
            colors.insert(
                HolidaysVisualizer.colors(evening.look, evening.u).flatMap { color in
                    (0..<3).map { Int((color[$0] * 100).rounded()) }
                })
        }
        #expect(colors.count == 4)
        #expect(candles.count == 4)
        #expect(Set((0..<4).map(bars)).count == 4)
    }

    /// A new song begins a Section, also right after the last one did. The bulbs finish what they are at first.
    @Test func aSectionThatComesTooSoonWaits() {
        var evening = Evening()
        evening.go(seconds: 3)
        func colors(_ evening: Evening) -> [SIMD3<Float>] {
            HolidaysVisualizer.colors(evening.look, evening.u)
        }
        var all = [colors(evening)]
        evening.moment.section = 1
        all += evening.go(seconds: 0.4, colors)
        evening.moment.section = 2
        all += evening.go(seconds: 4, colors)
        for (before, after) in zip(all, all.dropFirst()) {
            #expect(zip(before, after).allSatisfy { simd_distance($0, $1) < 0.06 })
        }
        #expect(evening.look.scheme == 2 && evening.look.turned == 1)
    }

    /// Whatever somebody has chosen, there are lights in the garland.
    @Test func everyPaletteLightsTheChain() {
        for index in Palettes.names.indices {
            var evening = Evening()
            evening.tuning.paletteIndex = index
            evening.go()
            for scheme in 0..<4 {
                var look = HearthFire.Look()
                look.scheme = scheme
                for color in HolidaysVisualizer.colors(look, evening.u) {
                    #expect(color.min() >= 0 && color.max() <= 1.001 && color.max() > 0.5)
                }
            }
        }
    }

    // MARK: - Sparks and Reduce Motion

    @Test func sparksFollowTheirSliderAndTheTreble() {
        func sparks(_ share: Float, _ treble: Float) -> Float {
            var evening = Evening()
            (evening.sparks, evening.treble) = (share, treble)
            return evening.go(seconds: 10) { $0.steps.reduce(0) { $0 + $1.sparks } }.reduce(0, +)
        }
        #expect(sparks(0, 1) == 0)
        #expect(abs(sparks(2, 0.5) - 2 * sparks(1, 0.5)) <= 3)
        #expect(sparks(1, 0.9) > 1.7 * sparks(1, 0.1))
    }

    /// They light much of the wall, so a hi-hat mustn't make them flicker.
    @Test func theCandlesBurnHigherWithTheTreble() {
        func candles(_ treble: @escaping (Int) -> Float) -> [Float] {
            var evening = Evening()
            return (0..<240).map { frame in
                evening.treble = treble(frame)
                evening.go()
                return evening.look.candles.max()
            }.suffix(120)
        }
        #expect(candles { _ in 0.8 }.min()! > 2 * candles { _ in 0 }.max()!)
        #expect(candles { _ in 0 }.min()! > 0.3)
        // Eight times a second.
        let hats = candles { exp(-Float($0 % 8) / 2) }
        #expect(hats.max()! < 1.12 * hats.min()!, "\(hats.min()!) \(hats.max()!)")
    }

    /// They all have a place in the buffer, and the oldest makes room for the next.
    @Test func sparksGoAroundInTheirBuffer() {
        var evening = Evening()
        evening.sparks = 2
        var next: Float?
        for _ in 0..<3_000 {
            evening.go()
            for step in evening.steps {
                if let next { #expect(step.firstSpark == next) }
                #expect(step.firstSpark < Float(HearthFire.sparkCount))
                next = (step.firstSpark + step.sparks)
                    .truncatingRemainder(dividingBy: Float(HearthFire.sparkCount))
            }
        }
    }

    @Test func reduceMotionBreaksNoLogs() {
        var evening = Evening()
        evening.isCalm = true
        evening.go(seconds: 3)
        let logs = evening.look.logs
        evening.moment.sinceDrop = 0
        let after = evening.go(seconds: 3) { ($0.steps.last!, $0.look) }
        #expect(after.allSatisfy { $0.0.isBreak == 0 && $0.0.sparks <= 2 && $0.1.wave.y == 0 })
        #expect((0..<8).allSatisfy { evening.look.logs[$0] == logs[$0] })
        // The wires fade into each other.
        let wires = after.map(\.1.wires)
        #expect(zip(wires, wires.dropFirst()).allSatisfy { simd_reduce_max(simd_abs($1 - $0)) < 0.05 })
    }

    /// Two hours later it burns as in the first minute.
    @Test func itBurnsForHours() {
        var evening = Evening()
        // `dt` has a limit, so this is a frame for every tenth of a second.
        for _ in 0..<72_000 { evening.go(0.1) }
        let before = evening.fire.number
        let steps = evening.go(seconds: 2) { $0.steps }.flatMap { $0 }
        #expect(evening.fire.number > before)
        #expect(steps.allSatisfy { $0.dt > 0 && $0.supply > 0.5 && $0.supply < 1.6 })
        #expect(evening.look.wires.max() < 2.5)
    }

    // MARK: - The descriptor

    /// The flame color is persisted as an index, so this order is a file format: append to it, never reorder it.
    @Test func flameColorsKeepTheirIndices() throws {
        #expect(
            HolidaysVisualizer.flameColors == [
                "Natural", "Red & Green", "Blue & Silver", "Green", "Violet", "Match Palette",
            ])
        let descriptor = HolidaysVisualizer.descriptor
        let option = try #require(descriptor.options.first { $0.id == "flameColor" })
        #expect(VisualizerTuning.defaults(for: descriptor).value(for: option) == 0)
        #expect(option.range == 0...5)
    }

    /// Those that 1.4 has stored with other Options than there are now. The shaders get the same bytes.
    @Test func whatIsStoredForAnOptionThatIsGoneDoesNothing() {
        func bytes(_ stale: [String: Double]) -> [UInt8] {
            var evening = Evening()
            evening.tuning.options.merge(stale) { $1 }
            evening.go()
            return withUnsafeBytes(of: evening.u) { Array($0) }
        }
        #expect(bytes(["flicker": 2, "firelight": 0]) == bytes([:]))
        #expect(bytes(["snow": 0]) != bytes([:]))
    }
}
