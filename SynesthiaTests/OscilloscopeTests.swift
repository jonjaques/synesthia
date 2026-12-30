import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for what stands on the tube of Lissajous, frame by frame, and for what its shaders share with it.
@MainActor
@Suite(.takesTurns)
struct OscilloscopeTests {

    /// A tube as the app has it, with the uniforms that `FrameComposer` makes.
    private struct Tube {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var isCalm = false
        var speed = 1.0
        var sensitivity = 1.0
        var afterglow: Float = 1
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it. A Song Map knows of it, and on a first play it is known a moment after it.
        var drop: Double?
        var hasMap = true
        /// How much there is of the bass, the middle and the treble.
        var levels = SIMD3<Float>(0.8, 0.6, 0.4)
        /// A fifth, an octave and a fourth.
        var pairs = [(100, 150), (400, 800), (3_000, 4_000)].map { Tube.pair(Float($0.0), Float($0.1)) }
        var rate = 48_000.0

        private(set) var u = VizUniforms()
        private(set) var scope = Oscilloscope()
        var frame: Oscilloscope.Frame { scope.now.frame }
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private(set) var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init() {
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
        }

        static func pair(
            _ low: Float, _ high: Float, places: SIMD2<Float> = .zero, loudness: Float = 0.3
        ) -> Intervals.Pair {
            Intervals.Pair(
                low: .init(frequency: low, strength: 1, place: places.x),
                high: .init(frequency: high, strength: 1, place: places.y), loudness: loudness)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            time += dt
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                let isKnown = left <= (hasMap ? 0 : -0.14)
                moment.toDrop = hasMap && left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = isKnown ? -left : SongMoment.farAway
                // It rises to the end, or without a map to a third. As in `SongFollower` it isn't gone at once.
                let build = hasMap ? 1 - left / 16 : min((16 - left) / 8, 1) * 0.35
                moment.build = isKnown ? moment.build * exp(-dt / 0.05) : max(build, 0)
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long
        /// ago the last one was, in seconds, and `decibels` how loud it is.
        mutating func roll(sinceHit: Double, decibels: Float = -10, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            snapshot.loudness = decibels
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.bass, snapshot.mid, snapshot.treble) = (levels.x, levels.y, levels.z)
            snapshot.level = levels.max()
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: LissajousVisualizer.descriptor)
            (tuning.speed, tuning.sensitivity) = (speed, sensitivity)
            u = composer.uniforms(
                tuning: tuning, descriptor: LissajousVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            scope.advance(u, slow: u, pairs: pairs, rate: rate, afterglow: afterglow)
        }

        /// How far the figures went from what they were, at the most.
        mutating func far(_ step: (inout Tube) -> Void) -> Float {
            let before = scope.now.figures
            step(&self)
            return zip(before, scope.now.figures).map { simd_length($1 - $0) }.max()!
        }

        /// Another interval from another side for every `number`, so that no change goes unnoticed.
        mutating func play(_ number: Int) {
            for beam in 0..<3 {
                let factor: Float = [1.25, 1.5, 2, 1.6667][(number + beam) % 4]
                pairs[beam] = Tube.pair(400, 400 * factor, places: SIMD2(number % 2 == 0 ? -0.6 : 0.6, 0))
            }
        }

        func waves(_ beam: Int) -> [SIMD4<Float>] {
            Array(scope.now.figures[beam * Oscilloscope.waves..<(beam + 1) * Oscilloscope.waves])
        }

        /// The waves that a beam is made of, counted from 1: two of them, or one for a ring.
        func numbers(_ beam: Int) -> [Int] {
            waves(beam).enumerated().filter { simd_length($0.element) > 0.01 }.map { $0.offset + 1 }
        }

        /// How much light there is, that of the figures which are going out as well.
        var light: Float {
            let all = frame.light + (scope.leaving?.frame.light ?? .zero)
            return all.x + all.y + all.z
        }
    }

    /// Where a figure is on its way around, as the shader works it out.
    private static func points(_ waves: [SIMD4<Float>], count: Int = 400) -> [SIMD2<Float>] {
        (0..<count).map { step in
            waves.enumerated().reduce(into: SIMD2<Float>.zero) { p, wave in
                let angle = 2 * Float.pi * Float(step) / Float(count) * Float(wave.offset + 1)
                p += SIMD2(
                    wave.element.x * cos(angle) + wave.element.y * sin(angle),
                    wave.element.z * cos(angle) + wave.element.w * sin(angle))
            }
        }
    }

