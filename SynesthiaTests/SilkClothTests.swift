import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Silk that has a memory, for whether the shaders fold the same cloth, and for whether the
/// Options are seen.
@MainActor
@Suite(.takesTurns)
struct SilkClothTests {

    /// A cloth as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Weave {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var isCalm = false
        var (threads, spin): (Float, Float) = (1, 1)
        var tuning = VisualizerTuning.defaults(for: SilkVisualizer.descriptor)
        /// How loud the bass is, and how loud all of it, after the automatic gain.
        var (bass, level): (Float, Float) = (0, 0)
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it, and how many beats of a Build there are before it.
        var drop: Double?
        var climb = 16.0
        /// How far a Build gets. A First Play doesn't know when the Drop comes and stops at about a half.
        var top = 1.0
        /// How many bars a Section has, if the song has any.
        var section: Int?

        private(set) var u = VizUniforms()
        private(set) var frame = SilkCloth.Frame()
        private(set) var cloth = SilkCloth()
        /// How far everything has traveled, in beats. It is `flow` without the circle.
        private(set) var way = 0.0
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(energy: Double = 0.5) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength, moment.energy) = (4, 1, energy)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.bar = Int(beat) / moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                // It is gone 0.05 s after the Drop and not with it, as `SongFollower` has it.
                moment.build = top * max(left > 0 ? 1 - left / climb : 1 + left * moment.period / 0.05, 0)
            }
            if let section {
                let (number, bar) = moment.bar.quotientAndRemainder(dividingBy: section)
                moment.section = number
                moment.sectionPhase = (Double(bar) + moment.barPhase) / Double(section)
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long
        /// ago the last one was, in seconds, and `energy` how loud it is.
        mutating func roll(sinceHit: Double, energy: Double? = nil, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            if let energy { moment.energy = energy }
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.level, snapshot.bass) = (level, bass)
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            u = composer.uniforms(
                tuning: tuning, descriptor: SilkVisualizer.descriptor, resolution: resolution, sinceBuild: 1)
            let before = Double(frame.flow)
            frame = cloth.advance(u, threads: threads, spin: spin)
            way += (Double(frame.flow) - before).remainder(dividingBy: 64)
        }

        /// Until this beat.
        mutating func go(to beat: Double, _ dt: Double = 1.0 / 64) { while moment.beats < beat { go(dt) } }

        /// Until shortly before this beat, in long steps, and from there in short ones.
        mutating func leap(to beat: Double) {
            go(to: beat - 4, 1.0 / 30)
            go(to: beat)
        }
    }

    /// Some places of the sheet, none of them at its edge.
    private static func places(_ count: Int) -> [SIMD2<Float>] {
        (0..<count).map { i in
            let (x, y) = (Float(i * 7 % 31 + 1), Float(i * 11 % 31 + 1))
            return SIMD2(x, y) / 32
        }
    }

    /// Where the shader puts places of the sheet, one for each frame, or something else that it knows about
    /// them.
    private static func placed(
        _ frames: [SilkCloth.Frame], _ field: String = "p", at places: [SIMD2<Float>]
    ) throws -> [SIMD3<Float>] {
        // `x` has both numbers in it, because there is only one.
        let numbers = places.map { ($0.x * 4096).rounded(.down) * 4096 + ($0.y * 4096).rounded(.down) }
        return try SharedShader.answers(
            "float4(silkPlace(f, float2(floor(x / 4096.0), fmod(x, 4096.0)) / 4096.0, 0.0).\(field), 0.0)",
            numbers.map { (VizUniforms(), $0) },
            in: SharedShader.File("Silk.metal", "SilkFrame", frames)
        ).map { SIMD3($0.x, $0.y, $0.z) }
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<SilkCloth.Frame>.stride == 224)
        var frame = SilkCloth.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }.filter {
            $0.0 != "bass"
        }
        let named = fields.enumerated().map { index, field in
            let tail = field.1 is SIMD2<Float> ? ", 0.0, 0.0" : ""
            return "x == \(index) ? float4(f.\(field.0)\(tail)) : "
        }
        let numbers = fields.indices.map { Float($0) } + (100..<120).map { Float($0) }
        let answers = try SharedShader.answers(
            named.joined() + "float4(f.bass[int(x) - 100])", numbers.map { (VizUniforms(), $0) },
            in: SharedShader.File("Silk.metal", "SilkFrame", [frame]))
        #expect(fields.count == 23 && answers.count == 43)
        for ((name, value), answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch value {
                case let four as SIMD4<Float>: four
                case let two as SIMD2<Float>: SIMD4(two.x, two.y, 0, 0)
                default: SIMD4(repeating: try #require(value as? Float))
                }
            #expect(answer == expected, "\(name)")
        }
        for index in 0..<20 {
            #expect(answers[fields.count + index].x == frame.bass[index], "bass \(index)")
        }
    }

    /// The camera goes by the cloth that Swift folds, and what one sees is the one that the shader does.
    @Test func bothFoldTheSameCloth() throws {
        var weave = Weave()
        weave.drop = 60
        var frames: [SilkCloth.Frame] = []
        while weave.moment.beats < 70 {
            for _ in 0..<13 { weave.go() }
            frames.append(weave.frame)
            // The camera goes by neither of these.
            (frames[frames.count - 1].roll, frames[frames.count - 1].bow.w) = (0, 0)
        }
        let places = Self.places(frames.count)
        let answers = try Self.placed(frames, at: places)
        for (i, frame) in frames.enumerated() {
            let (place, there) = (places[i], answers[i])
            let turns = (SilkCloth.Turn(frame.angle), SilkCloth.Turn(frame.turn), SilkCloth.Turn(frame.tilt))
            let here = SilkCloth.place(place, frame, turns)
            let off = simd_distance(here, there)
            #expect(off < 0.002, "\(place), off by \(off)")
        }
        #expect(frames.contains { $0.thin < 0.2 && abs($0.bow.x) > 0.05 } && frames.contains { $0.folds < 4 })
    }

    /// The light of the cloth is how far it is stretched in either direction, which the shader works out
    /// along with the place. Here it is measured, with the bass on its way through and the rope twisted, bent and
    /// lifted by two beats.
    @Test func theLightIsHowFarTheClothIsStretched() throws {
        var frame = SilkCloth.Frame()
        frame.knobs = SilkCloth.quiet[2].knobs
        (frame.folds, frame.angle, frame.turn, frame.tilt, frame.roll) = (2.6, 0.4, 1.1, 0.3, 0.7)
        (frame.stretch, frame.thin, frame.twist) = (1.1, 0.6, 1.4)
        (frame.bow, frame.length) = (SIMD4(0.3, 1.7, 0.4, 0.2), 0.9)
        (frame.wave, frame.waveLight) = (SIMD2(0.45, 0.7), SIMD2(1, 0.6))
        for i in 0..<20 { frame.bass[i] = 0.5 + 0.5 * sin(Float(i)) }
        let places = Self.places(40)
        let step: Float = 1.0 / 512
        for (field, way) in [("du", SIMD2(step, 0)), ("dv", SIMD2(0, step))] {
            // In one question, because every other expression is compiled anew.
            let around = try Self.placed([frame], at: places.map { $0 + way } + places.map { $0 - way })
            let slopes = try Self.placed([frame], field, at: places)
            for i in places.indices {
                let measured = (around[i] - around[i + places.count]) / (2 * step)
                let off = simd_distance(slopes[i], measured)
                #expect(off < 0.02 * simd_length(measured) + 0.05, "\(field) at \(places[i]): off by \(off)")
            }
        }
    }

    // MARK: - From one figure to the next

    /// Every four bars, and at another tempo not before it has been seen for a while, and then with the next
    /// bar. There are enough of them for minutes.
    @Test(arguments: [(0.5, 4, 4), (0.4, 4, 5), (0.5, 3, 5)])
    func itBecomesAnotherOneEveryFourBars(period: Double, beatsPerBar: Int, bars: Int) {
        var weave = Weave()
        (weave.moment.period, weave.moment.beatsPerBar) = (period, beatsPerBar)
        var changes: [Double] = []
        var seen = Set<Int>()
        var last: Int?
        while weave.moment.beats < 200, changes.count < 9 {
            weave.go(1.0 / 20)
            if let next = weave.cloth.next?.figure, next != last { changes.append(weave.moment.beats) }
            last = weave.cloth.next?.figure
            seen.insert(weave.cloth.figure)
        }
        #expect(changes.count > 8)
        for beat in changes {
            let late = beat.truncatingRemainder(dividingBy: Double(beatsPerBar))
            #expect(late < 0.13, "\(late) beats into its bar, at beat \(beat)")
        }
        for (one, other) in zip(changes, changes.dropFirst()) {
            #expect(abs(other - one - Double(bars * beatsPerBar)) < 0.2, "from \(one) to \(other)")
        }
        #expect(seen.count == SilkCloth.quiet.count && seen.max()! < SilkCloth.quiet.count)
    }

    /// A new Section brings another figure, and if one is on its way already that is the one. The four bars
    /// wait for a Section that is about to end.
    @Test func aSectionBringsOneFigureAndNotTwo() {
        func figures(section: Double, phase: Double) -> [Double] {
            var weave = Weave()
            var changes: [Double] = []
            while weave.moment.beats < 34 {
                weave.moment.section = weave.moment.beats < section ? 0 : 1
                weave.moment.sectionPhase = weave.moment.beats < section ? phase : 0
                let before = weave.cloth.next?.figure
                weave.go()
                if let next = weave.cloth.next?.figure, next != before { changes.append(weave.moment.beats) }
            }
            return changes
        }
        // Two beats after the four bars were over
        let taken = figures(section: 18, phase: 0.5)
        #expect(taken.count == 2 && abs(taken[0] - 16) < 0.2 && abs(taken[1] - 32) < 0.2, "\(taken)")
        let waited = figures(section: 20, phase: 0.9)
        #expect(waited.count == 1 && abs(waited[0] - 20) < 0.2, "\(waited)")
    }

    /// In Sections of any length one figure is seen for more than three bars before the next one begins, and it
    /// begins with a bar. Whoever comes in the middle of a Section can't tell how long it is, so the first one
    /// doesn't count.
    @Test(arguments: [(0.5, 4, 6), (60.0 / 174, 4, 6), (60.0 / 174, 4, 8), (60.0 / 140, 3, 8)])
    func sectionsAndBarsShareTheFigures(period: Double, beatsPerBar: Int, section: Int) {
        var weave = Weave()
        (weave.moment.period, weave.moment.beatsPerBar, weave.section) = (period, beatsPerBar, section)
        var changes: [Double] = []
        let length = Double(beatsPerBar)
        while weave.moment.beats < Double(5 * section) * length {
            let before = weave.cloth.next?.figure
            weave.go(1.0 / 20)
            if let next = weave.cloth.next?.figure, next != before, weave.moment.bar >= section {
                changes.append(weave.moment.beats)
            }
        }
        #expect(changes.count >= 4)
        for beat in changes {
            #expect(beat.truncatingRemainder(dividingBy: length) < 0.4, "beat \(beat)")
        }
        for (one, other) in zip(changes, changes.dropFirst()) {
            #expect(other - one > 3 * length, "\(changes.map { $0 / length })")
        }
        // Every Section brings one, unless one is on its way already.
        for start in 2..<5 {
            let beat = Double(start * section) * length
            #expect(changes.contains { abs($0 - beat) < 1.5 * length }, "none at \(beat) in \(changes)")
        }
    }

    /// Where only the Hits lead, a bar can go by without a beat that begins it. It used to wait for one, and then
    /// the same figure was there for 24 seconds.
    @Test(arguments: [0.34, 0.71])
    func byTheHitsItChangesAsOften(every distance: Double) {
        var weave = Weave()
        var changes: [Double] = []
        for step in 0..<(50 * 20) {
            let (time, before) = (Double(step) / 20, weave.cloth.next?.figure)
            weave.roll(sinceHit: time.truncatingRemainder(dividingBy: distance), 1.0 / 20)
            if let next = weave.cloth.next?.figure, next != before { changes.append(time) }
        }
        let longest = zip(changes, changes.dropFirst()).map { $1 - $0 }.max() ?? 50
        #expect(changes.count > 3 && longest < 15, "\(changes)")
    }

    /// The loud ones are for loud music. The level of the sound doesn't say which that is, because the
    /// automatic gain brings a quiet part up to that of a loud one.
    @Test func loudMusicHasFiguresOfItsOwn() {
        var weave = Weave(energy: 0.9)
        weave.go(to: 40, 1.0 / 30)
        #expect(weave.cloth.figure >= SilkCloth.quiet.count)
        #expect(weave.frame.folds == 4)
        var quiet = Weave(energy: 0.2)
        quiet.level = 1
        quiet.go(to: 10, 1.0 / 30)
        #expect(quiet.cloth.figure < SilkCloth.quiet.count && quiet.frame.folds < 2.1)
    }

    /// Every Section has colors of its own, and gets them slowly.
    @Test func everySectionHasItsOwnColors() {
        let hues = (0..<12).map { SilkCloth.hue(of: Float($0)) }
        #expect(hues.allSatisfy { abs($0) <= 0.17 })
        for (one, other) in zip(hues, hues.dropFirst()) { #expect(abs(one - other) > 0.1) }
        var weave = Weave()
        weave.go(to: 8)
        let before = weave.frame.hue
        weave.moment.section += 1
        weave.go()
        #expect(abs(weave.frame.hue - before) < 0.01)
        weave.go(to: 16)
        #expect(abs(weave.frame.hue - before) > 0.1)
    }

    /// No color of any Palette is less than nothing, and each is about as bright as the visualizer's own in the
    /// same place.
    @Test func everyPaletteIsAsBrightAsItsOwn() throws {
        let palettes = (0..<7).filter { $0 != Palettes.own }
        let questions = palettes.flatMap { palette in
            (0...40).map { i -> (VizUniforms, Float) in
                var u = VizUniforms()
                u.palette = Float(palette)
                // Colors that are far apart. In between, the palette goes below 0.
                (u.cover0, u.cover1, u.cover2) = (0.9, 0.1, 0.05)
                (u.cover4, u.cover6, u.cover7, u.cover8) = (0.3, 0.8, 0.8, 0.7)
                return (u, Float(i) / 40)
            }
        }
        let file = SharedShader.File("Silk.metal", "SilkFrame", [SilkCloth.Frame()])
        let colors = try SharedShader.answers("float4(silkColor(u, x), 0.0)", questions, in: file)
        let own = try SharedShader.answers("float4(silkOwn(x), 0.0)", questions, in: file)
        let light = SIMD4<Float>(0.2126, 0.7152, 0.0722, 0)
        for (i, color) in colors.enumerated() {
            let ratio = simd_dot(color, light) / simd_dot(own[i], light)
            #expect(simd_reduce_min(color) >= 0, "palette \(questions[i].0.palette) at \(questions[i].1)")
            // Only a cover can have colors so dark that there is a limit to what they get.
            let least: Float = Int(questions[i].0.palette) == Palettes.cover ? 0.1 : 0.3
            #expect(
                (least...1.01).contains(ratio),
                "palette \(questions[i].0.palette) at \(questions[i].1): \(ratio)")
        }
    }

    /// Silence has no bars, and the cloth still becomes another one now and then.
    @Test func withoutAnyBeatItChangesAsWell() {
        var weave = Weave(energy: 0)
        weave.moment = SongMoment()
        let first = weave.cloth.figure
        for _ in 0..<(35 * 32) { weave.roll(sinceHit: 100, 1.0 / 32) }
        #expect(weave.cloth.figure != first)
        #expect(weave.way > 20)
    }

    // MARK: - What travels

    /// Where only the Hits lead, the Count waits for the next one, for up to a second. The turn and the
    /// lights in the threads don't, and neither does a handover.
    @Test(arguments: [0.5, 1, 1.5])
    func itGoesOnWhileTheCountWaits(every distance: Double) {
        var weave = Weave()
        var (waits, handovers) = (0, 0)
        for step in 0..<(24 * 32) {
            let (time, before) = (Double(step) / 32, weave)
            weave.roll(sinceHit: time.truncatingRemainder(dividingBy: distance), 1.0 / 32)
            guard time > 4 else { continue }
            waits += weave.moment.beats == before.moment.beats ? 1 : 0
            let pace = (weave.way - before.way) * 32
            #expect((0.6...8).contains(pace), "\(pace) beats a second at \(time) s")
            if let now = weave.cloth.next, let then = before.cloth.next, now.figure == then.figure {
                #expect(now.done > then.done)
                handovers += 1
            }
        }
        #expect(distance == 0.5 || waits > 50)
        #expect(handovers > 32)
        #expect(weave.way > 25)
    }

    /// A Float can't tell the frames of a beat apart after a day. Nothing goes by the number of beats.
    @Test func itIsAsSmoothAfterADay() {
        var late = Weave()
        late.moment.beats = 200_000
        for _ in 0..<600 {
            let before = late.way
            late.go(1.0 / 30)
            #expect(late.way > before && late.way - before < 0.3)
            #expect((0..<64).contains(late.frame.flow) && abs(late.frame.turn) < 3.2)
        }
    }

    /// How far it turns in so many beats, a second after it began.
    private func turned(in beats: Double = 8, _ change: (inout Weave) -> Void) -> Float {
        var weave = Weave()
        change(&weave)
        weave.go(to: 2, 1.0 / 30)
        var (sum, before) = (Float(0), weave.frame.turn)
        while weave.moment.beats < 2 + beats {
            weave.go(1.0 / 30)
            sum += (weave.frame.turn - before).remainder(dividingBy: 2 * .pi)
            before = weave.frame.turn
        }
        return abs(sum)
    }

    /// The slider sets how fast it turns, down to not at all. Speed does as well, but less than it says.
    @Test func spinTurnsIt() {
        let turns = [0, 1, 2].map { spin in turned { $0.spin = spin } }
        #expect(turns[0] == 0 && turns[1] > 0.2 && turns[2] > 1.4 * turns[1], "\(turns)")
        // For so long that it goes around, because not all of that is equally fast.
        let (slow, fast) = (
            turned(in: 60) { ($0.spin, $0.tuning.speed) = (2, 1) },
            turned(in: 60) { ($0.spin, $0.tuning.speed) = (2, 3) }
        )
        #expect((1.4...1.9).contains(fast / slow), "\(slow), \(fast)")
    }

    /// The lower half of the slider does what it says. The upper one does half of that, because with all of it the
    /// picture flashes.
    @Test func speedGoesNoFurtherThanItMay() {
        #expect([0, 0.2, 1, 2, 3].map { SilkCloth.pace($0) } == [0.01, 0.2, 1, 1.5, 2])
        func way(_ speed: Double) -> Double {
            var weave = Weave()
            weave.tuning.speed = speed
            weave.go(to: 16, 1.0 / 30)
            return weave.way
        }
        let usual = way(1)
        #expect(abs(way(3) / usual - 2) < 0.1 && abs(way(0.25) / usual - 0.25) < 0.05)
    }

    /// Everything that travels gets a push from a beat.
    @Test func aBeatPushesWhatTravels() {
        for isCalm in [false, true] {
            var weave = Weave()
            weave.isCalm = isCalm
            weave.go(to: 8)
            let start = weave.way
            weave.go(to: 8.25)
            let first = weave.way - start
            weave.go(to: 8.75)
            let middle = weave.way
            weave.go(to: 9)
            let last = weave.way - middle
            #expect(isCalm ? abs(first / last - 1) < 0.2 : first > 2 * last, "\(first), \(last)")
        }
    }

    /// A frame has its beat somewhere in its middle, and what comes after that is pushed. If all of the frame
    /// counted as before or after, 20 frames a second would be another song than 200.
    @Test func aBeatCountsFromWhereItIsInItsFrame() {
        var (slow, fast) = (Weave(), Weave())
        (slow.moment.period, fast.moment.period) = (0.47, 0.47)
        var most = 0.0
        for _ in 0..<200 {
            slow.go(1.0 / 20)
            for _ in 0..<10 { fast.go(1.0 / 200) }
            most = max(most, abs(slow.way - fast.way))
        }
        #expect(most < 0.03, "\(most)")
    }

    // MARK: - The bass

    /// A kick gets into the sheet at once, and from there along the threads, at any frame rate.
    @Test(arguments: [30, 64, 120])
    func theBassRunsAlongTheThreads(rate: Double) {
        var weave = Weave()
        weave.go(to: 1, 1 / rate)
        #expect((0..<20).allSatisfy { weave.frame.bass[$0] == 0 })
        /// When each knot has the most, in seconds.
        var peaks = [Double](repeating: 0, count: 8), most = [Float](repeating: 0, count: 8)
        for step in 0..<Int(rate) {
            let time = Double(step) / rate
            weave.bass = time < 0.1 ? 0.9 : 0
            weave.go(1 / rate)
            for i in 0..<8 where weave.frame.bass[i] > most[i] {
                (peaks[i], most[i]) = (time, weave.frame.bass[i])
            }
        }
        #expect(most.allSatisfy { $0 > 0.45 } && peaks[0] < 0.15, "\(most), \(peaks)")
        for i in 1..<8 {
            #expect(abs(peaks[i] - peaks[0] - Double(i) * SilkCloth.knotTime) < 0.05, "\(peaks)")
        }
    }

    /// Reduce Motion leaves less than half of it, and Sensitivity lifts one that is quiet.
    @Test func theBassGoesByReduceMotionAndSensitivity() {
        func swell(_ change: (inout Weave) -> Void) -> Float {
            var weave = Weave()
            weave.bass = 0.3
            change(&weave)
            weave.go(to: 8)
            return weave.frame.bass[4]
        }
        let usual = swell { _ in }
        #expect(abs(usual - 0.3) < 0.02)
        #expect(swell { $0.isCalm = true } < 0.5 * usual)
        #expect(swell { $0.tuning.sensitivity = 0.5 } < 0.6 * usual)
        #expect(swell { $0.tuning.sensitivity = 2 } > 1.5 * usual)
        #expect(swell { ($0.tuning.sensitivity, $0.bass) = (3, 1) } <= 1)
    }

    // MARK: - A beat, a Build and a Drop

    /// How far the four numbers go in the first eighth of a second after each of some beats.
    private func pulls(isCalm: Bool, drums: Double = 1, threads: Float = 1) -> Float {
        var weave = Weave()
        (weave.isCalm, weave.moment.drum, weave.threads) = (isCalm, drums, threads)
        weave.go(to: 7.99)
        var most: Float = 0
        for beat in 8..<12 {
            let before = weave.frame.knobs
            weave.go(to: Double(beat) + 0.25)
            most = max(most, simd_length(weave.frame.knobs - before))
            weave.go(to: Double(beat) + 0.99)
        }
        return most
    }

    @Test func aBeatPullsAndReduceMotionDoesNot() {
        let (loud, soft, calm) = (pulls(isCalm: false), pulls(isCalm: false, drums: 0), pulls(isCalm: true))
        #expect(loud > 0.04 && soft < 0.8 * loud && calm < 0.2 * loud, "\(loud), \(soft), \(calm)")
        // Bright threads that swing as far flash where they cross each other.
        #expect(pulls(isCalm: false, threads: 2) < 0.8 * loud)
        // Its light goes along the threads from one end to the other.
        var weave = Weave()
        weave.go(to: 8.02)
        #expect(weave.frame.wave.x < 0.1 && weave.frame.waveLight.x > 0.5)
        weave.go(to: 8.9)
        #expect(weave.frame.wave.x > 0.8 && weave.frame.waveLight.x < 0.2)
    }

    /// The Build wrings it out, also without a map, and has the next figure ready. So the Drop has only to
    /// let go.
    @Test(arguments: [0.5, 1])
    func aBuildWringsItAndTheDropLetsGo(top: Double) {
        var weave = Weave(energy: 0.8)
        (weave.drop, weave.top) = (60, top)
        weave.go(to: 43, 1.0 / 30)
        let figure = weave.cloth.figure
        #expect(weave.frame.thin > 0.95 && abs(weave.frame.twist) < 0.2)
        weave.leap(to: 59.9)
        #expect(weave.frame.thin < (top == 1 ? 0.25 : 0.45) && abs(weave.frame.twist) > 1.8)
        #expect(weave.cloth.figure != figure && weave.cloth.next == nil)
        // Its long side lies across.
        #expect(abs(weave.frame.turn.remainder(dividingBy: .pi)) < 0.3)
        let ready = weave.cloth.figure
        weave.go(to: 60)
        weave.moment.section += 1
        weave.go(to: 62)
        #expect(weave.frame.thin > 0.85)
        #expect(weave.cloth.figure == ready && weave.cloth.next == nil)
    }

    /// Two Builds in a song are two different ropes, and every beat makes one tighter and runs along it.
    @Test func everyBuildHasARopeOfItsOwn() {
        for (one, other) in zip(SilkCloth.wringings, SilkCloth.wringings.dropFirst()) {
            #expect(one.twist != other.twist && one.lean * other.lean < 0)
        }
        var weave = Weave(energy: 0.8)
        var ropes: [(SilkCloth.Wringing, roll: Float)] = []
        for drop in [40.0, 80, 120] {
            weave.drop = drop
            weave.leap(to: drop - 6)
            #expect(weave.frame.rope > 0.5 && weave.frame.bow.x != 0)
            while weave.moment.beats < drop - 1.1 {
                let (beat, before) = (weave.moment.beats.rounded(.down), weave.frame)
                weave.go(to: beat + 1.1)
                #expect(weave.frame.waveLight.x > 1 && abs(weave.frame.bow.w) > 0.02)
                weave.go(to: beat + 1.4)
                #expect(abs(weave.frame.twist) > abs(before.twist) + 0.03, "beat \(weave.moment.beats)")
            }
            ropes.append((SilkCloth.wringings[weave.cloth.wringing], weave.frame.roll))
            weave.go(to: drop + 1)
        }
        for (one, other) in zip(ropes, ropes.dropFirst()) {
            #expect(one.0 != other.0)
            #expect(abs((one.roll - other.roll).remainder(dividingBy: .pi)) > 0.2, "\(ropes)")
        }
        // Reduce Motion has the rope and none of that.
        var calm = Weave(energy: 0.8)
        (calm.isCalm, calm.drop) = (true, 40)
        calm.leap(to: 39.1)
        #expect(calm.frame.rope > 0.2 && calm.frame.bow.w == 0)
    }

    /// A shipped app doesn't know of a Drop in system audio. It hears the bass come back, and that opens the cloth
    /// and brings another figure. Where somebody listens for Drops, that isn't one, and Reduce Motion knows none.
    @Test func theBassThatComesBackIsADropByTheHits() {
        func rise(
            isCalm: Bool = false, _ next: (inout Weave, _ time: Double, _ energy: Double) -> Void
        )
            -> (glow: Float, soon: Float, late: Float, figure: Bool)
        {
            var weave = Weave(energy: 0.45)
            weave.isCalm = isCalm
            weave.bass = 0.2
            for step in 0..<(12 * 30) { next(&weave, Double(step) / 30, 0.45) }
            let (before, figure) = (weave.frame, weave.cloth.next?.figure ?? weave.cloth.figure)
            weave.bass = 0.9
            // It comes to its light at once, and closer within a second and a half.
            var (glow, zooms) = (Float(0), [Float]())
            for step in 0..<45 {
                next(&weave, 12 + Double(step) / 30, 0.75)
                if step < 5 { glow = max(glow, weave.frame.glow) }
                zooms.append(weave.frame.zoom / before.zoom)
            }
            return (glow, zooms[5], zooms[44], (weave.cloth.next?.figure ?? weave.cloth.figure) != figure)
        }
        func roll(_ weave: inout Weave, _ time: Double, _ energy: Double) {
            weave.roll(sinceHit: time.truncatingRemainder(dividingBy: 0.5), energy: energy, 1.0 / 30)
        }
        let hits = rise(roll)
        #expect(hits.glow > 0.75 && hits.soon < 1.15 && hits.late > 1.3 && hits.figure, "\(hits)")
        let calm = rise(isCalm: true, roll)
        #expect(calm.glow < 0.65 && calm.late < 1.2 && !calm.figure, "\(calm)")
        let heard = rise { weave, _, energy in
            weave.moment.energy = energy
            weave.go(1.0 / 30)
        }
        #expect(heard.glow < 0.65 && heard.late < 1.2, "\(heard)")
    }

    /// A map that finds out better where in the song the music is can take the Drop back a little. That made
    /// another one of it, with another figure and the camera thrown forward again.
    @Test func aCorrectedPositionIsNoDrop() {
        var weave = Weave(energy: 0.8)
        weave.drop = 40
        weave.leap(to: 40.6)
        var corrected = weave
        corrected.drop = 40.04
        while weave.moment.beats < 44 {
            weave.go()
            corrected.go()
            #expect(abs(corrected.frame.zoom / weave.frame.zoom - 1) < 0.01, "beat \(weave.moment.beats)")
            #expect(corrected.cloth.next?.figure == weave.cloth.next?.figure)
            #expect(corrected.cloth.figure == weave.cloth.figure)
        }
    }

    /// While a Drop opens the cloth, the beats hardly pull at it. With both at once, edges cross the same
    /// places so often that they flash.
    @Test func theBeatsPullAgainOnceTheClothIsOpen() {
        var weave = Weave(energy: 0.8)
        weave.drop = 60
        weave.leap(to: 60.1)
        func swing(until end: Double) -> Float {
            var most: Float = 0
            while weave.moment.beats < end {
                let before = weave.frame.knobs
                weave.go()
                most = max(most, simd_distance(weave.frame.knobs, before))
            }
            return most
        }
        let opening = swing(until: 60 + 1.4 / weave.moment.period)
        weave.go(to: 66.1)
        let open = swing(until: 68)
        #expect(opening < 0.5 * open, "\(opening), then \(open)")
    }

    /// Reduce Motion wrings it half as much, and a Drop is only a new Section.
    @Test func reduceMotionHoldsBackTheBuildAndTheDrop() {
        var weave = Weave(energy: 0.8)
        (weave.isCalm, weave.drop) = (true, 60)
        weave.leap(to: 59.9)
        #expect((0.45...0.7).contains(weave.frame.thin), "\(weave.frame.thin)")
        let (figure, zoom) = (weave.cloth.figure, weave.frame.zoom)
        var most = zoom
        while weave.moment.beats < 62 {
            weave.go()
            most = max(most, weave.frame.zoom)
        }
        #expect(most < 1.25 * zoom, "from \(zoom) to \(most)")
        #expect(weave.cloth.figure == figure && weave.cloth.next == nil)
    }

    /// If it comes while the cloth is still on its way to the next figure, that one hurries.
    @Test func aDropFinishesWhatTheBuildBegan() throws {
        var weave = Weave(energy: 0.8)
        (weave.drop, weave.climb) = (40, 6)
        weave.go(to: 39.9)
        let next = try #require(weave.cloth.next)
        #expect(next.done < 0.7)
        weave.go(to: 40 + 0.9 / weave.moment.period)
        #expect(weave.cloth.figure == next.figure && weave.cloth.next == nil)
    }

    /// It throws the cloth toward the camera, and all of its light with it.
    @Test func aDropIsLargerAndBrighterThanWhatIsAroundIt() {
        var weave = Weave(energy: 0.4)
        weave.drop = 60
        weave.leap(to: 59.9)
        let before = Self.seen(weave)
        weave.moment.energy = 0.8
        weave.go(to: 61.5)
        let drop = Self.seen(weave)
        weave.go(to: 75)
        let after = Self.seen(weave)
        #expect(drop.reach > 1.15 * after.reach && drop.reach > 1.15 * before.reach)
        #expect(
            drop.light > 1.2 * after.light && drop.light > 1.4 * before.light, "\(before), \(drop), \(after)")
    }

    /// So is a Drop that nobody saw coming.
    @Test func aDropWithoutABuildIsAnotherFigure() {
        var weave = Weave(energy: 0.8)
        (weave.drop, weave.climb) = (40.5, 0.01)
        weave.go(to: 40.4)
        let figure = weave.cloth.figure
        weave.go(to: 48)
        #expect(weave.cloth.figure != figure && weave.cloth.next == nil)
    }

    /// There is no rope then, and an open cloth that is thrown as fast as out of one flashes.
    @Test func aDropWithoutABuildIsSlower() {
        func zoom(climb: Double) -> Float {
            var weave = Weave(energy: 0.8)
            (weave.drop, weave.climb) = (40, climb)
            weave.go(to: 39.9)
            let before = weave.frame.zoom
            weave.go(to: 40.6)
            return weave.frame.zoom / before
        }
        let (rope, cloth) = (zoom(climb: 16), zoom(climb: 0.01))
        #expect(rope > 1.2 && cloth > 1 && cloth < 1.08, "\(rope) and \(cloth)")
    }

    /// Four bars are the least that a First Play takes for a Build. The cloth is still nearly open then, and the next figure
    /// has only begun, so it can't be there as soon as after a long one.
    @Test func afterAShortBuildTheNextFigureTakesItsTime() {
        /// How much of the way it goes in the first seven tenths of a beat.
        func change(after build: Double) -> Double {
            var weave = Weave(energy: 0.8)
            (weave.drop, weave.top) = (40, build)
            weave.go(to: 39.99)
            let before = weave.cloth.next?.done ?? 1
            weave.go(to: 40.7)
            return (weave.cloth.next?.done ?? 1) - before
        }
        for build in [0.22, 0.25, 0.28] { #expect(change(after: build) < 0.2, "\(build)") }
        #expect(change(after: 0.33) > 0.3)
    }

    /// With Reduce Motion there is another one with every Section and at no other time.
    @Test func withReduceMotionItChangesOncePerSection() {
        var weave = Weave()
        weave.isCalm = true
        weave.go(to: 50, 1.0 / 30)
        let first = weave.cloth.figure
        #expect(weave.cloth.next == nil)
        weave.moment.section += 1
        weave.go(to: 65, 1.0 / 30)
        let second = weave.cloth.figure
        #expect(second != first)
        weave.go(to: 110, 1.0 / 30)
        #expect(weave.cloth.figure == second && weave.cloth.next == nil)
    }

    /// The same at 30 and at 120 frames a second.
    @Test func aDropIsTheSameAtAnyFrameRate() {
        var slow = Weave(energy: 0.8)
        slow.drop = 40
        slow.go(to: 30, 1.0 / 30)
        var fast = slow
        for _ in 0..<(13 * 30) {
            slow.go(1.0 / 30)
            for _ in 0..<4 { fast.go(1.0 / 120) }
            // The step at a Drop falls into the frame that has it, so for one frame they are apart.
            guard abs(slow.moment.beats - 40) > 0.2 else { continue }
            #expect(abs(slow.frame.thin - fast.frame.thin) < 0.1, "\(slow.moment.beats)")
            let turn = (slow.frame.turn - fast.frame.turn).remainder(dividingBy: 2 * .pi)
            #expect(abs(turn) < 0.05, "off by \(turn) at \(slow.moment.beats)")
            #expect(simd_distance(slow.frame.knobs, fast.frame.knobs) < 0.08, "\(slow.moment.beats)")
        }
    }

    // MARK: - The camera

    /// One flat sheet gets more light than many layers, and gets it slowly, or a beat that pulls at the cloth
    /// would make the whole picture flicker.
    @Test func littleClothGetsMoreLight() {
        #expect(SilkCloth.exposure(of: 2) > 1.2 && SilkCloth.exposure(of: 20) < 0.8)
        var weave = Weave(energy: 0.8)
        weave.go(to: 1)
        var (least, most) = (weave.cloth.exposure, weave.cloth.exposure)
        while weave.moment.beats < 130 {
            let before = weave.cloth.exposure
            weave.go(1.0 / 30)
            let now = weave.cloth.exposure
            #expect(abs(now - before) < 0.06 * before, "beat \(weave.moment.beats)")
            (least, most) = (min(least, now), max(most, now))
        }
        #expect(least > 0.5 && most < 2.2 && most > 1.2 * least, "\(least) to \(most)")
    }

    /// How far the cloth reaches in the picture, where 1 is the edge, and how much light there is in all of it.
    private static func seen(_ weave: Weave) -> (reach: Float, light: Float) {
        let roll = SilkCloth.Turn(weave.frame.roll)
        let points = SilkCloth.outline(weave.frame).map {
            (roll($0) - weave.frame.pan) * weave.frame.zoom / SIMD2(1.6, 1)
        }
        let (low, high) = (points.reduce(points[0], simd_min), points.reduce(points[0], simd_max))
        let size = simd_min(high, SIMD2(1, 1)) - simd_max(low, SIMD2(-1, -1))
        return (simd_reduce_max(simd_max(abs(low), abs(high))), weave.cloth.exposure * size.x * size.y)
    }

    /// The camera goes after the cloth so slowly that one sees it get larger and smaller with a beat.
    @Test func theCameraLeavesMostOfABeat() {
        /// How large the cloth is in the picture that this camera takes.
        func size(_ frame: SilkCloth.Frame, _ camera: SilkCloth.Frame) -> SIMD2<Float> {
            let roll = SilkCloth.Turn(camera.roll)
            let points = SilkCloth.outline(frame).map { roll($0) * camera.zoom }
            return points.reduce(points[0], simd_max) - points.reduce(points[0], simd_min)
        }
        var (moved, seen) = (Float(0), Float(0))
        for beat in 8..<16 {
            var weave = Weave()
            weave.go(to: Double(beat) - 0.01, 1.0 / 30)
            var still = weave
            still.moment.pulseStrength = 0
            weave.go(to: Double(beat) + 0.3)
            still.go(to: Double(beat) + 0.3)
            // Once with the camera that hasn't seen the beat, and once with the one that has.
            let without = size(still.frame, still.frame)
            moved += simd_reduce_max(abs(size(weave.frame, still.frame) - without))
            seen += simd_reduce_max(abs(size(weave.frame, weave.frame) - without))
        }
        #expect(moved > 0.1 && seen > 0.92 * moved, "\(seen) of \(moved)")
    }

    // MARK: - The Options

    /// The light that the cloth leaves behind feeds on itself, so there has to be less of it every time.
    @Test func afterglowIsHowMuchOfTheLightStays() {
        var cloth = SilkCloth()
        let lingers = [0, 0.5, 1, 1.5, 2].map { cloth.advance(VizUniforms(), afterglow: $0).linger }
        #expect(lingers[0] == 0 && lingers[4] < 1)
        for (one, other) in zip(lingers, lingers.dropFirst()) { #expect(other > one, "\(lingers)") }
    }

    /// Three seconds of the same sound with this Option set to that, and the last frame of them.
    private func picture(_ option: String, _ value: Double) throws -> [UInt8] {
        let context = try #require(MetalRenderContext.shared)
        let (width, height) = (320, 200)
        let visualizer = try SilkVisualizer.Pipelines(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm
        ).prepare(device: context.device, width: width, height: height)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        var tuning = VisualizerTuning.defaults(for: SilkVisualizer.descriptor)
        tuning.options[option] = value
        var moment = SongMoment()
        (moment.hasGrid, moment.confidence, moment.strength, moment.energy) = (true, 1, 1, 0.6)
        var composer = FrameComposer()
        let music = try MusicTextures(device: context.device)
        for frame in 0..<60 {
            moment.beats = Double(frame) / 10
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: Float(frame) / 20, dt: 1 / 20,
                reduceMotion: false, music: music)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands,
                    uniforms: composer.uniforms(
                        tuning: tuning, descriptor: SilkVisualizer.descriptor,
                        resolution: SIMD2(Float(width), Float(height)), sinceBuild: 10),
                    snapshot: AudioSnapshot(), music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        canvas.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    /// Both halves of every slider change the picture.
    @Test(arguments: ["threads", "afterglow", "spin"])
    func everyOptionIsSeen(id: String) throws {
        #expect(SilkVisualizer.descriptor.options.contains { $0.id == id })
        let pictures = try [0, 1, 2].map { try picture(id, $0) }
        for (one, other) in zip(pictures, pictures.dropFirst()) {
            let apart = zip(one, other).count { abs(Int($0) - Int($1)) > 6 }
            #expect(apart > one.count / 100, "\(apart) of \(one.count) bytes")
        }
    }

    // MARK: - How bright it is

    /// Loud music brings it closer and there is more light, whichever figures it is.
    @Test func loudMusicIsCloserAndBrighter() {
        func means(_ energy: Double) -> (reach: Float, light: Float) {
            var weave = Weave(energy: energy)
            var (reach, light, count) = (Float(0), Float(0), Float(0))
            while weave.moment.beats < 130 {
                for _ in 0..<10 { weave.go(1.0 / 20) }
                let seen = Self.seen(weave)
                (reach, light, count) = (reach + seen.reach, light + seen.light, count + 1)
            }
            return (reach / count, light / count)
        }
        let (quiet, loud) = (means(0.2), means(0.85))
        #expect(loud.reach > 1.15 * quiet.reach && loud.light > 1.25 * quiet.light, "\(quiet), \(loud)")
    }

    /// Its long side lies nearly across a wide window and stands upright in a tall one.
    @Test(
        arguments: [(SIMD2(1920, 1200), 0.3), (SIMD2(2560, 720), 0.12), (SIMD2(720, 1280), 1.2)]
            as [(SIMD2<Float>, Float)])
    func itsLongSideGoesByTheWindow(resolution: SIMD2<Float>, wanted: Float) {
        var weave = Weave(energy: 0.7)
        // The camera comes after it, and while the cloth turns it is never quite there.
        (weave.resolution, weave.spin) = (resolution, 0)
        var offs: [Float] = []
        while weave.moment.beats < 80 {
            for _ in 0..<10 { weave.go(1.0 / 20) }
            let axis = SilkCloth.axis(SilkCloth.outline(weave.frame))
            guard weave.moment.beats > 8, axis.long > 0.25 else { continue }
            offs.append(abs((axis.angle + weave.frame.roll - wanted).remainder(dividingBy: .pi)))
        }
        #expect(offs.count > 10)
        #expect(offs.reduce(0, +) / Float(offs.count) < 0.25, "\(offs)")
    }

    /// All of it is in the picture and it fills some of it, whatever the window. Only in a very wide one it
    /// may run off at the top and the bottom, and it is long enough for most of the width.
    @Test(
        arguments: [SIMD2(480, 480), SIMD2(1920, 1200), SIMD2(2560, 720), SIMD2(720, 1280)] as [SIMD2<Float>])
    func theClothIsInThePicture(resolution: SIMD2<Float>) {
        var weave = Weave(energy: 0.7)
        weave.resolution = resolution
        let aspect = resolution.x / resolution.y, tall: Float = aspect > 2 ? 1.5 : 1
        var widths: [Float] = []
        weave.go(to: 4, 1.0 / 30)
        while weave.moment.beats < 50 {
            for _ in 0..<8 { weave.go(1.0 / 30) }
            let frame = weave.frame, roll = SilkCloth.Turn(frame.roll)
            let seen = SilkCloth.outline(frame).map {
                (roll($0) - frame.pan) * frame.zoom / SIMD2(aspect, tall)
            }
            let (low, high) = (seen.reduce(seen[0], simd_min), seen.reduce(seen[0], simd_max))
            #expect(
                simd_reduce_max(simd_max(abs(low), abs(high))) < SilkCloth.edge(1) + 0.001,
                "beat \(weave.moment.beats), \(low), \(high)")
            #expect(simd_reduce_max(high - low) > 0.9, "beat \(weave.moment.beats)")
            widths.append((high.x - low.x) / 2)
        }
        let width = widths.reduce(0, +) / Float(widths.count)
        #expect(aspect < 2 || width > 0.65, "\(width)")
    }
}

/// Whether the figures get on with each other. That is a lot of cloth to fold and has nothing to wait for, so it isn't
/// done on the main actor.
nonisolated struct SilkFigureTests {

    /// Halfway from any figure to any other it is one as well: as large, and not a line. That is what the
    /// signs of their numbers are for.
    @Test func anyFigureCanBecomeAnyOther() {
        for from in SilkCloth.figures {
            #expect(from.knobs.x > 0 && from.knobs.y < 0 && from.knobs.z > 0)
            for to in SilkCloth.figures {
                let half = (from.knobs + to.knobs) / 2
                let between = SilkFigure(half.x, half.y, half.z, half.w)
                let size = simd_max(from.reach, to.reach)
                #expect(between.reach.x > 0.5 * size.x && between.reach.y > 0.3 * size.y, "\(half)")
                #expect(simd_length(between.middle) < 1.5)
            }
        }
    }

    /// How much of the cloth is a single piece without a fold, seen from a few sides: on average, and in the
    /// worst case.
    private static func largestPiece(_ knobs: SIMD4<Float>) -> (mean: Float, worst: Float) {
        let side = 32
        let points = (0..<(side * side)).map { i in
            let uv = SIMD2(Float(i % side), Float(i / side)) / Float(side - 1)
            return SilkFigure.place(uv, knobs, folds: SilkFigure.mostFolds)
        }
        let pieces = (0..<4).map { view -> Float in
            let turn = SilkCloth.Turn(Float(view) * .pi / 4)
            let flat = points.map { SIMD2(turn(SIMD2($0.x, $0.z)).x, $0.y) }
            var areas = (0..<(side * side)).map { i -> Float in
                guard i % side + 1 < side, i + side < points.count else { return 0 }
                let (one, other) = (flat[i + side + 1] - flat[i], flat[i + side] - flat[i + 1])
                return one.x * other.y - one.y * other.x
            }
            let whole = areas.reduce(0) { $0 + abs($1) }
            var largest: Float = 0
            for start in areas.indices where areas[start] != 0 {
                let sign = areas[start].sign
                var (piece, open) = (Float(0), [start])
                while let i = open.popLast() {
                    guard areas[i] != 0, areas[i].sign == sign else { continue }
                    piece += abs(areas[i])
                    areas[i] = 0
                    // The last column and row have no area, so none of these leaves the sheet.
                    if i % side > 0 { open.append(i - 1) }
                    if i >= side { open.append(i - side) }
                    open += [i + 1, i + side]
                }
                largest = max(largest, piece)
            }
            return largest / whole
        }
        return (pieces.reduce(0, +) / Float(pieces.count), pieces.max()!)
    }

    /// Whether the cloth stays folded on the way from one figure to the other.
    private static func isFolded(from: SilkFigure, to: SilkFigure) -> Bool {
        ([0.25, 0.5, 0.75] as [Float]).allSatisfy { way in
            let piece = largestPiece(simd_mix(from.knobs, to.knobs, SIMD4(repeating: way)))
            return piece.mean < 0.56 && piece.worst < 0.72
        }
    }

    /// If most of it was a single sheet for a while, it looked like a barrel.
    @Test func theClothIsNeverFlatOnItsWay() {
        for (i, from) in SilkCloth.figures.enumerated() {
            for to in SilkCloth.figures[(i + 1)...] {
                #expect(Self.isFolded(from: from, to: to), "\(from.knobs) to \(to.knobs)")
            }
        }
        // These were among them once.
        for flat in [SilkFigure(1.95, -1.18, 0.48, 1.37), SilkFigure(1.71, -1.15, 0.63, -0.64)] {
            #expect(SilkCloth.figures.contains { !Self.isFolded(from: flat, to: $0) })
        }
    }
}
