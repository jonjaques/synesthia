import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the figures that the plate of Cymatics rings in.
nonisolated struct SandFigureTests {

    /// How high the wave is at a place, added up as the shader does.
    private static func height(of waves: [SIMD4<Float>], at angle: Float, _ radius: Float) -> Float {
        let place = SIMD2(cos(angle), sin(angle)) * radius
        return waves.reduce(0) { sum, wave in
            let turn = simd_dot(place, SIMD2(wave.x, wave.y))
            return sum + wave.z * cos(turn) + wave.w * sin(turn)
        }
    }

    /// Turned by a fold a figure is the same, as far out as a window of 32:9 goes, and by half of one it
    /// isn't.
    @Test(arguments: SandFigure.all.joined() + SandFigure.ofADrop)
    func aFigureHasTheFoldsItSaysItHas(figure: SandFigure) {
        let waves = figure.waves(finer: 1)
        let fold = 2 * Float.pi / Float(figure.folds)
        var (same, other, power, area) = (Float(0), Float(0), Float(0), Float(0))
        for radius in stride(from: Float(0.1), through: 3.5, by: 0.1) {
            for turn in 0..<24 {
                let angle = Float(turn) * 0.27
                let here = Self.height(of: waves, at: angle, radius)
                same = max(same, abs(Self.height(of: waves, at: angle + fold, radius) - here))
                other = max(other, abs(Self.height(of: waves, at: angle + fold / 2, radius) - here))
                power += here * here * radius
                area += radius
            }
        }
        #expect(same < 0.03)
        #expect(other > 1)
        // Or one figure would glow and the next one be dark.
        #expect((0.6...2.5).contains(power / area), "\(power / area)")
    }

    @Test func thereAreFiguresFromThreeFoldsToTen() {
        #expect(SandFigure.all.map { Set($0.map(\.folds)) } == (3...10).map { [$0] })
        #expect(SandFigure.all.allSatisfy { $0.count > 1 })
        #expect(SandFigure.ofADrop.count > 1 && SandFigure.ofADrop.allSatisfy { $0.folds == 12 })
    }

    /// Every one has a wide field of sand in the middle and fine lines around it, and no heap right in the
    /// middle, where the eye goes first.
    @Test(arguments: SandFigure.all.joined() + SandFigure.ofADrop)
    func theMiddleIsQuieterThanTheRest(figure: SandFigure) {
        let waves = figure.waves(finer: 1)
        func high(_ radii: StrideThrough<Float>) -> Float {
            var (sum, area) = (Float(0), Float(0))
            for radius in radii {
                for turn in 0..<48 {
                    sum += abs(Self.height(of: waves, at: Float(turn) * 0.27, radius)) * radius
                    area += radius
                }
            }
            return sum / area
        }
        let (field, lines) = (
            high(stride(from: 0.02, through: 0.6, by: 0.04)), high(stride(from: 0.8, through: 1.4, by: 0.04))
        )
        #expect(field < 0.7 * lines, "\(field), \(lines)")
        #expect(abs(Self.height(of: waves, at: 0, 0)) > 0.4)
    }
}

/// Tests for the part of Cymatics that has a memory, and for what the shaders make of it.
@MainActor
@Suite(.takesTurns)
struct SandPlateTests {

    /// A plate and a song at 120 beats a minute whose beat is known.
    private struct Song {
        var plate = SandPlate()
        var u = VizUniforms()
        var symmetry: Float = 1
        private(set) var steps: [SandPlate.Frame] = []
        private(set) var beats = 0.0

        /// - Parameter beat: Where it begins.
        init(
            perBar: Int = 4, bpm: Float = 120, bass: Float = 0.6, middle: Float = 0.3, from beat: Double = 0
        ) {
            beats = beat
            u.resolution = SIMD2(1920, 1200)
            (u.beatsPerBar, u.bpm, u.sensitivity, u.clockConfidence) = (Float(perBar), bpm, 1, 1)
            (u.bass, u.mid, u.treble, u.energy) = (bass, middle, 0.3, 0.5)
        }

        mutating func go(_ dt: Float = 1.0 / 64) {
            let before = beats.rounded(.down)
            beats += Double(dt * u.bpm / 60)
            let beat = beats.rounded(.down)
            u.dt = dt
            u.beatHit = beat > before ? 1 : 0
            u.beat = beat > before ? 1 : u.beat * exp(-8 * dt)
            u.beatInBar = Float(Int(beat) % Int(u.beatsPerBar))
            if u.sinceDrop < Float(SongMoment.farAway) { u.sinceDrop += dt * u.bpm / 60 }
            if u.toDrop < Float(SongMoment.farAway) { u.toDrop -= dt * u.bpm / 60 }
            steps = plate.advance(u, symmetry: symmetry)
        }

        /// Goes on for so many bars. Returns every new figure and the beat it came on.
        mutating func play(bars: Int) -> [(beat: Double, figure: SandFigure)] {
            var seen: [(Double, SandFigure)] = []
            for _ in 0..<Int(Float(bars) * u.beatsPerBar * 60 / u.bpm * 64) {
                let before = plate.figures
                go()
                if plate.figures > before { seen.append((beats.rounded(.down), plate.figure)) }
            }
            return seen
        }

        mutating func drop() { (u.sinceDrop, u.toDrop) = (0, Float(SongMoment.farAway)) }

        /// A Build with a map: so many beats of it, which it takes from here to a Drop.
        mutating func build(beats: Float) -> [(beat: Double, figure: SandFigure)] {
            var seen: [(Double, SandFigure)] = []
            u.toDrop = beats
            while u.toDrop > 0.1 {
                u.build = 1 - u.toDrop / beats
                let before = plate.figures
                go()
                if plate.figures > before { seen.append((self.beats.rounded(.down), plate.figure)) }
            }
            return seen
        }
    }

    // MARK: - When there is another

