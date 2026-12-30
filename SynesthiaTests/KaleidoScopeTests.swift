import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the half of Kaleido that has a memory and no pixels: how far the picture grows, where the
/// figures are and how it is folded. The last ones ask the shader.
@MainActor
@Suite(.takesTurns)
struct KaleidoScopeTests {

    /// Kaleido as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Show {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var sensitivity = 1.0
        var isCalm = false
        var options = KaleidoScope.Options()
        var sound = AudioSnapshot()
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it, and whether a Song Map knows of it.
        var drop: Double?
        var isKnown = false
        /// How far a Build gets.
        var top = 1.0

        private(set) var u = VizUniforms()
        private(set) var frame = KaleidoScope.Frame()
        private(set) var scope = KaleidoScope()
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(from beats: Double = 0) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength, moment.beats) = (4, 1, beats)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            let bar = moment.beatsPerBar
            (moment.beatInBar, moment.bar) = (Int(beat) % bar, Int(beat) / bar)
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                moment.toDrop = left > 0 && isKnown ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                moment.build = left > 0 ? top * max(1 - left / 16, 0) : 0
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long
        /// ago the last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = sound
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            composer.advance(
                snapshot: sound, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: KaleidoVisualizer.descriptor)
            (tuning.speed, tuning.sensitivity) = (speed, sensitivity)
            u = composer.uniforms(
                tuning: tuning, descriptor: KaleidoVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            frame = scope.advance(u, options)
        }
    }

    /// How far the picture has grown in so many beats of a show.
    private static func growth(_ show: inout Show, beats: Double, _ dt: Double = 1.0 / 64) -> Double {
        let end = show.moment.beats + beats - 1e-6
        var sum = 0.0
        while show.moment.beats < end {
            show.go(dt)
            sum += Double(show.frame.growth)
        }
        return sum
    }

    // MARK: - The beat

    /// A ring of petals begins with every beat, and every beat makes the picture larger by the same share.
    @Test func aRingBeginsWithEveryBeat() {
        // From here no frame falls on a beat exactly.
        var show = Show(from: 0.003)
        var rings = 0
        while show.moment.beats < 99.5 {
            show.go()
            let (frame, beats) = (show.frame, show.moment.beats)
            guard beats > 2 else { continue }
            let phase = KaleidoScope.way(phase: show.moment.beatPhase, strength: Double(show.u.beatStrength))
            #expect(abs(Double(frame.stepNow - frame.stepNow.rounded(.down)) - phase) < 1e-3)
            let isNew = frame.stepNow >= 1
            #expect(isNew == (show.u.beatHit > 0.5), "\(beats)")
            rings += isNew ? 1 : 0
        }
        #expect(rings == 98)
        #expect(abs(Self.growth(&show, beats: 16) - 16 * KaleidoScope.step) < 1e-3)
    }

    /// Most of the way is in the first tenth of a second, and it never stands still or turns back.
    @Test(arguments: [0, 0.4, 1])
    func aBeatLeaps(strength: Double) {
        let ways = (0...100).map { KaleidoScope.way(phase: Double($0) / 100, strength: strength) }
        #expect(ways[0] == 0 && abs(ways[100] - 1) < 1e-9)
        for (before, after) in zip(ways, ways.dropFirst()) { #expect(after > before) }
        #expect(strength < 0.4 ? ways[20] < 0.4 : ways[20] > 0.45)
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat. The picture mustn't:
    /// it goes on in every frame, and every Hit pushes it and finds a ring that has just begun.
    @Test(arguments: [0.5, 1, 1.5])
    func itGoesOnWhileTheCountWaits(every distance: Double) {
        var show = Show()
        var (waits, hits, grown, pushed) = (0, 0, 0.0, 0.0)
        for step in 0..<(20 * 64) {
            let (time, before) = (Double(step) / 64, show.moment.beats)
            show.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += show.moment.beats == before ? 1 : 0
            #expect(show.frame.growth > 0.0005, "\(time)")
            grown += Double(show.frame.growth)
            if time.truncatingRemainder(dividingBy: distance) < 0.15 { pushed += Double(show.frame.growth) }
            guard show.u.beatHit > 0.5 else { continue }
            hits += 1
            #expect(show.frame.stepBefore <= 0.3)
        }
        #expect(distance == 0.5 || waits > 100)
        #expect(abs(Double(hits) - 16 / distance) <= 1)
        #expect(pushed / grown > 2 * 0.15 / distance, "\(pushed) of \(grown)")
        // At about the pace of the song, which is all that is known of it.
        #expect((0.5...1.6).contains(grown / KaleidoScope.step / 32), "\(grown)")
    }

    /// Three Hits a second, as in a roll before a Drop, bring the picture little farther than two do.
    @Test func aRollDoesNotRush() {
        func growth(every frames: Int) -> Double {
            var show = Show()
            var sum = 0.0
            for frame in 0..<(64 * 12) {
                show.roll(sinceHit: Double(frame % frames) / 64)
                if frame >= 64 * 4 { sum += Double(show.frame.growth) }
            }
            return sum
        }
        let (roll, kicks) = (growth(every: 22), growth(every: 32))
        #expect(roll > 0.9 * kicks && roll < 1.2 * kicks, "\(roll) and \(kicks)")
    }

    /// The clock finds the beat in the middle of a song and loses it again. Nothing jumps, and from the next
    /// beat on the rings are in step.
    @Test func theClockComesAndGoes() {
        var show = Show()
        for turn in 0..<3 {
            for step in 0..<Int(5.3 * 64) {
                show.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.47))
                #expect(show.frame.growth > 0 && show.frame.growth < 0.2)
            }
            var known = Show(from: 100.37 + Double(turn)).moment
            known.pulses = show.moment.pulses
            show.moment = known
            for step in 0..<(8 * 32) {
                show.go()
                #expect(show.frame.growth > 0 && show.frame.growth < 0.2)
                #expect(step < 32 || (show.frame.stepNow >= 1) == (show.u.beatHit > 0.5))
            }
        }
    }

    /// Somebody jumps in the song, or the canvas was covered for a minute. That is not made up for.
    @Test(arguments: [-40.0, 40])
    func aJumpInTheSongIsNoJumpInThePicture(beats: Double) {
        var show = Show(from: 60)
        _ = Self.growth(&show, beats: 8)
        show.moment.beats += beats
        show.go()
        #expect(show.frame.growth > 0 && show.frame.growth < 0.1)
        #expect(abs(Self.growth(&show, beats: 4) - 4 * KaleidoScope.step) < 0.1)
    }

    /// With more than `longestStep` a beat the picture flashes in a fast song.
    @Test(arguments: [0.2, 1, 3], [0.4, 1, 2] as [Float])
    func noBeatGoesTooFar(speed: Double, zoom: Float) {
        var show = Show()
        (show.speed, show.options.zoom) = (speed, zoom)
        _ = Self.growth(&show, beats: 4)
        let step = Self.growth(&show, beats: 8) / 8
        #expect(step <= KaleidoScope.longestStep + 1e-3)
        #expect(speed != 1 || abs(step - KaleidoScope.step * Double(min(zoom, 1.8333))) < 1e-3)
        #expect(
            speed <= 1 || step > KaleidoScope.step * Double(zoom) || step > KaleidoScope.longestStep - 1e-3)
        #expect(speed >= 1 || step < KaleidoScope.step * 0.21 * Double(zoom))
    }

    // MARK: - Build and Drop

    /// The Drop throws the picture outward, all at once. A beat later it falls inward for four bars, and then
    /// it grows again. It is the same at any frame rate.
    @Test(arguments: [30.0, 60, 120])
    func aDropTurnsTheZoomAround(rate: Double) {
        var show = Show()
        show.drop = 40
        _ = Self.growth(&show, beats: 39.9, 1 / rate)
        let thrown = Self.growth(&show, beats: 1.1, 1 / rate)
        #expect(abs(thrown / KaleidoScope.step - KaleidoScope.burst - 1) < 0.3, "\(thrown)")
        for _ in 0..<15 { #expect(Self.growth(&show, beats: 1, 1 / rate) < -0.9 * KaleidoScope.step) }
        _ = Self.growth(&show, beats: 2, 1 / rate)
        #expect(abs(Self.growth(&show, beats: 8, 1 / rate) - 8 * KaleidoScope.step) < 0.01)
    }

    /// The last two beats before a Drop that is known pull everything into the middle, and no deeper with more
    /// Speed or Zoom. The Drop throws it back out, and too much of the canvas would go both ways.
    @Test func theBreathIsNoDeeperWithMoreSpeed() {
        func breath(speed: Double, zoom: Float) -> Double {
            var show = Show()
            (show.speed, show.options.zoom, show.drop, show.isKnown) = (speed, zoom, 24, true)
            _ = Self.growth(&show, beats: 22.5)
            return Self.growth(&show, beats: 1.4)
        }
        let usual = breath(speed: 1, zoom: 1)
        #expect(usual < -KaleidoScope.step, "\(usual)")
        for (speed, zoom) in [(3, 1), (1, 2), (3, 2)] as [(Double, Float)] {
            let other = breath(speed: speed, zoom: zoom)
            #expect(abs(other / usual - 1) < 0.25, "\(other) and \(usual)")
        }
    }

    /// Four bars are twelve beats in a waltz.
    @Test(arguments: [3, 4])
    func theFallEndsWithABar(beatsPerBar: Int) {
        var show = Show()
        (show.moment.beatsPerBar, show.drop) = (beatsPerBar, 24)
        _ = Self.growth(&show, beats: 24 + 4 * Double(beatsPerBar))
        #expect(Self.growth(&show, beats: 1) < -0.9 * KaleidoScope.step)
        #expect(Self.growth(&show, beats: 1) > 0.9 * KaleidoScope.step)
    }

    /// A Song Map finds out during the first beats that the Drop was a little later than it seemed. The
    /// picture is falling by then and mustn't be thrown out again.
    @Test func aDropThatIsCorrectedComesOnce() {
        var show = Show()
        show.drop = 16
        _ = Self.growth(&show, beats: 17.5)
        for later in [16.05, 16.4] {
            show.drop = later
            show.go()
            for _ in 0..<8 {
                show.go()
                #expect(show.frame.growth < 0)
            }
        }
        // Whoever goes back to before the Build hears it once more.
        show.moment.beats = 4
        show.go()
        _ = Self.growth(&show, beats: 11.9)
        #expect(Self.growth(&show, beats: 1) > 2 * KaleidoScope.step)
    }

    /// The treble is on the outside while the picture falls inward. On the inside it would be gone at once.
    /// With Reduce Motion nothing falls, and there would be a hole in the middle.
    @Test(arguments: [false, true])
    func theTrebleMovesOutward(isCalm: Bool) {
        var show = Show()
        (show.drop, show.isCalm) = (8, isCalm)
        _ = Self.growth(&show, beats: 4)
        #expect(show.scope.figures[2].radius < log(0.14))
        _ = Self.growth(&show, beats: 6)
        #expect((show.scope.figures[2].radius > show.scope.figures[0].radius + 0.2) == !isCalm)
        #expect(!isCalm || show.scope.figures[2].radius < log(0.14))
        _ = Self.growth(&show, beats: 28)
        #expect(show.scope.figures[2].radius < log(0.14))
    }

    /// The figure on the edge of the canvas is there for the fall and for a Build, and it goes to where the
    /// corners are. The last breath before a Drop that is known is darker than the rest of the Build.
    @Test(arguments: [SIMD2(480, 480), SIMD2(1920, 1200), SIMD2(5120, 1440)] as [SIMD2<Float>])
    func theEdgeIsOnlyThereWhenItIsNeeded(resolution: SIMD2<Float>) throws {
        var show = Show()
        show.resolution = resolution
        _ = Self.growth(&show, beats: 4)
        let edge = show.scope.figures[4]
        #expect(edge.line == 0 && edge.fill == 0)
        let corner = simd_length(SIMD2(resolution.x / resolution.y, 1))
        #expect(exp(edge.radius) > corner && exp(edge.radius) < max(corner, 1.5) * 1.2)
        (show.drop, show.isKnown) = (24, true)
        _ = Self.growth(&show, beats: 17.5)
        let build = show.scope.figures[4].fill
        #expect(build > 0.2, "\(build)")
        _ = Self.growth(&show, beats: 2)
        let last = show.scope.figures[4].fill
        #expect(last > 0.03 && last < 0.6 * build, "\(last)")
        // The Drop throws the picture outward, and then this one would fill both sides of a wide window at
        // once.
        while show.moment.sinceDrop > 0.2 { show.go() }
        var most: Float = 0
        for _ in 0..<9 {
            show.go()
            most = max(most, show.scope.figures[4].fill)
        }
        #expect(most < 0.07, "\(most)")
        _ = Self.growth(&show, beats: 6)
        #expect(show.scope.figures[4].fill > 0.1)
        _ = Self.growth(&show, beats: 28)
        #expect(show.scope.figures[4].fill < 0.01)
    }

    /// What dims the picture dims the beat in it, or the beats of a Build are flashes.
    @Test func theBeatIsSmallerInABuild() {
        func brightest(from beat: Double) -> (heart: Float, shot: Float) {
            var show = Show()
            show.drop = 24
            _ = Self.growth(&show, beats: beat)
            var brightest: (heart: Float, shot: Float) = (0, 0)
            for _ in 0..<64 {
                show.go()
                brightest = (
                    max(brightest.heart, show.frame.heart), max(brightest.shot, show.frame.shotLight)
                )
            }
            return brightest
        }
        let (usual, build) = (brightest(from: 4), brightest(from: 20))
        #expect(usual.heart > 0.8 && build.heart < 0.2 * usual.heart, "\(build.heart)")
        #expect(usual.shot > 0.3 && build.shot < 0.5 * usual.shot, "\(build.shot)")
    }

    /// The burst is over before the ear has forgotten the Drop. But it doesn't begin with its fastest frame,
    /// or a Drop with a Song Map is a flash of one frame.
    @Test func theBurstIsShort() {
        var show = Show()
        show.drop = 8
        _ = Self.growth(&show, beats: 7.9)
        #expect(Self.growth(&show, beats: 0.5) > 0.8 * (KaleidoScope.burst + 0.6) * KaleidoScope.step)
        let ways = (0..<30).map { KaleidoScope.thrown(after: Double($0) / 120) }
        let frames = zip(ways, ways.dropFirst()).map { $1 - $0 }
        #expect(ways[0] == 0 && frames[0] < 0.05 && ways[29] > 0.99)
        #expect(frames.max()! < 0.12 && frames.firstIndex(of: frames.max()!)! >= 2)
    }

    /// With a Song Map a Drop comes out of the middle, and has farther to go to the edges than from the
    /// figures of a Build that nobody saw coming.
    @Test func whatIsTighterIsThrownFarther() {
        func thrown(isKnown: Bool) -> Double {
            var show = Show()
            (show.drop, show.isKnown) = (24, isKnown)
            _ = Self.growth(&show, beats: 23.99)
            return Self.growth(&show, beats: 0.9)
        }
        #expect(thrown(isKnown: true) > thrown(isKnown: false) + 0.5 * KaleidoScope.step)
    }

    /// On a first play a Drop is known a tenth of a second late. The ring of its beat is halfway to its dark
    /// end by then, and what a Drop throws out has to be bright. The next beat begins a ring as always.
    @Test func whatADropThrowsIsANewRing() {
        var show = Show()
        _ = Self.growth(&show, beats: 8.25)
        #expect(show.frame.stepNow > 0.6)
        show.drop = 8
        show.go()
        #expect(show.frame.stepBefore == 0 && show.frame.stepNow < 0.2, "\(show.frame.stepNow)")
        var last = show.frame.stepNow
        while show.moment.beats < 11 {
            show.go()
            #expect((show.frame.stepNow >= 1) == (show.u.beatHit > 0.5))
            #expect(show.frame.stepNow > last)
            last = show.u.beatHit > 0.5 ? show.frame.stepNow - 1 : show.frame.stepNow
        }
        #expect(show.frame.stepNow > 0.9)
    }

    /// After a Drop the picture has more light than before it, whatever the music does, and its rings don't
    /// go out. After a bar and a half it is as always.
    @Test func aDropIsBright() {
        var (show, usual) = (Show(), Show())
        (show.sound.mid, show.sound.level) = (0.02, 0.5)
        usual.sound = show.sound
        _ = (Self.growth(&show, beats: 8), Self.growth(&usual, beats: 8))
        show.drop = 8
        for beat in 0..<10 {
            _ = (Self.growth(&show, beats: 0.5), Self.growth(&usual, beats: 0.5))
            let share = show.scope.figures[1].line / usual.scope.figures[1].line
            if beat < 2 { #expect(share > 1.4 && show.frame.petalEnd > 0.35, "\(beat): \(share)") }
            _ = (Self.growth(&show, beats: 0.5), Self.growth(&usual, beats: 0.5))
        }
        let share = show.scope.figures[1].line / usual.scope.figures[1].line
        #expect(abs(share - 1) < 0.02 && show.frame.petalEnd < 0.06, "\(share)")
    }

    /// A song whose bass begins after a while has a Drop and no Build before it. Nothing has drawn the figures
    /// together then, and they leave light all over the canvas on their way out. So they go no farther and no
    /// faster than where the bass comes back by the Hits.
    @Test(arguments: [false, true])
    func aDropWithoutABuildIsSlower(hasBuild: Bool) {
        var (show, usual) = (Show(), Show())
        if hasBuild { show.drop = 16 }
        _ = (Self.growth(&show, beats: 16 - 1.0 / 32), Self.growth(&usual, beats: 16 - 1.0 / 32))
        show.drop = 16
        var (way, fastest) = (Float(0), Float(0))
        for _ in 0..<30 {
            show.go()
            usual.go()
            let more = show.frame.growth - usual.frame.growth
            (way, fastest) = (way + more, max(fastest, more))
        }
        let steps = Double(way) / KaleidoScope.step
        let most = Double(fastest) / KaleidoScope.step
        #expect(hasBuild ? steps > 3 : abs(steps - KaleidoScope.smallBurst) < 0.1, "\(steps)")
        #expect(hasBuild ? most > 0.5 : most < 0.3, "\(most) of a step in a frame")
    }

    /// Four bars are the least that a First Play takes for a Build, and the figures are only half drawn together then. When
    /// they got the whole throw, macOS's detector took it for a flash.
    @Test func theShorterTheBuildTheSmallerTheThrow() {
        /// How many steps a Drop throws the picture outward.
        func thrown(after build: Double) -> Double {
            var (show, usual) = (Show(), Show())
            (show.drop, show.top) = (16, build)
            _ = (Self.growth(&show, beats: 16 - 1.0 / 32), Self.growth(&usual, beats: 16 - 1.0 / 32))
            return Double(Self.growth(&show, beats: 1) - Self.growth(&usual, beats: 1)) / KaleidoScope.step
        }
        let throwns = [0, 0.24, 0.3, 0.36, 1].map(thrown)
        #expect(throwns == throwns.sorted(), "\(throwns)")
        #expect(throwns[1] < 2.2 && throwns[2] < 2.6 && throwns[4] > 3, "\(throwns)")
    }

    /// While it falls inward it is full to the edge. That much light all at once would be a flash.
    @Test func whatFallsHasLessLight() {
        var (show, usual) = (Show(), Show())
        show.drop = 8
        _ = (Self.growth(&show, beats: 15), Self.growth(&usual, beats: 15))
        let share = show.scope.figures[0].fill / usual.scope.figures[0].fill
        #expect(share > 0.6 && share < 0.85, "\(share)")
    }

    /// In a Build the picture nearly stops and the figures draw together. If the Drop is known, the last two
    /// beats pull everything into the middle.
    @Test(arguments: [false, true])
    func aBuildDrawsEverythingTogether(isKnown: Bool) {
        var show = Show()
        _ = Self.growth(&show, beats: 4)
        let wide = show.scope.figures
        (show.drop, show.isKnown) = (24, isKnown)
        _ = Self.growth(&show, beats: 17)
        #expect(Self.growth(&show, beats: 1) < 0.4 * KaleidoScope.step)
        _ = Self.growth(&show, beats: 1)
        let last = Self.growth(&show, beats: 0.95)
        #expect(isKnown ? last < -0.5 * KaleidoScope.step : last > 0 && last < 0.3 * KaleidoScope.step)
        for (figure, before) in zip(show.scope.figures, wide).prefix(5) {
            #expect(figure.radius < before.radius - 0.15)
        }
    }

    /// The light that is left after a beat, as a share.
    private static func left(_ show: inout Show) -> Double {
        let end = show.moment.beats + 1 - 1e-6
        var left = 1.0
        while show.moment.beats < end {
            show.go()
            left *= Double(show.frame.fade)
        }
        return left
    }

    /// The light fades as the picture goes and hardly in between, or all of the canvas gets darker after
    /// every beat. After a whole one that is as much as it would be by the time.
    @Test func theLightFadesWithTheWay() {
        var show = Show()
        _ = Self.growth(&show, beats: 8)
        #expect(abs(Self.left(&show) / pow(0.984, 30) - 1) < 0.01)
        var (early, late) = (1.0, 1.0)
        while show.moment.beats < 10 - 1e-6 {
            show.go()
            if show.moment.beats < 9.5 {
                early *= Double(show.frame.fade)
            } else {
                late *= Double(show.frame.fade)
            }
        }
        #expect(log(early) < 3 * log(late), "\(early) and \(late)")
    }

    /// Low Trails leave little light and long ones much, but not in a Build. A picture that is nearly black
    /// between two beats is what macOS's detector takes for flashing once the Drop comes on top, and with
    /// much light the Drop would be darker than the Build.
    @Test func aBuildKeepsItsLight() {
        func fades(trails: Float) -> (before: Double, build: Double) {
            var show = Show()
            show.options.trails = trails
            _ = Self.growth(&show, beats: 4)
            let before = Self.left(&show)
            show.drop = 24
            _ = Self.growth(&show, beats: 17)
            return (before, Self.left(&show))
        }
        let (shortest, usual, longest) = (fades(trails: 0), fades(trails: 1), fades(trails: 2))
        #expect(shortest.before < 0.92 * usual.before && usual.before < 0.9 * longest.before)
        #expect(abs(shortest.build / usual.build - 1) < 0.01 && abs(longest.build / usual.build - 1) < 0.01)
    }

    /// Nearly all of the picture is the middle in a Build. In teal and gold it was twice as bright as in
    /// azure, and brighter than the Drop after it.
    @Test(arguments: 0...Palettes.own)
    func noBuildIsBrighterThanTheOthers(palette: Int) {
        var u = VizUniforms()
        u.palette = Float(palette)
        let five = KaleidoColors.five(u)
        for first in 0..<5 {
            let (lights, share) = (
                KaleidoColors.lights(five, first: first), KaleidoColors.buildShare(five, first: first)
            )
            func light(_ index: Int) -> Float {
                KaleidoColors.lightness([lights[index].x, lights[index].y, lights[index].z]) * share * share
            }
            #expect(
                share > 0.4 && share <= 1 && 0.4 * light(2) + 0.6 * light(4) < 0.171, "\(first): \(share)")
        }
        // It is for the Build only.
        var (show, plain) = (Show(), Show())
        (show.moment.section, plain.moment.section) = (4, 4)
        _ = (Self.growth(&show, beats: 8), Self.growth(&plain, beats: 8))
        #expect(show.scope.figures[1].fill == plain.scope.figures[1].fill)
    }

    /// Everything swings less with less Sensitivity. But it is as bright, or a Build would be so dark that
    /// the Drop after it flashed.
    @Test func lessSensitivityIsNotLessLight() {
        func figures(_ sensitivity: Double) -> [KaleidoScope.Figure] {
            var show = Show()
            show.sensitivity = sensitivity
            (show.sound.bass, show.sound.mid, show.sound.treble) = (0.4, 0.3, 0.2)
            _ = Self.growth(&show, beats: 8)
            return show.scope.figures
        }
        for (less, usual) in zip(figures(0.2), figures(1)).prefix(4) {
            #expect(abs(less.line / usual.line - 1) < 0.02 && abs(less.fill / usual.fill - 1) < 0.02)
            #expect(less.swing < 0.9 * usual.swing)
        }
    }

    /// Nor is it more light while somebody turns it down. The figures follow the music slowly, and when what
    /// they had heard was made up for as well, the picture was twice as bright for some seconds.
    @Test func turningSensitivityDownChangesNoLight() {
        var (show, usual) = (Show(), Show())
        (show.sound.bass, show.sound.mid, show.sound.level) = (0.4, 0.3, 0.5)
        usual.sound = show.sound
        for step in 0..<(8 * 64) {
            if step == 4 * 64 { show.sensitivity = 0.2 }
            show.go()
            usual.go()
            for (figure, other) in zip(show.scope.figures, usual.scope.figures) {
                #expect(abs(figure.line - other.line) < 0.02 * other.line + 1e-6, "\(step)")
                #expect(abs(figure.fill - other.fill) < 0.02 * other.fill + 1e-6, "\(step)")
            }
        }
    }

    /// Long Trails and more Sensitivity both put more light on the same place, so every ring brings less.
    @Test func whereThereIsMoreLightARingBringsLess() {
        func fill(trails: Float = 1, sensitivity: Double = 1) -> Float {
            var show = Show()
            (show.options.trails, show.sensitivity) = (trails, sensitivity)
            (show.sound.bass, show.sound.mid, show.sound.treble) = (1, 1, 1)
            _ = Self.growth(&show, beats: 8)
            return show.scope.figures[0].fill
        }
        #expect(fill(trails: 2) < 0.6 * fill() && fill(trails: 2) > 0.3 * fill())
        #expect(fill(sensitivity: 3) < 0.8 * fill() && fill(sensitivity: 3) > 0.6 * fill())
        #expect(abs(fill(trails: 0) / fill() - 1) < 0.01 && fill(sensitivity: 0.5) == fill())
    }

    /// The rings of a Build fade as the Drop throws them out, and the more so the more there are.
    @Test func theDropThrowsOutWhatWasThere() {
        func left(trails: Float = 1, sensitivity: Double = 1) -> Double {
            var (show, usual) = (Show(), Show())
            (show.options.trails, show.sensitivity, show.drop) = (trails, sensitivity, 8)
            usual.options.trails = trails
            _ = (Self.growth(&show, beats: 7.9), Self.growth(&usual, beats: 7.9))
            return Self.left(&show) / Self.left(&usual)
        }
        #expect(abs(left() - exp(-0.1 * KaleidoScope.burst)) < 0.02, "\(left())")
        #expect(left(trails: 2) < left() - 0.1)
        #expect(left(sensitivity: 3) < left() - 0.1)
        // More of it at the sides of a wide window, where that is all there is, and only then.
        var (show, far) = (Show(), Float(1))
        show.drop = 8
        _ = Self.growth(&show, beats: 7.9)
        #expect(show.frame.farFade == 1)
        while show.moment.beats < 9 {
            show.go()
            far *= show.frame.farFade
        }
        #expect(far < 0.3 && show.frame.farFade > 0.999, "\(far)")
    }

    /// The figures spring back beyond where they belong, and are there again after two bars.
    @Test func theDropLetsTheFiguresGo() {
        var show = Show()
        _ = Self.growth(&show, beats: 4)
        let rest = show.scope.figures[0].radius
        show.drop = 24
        _ = Self.growth(&show, beats: 20)
        var widest = -Float.infinity
        for _ in 0..<(2 * 32) {
            show.go()
            widest = max(widest, show.scope.figures[0].radius)
        }
        #expect(widest > rest + 0.1)
        _ = Self.growth(&show, beats: 8)
        #expect(abs(show.scope.figures[0].radius - rest) < 0.02)
    }

    // MARK: - Calm

    /// With Reduce Motion nothing grows, not on a Drop either. The picture dissolves into the next one, as
    /// far with every beat, and no light runs along the spokes.
    @Test func withReduceMotionNothingGrows() {
        var show = Show()
        (show.isCalm, show.drop) = (true, 40)
        var left = 1.0
        for step in 0..<(64 * 32) {
            show.go()
            #expect(show.frame.growth == 0 && show.frame.way == 0 && show.frame.shotLight == 0)
            #expect(show.frame.leap > 0 && show.frame.dissolve > 0 && show.frame.dissolve < 0.5)
            if step >= 32 * 32 { left *= 1 - Double(show.frame.dissolve) }
        }
        #expect(abs(log(left) / 32 + 1.5) < 0.2, "\(log(left))")
    }

    /// The circle and the waves of the figures turn, as slowly as always, and the Drop takes no light away:
    /// nothing is thrown past the same places.
    @Test func withReduceMotionADropTakesNoLight() {
        var (show, usual) = (Show(), Show())
        (show.isCalm, usual.isCalm, show.drop) = (true, true, 8)
        _ = (Self.growth(&show, beats: 8), Self.growth(&usual, beats: 8))
        for _ in 0..<(4 * 32) {
            let turn = show.frame.turn
            show.go()
            usual.go()
            #expect(show.frame.fade == usual.frame.fade && show.frame.turn > turn)
        }
    }

    /// Zoom and Speed do what they do otherwise.
    @Test func withReduceMotionZoomStillCounts() {
        func leap(zoom: Float = 1, speed: Double = 1) -> Float {
            var show = Show()
            (show.isCalm, show.options.zoom, show.speed) = (true, zoom, speed)
            show.go()
            return show.frame.leap
        }
        #expect(
            leap(zoom: 0.4) < 0.5 * leap() && leap(zoom: 1.7) > 1.6 * leap()
                && leap(speed: 0.4) < 0.5 * leap())
    }

    // MARK: - Sections

    /// Another number of folds and other colors from one Section to the next, and it takes thirty of them
    /// until one comes back.
    @Test func everySectionLooksDifferent() {
        let looks = (0..<31).map(KaleidoScope.Look.init(section:))
        for (look, next) in zip(looks, looks.dropFirst()) {
            #expect(look.folds != next.folds && look.color != next.color)
        }
        for index in 1..<30 { #expect(looks[index] != looks[0], "\(index)") }
        #expect(looks[30] == looks[0])
        // A number of waves that isn't whole would leave a kink on every mirror.
        #expect(looks.allSatisfy { $0.waves == $0.waves.rounded(.toNearestOrEven) && $0.waves.min() >= 1 })
        #expect(KaleidoScope.Look(section: -1) == looks[0])
    }

    /// The new folds spread from the middle, and until they have reached the corners the old ones are outside
    /// of them.
    @Test func theNextFoldsComeFromTheMiddle() {
        var show = Show()
        // The first one is simply there.
        show.go()
        #expect(show.frame.front > 90 && show.frame.blend == 1 && show.frame.folds == 8)
        _ = Self.growth(&show, beats: 8)
        show.moment.section = 1
        show.go()
        #expect(show.frame.folds == 6 && show.frame.foldsBefore == 8 && show.frame.front < 1)
        #expect(show.frame.frontLight > 0.2 && show.scope.color != show.scope.colorBefore)
        var (front, frames) = (show.frame.front, 0)
        while show.frame.front < 90 {
            show.go()
            frames += 1
            // Other colors all over a square canvas within five frames are a flash.
            if frames < 6 { #expect(show.frame.front < 0.75, "after \(frames) frames") }
            #expect(show.frame.front > front && show.frame.foldsBefore == 8 && show.frame.blend == 1)
            // That is the corner of a window of 32:9.
            #expect(show.frame.front < 90 || front > 3.7)
            front = show.frame.front
        }
        #expect(show.moment.beats - 9 < 4)
    }

    /// Some looks fill more of the picture than others, so their figures have less light. That comes with
    /// their shapes and not before them.
    @Test func everyLookHasItsLight() {
        var (show, usual) = (Show(), Show())
        _ = (Self.growth(&show, beats: 8), Self.growth(&usual, beats: 8))
        show.moment.section = 1
        show.go()
        usual.go()
        #expect(abs(show.scope.figures[0].fill / usual.scope.figures[0].fill - 1) < 0.02)
        _ = (Self.growth(&show, beats: 8), Self.growth(&usual, beats: 8))
        let (first, next) = (KaleidoScope.Look(section: 0).light, KaleidoScope.Look(section: 1).light)
        #expect(next > 1.05 * first)
        #expect(abs(show.scope.figures[0].fill / usual.scope.figures[0].fill / (next / first) - 1) < 0.005)
    }

    /// With Reduce Motion there is no front, and one picture turns into the other all over the canvas.
    @Test func withReduceMotionTheNextFoldsFadeIn() {
        var show = Show()
        show.isCalm = true
        _ = Self.growth(&show, beats: 8)
        show.moment.section = 1
        var blend: Float = 0
        for step in 0..<(3 * 64) {
            show.go()
            #expect(show.frame.front > 90 && show.frame.frontLight == 0)
            #expect(show.frame.blend >= blend && show.frame.blend < blend + 0.02)
            #expect(show.frame.folds == 6 && show.frame.foldsBefore == 8)
            blend = show.frame.blend
            #expect((blend == 1) == (Float(step + 1) / 64 >= KaleidoScope.blendTime))
        }
    }

    /// Whoever chooses the Folds keeps them. The colors still go with the song.
    @Test func chosenFoldsStay() {
        var show = Show()
        show.options.folds = 12
        for section in 0..<4 {
            show.moment.section = section
            for _ in 0..<40 {
                show.go()
                #expect(show.frame.folds == 12 && show.frame.foldsBefore == 12)
            }
        }
        #expect(show.scope.color != show.scope.colorBefore)
    }

    // MARK: - The sound

    /// Each third of the spectrum has a figure of its own that swings with it and gets brighter. The bass is
    /// on the edge as well, and the middle in the corners.
    @Test(arguments: [(0, [0, 4]), (1, [1, 3]), (2, [2])])
    func everyThirdHasItsFigure(third: Int, own: [Int]) {
        func figures(_ loud: Float) -> [KaleidoScope.Figure] {
            var show = Show()
            var thirds: [Float] = [0.3, 0.3, 0.2]
            thirds[third] = loud
            (show.sound.bass, show.sound.mid, show.sound.treble) = (thirds[0], thirds[1], thirds[2])
            show.drop = 2
            _ = Self.growth(&show, beats: 8)
            return show.scope.figures
        }
        for (index, (loud, soft)) in zip(figures(0.6), figures(0.05)).enumerated() {
            #expect((loud.swing > soft.swing + 0.05) == own.contains(index), "\(index)")
            #expect((loud.fill > soft.fill + 0.02) == own.contains(index), "\(index)")
            #expect(own.contains(index) || (loud.swing == soft.swing && loud.fill == soft.fill), "\(index)")
        }
    }

    /// Where nothing plays the figures have light all the same, about as much as with music. That comes
    /// slowly, or a break of a second would be a flash.
    @Test func silenceIsNotDark() {
        var show = Show()
        (show.sound.bass, show.sound.mid, show.sound.treble, show.sound.level) = (0.4, 0.3, 0.2, 0.5)
        _ = Self.growth(&show, beats: 8)
        let music = show.scope.figures.prefix(3).map(\.line)
        show.sound = AudioSnapshot()
        var last = music
        for _ in 0..<(12 * 64) {
            show.go()
            let now = show.scope.figures.prefix(3).map(\.line)
            for (line, before) in zip(now, last) { #expect(abs(line / before - 1) < 0.05) }
            last = now
        }
        for (line, before) in zip(last, music) { #expect(line > 0.7 * before) }
    }

    /// A shipped app has only the Hits and how loud it is. A quiet part draws together, goes slower and has
    /// less light, and its rings go out before the next one, also in a break without a Hit. Nothing at all is no quiet
    /// music, and neither is a song that has just begun and that somebody listens to: until the first Reading hears the
    /// drums, its Energy is about a half.
    @Test func withoutAClockWhatIsQuietIsSmall() {
        func after(
            energy: Float, level: Float, hasHits: Bool = true, listens: Bool = false
        ) -> (figures: [KaleidoScope.Figure], growth: Float, petalEnd: Float) {
            var (scope, growth, last) = (KaleidoScope(), Float(0), KaleidoScope.Frame())
            for step in 0..<(8 * 64) {
                var u = Self.hits(step, energy: energy, level: level)
                (u.beatStrength, u.listens) = (hasHits && !listens ? 1 : 0, listens ? 1 : 0)
                if !hasHits { (u.beat, u.beatHit) = (0, 0) }
                last = scope.advance(u)
                growth += last.growth
            }
            return (scope.figures, growth, last.petalEnd)
        }
        let (quiet, loud) = (after(energy: 0.2, level: 0.4), after(energy: 0.95, level: 0.5))
        let (silence, start) = (after(energy: 0, level: 0), after(energy: 0.5, level: 0.5, listens: true))
        let pause = after(energy: 0.2, level: 0.4, hasHits: false)
        #expect(quiet.growth < 0.7 * loud.growth && quiet.petalEnd < 0.1 && loud.petalEnd > 0.15)
        for index in 0..<4 {
            #expect(quiet.figures[index].radius < loud.figures[index].radius - 0.1)
            #expect(quiet.figures[index].fill < loud.figures[index].fill)
            #expect(pause.figures[index].radius == quiet.figures[index].radius)
            #expect(silence.figures[index].radius == loud.figures[index].radius)
            #expect(start.figures[index].radius == loud.figures[index].radius)
            #expect(abs(start.figures[index].line / loud.figures[index].line - 1) < 0.02)
        }
        // A Hit pushes as well before the beat is found.
        #expect(start.growth == loud.growth)
    }

    /// Where the music comes back there is no Drop without a clock. `FrameComposer` hears it by the bass, and
    /// the picture is thrown out and gets another look, once.
    @Test func withoutAClockTheMusicComesBackWithABurst() {
        let back = 20 * 64 + 13
        func grown(isBack: Bool) -> (looks: [Int], growth: Float, light: Float, fastest: Float) {
            var (scope, looks, grown, light) = (KaleidoScope(), [Int](), Float(0), Float(0))
            var fastest: Float = 0
            for step in 0..<(40 * 64) {
                var u = Self.hits(step, energy: 0.6, level: 0.5)
                u.riseHit = isBack && step == back ? 1 : 0
                // The next half minute begins just after that.
                u.section = step < 24 * 64 ? 0 : 1
                let frame = scope.advance(u)
                if looks.last != scope.color { looks.append(scope.color) }
                // It begins out of a quiet part and together with the burst. As fast as after a Drop, which has the
                // corners of a square canvas in this time, all of that was a flash in Mono.
                if isBack, step == back + 5 { #expect((1..<1.4).contains(frame.front), "\(frame.front)") }
                if (back..<back + 64).contains(step) {
                    (grown, light) = (grown + frame.growth, scope.figures[1].line)
                    fastest = max(fastest, frame.growth)
                }
            }
            return (looks, grown, light, fastest)
        }
        let (rise, usual) = (grown(isBack: true), grown(isBack: false))
        #expect(rise.looks == [0, 2] && usual.looks == [0, 2])
        #expect(
            abs(Double(rise.growth - usual.growth) / KaleidoScope.step - KaleidoScope.smallBurst) < 0.05,
            "\(rise.growth) and \(usual.growth)")
        #expect(rise.light > 1.05 * usual.light)
        // As fast as a Drop it was a flash.
        let (slow, fast) = (KaleidoScope.risePace, 0.03)
        let most = { (pace: Double) in
            (0..<30).map {
                KaleidoScope.thrown(after: Double($0 + 1) / 60, pace: pace)
                    - KaleidoScope.thrown(after: Double($0) / 60, pace: pace)
            }.max()!
        }
        #expect(most(slow) < 0.7 * most(fast))
        #expect(
            rise.fastest - usual.fastest
                < Float(1.1 * most(slow) * KaleidoScope.smallBurst * KaleidoScope.step))
    }

    /// After a break the first Hit begins a Section, and a moment later the bass is back. That is one new
    /// look and not two.
    @Test func aBreakEndsWithOneNewLook() {
        var scope = KaleidoScope()
        var looks: [Int] = []
        for step in 0..<(40 * 64) {
            var u = Self.hits(step, energy: 0.6, level: 0.5)
            u.section = step < 20 * 64 ? 0 : 1
            u.riseHit = step == 20 * 64 + 13 ? 1 : 0
            _ = scope.advance(u)
            if looks.last != scope.color { looks.append(scope.color) }
        }
        #expect(looks == [0, 2])
    }

    /// The clock can find the beat a moment after the bass has come back and hear the same Drop once more, which begins a
    /// Section as well. That is one new look and not two.
    @Test(arguments: [1, 3.4, 8]) func theClockLeavesTheLookOfARiseAlone(sinceDrop: Float) {
        var scope = KaleidoScope()
        var looks: [Int] = []
        let rise = 20 * 64, known = rise + Int(sinceDrop * 32) - 12
        for step in 0..<(40 * 64) {
            var u = Self.hits(step, energy: 0.6, level: 0.5)
            (u.riseHit, u.sinceRise) = (step == rise ? 1 : 0, step < rise ? 1000 : Float(step - rise) / 64)
            if step >= known {
                (u.clockConfidence, u.listens, u.hadRise, u.section) = (1, 1, 1, 1)
                u.sinceDrop = sinceDrop + Float(step - known) / 32
            }
            _ = scope.advance(u)
            if looks.last != scope.color { looks.append(scope.color) }
        }
        #expect(looks == [0, 2])
    }

    /// The loudest part of a song can have no Hit for half a minute. A second after the last one the picture
    /// goes on faster by itself.
    @Test func withoutHitsItGetsFaster() {
        func way(from start: Double) -> Double {
            KaleidoScope.roll(start + 0.5, pace: 2, strength: 1)
                - KaleidoScope.roll(start, pace: 2, strength: 1)
        }
        #expect(abs(way(from: 0.5) - 0.4) < 0.01)
        #expect(way(from: 2.5) > 1.6 * way(from: 0.5) && way(from: 20) < 3 * way(from: 0.5))
        var show = Show()
        var (soon, late) = (Float(0), Float(0))
        for step in 0..<(12 * 64) {
            let since = (Double(step) / 64).truncatingRemainder(dividingBy: 3)
            show.roll(sinceHit: since)
            guard step > 6 * 64 else { continue }
            if (0.5..<1).contains(since) { soon += show.frame.growth }
            if (2.5..<3).contains(since) { late += show.frame.growth }
        }
        #expect(late > 1.4 * soon, "\(soon) and \(late)")
    }

    /// A frame where only the Hits lead, one every half second.
    private static func hits(_ step: Int, energy: Float, level: Float, bass: Float = 0.4) -> VizUniforms {
        var u = VizUniforms()
        (u.dt, u.bpm, u.beatsPerBar, u.speed, u.sensitivity) = (1.0 / 64, 120, 4, 1, 1)
        (u.sinceDrop, u.toDrop) = (VizUniforms.farAway, VizUniforms.farAway)
        (u.resolution, u.beats, u.beatStrength) = ([1920, 1200], Float(step) / 32, 1)
        (u.beatHit, u.energy, u.level) = (step % 32 == 0 ? 1 : 0, energy, level)
        (u.beat, u.bass, u.mid, u.treble) = (u.beatHit, bass, 0.4, 0.3)
        return u
    }

    // MARK: - The long run

    /// The same light is left after a second, and the figures have added as much, however many frames that
    /// was.
    @Test(arguments: [false, true])
    func theLightIsTheSameAtAnyFrameRate(onlyHits: Bool) {
        func light(_ rate: Int) -> (left: Double, line: Double) {
            var show = Show()
            var (left, line) = (1.0, 0.0)
            for step in 0..<(8 * rate) {
                let dt = 1 / Double(rate)
                if onlyHits {
                    show.roll(sinceHit: (Double(step) * dt).truncatingRemainder(dividingBy: 0.5), dt)
                } else {
                    show.go(dt)
                }
                guard step >= 7 * rate else { continue }
                left *= Double(show.frame.fade)
                line = line * Double(show.frame.fade) + Double(show.scope.figures[0].line * show.frame.ticks)
            }
            return (left, line)
        }
        let (slow, fast) = (light(30), light(120))
        #expect(abs(slow.left / fast.left - 1) < 0.03, "\(slow.left) and \(fast.left)")
        #expect(abs(slow.line / fast.line - 1) < 0.03, "\(slow.line) and \(fast.line)")
    }

    /// A Float can't tell the frames of a beat apart after a day. The picture goes by the phase.
    @Test func itIsAsSmoothAfterADay() {
        var (fresh, late) = (Show(), Show(from: 200_000))
        for step in 0..<2_000 {
            fresh.go()
            late.go()
            #expect(abs(fresh.frame.growth - late.frame.growth) < 1e-4, "\(step)")
            for angle in [late.frame.bendA, late.frame.bendB, late.frame.turn]
                + late.scope.figures.map(\.phase)
            {
                #expect(abs(angle) <= 2 * .pi)
            }
        }
    }

    /// The figures turn their waves at paces that have nothing in common. They used to be back where they
    /// were after thirty beats, and whoever came on later began with the same picture.
    @Test func noPictureComesBack() {
        var shapes: [[Float]] = []
        for start in stride(from: 0.0, to: 1_200, by: 15) {
            var show = Show(from: start)
            show.go()
            shapes.append(show.scope.figures.prefix(3).map(\.phase))
        }
        for (index, shape) in shapes.enumerated() {
            for other in shapes[..<index] {
                let apart = zip(shape, other).map { abs(($0 - $1).remainder(dividingBy: 2 * .pi)) }
                #expect(apart.max()! > 0.1, "\(index)")
            }
        }
    }

    // MARK: - The shader's side

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes
    /// are checked on the other side, by a `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        #expect(
            MemoryLayout<KaleidoScope.Figure>.stride == 32 && MemoryLayout<KaleidoScope.Frame>.stride == 92)
        try check("KaleidoFigure", KaleidoScope.Figure())
        try check("KaleidoFrame", KaleidoScope.Frame())
    }

    private func check<Value: BitwiseCopyable>(_ type: String, _ empty: Value) throws {
        var value = empty
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value as? Float) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Kaleido.metal", type, [value]))
        #expect(fields.count == MemoryLayout<Value>.size / 4)
        for ((name, value), answer) in zip(fields, answers) { #expect(answer.x == value, "\(type).\(name)") }
    }

    /// Every ring has its own level of light, and one can end and the next one begin within the same frame.
    /// That frame has to be like two, one up to where the ring begins and one from there on. With one level
    /// for all of it there was a black hairline around every petal.
    @Test(arguments: [0.01, 0.05, 0.12, -0.05] as [Float])
    func aRingMayBeginWithinAFrame(growth: Float) throws {
        // As the shader gets them, one after the other. The figure is a circle that only fills.
        typealias Figures = (
            KaleidoScope.Figure, KaleidoScope.Figure, KaleidoScope.Figure, KaleidoScope.Figure,
            KaleidoScope.Figure,
            KaleidoScope.Figure
        )
        struct Scene: BitwiseCopyable {
            var frame = KaleidoScope.Frame()
            var figures: Figures
        }
        let (circle, none) = (KaleidoScope.Figure(radius: log(0.6), fill: 1), KaleidoScope.Figure())
        var scene = Scene(figures: (circle, none, none, none, none, none))
        (scene.frame.isFresh, scene.frame.petalEnd) = (1, 0.2)
        let span: Float = 5.3471
        /// Around the circle, what crosses it on the way from one step to another, `shift` further out.
        func crossed(_ from: Float, _ to: Float, growth: Float, shift: Float = 0) throws -> [Float] {
            let places = (-60...60).map { (Float($0) / 200 - shift + log(0.6 / 0.02)) / span }
            return try SharedShader.answers(
                """
                kaleidoGrown(f, float2(0.5, x), \(growth), 0.0, float2(\(from), \(to)), 1.0,
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1),
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1), past)
                """, places.map { (VizUniforms(), $0) },
                in: SharedShader.File("Kaleido.metal", "KaleidoFrame", [scene])
            ).map(\.x)
        }
        let whole = try crossed(0.7, 1.3, growth: growth)
        let first = try crossed(0.7, 1, growth: growth / 2, shift: growth / 2)
        let second = try crossed(0, 0.3, growth: growth / 2)
        #expect(whole.max()! > 0.3)
        for (index, (one, two)) in zip(whole, zip(first, second)).enumerated() {
            #expect(abs(one - two.0 - two.1) < 0.06, "\(index): \(one), \(two)")
        }
    }

    /// A line that swings fills what it goes across in one direction only, or it would fill everything twice.
    @Test func aLineThatSwingsBackFillsNothing() throws {
        typealias Six = (
            KaleidoScope.Figure, KaleidoScope.Figure, KaleidoScope.Figure, KaleidoScope.Figure,
            KaleidoScope.Figure,
            KaleidoScope.Figure
        )
        struct Scene: BitwiseCopyable {
            var frame = KaleidoScope.Frame()
            var now: Six
            var then: Six
        }
        let none = KaleidoScope.Figure()
        /// The most that is anywhere after the line has gone from one radius to another, while the picture
        /// grows or falls by next to nothing.
        func filled(from: Float, to: Float, growth: Float) throws -> Float {
            let (now, then) = (
                KaleidoScope.Figure(radius: log(0.6) + to, fill: 1),
                KaleidoScope.Figure(radius: log(0.6) + from, fill: 1)
            )
            var scene = Scene(
                now: (now, none, none, none, none, none), then: (then, none, none, none, none, none))
            (scene.frame.isFresh, scene.frame.petalEnd) = (1, 1)
            let places = (-60...60).map { (Float($0) / 200 + log(0.6 / 0.02)) / 5.3471 }
            return try SharedShader.answers(
                """
                kaleidoGrown(f, float2(0.5, x), \(growth), 0.0, float2(0.2, 0.4), 1.0,
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1),
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1) + 6, past)
                """, places.map { (VizUniforms(), $0) },
                in: SharedShader.File("Kaleido.metal", "KaleidoFrame", [scene])
            ).map(\.x).max()!
        }
        // What is outside of a line has gone across it when the picture grows, and also when the line gets
        // smaller.
        #expect(try filled(from: 0.1, to: -0.1, growth: 1e-4) > 0.8)
        #expect(try filled(from: -0.1, to: 0.1, growth: 1e-4) < 1e-3)
        #expect(try filled(from: -0.1, to: 0.1, growth: -1e-4) > 0.8)
        #expect(try filled(from: 0.1, to: -0.1, growth: -1e-4) < 1e-3)
    }

    /// In the last beats before a Drop that is known the picture falls into the middle, and its own edge
    /// comes into a wide window. Its last row goes on beyond that and gets darker, or every line there would
    /// end in a cut.
    @Test func thePictureGoesOnBeyondItsEdge() throws {
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var snapshot = AudioSnapshot()
        snapshot.samples = Array(repeating: 0.5, count: AudioSnapshot.sampleCount)
        music.advance(to: SongMoment(), hearing: snapshot, passed: 1.0 / 60)
        struct Scene: BitwiseCopyable {
            var frame = KaleidoScope.Frame()
            // Nothing leaves any light.
            var figures = SIMD64<Float>()
        }
        /// Half as bright everywhere, a frame after it has fallen that far.
        func light(at row: Float, fallen: Float) throws -> Float {
            let answers = try SharedShader.answers(
                """
                kaleidoGrown(f, float2(0.5, x), \(-fallen), 0.0, float2(0.2, 0.3), 1.0,
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1),
                    reinterpret_cast<constant KaleidoFigure*>(structs + 1), wave)
                """, [(VizUniforms(), row)], music: music,
                in: SharedShader.File("Kaleido.metal", "KaleidoFrame", [Scene()]))
            return answers[0].x
        }
        #expect(abs(try light(at: 0.9, fallen: 0.2) - 0.5) < 1e-3)
        let (near, far) = (try light(at: 0.99, fallen: 0.1), try light(at: 0.99, fallen: 0.4))
        #expect(near < 0.4 && near > 0.2 && far < 0.5 * near && far > 0.05, "\(near) and \(far)")
    }

    // MARK: - The colors

    /// The five of every Palette have about as much light as each other, no less than nothing, and none is
    /// the color of the one next to it. White would flash where pink doesn't.
    @Test func everyPaletteHasLightToGive() {
        for palette in 0...Palettes.own {
            var u = VizUniforms()
            u.palette = Float(palette)
            let five = KaleidoColors.five(u)
            #expect(five.count == 5)
            for (index, color) in five.enumerated() {
                #expect(color.min() >= 0, "Palette \(palette): \(color)")
                let light = KaleidoColors.lightness(color)
                #expect(light > 0.1 && light < 0.51, "Palette \(palette): \(light)")
                #expect(simd_distance(color, five[(index + 1) % 5]) > 0.04, "Palette \(palette), \(index)")
            }
        }
    }

    /// Every figure has a color of its own in every Section, and where there is little light it is another
    /// one that is no lighter and no grayer.
    @Test func theColorsGoAround() {
        var u = VizUniforms()
        u.palette = Float(Palettes.own)
        var bass: Set<Float> = []
        for first in 0..<5 {
            let lights = KaleidoColors.lights(KaleidoColors.five(u), first: first)
            #expect(lights.count == 10)
            let full = stride(from: 0, to: 10, by: 2).map { lights[$0] }
            #expect(Set(full.map(\.y)).count == 5)
            bass.insert(full[0].y)
            for index in stride(from: 0, to: 10, by: 2) {
                let (color, dim) = (lights[index], lights[index + 1])
                #expect(simd_distance(color, dim) > 0.1)
                #expect(KaleidoColors.lightness([dim.x, dim.y, dim.z]) < 0.5)
                #expect(min(dim.x, dim.y, dim.z) < 0.35 * dim.max())
            }
        }
        #expect(bass.count == 5)
    }

    /// Petals in gold are twice as light as the same ones in blue, and most of the picture is petals. So the
    /// Sections with gold ones were half as bright again as those with blue ones.
    @Test(arguments: 0...Palettes.own)
    func everySectionHasAsMuchLight(palette: Int) {
        var u = VizUniforms()
        u.palette = Float(palette)
        let lights = (0..<5).map { first in
            let lights = KaleidoColors.lights(KaleidoColors.five(u), first: first)
            return zip([0, 2, 4, 6], [0.5, 0.2, 0.2, 0.1] as [Float]).reduce(0) {
                $0 + $1.1 * KaleidoColors.lightness([lights[$1.0].x, lights[$1.0].y, lights[$1.0].z])
            }
        }
        #expect(lights.max()! < 1.01 * lights.min()!, "\(lights)")
    }
}