    // MARK: - What is shared with the shaders

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<Oscilloscope.Frame>.stride == 192)
        var frame = Oscilloscope.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            for (index, float) in bytes.bindMemory(to: Float.self).indices.enumerated() {
                bytes.bindMemory(to: Float.self)[float] = Float(index + 1)
            }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Lissajous.metal", "ScopeFrame", [frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    /// Too few pieces here would leave a beam open, and too many would draw a twin that isn't there.
    @Test func thePiecesAndTheWavesAreThoseOfTheShader() throws {
        let numbers = try SharedShader.answers(
            "float4(kScopeFirst[3], kScopeRing, kScopeWaves, 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Lissajous.metal", "ScopeFrame", [Oscilloscope.Frame()]))[0]
        #expect(Int(numbers.x) == LissajousVisualizer.pieces)
        #expect(Int(numbers.y) == LissajousVisualizer.ringPieces)
        #expect(Int(numbers.z) == Oscilloscope.waves)
    }

    /// The grid is drawn where the beams would be drawn. Both go over the same glass, one of them backwards. Close
    /// to the middle and on nearly flat glass there was once nothing left of that but what floats round off.
    @Test(arguments: [Float(0), 0.02, 0.15, 1, 2]) func theGlassBendsTheGridLikeTheBeams(tube: Float) throws {
        var u = VizUniforms()
        u.resolution = SIMD2(1920, 1200)
        u[parameter: LissajousVisualizer.Opt.tube] = tube
        let places = [1e-4, 1e-3, 0.004, 0.01, 0.02] + (0...20).map { Float($0) / 20 }
        let there = try SharedShader.answers(
            "float4(scopeOff(u, scopeOnto(u, x * float2(1.6, -1.0))), scopeOnto(u, x * float2(1.6, -1.0)))",
            places.map { (u, $0) },
            in: SharedShader.File("Lissajous.metal", "ScopeFrame", [Oscilloscope.Frame()]))
        for (x, answer) in zip(places, there) {
            #expect(abs(answer.x - 1.6 * x) < 1e-5 && abs(answer.y + x) < 1e-5, "\(x)")
            // And nothing goes over the edge that was inside of it.
            #expect(abs(answer.z) <= 1.6001 && abs(answer.w) <= 1.0001)
            // What is halfway is further out, unless it is flat.
            if x == 0.5 { #expect(abs(answer.z / 0.8 - 1 - 0.056 * tube) < 0.01, "\(answer.z)") }
        }
    }

    // MARK: - The figures

    /// What is played while a chord lasts, beat by beat, beam by beam.
    private func figures(
        _ pairs: [Intervals.Pair], energy: Double = 0.8, drop: Double? = nil, beats: Int = 12
    ) -> [[[Int]]] {
        var tube = Tube()
        (tube.pairs, tube.drop, tube.moment.energy) = (pairs, drop, energy)
        while tube.moment.beats < (drop ?? 0) + 1.5 { tube.go() }
        let start = tube.moment.beats.rounded(.down)
        let seen = (0..<beats).map { beat in
            while tube.moment.beats < start + Double(beat) + 0.5 { tube.go() }
            return (0..<3).map(tube.numbers)
        }
        return (0..<3).map { beam in seen.map { $0[beam] } }
    }

    /// A fifth, an octave and a fourth have theirs. While they last, every second beat has the second closest, or
    /// nobody would see that there was a beat.
    @Test func anIntervalHasItsFigure() {
        let nearest: [[Int]] = [[2, 3], [1, 2], [3, 4]]
        for (seen, figure) in zip(figures(Tube().pairs), nearest) {
            #expect(seen.count { $0 == figure } == 6, "\(seen)")
        }
        var pairs = Tube().pairs
        pairs[1] = Tube.pair(400, 667)
        #expect(figures(pairs)[1].count { $0 == [3, 5] } == 6)
        // Where little is going on, it is something with fewer lines.
        #expect(figures(pairs, energy: 0)[1].count { $0 == [2, 3] } == 6)
    }

    /// Whatever is played, no beat has the figure of the one before it. The treble never is a net, because in
    /// one that small nobody sees any lines.
    @Test(arguments: [1, 1.0595, 1.1225, 1.2, 1.25, 1.3333, 1.4142, 1.5, 1.6667, 2, 3, 4] as [Float])
    func noFigureComesTwiceInARow(factor: Float) {
        for strength: Float in [1, 0] {
            var pairs = [100, 500, 3_000].map { Tube.pair($0, $0 * factor) }
            for beam in 0..<3 { pairs[beam].high.strength = strength }
            for (beam, seen) in figures(pairs).enumerated() {
                #expect(zip(seen, seen.dropFirst()).allSatisfy { $0 != $1 }, "\(seen)")
                #expect(
                    beam < 2 || seen.allSatisfy { $0.last! <= 5 && $0 != [4, 5] && $0 != [3, 5] }, "\(seen)")
            }
        }
    }

    /// Two rings beside each other are a pair of eyes.
    @Test func noRingIsATwin() {
        var pairs = [100, 500, 3_000].map { Tube.pair($0, $0) }
        for beam in 0..<3 { pairs[beam].high.strength = 0 }
        let seen = figures(pairs, drop: 24, beats: 6)
        #expect(!seen[1].contains([1]) && !seen[2].contains([1]), "\(seen)")
        #expect(figures(pairs)[1].contains([1]))
    }

    /// Whatever the notes are and wherever they come from, a figure is as large as it is told to be.
    @Test func aFigureStaysInItsSize() {
        for ratio in Intervals.Ratio.all {
            for turn in stride(from: 0.0, to: 1, by: 0.05) {
                for places in [SIMD2<Float>(0, 0), SIMD2(-1, 1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, -1)] {
                    let points = Self.points(Oscilloscope.figure(ratio, turn: turn, places: places))
                    let (wide, high) = (points.map { abs($0.x) }.max()!, points.map { abs($0.y) }.max()!)
                    #expect(max(wide, high) < 1.001)
                    #expect(max(wide, high) > 0.6)
                }
            }
        }
    }

    /// Left is more from side to side and right more up and down, as on a real one. But not nothing else, or
    /// a note on one side would only draw a line.
    @Test func theSidesPullItTheirWay() {
        func reach(_ place: Float) -> SIMD2<Float> {
            let points = Self.points(
                Oscilloscope.figure(.init(low: 2, high: 3), turn: 0.1, places: SIMD2(place, place)))
            return SIMD2(points.map { abs($0.x) }.max()!, points.map { abs($0.y) }.max()!)
        }
        #expect(reach(-1).x > 1.7 * reach(-1).y)
        #expect(reach(1).y > 1.7 * reach(1).x)
        #expect(abs(reach(0).x - reach(0).y) < 0.1)
    }

    /// The two notes of a treble change with every frame. When the figures went after them, their lines
    /// passed the same places several times for each beat, and most of the picture flashed.
    @Test func aFigureChangesOnTheBeatAndOnlyTurnsInBetween() {
        var tube = Tube()
        for _ in 0..<80 { tube.go() }
        // How long after its beat each change came.
        var changes: [Double] = []
        for step in 0..<640 {
            tube.play(step)
            if tube.far({ $0.go() }) > 0.05 { changes.append(tube.moment.beatPhase * tube.moment.period) }
        }
        // 20 beats, and one frame for each. Nobody hears its notes any sooner, and later it would look late.
        #expect(changes.count == 20)
        #expect(changes.allSatisfy { (0.025...0.05).contains($0) }, "\(changes)")
    }

    /// Without a clock there are only the Hits, and those come when they like. What turns has to go on
    /// turning.
    @Test(arguments: [1, 1.5]) func itGoesOnTurningBetweenKicksThatAreFarApart(seconds: Double) {
        var tube = Tube()
        for step in 0..<(64 * 12) {
            let far = tube.far {
                $0.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: seconds))
            }
            if step > 64 { #expect(far > 1e-4, "it stands still after \(Double(step) / 64) s") }
        }
        #expect((0..<3).allSatisfy { tube.numbers($0).count == 2 })
    }

    /// Hits so many seconds apart, and when the figures changed.
    private func changes(byHits apart: Double) -> [Double] {
        var tube = Tube()
        var changes: [Double] = []
        for step in 0..<(64 * 24) {
            tube.play(step)
            let far = tube.far {
                $0.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: apart))
            }
            if step > 64 * 4, far > 0.05 { changes.append(tube.time) }
        }
        return changes
    }

    /// Kicks can be more than a second apart. The figures wait for them, or they would change just before one and leave
    /// it out.
    @Test(arguments: [0.5, 1, 1.2, 1.5]) func theyChangeWithEveryHitAndWithNothingElse(apart: Double) {
        let changes = changes(byHits: apart)
        #expect(abs(changes.count - Int(20 / apart)) <= 1, "\(changes.count)")
        for time in changes {
            #expect((time - 1.0 / 64).truncatingRemainder(dividingBy: apart) < 0.06, "\(time)")
        }
    }

    /// Three changes in a second flash. Hits can come that fast, and then every second one is left out.
    @Test func hitsThatComeFastChangeThemOnlyNowAndThen() {
        let changes = changes(byHits: 0.35)
        #expect(zip(changes, changes.dropFirst()).allSatisfy { $1 - $0 > 0.6 && $1 - $0 < 0.8 })
    }

    @Test func whereThereIsNoBeatTheyChangeOnceASecond() {
        var tube = Tube()
        for _ in 0..<64 { tube.roll(sinceHit: 100) }
        let changes = (0..<640).count { step in
            tube.play(step)
            return tube.far { $0.roll(sinceHit: 100) } > 0.05
        }
        #expect((9...10).contains(changes))
    }

    /// At 150 BPM a beat is as long as the least that there may be between two changes. When it went by the time, a
    /// frame more or less decided which beats were left out, and another number of frames a second left out others.
    @Test(arguments: [140.0, 148, 150, 155, 170], [60.0, 120])
    func itIsTheTempoThatSaysWhichBeatsTheyChangeWith(bpm: Double, rate: Double) {
        var tube = Tube()
        tube.moment.period = 60 / bpm
        // The first beat that it sees is the second of a bar.
        tube.moment.beats = 0.9
        var beats: [Int] = []
        while tube.moment.beats < 40 {
            tube.play(Int(tube.time * rate))
            let far = tube.far { $0.go(1 / rate) }
            if far > 0.05, tube.moment.beats > 4 { beats.append(tube.moment.beatInBar) }
        }
        #expect(beats.prefix(8) == (bpm < 142 ? [0, 1, 2, 3, 0, 1, 2, 3] : [0, 2, 0, 2, 0, 2, 0, 2]))
        #expect(beats.count == (bpm < 142 ? 36 : 18))
    }

    @Test func itLooksTheSameAtAnyFrameRate() {
        func after(_ rate: Int) -> Tube {
            var tube = Tube()
            // In the middle between two beats, or one rate would have seen one more of them.
            for _ in 0..<(rate * 41 / 4) { tube.go(1 / Double(rate)) }
            return tube
        }
        let sixty = after(64)
        for rate in [32, 128] {
            let other = after(rate)
            for (a, b) in zip(sixty.scope.now.figures, other.scope.now.figures) {
                #expect(simd_length(a - b) < 0.03)
            }
            for beam in 0..<3 {
                #expect(abs(other.frame.size[beam] / sixty.frame.size[beam] - 1) < 0.02)
                #expect(abs(other.frame.light[beam] / sixty.frame.light[beam] - 1) < 0.02)
            }
            #expect(abs(pow(other.frame.keeps, Float(rate) / 64) - sixty.frame.keeps) < 1e-3)
        }
    }

    // MARK: - What the song does

    @Test(arguments: [24.0, 32]) func aBuildClosesItToACircleAndTheDropDoublesIt(drop: Double) {
        var tube = Tube()
        tube.drop = drop
        while tube.moment.beats < drop - 16 { tube.go() }
        #expect(tube.frame.twin < 0.01 && tube.frame.dark < 0.1)
        while tube.moment.beats < drop - 0.1 { tube.go() }
        for beam in 0..<3 {
            for point in Self.points(tube.waves(beam)) { #expect(abs(simd_length(point) - 1) < 0.1) }
        }
        let ring = tube.frame.size.x

        // With the notes of the beat and all in one frame, or whoever sees it come out of the middle sees it flash.
        while tube.moment.beats < drop + 0.1 { tube.go() }
        #expect(tube.frame.twin > 0.9 && tube.frame.dark == 0)
        #expect(tube.frame.light.w > 1)
        // The two of the bass cross in the middle. In their heart are either those of the middle or of the treble,
        // and the others are on both sides.
        let (inside, outside) = drop == 32 ? (1, 2) : (2, 1)
        #expect(tube.frame.apart.x > 0.25 && tube.frame.apart.x < tube.frame.size.x * tube.frame.stretch.x)
        #expect(tube.frame.apart[inside] == 0)
        #expect(tube.frame.apart[outside] > 1.5 * tube.frame.size[outside])
        while tube.moment.beats < drop + 1.5 { tube.go() }
        #expect(tube.numbers(0).count == 2)
        #expect(tube.frame.size.x > 1.2 * ring)
        #expect(tube.frame.size.w > 2)
        while tube.moment.beats < drop + 10 { tube.go() }
        #expect(tube.frame.twin > 0.95 && tube.frame.light.w == 0)
        // And one again.
        while tube.moment.beats < drop + 28 { tube.go() }
        #expect(tube.frame.twin < 0.01 && abs(tube.frame.apart.x) < 0.01)
    }

    /// However many beats there are between them, which is mostly 32 or 64.
    @Test(arguments: [32.0, 48, 64]) func everyOtherDropLooksDifferent(apart: Double) {
        var tube = Tube()
        let sides = (1...4).map { number in
            tube.drop = Double(number) * apart
            while tube.moment.beats < Double(number) * apart + 1 { tube.go() }
            #expect(tube.frame.twin > 0.9)
            return tube.frame.apart.y > 0.3
        }
        #expect(sides[0] != sides[1] && sides[0] == sides[2] && sides[1] == sides[3], "\(sides)")
    }

    /// With a Song Map its beat is no surprise, and the figures wait until the notes of that beat can be heard. On a
    /// first play the Drop itself is only known then, and whatever is added to that is late.
    @Test(arguments: [true, false], [true, false])
    func aDropComesAsSoonAsItsNotesAreKnown(hasMap: Bool, isCalm: Bool) throws {
        var tube = Tube()
        (tube.drop, tube.hasMap, tube.isCalm) = (24, hasMap, isCalm)
        var known: Double?
        while tube.frame.twin < 0.5 {
            tube.go()
            if tube.u.sinceDrop < 1 { known = known ?? tube.time }
            try #require(tube.moment.beats < 26)
        }
        let late = tube.time - (try #require(known))
        #expect(hasMap ? (0.025...0.05).contains(late) : late == 0, "\(late)")
    }

    /// The Build is over on the beat, and the picture has the Drop a moment later. In between the rings once jumped
    /// back to where they had come from, for two frames, and with Reduce Motion for longer.
    @Test(arguments: [true, false], [true, false])
    func theRingsStayWhereTheyAreUntilTheDropIsSeen(hasMap: Bool, isCalm: Bool) {
        var tube = Tube()
        (tube.drop, tube.hasMap, tube.isCalm) = (24, hasMap, isCalm)
        while tube.moment.beats < 20 { tube.go() }
        while true {
            let before = tube.frame
            tube.go()
            if tube.frame.twin > 0.5 {
                #expect(tube.moment.beats < 24.2)
                // And those that go out do it where they were.
                guard isCalm else { return }
                let old = tube.scope.leaving?.frame
                for beam in 0..<3 {
                    #expect(old?.size[beam] == before.size[beam] && old?.apart[beam] == before.apart[beam])
                }
                return
            }
            for beam in 0..<3 {
                #expect(abs(tube.frame.size[beam] / before.size[beam] - 1) < 0.04, "\(tube.moment.beats)")
            }
            #expect(tube.frame.dark > before.dark - 0.02)
            // Nor does the one that has just run in go away before it is there.
            if tube.moment.beats > 24, hasMap, !isCalm {
                #expect(tube.frame.size.w < 1.1 * before.size.w && tube.frame.light.w > 0.9 * before.light.w)
            }
        }
    }

    /// When a map finds out better where in the song the music is, `sinceDrop` goes back a little. That was another
    /// Drop once.
    @Test(arguments: [0.1, 0.3]) func aBetterPositionIsNoOtherDrop(back: Double) {
        var tube = Tube()
        tube.drop = 24
        while tube.moment.beats < 24.4 { tube.go() }
        let ring = tube.frame.size.w
        tube.moment.beats -= back
        tube.go()
        #expect(tube.moment.beats < 24.6 && tube.frame.size.w > ring)
        for _ in 0..<8 { tube.go() }
        #expect(tube.frame.size.w > ring + 0.2)
        // But the next one is.
        while tube.moment.beats < 60 { tube.go() }
        tube.drop = 64
        while tube.moment.beats < 64.2 { tube.go() }
        #expect(tube.frame.twin > 0.9 && tube.frame.light.w > 1)
    }

    /// When it had all of its size and light in one frame, macOS's detector took it for flashing.
    @Test func aDropGrowsAlongWithItsRing() {
        var tube = Tube()
        tube.drop = 24
        while tube.moment.beats < 24 - 1 / 32 { tube.go() }
        let before = tube.frame
        // Its beat lights up nothing until the picture has it.
        tube.go()
        #expect(tube.moment.beats >= 24 && tube.u.beat > 0.9 && tube.frame.twin < 0.01)
        #expect(tube.frame.light.x < 1.1 * before.light.x && tube.frame.glow < 1.1 * before.glow)
        while tube.frame.twin < 0.5 { tube.go() }
        let first = tube.frame
        for _ in 0..<26 { tube.go() }
        #expect(tube.frame.size.x > 1.1 * first.size.x)
        #expect(tube.frame.size.w > 2 * first.size.w)
        #expect(first.light.x < 2.2 * before.light.x)
    }

    /// Or with a low Sensitivity it would be all that one sees.
    @Test func theRingOfADropIsNoBrighterThanTheBeams() {
        func ring(_ gain: Float) -> Float {
            var tube = Tube()
            tube.drop = 24
            tube.levels *= gain
            while tube.moment.beats < 24.2 { tube.go() }
            return tube.frame.light.w
        }
        #expect(ring(1) > 1)
        #expect(ring(0.2) < 0.6 * ring(1))
    }

    /// On a first play a Build gets to about a third, and nobody says when the Drop will come. So they are closed
    /// by then. And on the way there they are ovals, because any other figure is a dented ring halfway.
    @Test func aBuildThatNobodyKnewOfClosesThemToo() {
        var tube = Tube()
        while tube.moment.beats < 8 { tube.go() }
        while tube.moment.beats < 24 {
            tube.moment.build = min((tube.moment.beats - 8) / 8 * 0.35, 0.35)
            tube.go()
            guard tube.moment.beats > 10.2 else { continue }
            for beam in 0..<3 {
                #expect(tube.waves(beam).dropFirst().allSatisfy { simd_length($0) < 1e-4 })
            }
        }
        while tube.moment.beatPhase < 0.9 { tube.go() }
        for beam in 0..<3 {
            for point in Self.points(tube.waves(beam)) { #expect(abs(simd_length(point) - 1) < 0.08) }
        }
        // They lean over with a beat, or nothing would move for the whole Build.
        while tube.u.beatHit < 0.5 { tube.go() }
        #expect(Self.points(tube.waves(0)).contains { abs(simd_length($0) - 1) > 0.05 })
    }

    /// So many beats of a Build, and how large the rings are just before each.
    private func rings(_ beats: Int, isCalm: Bool = false, hasMap: Bool = false) -> [Float] {
        var tube = Tube()
        (tube.isCalm, tube.levels) = (isCalm, SIMD3(repeating: 0.8))
        while tube.moment.beats < 8 { tube.go() }
        return (0..<beats).map { _ in
            while true {
                tube.moment.build = min((tube.moment.beats - 8) / 8 * 0.35, 0.35)
                tube.moment.toDrop = hasMap ? 100 : SongMoment.farAway
                tube.go()
                if tube.moment.beatPhase > 0.95 { break }
            }
            while tube.moment.beatPhase > 0.5 { tube.go() }
            return tube.frame.size.x
        }
    }

    /// It can take half a minute, and nothing but the beats says how far it is. So each of them winds the rings up a
    /// little, less and less.
    @Test(arguments: [false, true]) func aBuildThatNobodyKnewOfIsWoundUpByItsBeats(isCalm: Bool) {
        let sizes = rings(48, isCalm: isCalm)
        let (first, last) = (sizes[8], sizes[47])
        #expect(first > 1.25 * last, "\(sizes)")
        for beat in 9..<24 { #expect(sizes[beat] < sizes[beat - 1] - 0.001, "\(beat): \(sizes)") }
        // Most of it in the first 16 beats, and then it levels off and never begins anew.
        #expect(first - sizes[24] > 0.6 * (first - last), "\(sizes)")
        #expect(zip(sizes.dropFirst(24), sizes.dropFirst(25)).allSatisfy { $1 < $0 + 1e-3 }, "\(sizes)")
        // With a map it is the map that says it.
        let known = rings(48, isCalm: isCalm, hasMap: true)
        #expect(abs(known[47] / known[16] - 1) < 0.01, "\(known)")
    }

    /// In a Build something comes to every beat: a ring runs in from the rim and is with the others when the beat is.
    @Test func inABuildARingRunsInToEveryBeat() {
        var tube = Tube()
        (tube.drop, tube.hasMap) = (40, false)
        while tube.moment.beats < 36 { tube.go() }
        for beat in 36..<39 {
            while tube.moment.beats < Double(beat) + 0.05 { tube.go() }
            #expect(tube.frame.size.w > 1.3 && tube.frame.light.w < 0.05)
            var before = tube.frame
            while tube.moment.beats < Double(beat) + 0.95 {
                tube.go()
                #expect(tube.frame.size.w < before.size.w && tube.frame.light.w >= before.light.w)
                before = tube.frame
            }
            #expect(tube.frame.size.w < 1.2 * tube.frame.size.x && tube.frame.light.w > 0.5)
        }
        // Not without a Build, and not with Reduce Motion.
        #expect(rings(1).count == 1)
        var other = Tube()
        for _ in 0..<(64 * 8) {
            other.go()
            #expect(other.frame.light.w == 0)
        }
    }

    @Test func everySectionHasATube() {
        var tube = Tube()
        for section in 0..<6 {
            tube.moment.section = section
            for _ in 0..<(64 * 8) { tube.go() }
            #expect(tube.frame.tube == Float(section % 3))
        }
    }

    /// Also at a tempo at which the figures leave out every second beat. If the first one they changed with was the
    /// second of its bar, the tube once came a whole beat late.
    @Test(arguments: [155.0, 165, 174], [0.9, 1.9]) func aTubeComesWithItsBarLine(bpm: Double, first: Double)
    {
        var tube = Tube()
        (tube.moment.period, tube.moment.beats) = (60 / bpm, first)
        var late: [Double] = []
        while tube.moment.beats < 70 {
            let before = tube.frame.tube
            // Known in the frame of its beat.
            tube.moment.section = Int(tube.moment.beats + 1 / 64 / tube.moment.period) / 16
            tube.go()
            if tube.time > 0.1, tube.frame.tube != before {
                late.append(tube.moment.beats.truncatingRemainder(dividingBy: 16) * tube.moment.period)
            }
        }
        #expect(late.count == 4)
        #expect(late.allSatisfy { $0 < 0.05 }, "\(late)")
    }

    // MARK: - Where nobody listens

    /// The Hits say nothing about a Drop. But the bass was gone, and there it is.
    @Test func theBassThatComesBackIsADrop() {
        var tube = Tube()
        func roll(_ seconds: Double, bass: Float, decibels: Float) {
            let end = tube.time + seconds
            while tube.time < end {
                tube.pairs[0] = Tube.pair(
                    60, 90, loudness: tube.time.truncatingRemainder(dividingBy: 0.5) < 0.2 ? bass : 0.01)
                tube.roll(sinceHit: tube.time.truncatingRemainder(dividingBy: 0.5), decibels: decibels)
            }
        }
        // Once when it begins to play. After that a kick is only a kick.
        roll(20, bass: 0.4, decibels: -10)
        #expect(tube.frame.twin < 0.01)
        let before = tube.frame.tube
        roll(6, bass: 0.03, decibels: -24)
        #expect(tube.frame.twin < 0.01 && tube.frame.tube == before)
        // The figures are there at once, and what they are lit up with takes a moment, or it flashes.
        var lit: [Float] = []
        while tube.frame.tube == before { roll(1.0 / 64, bass: 0.4, decibels: -10) }
        for _ in 0..<20 {
            #expect(tube.frame.twin > 0.9)
            lit.append(tube.frame.light.w)
            roll(1.0 / 64, bass: 0.4, decibels: -10)
        }
        let most = lit.max()!
        #expect(most > 0.7 && lit[0] < 0.2 * most && lit[2] < 0.5 * most, "\(lit)")
        #expect(zip(lit, lit.dropFirst()).prefix(6).allSatisfy { $0 < $1 }, "\(lit)")
        // And not again as soon as it has been gone once more.
        roll(5, bass: 0.03, decibels: -24)
        let one = tube.frame.tube
        roll(1, bass: 0.4, decibels: -10)
        #expect(tube.frame.tube == one)
        roll(14, bass: 0.4, decibels: -10)
        #expect(tube.frame.twin < 0.01)
    }

    /// The clock can find the beat a moment after that and hear the same Drop once more, which begins a Section as well.
    /// Its light doesn't come twice, and the tube has its new figures already.
    @Test(arguments: [0, 1.2, 3.4, 8])
    func theClockHearsItOnceMore(sinceDrop: Double) {
        var tube = Tube()
        func roll(_ seconds: Double, bass: Float) {
            let end = tube.time + seconds
            while tube.time < end {
                let sinceHit = tube.time.truncatingRemainder(dividingBy: 0.5)
                tube.pairs[0] = Tube.pair(60, 90, loudness: sinceHit < 0.2 ? bass : 0.01)
                tube.roll(sinceHit: sinceHit)
            }
        }
        roll(20, bass: 0.4)
        roll(6, bass: 0.03)
        while tube.frame.twin < 0.9 { roll(1.0 / 64, bass: 0.4) }
        roll(max(sinceDrop, 0.45) / 2, bass: 0.4)
        let known = Tube().moment
        (tube.moment.hasGrid, tube.moment.confidence, tube.moment.strength) = (true, 1, known.strength)
        tube.moment.section += 1
        var lit = [tube.frame.light.w]
        let was = tube.frame.tube
        for step in 0..<32 {
            tube.moment.sinceDrop = sinceDrop + Double(step) / 32
            tube.go()
            lit.append(tube.frame.light.w)
            #expect(tube.frame.tube == was)
        }
        // Some beats later nothing is left of it.
        #expect((lit[0] > 0.1) == (sinceDrop < 2))
        for (before, light) in zip(lit, lit.dropFirst()) {
            #expect(light <= before && light >= 0.9 * before)
        }
    }

    /// On a first play a song whose bass begins after a while has a Drop and no Build before it. Nothing has closed
    /// the figures to rings then, so its light comes up as slowly.
    @Test(arguments: [false, true])
    func aDropWithoutABuildTakesAMoment(hasBuild: Bool) {
        var tube = Tube()
        (tube.hasMap, tube.drop) = (false, hasBuild ? 24 : nil)
        while tube.moment.beats < 24.1 { tube.go() }
        #expect(tube.frame.twin < 0.01)
        var lit: [Float] = []
        for step in 0..<40 {
            if !hasBuild { tube.moment.sinceDrop = 0.14 + Double(step) / 32 }
            tube.go()
            if tube.frame.twin > 0.9 { lit.append(tube.frame.light.w) }
        }
        let most = lit.max()!
        #expect(lit.count > 20 && most > 0.7)
        #expect(hasBuild ? lit[0] > 0.9 * most : lit[0] < 0.2 * most && lit[2] < 0.5 * most, "\(lit)")
    }

    /// Whoever listens knows better whether there was one.
    @Test func whereSomebodyListensItIsNone() {
        var tube = Tube()
        while tube.moment.beats < 48 {
            // Gone for six seconds.
            tube.pairs[0].loudness = (24..<36).contains(tube.moment.beats) ? 0.01 : 0.4
            tube.go()
            #expect(tube.frame.twin < 0.01 && tube.frame.tube == 0)
        }
    }

    @Test func aKickEveryTwoSecondsIsNoDrop() {
        var comeback = Comeback()
        let drops = (0..<(64 * 60)).count { step in
            comeback.hears(step % 128 < 8 ? 0.4 : 0.01, atLeast: 0.1, isPlaying: true, dt: 1 / 64)
        }
        #expect(drops == 0)
    }

    /// Nor is the first note after a pause, or a hum that gets a little louder.
    @Test func neitherIsABeginningOrAHum() {
        var comeback = Comeback()
        func drops(_ seconds: Double, _ bass: Float, isPlaying: Bool = true) -> Int {
            (0..<Int(seconds * 64)).count { _ in
                comeback.hears(bass, atLeast: 0.1, isPlaying: isPlaying, dt: 1 / 64)
            }
        }
        #expect(drops(10, 0, isPlaying: false) == 0)
        #expect(drops(1, 0.4) == 0)
        #expect(drops(10, 0.01) == 0)
        #expect(drops(5, 0.05) == 0)
        #expect(drops(1, 0.3) == 1)
    }

    /// The bands say the same about both after the automatic gain. How loud it is doesn't.
    @Test func aLoudPassageLooksLikeOne() {
        func look(_ decibels: Float) -> Oscilloscope.Frame {
            var tube = Tube()
            for step in 0..<(64 * 30) {
                tube.roll(
                    sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.5),
                    decibels: step < 64 * 15 ? -10 : decibels)
            }
            return tube.frame
        }
        let (loud, quiet) = (look(-10), look(-22))
        #expect(loud.size.x > 1.2 * quiet.size.x)
        #expect(loud.light.x > 2 * quiet.light.x)
        #expect(loud.spot.x > 1.3 * quiet.spot.x)
        #expect(loud.glow > quiet.glow + 0.3)
    }

    /// By the Hits a soft song had three figures in the middle of an empty glass. Now the bass is at least half as
    /// wide as the window, and what is inside of it has room to be seen.
    @Test(arguments: [-10, -22] as [Float], [0.1, 0.4, 0.8] as [Float])
    func everyFigureHasItsRoom(decibels: Float, bass: Float) {
        var tube = Tube()
        for middle: Float in [0.1, 0.5, 1] {
            tube.levels = SIMD3(bass, middle, middle)
            for step in 0..<(64 * 12) {
                tube.roll(
                    sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.5), decibels: decibels)
            }
            let size = tube.frame.size
            #expect(size.x * tube.frame.stretch.x > 0.5 * 1.6 || bass < 0.2, "\(size)")
            #expect(size.y < 0.72 * size.x || bass < 0.2, "\(size)")
            #expect(size.z < 0.7 * size.y && size.y > 0.3 && size.z > 0.15, "\(size)")
        }
    }

    /// Whoever wants more or less of it gets that.
    @Test func speedIsHowFastTheyTurn() {
        func far(_ speed: Double) -> Float {
            var tube = Tube()
            tube.speed = speed
            while tube.moment.beats < 4.5 { tube.go() }
            return tube.far { $0.go() }
        }
        #expect(far(3) > 1.5 * far(1) && far(0.2) < 0.6 * far(1), "\(far(0.2)), \(far(1)), \(far(3))")
    }

    @Test func sensitivityIsHowMuchOfTheSoundTheyShow() {
        func look(_ sensitivity: Double) -> Oscilloscope.Frame {
            var tube = Tube()
            tube.sensitivity = sensitivity
            tube.levels = SIMD3(0.3, 0.25, 0.2)
            while tube.moment.beats < 12 { tube.go() }
            return tube.frame
        }
        let (little, usual, much) = (look(0.2), look(1), look(3))
        for beam in 0..<3 {
            #expect(little.light[beam] < 0.5 * usual.light[beam])
            #expect(usual.size[beam] < 0.9 * much.size[beam])
        }
    }

    /// Left is more from side to side, and right more up and down.
    @Test func itShowsWhereTheNotesComeFrom() {
        func reach(_ place: Float) -> SIMD2<Float> {
            var tube = Tube()
            tube.pairs[1] = Tube.pair(400, 600, places: SIMD2(repeating: place))
            while tube.moment.beats < 4.5 { tube.go() }
            let points = Self.points(tube.waves(1))
            return SIMD2(points.map { abs($0.x) }.max()!, points.map { abs($0.y) }.max()!)
        }
        #expect(reach(-1).x > 1.7 * reach(-1).y && reach(1).y > 1.7 * reach(1).x)
    }

    // MARK: - What the sound does

    /// Only the middle gets a little smaller for a louder bass, because it stands inside of that.
    @Test func aLouderThirdIsALargerAndBrighterBeamAndNoOther() {
        func look(_ levels: SIMD3<Float>) -> Oscilloscope.Frame {
            var tube = Tube()
            tube.levels = levels
            for _ in 0..<(64 * 6) { tube.go() }
            return tube.frame
        }
        let before = look(SIMD3(repeating: 0.15))
        for beam in 0..<3 {
            var levels = SIMD3<Float>(repeating: 0.15)
            levels[beam] = 0.6
            let after = look(levels)
            for other in 0..<3 {
                let (size, light) = (
                    after.size[other] / before.size[other], after.light[other] / before.light[other]
                )
                let isInside = beam == 0 && other == 1
                #expect(
                    other == beam ? size > 1.08 : isInside ? size > 0.8 : abs(size - 1) < 1e-3,
                    "\(beam), \(other): \(size)")
                // The treble has nearly all of its light with a little already, or cymbals would flicker.
                #expect(other == beam ? light > 1.25 : abs(light - 1) < 1e-3)
            }
        }
    }

    @Test func theSoundShakesTheMiddleAndTheTreble() {
        func look(_ gain: Float, _ rate: Double) -> Oscilloscope.Frame {
            var tube = Tube()
            tube.rate = rate
            tube.pairs = [
                Tube.pair(60, 90, loudness: 0.3 * gain), Tube.pair(400, 800, loudness: 0.05 * gain),
                Tube.pair(3_000, 4_000, loudness: 0.01 * gain),
            ]
            for _ in 0..<(64 * 6) { tube.go() }
            return tube.frame
        }
        let usual = look(1, 48_000)
        #expect(usual.tremor.x == 0 && usual.tremor.y * 0.05 > 0.04 && usual.tremor.z * 0.01 > 0.04)
        // As much where all of it is 20 dB softer, and as many waves at another rate.
        let soft = look(0.1, 48_000)
        let fine = look(1, 192_000)
        for beam in 1..<3 {
            #expect(abs(soft.tremor[beam] * 0.1 / usual.tremor[beam] - 1) < 0.01)
            #expect(abs(fine.fine[beam] / usual.fine[beam] - 4) < 0.01)
        }
        // Whole waves of a note go around once, and all of them are among the samples that there are.
        for (frame, rate) in [(usual, 48_000), (fine, 192_000)] {
            for (beam, note) in [(1, 800), (2, 4_000)] {
                let waves = frame.span[beam] * Float(note) / Float(rate)
                #expect(waves > 4 && abs(waves - waves.rounded()) < 0.01)
                #expect(frame.start[beam] - frame.span[beam] > 2 * frame.fine[beam])
                #expect(frame.start[beam] < Float(AudioSnapshot.stereoCount) - 2 * frame.fine[beam])
            }
        }
    }

    @Test func thePulseMakesItBrighterAndThicker() {
        var tube = Tube()
        for _ in 0..<(64 * 4) { tube.go() }
        while tube.u.beatHit < 0.5 { tube.go() }
        let frames = (0..<24).map { _ in
            defer { tube.go() }
            return tube.frame
        }
        #expect(frames[0].light.x > 1.5 * frames[23].light.x)
        #expect(frames[0].spot.x > 1.2 * frames[23].spot.x)
        // And a little larger.
        #expect(frames.map(\.size.x).max()! > 1.03 * frames[23].size.x)
        #expect(frames.map(\.size.x).max()! < 1.1 * frames[23].size.x)
    }

    /// To a third in half a beat. With a shorter one the trace flashes.
    @Test(arguments: [Float(0.3), 1, 3]) func theAfterglowTakesHalfABeatToAThird(option: Float) {
        var tube = Tube()
        tube.afterglow = option
        for _ in 0..<64 { tube.go() }
        let frames = 0.5 * Float(tube.moment.period) * option * 64
        #expect(abs(pow(tube.frame.keeps, frames) - 1.0 / 3) < 0.01)
        // With as much light as it loses it would be the longer the fainter, and nobody would see that it is longer.
        let share = tube.frame.takes / (1 - tube.frame.keeps)
        #expect(option == 1 ? share == 1 : option > 1 ? share > 1.5 : share < 0.7)
    }

    /// Two cymbals between the beats are twice as many flashes as beats if a beam gets brighter with them.
    @Test func aCymbalBetweenTheBeatsIsNoFlash() {
        var tube = Tube()
        tube.moment.pulseStrength = 0
        for step in 0..<(64 * 6) {
            tube.levels.z = step % 32 < 8 ? 0.6 : 0.1
            tube.go()
        }
        let light = (0..<64).map { step in
            tube.levels.z = step % 32 < 8 ? 0.6 : 0.1
            tube.go()
            return tube.frame.light.z
        }
        #expect(light.max()! < 1.35 * light.min()!)
    }

    /// Nothing but one figure that turns slowly.
    @Test func inSilenceThereIsStillAFigure() {
        var tube = Tube()
        for _ in 0..<(64 * 4) { tube.go() }
        tube.levels = .zero
        tube.pairs = [Intervals.Pair](repeating: .init(), count: 3)
        for _ in 0..<(64 * 10) { tube.roll(sinceHit: 100, decibels: -90) }
        #expect(tube.numbers(1) == [2, 3])
        #expect(tube.frame.light.y > 0.3 && tube.frame.size.y > 0.5)
        #expect(tube.frame.light.x < 0.02 && tube.frame.light.z < 0.02)
        let before = tube.waves(1)
        for _ in 0..<64 { tube.roll(sinceHit: 100, decibels: -90) }
        #expect(zip(before, tube.waves(1)).map { simd_length($1 - $0) }.max()! > 0.05)
    }

    // MARK: - Reduce Motion

    @Test func withReduceMotionItGlowsLongerAndDoesNotSwing() {
        var (tube, calm) = (Tube(), Tube())
        calm.isCalm = true
        for _ in 0..<(64 * 6) {
            tube.go()
            calm.go()
        }
        #expect(log(tube.frame.keeps) < 2 * log(calm.frame.keeps))
        #expect(calm.frame.tremor.z < 0.3 * tube.frame.tremor.z)
        let sizes = (0..<64).map { _ in
            calm.go()
            return calm.frame.size.x
        }
        #expect(sizes.max()! / sizes.min()! < 1.01)
    }

    /// No line sweeps over the glass and nothing goes dark: what a beam has drawn goes out where it is while the next
    /// figure comes up. One after the other they do that, and for a new tube or a Drop all of them.
    @Test(arguments: [true, false]) func withReduceMotionOneFigureGoesOutWhileTheNextComesUp(hasMap: Bool) {
        var tube = Tube()
        (tube.isCalm, tube.drop, tube.hasMap) = (true, 40, hasMap)
        tube.levels = SIMD3(0.8, 0.7, 0.6)
        var (changes, tubes, twins, together) = ([0, 0, 0], 0, 0, 0)
        while tube.moment.beats < 80 {
            tube.play(Int(tube.moment.beats))
            tube.moment.section = tube.moment.beats < 16 ? 0 : 1
            let (before, light, beams) = (tube.frame, tube.light, (0..<3).map(tube.waves))
            tube.go()
            guard tube.moment.beats > 6 else { continue }
            let new = (0..<3).filter { beam in
                zip(beams[beam], tube.waves(beam)).map { simd_length($1 - $0) }.max()! > 0.05
            }
            for beam in new {
                changes[beam] += 1
                // Nobody sees it yet, and the one before it is still there and as bright.
                #expect(tube.frame.light[beam] < 0.1 * before.light[beam], "\(tube.moment.beats)")
                let old = tube.scope.leaving
                #expect(old.map { $0.frame.light[beam] > 0.9 * before.light[beam] } == true)
                #expect(old?.figures[beam * 6] == beams[beam][0])
            }
            if new.count > 1 { together += 1 }
            if tube.frame.tube != before.tube { tubes += 1 }
            if tube.frame.twin != before.twin { twins += 1 }
            // Neither a step nor a dark moment: a beat only makes it a third brighter.
            #expect(abs(tube.light / light - 1) < 0.45, "\(tube.moment.beats)")
            #expect(tube.light > 0.5, "\(tube.moment.beats)")
            // No ring runs over the glass.
            #expect(tube.frame.light.w == 0 && (tube.scope.leaving?.frame.light.w ?? 0) == 0)
        }
        #expect(changes.min()! >= 5)
        #expect(tubes == 1 && twins == 2 && tube.frame.twin == 0)
        // The tube, into the Build, out of it with the Drop, and the end of the twins.
        #expect(together == 4, "\(together)")
    }

    /// Whoever turns away from what moves should get no dark moment for it instead.
    @Test(arguments: [true, false]) func withReduceMotionADropIsNotDark(hasMap: Bool) {
        var tube = Tube()
        (tube.isCalm, tube.drop, tube.hasMap) = (true, 24, hasMap)
        // Without its beats, which light up more than that.
        tube.moment.pulseStrength = 0
        while tube.moment.beats < 23.9 { tube.go() }
        let before = tube.light
        while tube.moment.beats < 28 {
            tube.go()
            #expect(tube.light > 0.75 * before, "\(tube.moment.beats): \(tube.light) of \(before)")
        }
        #expect(tube.frame.twin == 1 && tube.scope.leaving == nil && tube.light > before)
    }

    /// The twin is there or not there. When somebody turned Reduce Motion on while it was about to go, half of it was
    /// left until the next Drop.
    @Test func aTwinDoesNotStayHalfwayWithReduceMotion() {
        var tube = Tube()
        tube.drop = 24
        while tube.moment.beats < 42 { tube.go() }
        #expect((0.2...0.8).contains(tube.frame.twin))
        tube.isCalm = true
        while tube.moment.beats < 50 { tube.go() }
        #expect(tube.frame.twin == 0)
    }

    /// The phosphor glows between where a beam was a frame ago and where it is now, but not between two figures.
    @Test func itKnowsWhereTheBeamsHaveComeFrom() {
        var tube = Tube()
        tube.drop = 24
        while tube.moment.beats < 26 {
            let (before, numbers) = (tube.scope.now, (0..<3).map(tube.numbers))
            tube.go()
            // Between a ring and an oval there is a way.
            let isBuild = tube.frame.dark > 0 && before.frame.dark > 0
            for beam in 0..<3 {
                let hasJumped =
                    tube.numbers(beam) != numbers[beam] && !isBuild
                    || tube.frame.twin > 0.5 && before.frame.twin < 0.5
                let from = hasJumped ? tube.scope.now : before
                #expect(tube.scope.before.frame.size[beam] == from.frame.size[beam])
                #expect(tube.scope.before.frame.apart[beam] == from.frame.apart[beam])
            }
        }
        // The ring of the Drop comes from where it was as well.
        #expect(abs(tube.frame.size.w - tube.scope.before.frame.size.w - 2.2 / 64) < 1e-3)
    }

    // MARK: - Windows

    /// Whatever shape the window has, nothing goes over its edge, and no side of it stays empty.
    @Test(arguments: [SIMD2<Float>(480, 480), SIMD2(1920, 1200), SIMD2(2560, 1080), SIMD2(5120, 1440)])
    func itFillsAWindowAndStaysInIt(resolution: SIMD2<Float>) {
        var tube = Tube()
        (tube.resolution, tube.levels, tube.drop) = (resolution, SIMD3(repeating: 1), 24)
        tube.moment.energy = 1
        let aspect = resolution.x / resolution.y
        var widest: [Int: Float] = [:]
        while tube.moment.beats < 56 {
            tube.go()
            for beam in 0..<3 {
                let points = Self.points(tube.waves(beam), count: 60)
                let far = points.map {
                    abs($0.x * tube.frame.stretch[beam] * tube.frame.size[beam] + tube.frame.apart[beam])
                }.max()!
                #expect(far < aspect * 0.97, "\(tube.moment.beats)")
                #expect(points.map { abs($0.y) * tube.frame.size[beam] }.max()! < 0.96)
                widest[Int(tube.moment.beats) / 8, default: 0] = max(
                    widest[Int(tube.moment.beats) / 8, default: 0], far / aspect)
            }
        }
        // Before the Build, at its end, after the Drop and long after it.
        #expect(widest[0]! > 0.6 && widest[3]! > 0.85 && widest[6]! > 0.6, "\(widest)")
        #expect(widest[2]! > 0.38, "\(widest)")
    }
}