    @Test func everyBarBeginsAnotherFigure() {
        var song = Song()
        let seen = song.play(bars: 24)
        #expect(seen.map(\.beat) == (1...24).map { Double($0 * 4) })
        for (one, next) in zip(seen, seen.dropFirst()) { #expect(one.figure != next.figure) }
        // A steady song goes around a few folds and has more than one figure of each.
        #expect(Set(seen.map(\.figure.folds)).count >= 4)
        #expect(Set(seen.map { "\($0.figure)" }).count >= 7)
    }

    /// Nobody can see what a figure is in a second.
    @Test func aFigureStaysTwoBarsWhereTheyAreShort() {
        var song = Song(bpm: 172)
        #expect(song.play(bars: 13).map(\.beat) == [8, 16, 24, 32, 40, 48])
        var waltz = Song(perBar: 3, bpm: 96)
        #expect(waltz.play(bars: 6).map(\.beat) == (1...6).map { Double($0 * 3) })
    }

    /// Not a number of bars after the one before, or a song that is found in the middle of a bar would have
    /// every figure there.
    @Test func aFigureBeginsWithABar() {
        var late = Song(from: 2)
        #expect(late.play(bars: 6).allSatisfy { $0.beat.truncatingRemainder(dividingBy: 4) == 0 })
        // Its bars are shorter than the shortest time a figure can have.
        var fast = Song(perBar: 3, bpm: 190)
        fast.u.speed = 2
        let seen = fast.play(bars: 20)
        #expect(seen.count >= 8)
        #expect(seen.allSatisfy { $0.beat.truncatingRemainder(dividingBy: 3) == 0 }, "\(seen.map(\.beat))")
    }

    /// After a while there is another one also where the Beat Clock has the beat and doesn't say when it is.
    @Test func aSongWithoutPulsesHasNewFigures() {
        var plate = SandPlate()
        var u = VizUniforms()
        (u.bass, u.mid, u.dt, u.bpm, u.clockConfidence) = (0.6, 0.3, 1.0 / 64, 120, 1)
        var times: [Float] = []
        for frame in 1...64 * 20 {
            let before = plate.figures
            let steps = plate.advance(u)
            if plate.figures > before {
                times.append(Float(frame) / 64)
                // Without a blow the sand would have to crawl there.
                #expect(steps[0].kick > 0.3)
            }
        }
        #expect(times.count == 2 && abs(times[0] - 7) < 0.1 && abs(times[1] - 14) < 0.2, "\(times)")
    }

    @Test func aFigureStaysFourBarsWithReduceMotion() {
        var song = Song()
        song.u.reduceMotion = 1
        #expect(song.play(bars: 12).map(\.beat) == [16, 32, 48])
    }

    @Test func speedSaysHowLongAFigureStays() {
        func beats(speed: Float, bpm: Float) -> [Double] {
            var song = Song(bpm: bpm)
            song.u.speed = speed
            return song.play(bars: 9).map(\.beat)
        }
        #expect(beats(speed: 0.5, bpm: 120) == [8, 16, 24, 32])
        #expect(beats(speed: 0.2, bpm: 120) == [16, 32])
        #expect(beats(speed: 3, bpm: 120).prefix(8) == [4, 8, 12, 16, 20, 24, 28, 32])
        #expect(beats(speed: 3, bpm: 172).prefix(8) == [4, 8, 12, 16, 20, 24, 28, 32])
    }

    /// Where only the Hits lead, a bar is four of them. Where the beat is known but no bar comes, another
    /// figure does all the same after a while.
    @Test(arguments: [(Float(0), [4, 8, 12]), (Float(1), [6, 12])])
    func thereIsAnotherFigureWithoutABar(confidence: Float, beats: [Int]) {
        var plate = SandPlate()
        var u = VizUniforms()
        (u.bass, u.mid, u.beatInBar, u.dt, u.clockConfidence) = (0.6, 0.3, 1, 1.0 / 64, confidence)
        var changes: [Int] = []
        for frame in 1...64 * 13 {
            u.beatHit = frame % 64 == 0 ? 1 : 0
            u.beat = u.beatHit
            let before = plate.figures
            _ = plate.advance(u)
            if plate.figures > before { changes.append(frame / 64) }
        }
        #expect(changes == beats)
    }

    @Test func silenceKeepsItsFigure() {
        var song = Song(bass: 0, middle: 0)
        (song.u.treble, song.u.bpm) = (0, 0.001)
        for _ in 0..<64 * 12 { song.go() }
        let from = song.plate.figures
        for _ in 0..<64 * 60 {
            song.go()
            #expect(song.steps.allSatisfy { $0.kick == 0 && $0.lift == 0 })
        }
        #expect(song.plate.figures == from)
    }

    // MARK: - What the sound has to do with it

    private static func folds(bass: Float, energy: Float = 0.5, symmetry: Float = 1) -> Float {
        var song = Song(bass: bass)
        song.u.energy = energy
        song.symmetry = symmetry
        _ = song.play(bars: 2)
        let seen = song.play(bars: 16)
        return Float(seen.map(\.figure.folds).reduce(0, +)) / Float(seen.count)
    }

    @Test func theBassSaysHowManyFolds() {
        let folds = [Float(0.2), 0.4, 0.6, 0.8].map { Self.folds(bass: $0) }
        for (one, next) in zip(folds, folds.dropFirst()) { #expect(next > one + 0.5, "\(folds)") }
    }

    /// The automatic gain makes a quiet passage as loud as a Drop. Only the energy still knows.
    @Test func soDoesTheEnergy() {
        let folds = [Float(0.1), 0.5, 0.9].map { Self.folds(bass: 0.5, energy: $0) }
        for (one, next) in zip(folds, folds.dropFirst()) { #expect(next > one + 0.8, "\(folds)") }
    }

    /// Also where the bass alone asks for as many as there are.
    @Test(arguments: [Float(0.3), 0.6, 0.9])
    func symmetryGivesItMoreOrLess(bass: Float) {
        let folds = [Float(0), 1, 2].map { Self.folds(bass: bass, symmetry: $0) }
        for (one, next) in zip(folds, folds.dropFirst()) { #expect(next > one + 0.3, "\(folds)") }
        #expect(folds[2] > folds[0] + 3, "\(folds)")
    }

    @Test func theMiddleSaysHowFineItIs() {
        let finer = [Float(0.1), 0.3, 0.6].map { middle in
            var song = Song(middle: middle)
            _ = song.play(bars: 6)
            // The shaders divide by it.
            #expect(song.plate.frame.fineness == song.plate.figure.fineness * song.plate.finer)
            return song.plate.finer
        }
        for (one, next) in zip(finer, finer.dropFirst()) { #expect(next > one * 1.15, "\(finer)") }
    }

    /// A figure stays for a bar and that of a Drop for four, so each third of the spectrum also has something
    /// that answers at once.
    @Test func thePlateAndTheLinesAnswerAtOnce() {
        func frame(bass: Float, middle: Float) -> SandPlate.Frame {
            var song = Song()
            song.drop()
            song.go()
            (song.u.bass, song.u.mid) = (bass, middle)
            for _ in 0..<64 { song.go() }
            #expect(song.plate.figure.folds == 12)
            return song.plate.frame
        }
        let (loud, noBass, noMiddle) = (
            frame(bass: 0.6, middle: 0.5), frame(bass: 0, middle: 0.5), frame(bass: 0.6, middle: 0)
        )
        #expect(loud.bass > 3 * noBass.bass && loud.bass == noMiddle.bass)
        #expect(loud.overtone > 3 * noMiddle.overtone && loud.overtone == noBass.overtone)
        #expect(loud.width > 1.4 * noMiddle.width && loud.width == noBass.width)
    }

    /// `Afterglow` leaves a Sensitivity below 1 to whoever reads the bands.
    @Test func sensitivityReachesThePlate() {
        func frame(_ sensitivity: Float) -> SandPlate.Frame {
            var song = Song()
            song.u.sensitivity = sensitivity
            for _ in 0..<64 * 8 { song.go() }
            return song.plate.frame
        }
        let (all, half) = (frame(1), frame(0.5))
        #expect(abs(half.bass / all.bass - 0.5) < 0.01)
        #expect(abs(half.overtone / all.overtone - 0.5) < 0.01)
        #expect(half.dust < 0.8 * all.dust && half.hop < 0.8 * all.hop)
        #expect(frame(2).bass == all.bass)
    }

    /// The automatic gain hides how loud a passage is, so the energy also says it with the light and with how
    /// wide the lines are.
    @Test func theEnergyWidensTheLinesAndTheLight() {
        func look(_ energy: Float) -> (width: Float, light: Float) {
            var song = Song()
            song.u.energy = energy
            for _ in 0..<64 * 8 { song.go() }
            return (song.plate.frame.width, song.plate.light.keyColor.x)
        }
        let (quiet, loud) = (look(0.1), look(0.9))
        #expect(loud.width > 1.5 * quiet.width && loud.light > 1.4 * quiet.light, "\(quiet), \(loud)")
    }

    @Test func theTrebleHasTheDustHop() {
        var song = Song()
        (song.u.treble, song.u.trebleBeat) = (0, 0)
        for _ in 0..<300 { song.go() }
        let quiet = song.plate.frame
        (song.u.treble, song.u.trebleBeat) = (0.6, 0.5)
        for _ in 0..<30 { song.go() }
        #expect(song.plate.frame.hop > 5 * quiet.hop)
        #expect(song.plate.frame.dust > quiet.dust + 0.4)
        // Also a hi-hat by itself, where there is as much treble before and after it.
        let before = song.plate.frame.hop
        song.u.trebleBeat = 1
        song.go()
        #expect(song.plate.frame.hop > before + 8)
    }

    /// A hi-hat sends a ring of light through every heap of dust, from its middle outward. The next one starts
    /// another, but not before one has seen the first.
    @Test func aHiHatRunsThroughTheDust() {
        var song = Song()
        for _ in 0..<64 { song.go() }
        func hit() {
            song.u.trebleHit = 1
            song.go()
            song.u.trebleHit = 0
        }
        hit()
        #expect(song.plate.frame.sparkle == 0)
        for _ in 0..<5 { song.go() }
        let early = song.plate.frame.sparkle
        #expect(early > 0.5 && early < 1)
        hit()
        #expect(song.plate.frame.sparkle > early)
        for _ in 0..<6 { song.go() }
        hit()
        #expect(song.plate.frame.sparkle == 0)
    }

    // MARK: - The blow

    /// However many frames there are, a second has the same time in it, no step is long enough for a grain to
    /// fly past its line, and a beat strikes once.
    @Test(arguments: [Float(10), 24, 30, 60, 64, 120, 240])
    func theStepsAddUp(rate: Float) {
        var song = Song()
        var (kicks, time) = (0, Float(0))
        for _ in 0..<Int(rate * 4) {
            song.go(1 / rate)
            #expect(abs(song.steps.reduce(0) { $0 + $1.step } - 1 / rate) < 1e-5)
            #expect(song.steps.allSatisfy { $0.step <= 1 / 60 + 1e-5 })
            #expect(song.steps.dropFirst().allSatisfy { $0.kick == 0 })
            kicks += song.steps.count { $0.kick > 0 }
            time += song.steps.reduce(0) { $0 + $1.step }
        }
        #expect(abs(time - 4) < 1e-3)
        #expect((7...8).contains(kicks))
    }

    /// What the plate makes of a song in which only the Hits say where the beat is.
    private struct Stage {
        var plate = SandPlate()
        private var (composer, follower) = (FrameComposer(), SongFollower())
        private var time = 0.0
        var reduceMotion = false

        /// Returns the steps of the frame, and whether it has a Pulse.
        mutating func go(_ snapshot: AudioSnapshot) -> (steps: [SandPlate.Frame], isPulse: Bool) {
            time += 1.0 / 64
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            composer.advance(
                snapshot: snapshot, moment: follower.moment, time: 0, dt: 1.0 / 64,
                reduceMotion: reduceMotion, music: nil)
            let u = composer.uniforms(
                tuning: VisualizerTuning.defaults(for: CymaticsVisualizer.descriptor),
                descriptor: CymaticsVisualizer.descriptor, resolution: SIMD2(1920, 1200), sinceBuild: 1)
            return (plate.advance(u), u.beatHit > 0.5)
        }

        /// Plays Hits at these times, in seconds. Returns when there was a Pulse, a blow or another figure.
        mutating func play(
            _ hits: [Double], for seconds: Double, bass: Float = 0.5
        ) -> (pulses: [Double], blows: [Double], figures: [Double], hardest: Float) {
            var seen: (pulses: [Double], blows: [Double], figures: [Double], hardest: Float) = ([], [], [], 0)
            let from = time
            while time - from < seconds {
                let now = time - from
                var snapshot = AudioSnapshot()
                (snapshot.bass, snapshot.mid) = (bass, 0.3)
                snapshot.beat = hits.last { $0 <= now }.map { Float(exp(-8 * (now - $0))) } ?? 0
                let before = plate.figures
                let (steps, isPulse) = go(snapshot)
                if isPulse { seen.pulses.append(now) }
                // Only a blow without a beat runs over the plate.
                if steps.contains(where: { $0.kick > 0 && $0.shockTo == SandPlate.everywhere }) {
                    seen.blows.append(now)
                    seen.hardest = max(seen.hardest, steps[0].kick)
                }
                if plate.figures > before { seen.figures.append(now) }
            }
            return seen
        }
    }

    /// With Reduce Motion half as fast, so a quarter as high. `FrameComposer` has already made the beat
    /// smaller, so it has to be asked, too.
    @Test func shakeAndReduceMotionSayHowHard() {
        func kick(shake: Float) -> Float {
            var plate = SandPlate()
            var u = VizUniforms()
            (u.beatHit, u.beat, u.beatInBar) = (1, 1, 1)
            return plate.advance(u, shake: shake)[0].kick
        }
        #expect(abs(kick(shake: 1.6) / kick(shake: 0.2) - 8) < 0.01)

        let hits = (0..<8).map { 0.5 + Double($0) * 0.5 }
        var (moving, calm) = (Stage(), Stage())
        calm.reduceMotion = true
        // Fewer bars than it takes for another figure, which has a harder blow.
        let (one, other) = (moving.play(hits, for: 1.9), calm.play(hits, for: 1.9))
        #expect(one.blows == other.blows && one.blows.count == 3)
        #expect((0.4...0.55).contains(other.hardest / one.hardest), "\(other.hardest), \(one.hardest)")
    }

    /// A blow lets the plate ring, and with another figure many grains go somewhere else altogether.
    @Test func aBlowRingsOutAndScattersTheSand() {
        var song = Song()
        var (rings, strays, others): ([Float], [Float], [Float]) = ([], [], [])
        for _ in 0..<64 * 12 {
            let before = song.plate.figures
            song.go()
            guard song.steps[0].kick > 0 else { continue }
            if song.plate.figures > before {
                strays.append(song.steps[0].stray)
            } else {
                others.append(song.steps[0].stray)
            }
            rings.append(song.plate.frame.tremble)
            let front = song.plate.frame.front
            for _ in 0..<24 { song.go() }
            #expect(song.plate.frame.tremble < 0.3 * rings.last!)
            #expect(song.plate.frame.front < 0.3 * front)
        }
        #expect(rings.count > 20 && rings.allSatisfy { $0 > 0.8 })
        #expect(strays.count > 4 && others.min()! > 0)
        #expect(strays.min()! > 2 * others.max()!)
    }

    /// That of a Drop is the hardest.
    @Test func shakeAndReduceMotionAlsoSayItOfADrop() {
        func drop(shake: Float = 1, reduceMotion: Float = 0) -> (kick: Float, push: Float, tremble: Float) {
            var plate = SandPlate()
            var u = VizUniforms()
            (u.resolution, u.reduceMotion, u.sinceDrop) = (SIMD2(1920, 1200), reduceMotion, 0)
            let steps = plate.advance(u, shake: shake)
            return (steps[0].kick, steps[0].push, plate.frame.tremble)
        }
        let (usual, hard, calm) = (drop(), drop(shake: 1.6), drop(reduceMotion: 1))
        #expect(usual.kick > 1.2 && usual.push > 0.5 && usual.tremble > 0.8)
        #expect(abs(hard.kick / usual.kick - 1.6) < 0.01 && abs(hard.push / usual.push - 1.6) < 0.01)
        #expect(abs(calm.kick / usual.kick - 0.5) < 0.01 && abs(calm.push / usual.push - 0.5) < 0.01)
        #expect(calm.tremble < 0.3)
    }

    // MARK: - The grains

    /// A grain that is smaller than two pixels flickers. A window that needs larger ones has fewer of them
    /// jump.
    @Test func aSmallWindowHasLargerGrains() {
        func frame(_ resolution: SIMD2<Float>) -> (grain: Float, share: Float, coarse: Float, drop: Float) {
            var plate = SandPlate()
            var u = VizUniforms()
            (u.resolution, u.beatHit, u.beat, u.beatInBar) = (resolution, 1, 1, 1)
            let beat = plate.advance(u)[0]
            (u.beatHit, u.sinceDrop) = (0, 0)
            let drop = plate.advance(u)[0]
            return (beat.grain * resolution.y / 2, beat.share, beat.coarse, drop.share)
        }
        let (small, large) = (frame([480, 480]), frame([2880, 1800]))
        #expect(small.grain > 1.6 && large.grain > 4)
        #expect(small.share < 0.8 * large.share && small.drop < 0.6 * large.drop)
        #expect(small.coarse > 0.6 && large.coarse == 0)
        // It doesn't end where the grains are as large as they should be.
        let shares = [Float(480), 640, 800, 1000].map { frame([$0, $0]).share }
        #expect(zip(shares, shares.dropFirst()).allSatisfy { $1 > 1.2 * $0 }, "\(shares)")
        #expect(shares[3] == large.share)
    }

    /// Or the lines of it would have gaps, because the sand only goes to the line next to it.
    @Test func moreOfThemFlyToANewFigureInASmallWindow() {
        var song = Song()
        song.u.resolution = SIMD2(480, 480)
        var (beats, bars): ([Float], [Float]) = ([], [])
        for _ in 0..<64 * 8 {
            let before = song.plate.figures
            song.go()
            guard song.steps[0].kick > 0 else { continue }
            if song.plate.figures > before {
                bars.append(song.steps[0].share)
            } else {
                beats.append(song.steps[0].share)
            }
        }
        #expect(bars.count > 2 && bars.min()! > 1.8 * beats.max()!)
    }

    @Test func grainsSayHowManyAndHowWideTheLinesAre() {
        func plate(_ grains: Float) -> SandPlate {
            var plate = SandPlate()
            var u = VizUniforms()
            u.resolution = SIMD2(2880, 1800)
            _ = plate.advance(u, grains: grains)
            return plate
        }
        let counts = [Float(0.4), 1, 1.6].map { plate($0).count(grains: $0, resolution: [2880, 1800]) }
        #expect(counts[0] * 2 < counts[1] && counts[1] * 3 < counts[2] * 2, "\(counts)")
        // As many as asked for, also in a wide window.
        #expect(counts[2] < CymaticsVisualizer.capacity)
        #expect(plate(1).count(grains: 1, resolution: [5120, 1440]) < CymaticsVisualizer.capacity)
        #expect(plate(1.6).frame.width > 1.5 * plate(0.4).frame.width)
    }

    // MARK: - Builds and Drops

    @Test func theDropHasTwelveFoldsForFourBars() {
        var song = Song()
        _ = song.play(bars: 5)
        // Between two beats, as on a first play.
        for _ in 0..<7 { song.go() }
        song.drop()
        song.go()
        #expect(song.plate.figure.folds == 12)
        let from = song.beats
        while song.plate.figure.folds == 12 && song.beats < 100 { song.go() }
        #expect((15...17).contains(song.beats - from))
        #expect(song.plate.figure.folds < 12)
    }

    /// The blow of a Drop runs over the plate. At every frame rate it leaves no ring out and hits none twice.
    @Test(arguments: [Float(30), 60, 120])
    func theDropHitsEveryGrainOnce(rate: Float) {
        for resolution in [SIMD2<Float>(1920, 1200), [480, 480], [2560, 720]] {
            var song = Song()
            song.u.resolution = resolution
            // Further from the next beat than the blow takes.
            for _ in 0..<Int(0.05 * rate) { song.go(1 / rate) }
            song.drop()
            var rings: [SandPlate.Frame] = []
            for _ in 0..<Int(0.4 * rate) {
                song.go(1 / rate)
                rings += song.steps.filter { $0.kick > 0 }
            }
            #expect(rings.first?.shockFrom == 0)
            for (one, next) in zip(rings, rings.dropFirst()) { #expect(one.shockTo == next.shockFrom) }
            let corner = simd_length(SIMD2(resolution.x / resolution.y, 1)) * CymaticsVisualizer.margin
            #expect((rings.last?.shockTo ?? 0) >= corner)
            #expect(rings.reduce(0) { $0 + $1.step } < 0.27)
        }
    }

    /// They take turns, or every Drop would look like the last one.
    @Test func everyDropHasAnotherFigure() {
        var song = Song()
        let seen = SandFigure.ofADrop.map { _ in
            _ = song.play(bars: 5)
            song.drop()
            song.go()
            return song.plate.figure
        }
        #expect(seen == SandFigure.ofADrop)
    }

    /// Once the song is recognized, its map knows better where the Drop was.
    @Test func aCorrectedDropIsNotAnotherOne() {
        var song = Song()
        _ = song.play(bars: 2)
        song.drop()
        for _ in 0..<48 { song.go() }
        let (figures, tremble) = (song.plate.figures, song.plate.frame.tremble)
        song.u.sinceDrop -= 0.3
        song.u.beatHit = 0
        _ = song.plate.advance(song.u)
        #expect(song.plate.figures == figures && song.plate.frame.tremble <= tremble)
    }

    /// With a map the Build says how far along it is. Without one it stays where it is until the Drop comes,
    /// and the sand has to go on rising.
    @Test func theSandRisesThroughABuild() {
        var known = Song()
        _ = known.build(beats: 16)
        #expect(known.plate.frame.lift > 0.85)

        var first = Song()
        first.u.build = 0.4
        let lifts = (0..<3).map { _ in
            for _ in 0..<64 * 3 { first.go() }
            return first.plate.frame.lift
        }
        #expect(lifts[0] > 0.2 && lifts[1] > lifts[0] + 0.05 && lifts[2] > lifts[1] + 0.05, "\(lifts)")

        var calm = Song()
        (calm.u.build, calm.u.reduceMotion) = (0.4, 1)
        for _ in 0..<64 * 9 { calm.go() }
        #expect(abs(calm.plate.frame.lift / lifts[2] - 0.6) < 0.02)

        // The Drop lets the sand fall at once.
        first.drop()
        first.go()
        #expect(first.plate.frame.lift == 0)
        for _ in 0..<64 {
            // The song says a little longer that there is a Build.
            first.u.build *= 0.8
            first.go()
            #expect(first.plate.frame.lift == 0)
        }
    }

    /// The first step up is smaller the more frames there are, and none of them may be so small that it is
    /// taken for nothing.
    @Test func theSandRisesAsFastAtEveryFrameRate() {
        let lifts = [Float(30), 60, 120, 240].map { rate in
            var song = Song()
            song.u.toDrop = 64
            for _ in 0..<Int(6 * rate) {
                song.u.build = 1 - song.u.toDrop / 64
                song.go(1 / rate)
            }
            return song.plate.frame.lift
        }
        #expect(lifts[0] > 0.01 && lifts.max()! < 1.2 * lifts.min()!, "\(lifts)")
    }

    /// As if somebody turned up the pitch: more and more folds, and faster and faster.
    @Test func aBuildClimbsThroughTheFolds() {
        var song = Song()
        _ = song.play(bars: 4)
        // It takes a moment until it is one.
        let seen = song.build(beats: 64).filter { $0.beat >= 16 + 10 }
        let folds = seen.map(\.figure.folds)
        #expect(folds.last == 10 && seen.count > 6, "\(folds)")
        for (one, next) in zip(folds, folds.dropFirst()) { #expect(next > one || next == 10, "\(folds)") }
        for (one, next) in zip(seen, seen.dropFirst()) { #expect(one.figure != next.figure) }
        let gaps = zip(seen, seen.dropFirst()).map { $1.beat - $0.beat }
        #expect(Set(gaps) == [8, 4] && gaps == gaps.sorted(by: >), "\(gaps)")
    }

    /// Without a map it does the same, but a stretch without bass can also be a quiet part of the song. After
    /// 16 bars the sand comes down, and the figures go on as anywhere else.
    @Test func aBuildThatNeverEndsIsNone() {
        var song = Song(bass: 0.15)
        song.u.build = 0.4
        let climb = song.play(bars: 15)
        let folds = climb.map(\.figure.folds)
        #expect(zip(folds, folds.dropFirst()).allSatisfy { $1 > $0 || $1 == 10 } && folds.last == 10)
        #expect(song.plate.frame.lift > 0.4)
        _ = song.play(bars: 4)
        #expect(song.plate.frame.lift == 0 && song.plate.frame.haze == 1)
        let after = song.play(bars: 8)
        #expect(after.count == 8)
        #expect(after.allSatisfy { $0.figure.folds < 8 }, "\(after.map(\.figure.folds))")
    }

    /// One that comes to nothing leaves nothing behind. The next one starts from the beginning.
    @Test func aBuildWithoutADropIsOver() {
        var song = Song()
        func rise() -> Float {
            song.u.build = 0.4
            _ = song.play(bars: 5)
            return song.plate.frame.lift
        }
        let first = rise()
        song.u.build = 0
        #expect(song.play(bars: 4).count == 4)
        #expect(song.plate.frame.lift == 0 && song.plate.frame.swellHeight == 0)
        #expect(abs(rise() / first - 1) < 0.02)
    }

    /// The clock goes on for ten seconds when somebody presses pause, and the Build with it.
    @Test func theSandFallsWhenTheMusicStops() {
        var song = Song()
        song.u.build = 0.9
        _ = song.play(bars: 4)
        #expect(song.plate.frame.lift > 0.7)
        (song.u.bass, song.u.mid, song.u.treble) = (0, 0, 0)
        for _ in 0..<64 * 8 { song.go() }
        #expect(song.plate.frame.lift == 0)
    }

    /// In a Build a beat runs outward through the haze as a swell, and so does a Drop. The beats after that
    /// have none: three in a second make the dunes flash.
    @Test func aBeatRunsThroughTheHaze() {
        var song = Song()
        _ = song.play(bars: 2)
        #expect(song.plate.frame.swellHeight == 0)
        song.u.build = 0.9
        _ = song.play(bars: 4)
        let start = song.plate.frame
        for _ in 0..<16 { song.go() }
        let later = song.plate.frame
        #expect(start.swellHeight > 0.05 && later.swellAt > start.swellAt + 0.9)
        #expect(later.swellHeight < start.swellHeight && later.swellHeight > 0.02)
        // The plate shakes hard, although a Build has hardly any bass.
        song.u.bass = 0
        for _ in 0..<64 { song.go() }
        while song.u.beatHit < 0.5 { song.go() }
        #expect(song.steps[0].kick > 0.8)

        song.drop()
        song.go()
        #expect(song.plate.frame.swellHeight > 0.09)
        song.u.build = 0
        while song.u.beatHit < 0.5 { song.go() }
        song.go()
        #expect(song.plate.frame.swellHeight == 0)
    }

    /// And not more than two of them in a second, for the same reason.
    @Test(arguments: [(Float(120), 1), (Float(140), 2), (Float(174), 2)])
    func aFastSongHasASwellForEveryOtherBeat(bpm: Float, beats: Int) {
        var song = Song(bpm: bpm)
        song.u.build = 0.9
        _ = song.play(bars: 4)
        var (starts, before): ([Double], Float) = ([], 0)
        for _ in 0..<Int(16 * 60 / bpm * 64) {
            song.go()
            if song.plate.frame.swellAt < before { starts.append(song.beats.rounded(.down)) }
            before = song.plate.frame.swellAt
        }
        #expect(starts.count > 5)
        #expect(zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 == Double(beats) }, "\(starts)")
    }

    /// The steps of a frame add up to how much wider the lines have got.
    @Test func theLinesSwellByAsMuchAsTheyShould() {
        var song = Song()
        for _ in 0..<64 { song.go() }
        func width() -> Float { song.plate.frame.width * song.plate.frame.haze }
        let before = width()
        song.u.build = 0.9
        var wider: Float = 1
        for _ in 0..<64 {
            song.go(1.0 / 32)
            for step in song.steps { wider /= 1 - step.swell }
        }
        #expect(wider > 3)
        #expect(abs(wider / (width() / before) - 1) < 0.05)
    }

    /// The Drop brings more light. All of it in one frame is a flash, at least in a dark Palette.
    @Test func theLampOfADropTakesAFewFrames() {
        var song = Song()
        _ = song.build(beats: 16)
        func light() -> Float { song.plate.light.keyColor.x }
        let before = light()
        song.drop()
        song.go()
        let first = light()
        for _ in 0..<13 { song.go() }
        #expect(first > 1.1 * before)
        #expect(light() - before > 1.4 * (first - before))
    }

    /// With Reduce Motion the light comes slowly, and there is no more of it than the song asks for.
    @Test func theLampOfACalmDropDoesNotJump() {
        func lights(reduceMotion: Float) -> [Float] {
            var song = Song()
            song.u.reduceMotion = reduceMotion
            _ = song.build(beats: 16)
            song.drop()
            return (0..<64).map { _ in
                song.go()
                return song.plate.light.keyColor.x
            }
        }
        let (moving, calm) = (lights(reduceMotion: 0), lights(reduceMotion: 1))
        func jump(_ lights: [Float]) -> Float { zip(lights, lights.dropFirst()).map { $1 - $0 }.max()! }
        #expect(moving[0] > 1.1 * calm[0])
        #expect(jump(calm) < 0.05)
        #expect(moving.max()! > calm.max()! + 0.15)
    }

    // MARK: - By the Hits

    /// Nobody listens, so nothing but the Hits says when.
    @Test(arguments: [1.0, 1.5])
    func theHitsStrikeAsWell(apart: Double) {
        var stage = Stage()
        let hits = Array(stride(from: apart, to: 24, by: apart))
        let seen = stage.play(hits, for: 24)
        #expect(seen.blows == seen.pulses)
        #expect((hits.count - 1...hits.count).contains(seen.blows.count))
        #expect(seen.figures.count >= 3)
    }

    /// Real Hits aren't even, and some are missing. `HitCount` then takes a moment to get to the beat that a
    /// Hit has called for, and whoever asks it for the beat of the bar gets another figure twice in a row.
    @Test(arguments: [
        [0.35, 0.65], [0.47, 0.47, 0.47, 0.94], [0.5, 0.5, 0.25, 0.75], [0.43, 0.52, 0.38, 0.61, 1.3],
    ])
    func unevenHitsHaveOneFigureAtATime(gaps: [Double]) {
        var (stage, hits) = (Stage(), [0.5])
        while hits.last! < 40 { hits.append(hits.last! + gaps[hits.count % gaps.count]) }
        let seen = stage.play(hits, for: 40)
        #expect(seen.pulses.count > 20 && seen.blows == seen.pulses)
        #expect(seen.figures.count >= 5)
        for (one, next) in zip(seen.figures, seen.figures.dropFirst()) {
            #expect(next - one > 1, "\(seen.figures)")
            // With every fourth Pulse, or after a while without any.
            #expect(seen.pulses.count { $0 > one && $0 <= next } >= 4, "\(seen.figures)")
        }
    }

    /// Loud, but with nothing that is a Hit, as after the Drop of the drum and bass song. The sand mustn't
    /// lie still for all that time.
    @Test func aLoudSongWithoutHitsMovesTheSand() {
        func rings(bass: Float, clock: Float, hiHats: Double? = nil) -> [Double] {
            var (plate, u, starts) = (SandPlate(), VizUniforms(), [Double]())
            (u.dt, u.bass, u.energy, u.clockConfidence, u.bpm) = (1.0 / 64, bass, bass, clock, 120)
            for frame in 0..<640 {
                u.trebleHit = hiHats.map { frame % Int($0 * 64) == 0 ? 1 : 0 } ?? 0
                if plate.advance(u).contains(where: { $0.kick > 0 && $0.shockFrom == 0 }) {
                    starts.append(Double(frame) / 64)
                }
            }
            return starts
        }
        let loud = rings(bass: 0.6, clock: 0)
        #expect(loud.count >= 8, "\(loud)")
        #expect(zip(loud, loud.dropFirst()).allSatisfy { $1 - $0 < 1.2 }, "\(loud)")
        #expect(rings(bass: 0, clock: 0).isEmpty)
        // Who knows the beat waits for it.
        #expect(rings(bass: 0.6, clock: 1).count <= 1)
        // A hi-hat calls for the next one, but not for every one.
        for apart in [0.5, 0.25] {
            // Until another figure comes.
            let seen = rings(bass: 0.6, clock: 0, hiHats: apart).filter { $0 < 7 }.dropFirst(3)
            #expect(zip(seen, seen.dropFirst()).allSatisfy { abs($1 - $0 - 0.5) < 0.02 }, "\(seen)")
        }
    }

    // MARK: - The lamps

    /// Every Palette, and covers that are hard to make something of.
    private static let palettes: [(name: String, colors: SandColors)] =
        Palettes.names.indices.filter { $0 != Palettes.cover }.map { index in
            (Palettes.names[index], index == Palettes.own ? .own : SandColors(Palettes.wave(index)))
        }
        + [
            (
                "a red cover",
                CoverColors([0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
            ),
            (
                "a green cover",
                CoverColors([0.3, 0.5, 0.2], [0.6, 0.7, 0.3], [0.2, 0.3, 0.1], [0.8, 0.8, 0.5])
            ),
            (
                "a pale cover",
                CoverColors([0.9, 0.9, 0.85], [0.8, 0.8, 0.8], [0.6, 0.6, 0.65], [1, 1, 1])
            ),
        ].map { ($0.0, SandColors(.through($0.1))) }

    /// Some Palettes are nearly black in places. Whatever is chosen, there is sand to see and a second color
    /// on it.
    @Test func everyPaletteLightsTheSand() {
        for (name, colors) in Self.palettes {
            for section in 0..<3 {
                var hours = SIMD3<Float>(repeating: 0)
                hours[section] = 1
                let light = SandLight(swing: 0, hours: hours, lamp: 1.6, colors: colors)
                #expect(light.pale.max() > 0.6 && light.warm.max() > 0.4, "\(name)")
                #expect(light.keyColor.max() > 1, "\(name)")
                #expect(light.rimColor.max() > 0.3, "\(name)")
                #expect(light.dustAbove.max() > 0.3 && light.dustBelow.max() > 0.3, "\(name)")
                // The second lamp can't light up all of the plate, and no sand is much brighter than usual.
                let weight = SIMD4<Float>(0.21, 0.72, 0.07, 0)
                #expect(simd_dot(light.rimColor, weight) < 0.45, "\(name)")
                #expect(simd_dot(light.warm, weight) < 0.75, "\(name)")
            }
        }
    }

    /// The second lamp and the plate never have the color of the sand, and none is a muddy one: a gray that
    /// isn't meant, or a dark yellow.
    @Test func theLampsHaveClearColorsOfTheirOwn() {
        for (name, colors) in Self.palettes where !["Mono", "a pale cover"].contains(name) {
            for (index, lamp) in colors.lamps.enumerated() {
                let hue = SandColors.hue(lamp)
                #expect(simd_length(hue) > 0.6, "\(name) \(index): \(lamp)")
                #expect(simd_distance(hue, SandColors.hue(colors.sand)) > 0.15, "\(name) \(index): \(lamp)")
                let isYellow = lamp.z < 0.3 * lamp.y && lamp.x < 1.6 * lamp.y && lamp.y < 1.6 * lamp.x
                #expect(!isYellow, "\(name) \(index): \(lamp)")
            }
        }
        // Beside golden or red sand a green lamp is too much, and an amber one is nothing new.
        for (name, colors) in Self.palettes where ["Prism", "Ember", "Violet"].contains(name) {
            for lamp in colors.lamps {
                #expect(lamp.y < lamp.z + 0.01 || lamp.y < 0.3 * lamp.x, "\(name): \(lamp)")
            }
        }
        // Where there is no color there is a gray, and nothing makes one up.
        for lamp in SandColors(Palettes.wave(4)).lamps { #expect(simd_length(SandColors.hue(lamp)) < 0.01) }
    }

    /// Another Palette comes without a flash. A cover has got there a second later.
    @Test func anotherPaletteTakesAFewFrames() {
        var (plate, u) = (SandPlate(), VizUniforms())
        u.dt = 1.0 / 60
        func rim(_ palette: Int?) -> SIMD4<Float> {
            _ = plate.advance(u, palette: palette.map { Palettes.wave($0) })
            return plate.light.rimColor
        }
        let (own, first) = (rim(nil), rim(2))
        let after = (0..<40).map { _ in rim(2) }.last!
        #expect(simd_distance(own, first) < 0.3 * simd_distance(own, after))
        var other = SandPlate()
        _ = other.advance(u, palette: Palettes.wave(2))
        #expect(simd_distance(other.light.rimColor, after) < 0.002)
    }

    /// Every kind of Section has a color of its own, from the first frame on, and the light goes around the
    /// plate, also in silence.
    @Test func theLampsGoWithTheSong() {
        var colors: [SIMD4<Float>] = []
        for section in 0..<3 {
            var song = Song()
            song.u.section = Float(section)
            song.go()
            colors.append(song.plate.light.rimColor)
            for _ in 0..<64 * 5 { song.go() }
            #expect(simd_distance(song.plate.light.rimColor, colors[section]) < 0.01)
            // And another one comes slowly.
            song.u.section += 1
            song.go()
            #expect(simd_distance(song.plate.light.rimColor, colors[section]) < 0.05)
        }
        for (one, other) in [(0, 1), (1, 2), (2, 0)] {
            #expect(simd_distance(colors[one], colors[other]) > 0.3, "\(colors)")
        }
        func turn(bass: Float) -> Float {
            var song = Song(bass: bass, middle: bass)
            song.u.treble = bass
            for _ in 0..<64 * 8 { song.go() }
            let before = song.plate.light.key
            for _ in 0..<64 * 2 { song.go() }
            return simd_distance(before, song.plate.light.key)
        }
        let (playing, silent) = (turn(bass: 0.5), turn(bass: 0))
        #expect(playing > 0.03 && silent > 2 * playing, "\(playing), \(silent)")
    }

    /// One corner has more light than the middle and the one across less, but none has so much that jumping
    /// sand flashes there, and none is dark. However wide the window is, and wherever the lamp is just then.
    @Test func aLampLightsItsOwnSideMore() throws {
        var (questions, places): ([(VizUniforms, Float)], [SandLight]) = ([], [])
        for resolution in [SIMD2<Float>(480, 480), [1920, 1200], [2560, 720]] {
            for swing in stride(from: Float(0), to: 2 * .pi, by: 0.5) {
                let way = SIMD2(cos(swing), sin(swing))
                let side = SIMD2(resolution.x / resolution.y, 1)
                let edge = way * min(side.x / max(abs(way.x), 1e-4), side.y / max(abs(way.y), 1e-4))
                let lamps = SandLight(swing: swing, hours: [1, 0, 0], lamp: 1, colors: .own)
                for part: Float in [-1, 0, 1] {
                    // The place goes where the second lamp is, because one call compiles the file only once.
                    var light = lamps
                    light.rim = SIMD4(edge.x * part, edge.y * part, 0, 0)
                    places.append(light)
                    var u = VizUniforms()
                    u.resolution = resolution
                    questions.append((u, part))
                }
            }
        }
        let shares = try SharedShader.answers(
            "float4(cymaticsReach(f.key, f.rim.xy, u), 0.0, 0.0, 0.0)", questions,
            in: SharedShader.File("Cymatics.metal", "CymaticsLight", places)
        ).map(\.x)
        for (question, share) in zip(questions, shares) {
            let range: ClosedRange<Float> =
                question.1 < 0 ? 0.4...0.9 : question.1 > 0 ? 1.1...1.8 : 0.99...1.01
            #expect(range.contains(share), "\(question.0.resolution), \(question.1): \(share)")
        }
    }

    // MARK: - What the shaders get

    /// Asks the shader for each field by its name, after filling the struct with 1, 2, 3 and so on.
    private static func check<Value: BitwiseCopyable>(
        _ empty: Value, _ type: String, bytes: Int
    ) throws {
        #expect(MemoryLayout<Value>.stride == bytes)
        var value = empty
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Cymatics.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        try Self.check(SandPlate.Frame(), "CymaticsFrame", bytes: 108)
        try Self.check(SandPlate().light, "CymaticsLight", bytes: 176)
        #expect(MemoryLayout<CymaticsVisualizer.Grain>.stride == 16)
    }

    @Test func theNumbersAreTheOnesInTheShaders() throws {
        let answer = try SharedShader.answers(
            "float4(kCymaticsWaves, kCymaticsMargin, 0.0, 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Cymatics.metal", "CymaticsFrame", [SandPlate.Frame()]))[0]
        #expect(answer.x == Float(SandFigure.waveCount))
        #expect(answer.y == CymaticsVisualizer.margin)
    }

    /// The overtone moves a line to either side, by as much as it is high there.
    @Test func theOvertonePutsWavesIntoALine() throws {
        var (still, moved) = (SandPlate.Frame(), SandPlate.Frame())
        (still.overtone, moved.overtone) = (0, 0.05)
        func ways(_ frame: SandPlate.Frame) throws -> [Float] {
            // The same grain of sand beside the line, at places where the overtone is so high.
            try SharedShader.answers(
                "float4(cymaticsWay(float4(0.7, 1.0, 0.0, x), f, 8u, 0.0), 0.0, 0.0)",
                [-2, -1, 0, 1, 2].map { (VizUniforms(), $0) },
                in: SharedShader.File("Cymatics.metal", "CymaticsFrame", [frame])
            ).map(\.x)
        }
        let by = zip(try ways(moved), try ways(still)).map { ($0 - $1) * still.fineness }
        #expect(zip(by, by.dropFirst()).allSatisfy { $0 > $1 }, "\(by)")
        #expect(abs(by[2]) < 1e-5 && abs(by[0] + by[4]) < 1e-4, "\(by)")
        #expect((0.08...0.1).contains(by[0]), "\(by)")
    }

    /// Sand goes to where the plate is quiet and stays there, so where the wave is flat it lies in a wide
    /// field. The dust, one grain in eight, goes up the wave.
    @Test func theSandGoesToTheLineAndTheDustToTheWave() throws {
        let frame = SandPlate.Frame()
        func ways(from wave: Float, _ ids: [Int], away: Float = 0) throws -> [Float] {
            try SharedShader.answers(
                "float4(cymaticsWay(float4(\(wave), 1.0, 0.0, 0.0), f, uint(x), \(away)), 0.0, 0.0)",
                ids.map { (VizUniforms(), Float($0)) },
                in: SharedShader.File("Cymatics.metal", "CymaticsFrame", [frame])
            ).map { $0.x * frame.fineness }
        }
        let (sand, dust) = ((0..<4096).filter { $0 % 8 != 7 }, (0..<4096).filter { $0 % 8 == 7 })
        #expect(try ways(from: 0, sand).allSatisfy { $0 == 0 })
        for wave: Float in [-0.6, 0.6] {
            let steps = try ways(from: wave, sand)
            // Where the wave is as high as each of them can stand.
            let ends = steps.map { abs(wave + $0) }
            #expect(ends.count { $0 < 3 * frame.width } > ends.count * 9 / 10)
            #expect(steps.allSatisfy { $0 == 0 || ($0 > 0) == (wave < 0) })
            let up = try ways(from: wave, dust)
            #expect(up.reduce(0, +) * (wave > 0 ? 1 : -1) > 0.05 * frame.fineness * Float(up.count))
        }
        // Close to the line many stay where they are, and fewer of them far from the middle.
        let (field, edge) = (try ways(from: 0.12, sand), try ways(from: 0.12, sand, away: 1.5))
        #expect(field.count { $0 == 0 } > sand.count / 3)
        #expect(field.count { $0 == 0 } > edge.count { $0 == 0 } * 3 / 2)
    }
}
