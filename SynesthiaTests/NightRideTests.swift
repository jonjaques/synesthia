import Foundation
import Testing

@testable import Synesthia

/// Tests for the part of Night Drive that has a memory, for what the shaders make of it, and for the spring it
/// hangs the sun on.
@MainActor
@Suite(.takesTurns)
struct NightRideTests {

    /// A drive as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Drive {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var u = VizUniforms()
        private(set) var frame = NightRide.Frame()
        /// Where the road is, in rows since the start. It is `row` and `along` without the circle.
        private(set) var way = 0.0
        private var (ride, composer) = (NightRide(), FrameComposer())
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength) = (perBar, 1)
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
                moment.toDrop = left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                moment.build = left > 0 ? max(1 - left / 16, 0) : 0
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm,
                music: nil)
            var tuning = VisualizerTuning.defaults(for: NightDriveVisualizer.descriptor)
            tuning.speed = speed
            u = composer.uniforms(
                tuning: tuning, descriptor: NightDriveVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            frame = ride.advance(u)
            let now = Double(frame.row) + Double(frame.along)
            way += (now - way).remainder(dividingBy: NightRide.circle)
        }
    }

    /// Uniforms of a song at 120 beats a minute, for whatever has nothing to do with the road.
    private static func uniforms(
        beats: Double, dt: Float = 1 / 60, _ change: (inout VizUniforms) -> Void = { _ in }
    ) -> VizUniforms {
        var u = VizUniforms()
        u.resolution = SIMD2(1920, 1200)
        (u.beats, u.beatPhase, u.beatStrength) = (Float(beats), Float(beats - beats.rounded(.down)), 1)
        (u.beatInBar, u.clockConfidence) = (Float(Int(beats) % 4), 1)
        u.dt = dt
        change(&u)
        return u
    }

    /// Whether a row has lit up in this frame.
    private static func lights(_ drive: Drive, after before: Drive) -> Bool {
        drive.u.beatHit > 0.5 && drive.frame.litLight[0] > before.frame.litLight[0] + 0.1
    }

    /// Where the points of a frame are in the picture, from -1 to 1 both ways, as the shader has it.
    private static func seen(
        _ point: String, _ drives: [Drive], _ numbers: [Float]? = nil
    ) throws -> [SIMD2<Float>] {
        let questions = drives.enumerated().map { (u: $1.u, x: numbers?[$0] ?? 0) }
        return try SharedShader.answers(
            "nightProject(u, f, \(point))", questions,
            in: SharedShader.File("NightDrive.metal", "NightFrame", drives.map(\.frame))
        ).map { SIMD2($0.x, $0.y) / $0.w }
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<NightRide.Frame>.stride == 176)
        var frame = NightRide.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            for (index, float) in bytes.bindMemory(to: Float.self).indices.enumerated() {
                bytes.bindMemory(to: Float.self)[float] = Float(index + 1)
            }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("NightDrive.metal", "NightFrame", [frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    // MARK: - The road

    @Test func theRoadGoesOneRowABeat() {
        var drive = Drive()
        for beat in 1...200 {
            for _ in 0..<32 { drive.go() }
            // It begins somewhere in a beat and catches up.
            #expect(abs(drive.way - Double(beat)) < (beat > 8 ? 1e-4 : 0.3))
            #expect(drive.frame.rowsPerBeat == 1 && drive.frame.rowLength == Float(NightRide.rowLength))
        }
    }

    /// A Reading missed, so the clock has no confidence left. It goes on, and the rows stay on its beats and its bars. They
    /// used to go by the odometer then, off the beat and with the wrong ones pink.
    @Test func aClockWithoutConfidenceIsStillAClock() {
        var drive = Drive(perBar: 3)
        for _ in 0..<(30 * 32) {
            let before = drive
            drive.moment.confidence = (10..<16).contains(drive.moment.beats) ? 0 : 1
            drive.go()
            let beat = drive.moment.beats.rounded(.down)
            guard beat > 8 else { continue }
            let way = beat + NightRide.way(phase: drive.moment.beatPhase, strength: 1)
            #expect(abs(drive.way - way) < 1e-3, "beat \(drive.moment.beats)")
            #expect(drive.frame.sure > 0.99)
            if Self.lights(drive, after: before) {
                #expect((drive.frame.litFirst[0] == 1) == (drive.moment.beatInBar == 0))
            }
        }
    }

    /// It never rolls back and never stands still, whatever the strength of the beats.
    @Test(arguments: [0, 0.4, 1])
    func itOnlyGoesForward(strength: Double) {
        var drive = Drive()
        drive.moment.strength = strength
        for _ in 0..<2000 {
            let before = drive.way
            drive.go()
            #expect(drive.way > before)
        }
        // Every beat gives it a push, and without one it goes evenly.
        let half = NightRide.way(phase: 0.3, strength: strength)
        #expect(strength == 0 ? half == 0.3 : half > 0.4)
        #expect(NightRide.way(phase: 1, strength: strength) == 1)
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat. It can wait for a second, and
    /// the car stood still for as long. It has to go on in every frame, at about the pace of the song, and every Hit
    /// has to be seen on the road.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func theCarGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var drive = Drive()
        drive.isCalm = isCalm
        var (waits, lights) = (0, 0)
        for step in 0..<Int(20 * 64) {
            let (time, before) = (Double(step) / 64, drive)
            drive.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += drive.moment.beats == before.moment.beats ? 1 : 0
            let rows = (drive.way - before.way) * 64
            #expect((1.4...4.5).contains(rows), "\(rows) rows a second at \(time) s")
            lights += Self.lights(drive, after: before) ? 1 : 0
        }
        #expect(distance == 0.5 || waits > 100)
        // With Reduce Motion it is every other one.
        #expect(abs(Double(lights) - 16 / distance / (isCalm ? 2 : 1)) <= 1.5, "\(lights)")
        #expect(abs(drive.way - 40) < 4)
    }

    /// Every Hit gives it a push, which is how the road shows them. With Reduce Motion there is none.
    @Test(arguments: [false, true])
    func aHitPushesTheCar(isCalm: Bool) {
        var drive = Drive()
        drive.isCalm = isCalm
        var (after, later) = ([] as [Double], [] as [Double])
        for step in 0..<(10 * 64) {
            let before = drive.way
            drive.roll(sinceHit: Double(step % 64) / 64)
            guard step > 5 * 64 else { continue }
            if step % 64 == 4 { after.append(drive.way - before) }
            if step % 64 == 36 { later.append(drive.way - before) }
        }
        for (after, later) in zip(after, later) {
            #expect(isCalm ? abs(after / later - 1) < 0.02 : after > 1.5 * later, "\(after) and \(later)")
        }
        #expect(after.count > 3)
    }

    /// The clock finds the beat in the middle of a song and loses it again. The car doesn't roll back, and a few
    /// seconds later the rows are back on the beats, and at a low Speed at least on the first of every bar.
    @Test(arguments: [0.2, 0.3, 0.5, 1, 2, 3])
    func theClockComesAndGoes(speed: Double) {
        var drive = Drive()
        drive.speed = speed
        for turn in 0..<3 {
            for step in 0..<Int(5.3 * 64) {
                let before = drive.way
                drive.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.47))
                #expect(drive.way > before)
            }
            #expect(drive.frame.sure < 0.05)
            // From somewhere in a beat on, and in a bar.
            var known = Drive().moment
            (known.beats, known.period, known.pulses) = (100.37 + Double(turn), 0.5, drive.moment.pulses)
            drive.moment = known
            for step in 0..<(24 * 32) {
                let before = drive.way
                drive.go()
                #expect(drive.way > before && drive.way - before < 1, "\(step)")
                guard step > 6 * 32, drive.u.beatHit > 0.5, drive.moment.beatInBar == 0 else { continue }
                // How far the car is past the beat already.
                let off = drive.way - Double(drive.moment.beatPhase) * 2.5 * Double(drive.frame.rowsPerBeat)
                #expect(abs(off - off.rounded()) < 0.05, "Speed \(speed), beat \(drive.moment.beats)")
            }
            #expect(drive.frame.sure > 0.99)
        }
    }

    /// Another song begins in the middle of a beat, and the strength is gone at once.
    @Test func itDoesNotRollBackWhenTheBeatIsLost() {
        var drive = Drive()
        while drive.moment.beats < 7.4 { drive.go() }
        let before = drive.way
        drive.moment.strength = 0
        drive.go()
        #expect(drive.way > before && drive.way - before < 0.1)
    }

    /// A row arrives with a beat at any Speed, and the rows stay a grid: neither hair-thin nor out of sight.
    @Test func aRowStillArrivesWithABeatAtOtherSpeeds() {
        // From 0.2 to 3 is what a user can set, and Reduce Motion halves it.
        for speed in stride(from: 0.1, through: 3, by: 0.05) {
            let (perBeat, length) = NightRide.rows(speed: speed)
            #expect(perBeat == exp2(log2(perBeat).rounded()))
            #expect((0.6...2.7).contains(length), "Speed \(speed) has rows of \(length)")
            #expect(abs(perBeat * length - NightRide.rowLength * speed) < 1e-9, "as fast as it should be")
        }
        #expect(NightRide.rows(speed: 1).perBeat == 1)
        #expect(NightRide.rows(speed: 0.5).perBeat == 1)
        #expect(NightRide.rows(speed: 0.25).perBeat == 0.5)
        #expect(NightRide.rows(speed: 3).perBeat == 2)
    }

    /// A Float can't tell the frames of a beat apart after a day. The road goes by the phase, and by rows that start
    /// over.
    @Test func itIsAsSmoothAfterADay() {
        var (fresh, late) = (Drive(), Drive())
        late.moment.beats = 200_000
        for _ in 0..<2_000 {
            fresh.go()
            late.go()
            #expect(abs(fresh.way - late.way) < 1e-3)
        }
        // A beat with every frame, until the rows have started over.
        for _ in 0..<5_000 {
            let before = late.way
            late.go(0.5)
            #expect(abs(late.way - before - 1) < 1e-3 && (0..<4096).contains(late.frame.row))
        }
    }

    // MARK: - What a beat lights

    /// The row that lights up is in the picture, and near: from its lower edge to halfway up to the horizon. Below the
    /// edge, where it was with Reduce Motion, nobody sees any beat at all.
    @Test(arguments: [false, true])
    func theRowOfABeatIsInThePicture(isCalm: Bool) throws {
        var seen: [Drive] = []
        for speed in [0.2, 0.35, 0.5, 0.75, 1, 1.4, 1.6, 2, 3] {
            var drive = Drive()
            (drive.isCalm, drive.speed) = (isCalm, speed)
            var beats: [Drive] = []
            for _ in 0..<(32 * 32) {
                let before = drive
                drive.go()
                if Self.lights(drive, after: before) { beats.append(drive) }
            }
            // At the lowest Speeds not every beat has a row.
            #expect(
                beats.count >= (speed < 0.25 ? 3 : speed < 0.5 ? 7 : 15), "Speed \(speed): \(beats.count)")
            // Reduce Motion takes three quarters of every beat's light, and some of that is back.
            #expect(beats.allSatisfy { $0.frame.litLight[0] > (isCalm ? 0.5 : 1) })
            seen += beats
        }
        let places = try Self.seen("float3(0.0, 0.0, (f.litRows.x - f.along) * f.rowLength)", seen)
        for (drive, place) in zip(seen, places) {
            #expect(
                place.y > -0.95 && place.y < -0.4, "Speed \(drive.speed) at \(drive.moment.beats): \(place.y)"
            )
        }
    }

    /// With Reduce Motion it is the first beat of every bar and every other one after it. Beats that take turns would
    /// light the second and the fourth in one bar of a waltz and the first and the third in the next.
    @Test(arguments: [(2, [0]), (3, [0]), (4, [0, 2]), (5, [0, 2]), (6, [0, 2, 4]), (7, [0, 2, 4])])
    func reduceMotionLeavesTheBeatsOfABarAlone(perBar: Int, lit: [Int]) {
        var drive = Drive(perBar: perBar)
        drive.isCalm = true
        var beats = Set<Int>()
        for _ in 0..<(8 * perBar * 32) {
            let before = drive
            drive.go()
            guard Self.lights(drive, after: before) else { continue }
            beats.insert(drive.moment.beatInBar)
            #expect((drive.frame.litFirst[0] == 1) == (drive.moment.beatInBar == 0))
        }
        #expect(beats == Set(lit))
    }

    /// The rows that belong to the first beat of a bar are marked for as long as somebody knows which those are. Each
    /// of them is the one that lights up on it.
    @Test func aBarIsWhereItsFirstBeatLights() throws {
        var (drive, firsts) = (Drive(perBar: 3), [Drive]())
        for _ in 0..<(30 * 32) {
            drive.go()
            if drive.u.beatHit > 0.5, drive.moment.beats > 9 { firsts.append(drive) }
        }
        let bars = try SharedShader.answers(
            "float4(nightIsBar(u, f, f.litRows.x), nightIsBar(u, f, f.litRows.x + 1), "
                + "nightIsBar(u, f, f.litRows.x + 2), nightIsBar(u, f, f.litRows.x + 0.5))",
            firsts.map { ($0.u, 0) },
            in: SharedShader.File("NightDrive.metal", "NightFrame", firsts.map(\.frame)))
        for (drive, bar) in zip(firsts, bars) {
            let inBar = drive.moment.beatInBar
            #expect((bar.x > 0.9) == (inBar == 0))
            #expect((bar.y > 0.9) == (inBar == 2))
            #expect((bar.z > 0.9) == (inBar == 1))
            #expect(bar.w == 0)
        }
        #expect(firsts.count > 15)
    }

    // MARK: - Calm

    @Test func withReduceMotionTheCameraDoesNotSway() {
        var ride = NightRide()
        for step in 0..<3000 {
            let beats = Double(step) / 30
            let frame = ride.advance(
                Self.uniforms(beats: beats) {
                    ($0.reduceMotion, $0.speed) = (1, 0.5)
                    $0.build = Float(step % 900) / 900
                    $0.sinceDrop = Float(beats.truncatingRemainder(dividingBy: 30))
                })
            #expect(frame.bend == 0 && frame.lean == 0 && frame.aside == 0)
            #expect(frame.height == NightRide.height && frame.lens == NightRide.lens)
            // The sun sinks and rises, but doesn't bounce.
            #expect(frame.sun <= NightRide.sun + 1e-4)
            #expect(frame.calm == 1)
        }
        // And no beat pushes.
        var drive = Drive()
        drive.isCalm = true
        for step in 0..<1_000 {
            let before = drive.way
            drive.go()
            #expect(step < 500 || abs(drive.way - before - 1.0 / 32) < 1e-4)
        }
    }

    // MARK: - Build and Drop

    /// Ten seconds with a Build of eight up to a Drop, and what follows.
    /// With `correction` a map finds out a second later that it was so many beats later.
    private func drop(
        rate: Double, top: Float = 0.5, correction: Float = 0
    ) -> [(time: Double, frame: NightRide.Frame)] {
        var ride = NightRide()
        return (0..<Int(14 * rate)).map { step in
            let time = Double(step) / rate
            let u = Self.uniforms(beats: time * 2, dt: Float(1 / rate)) {
                $0.build = time < 10 ? top * Float(max(time - 2, 0) / 8) : 0
                $0.sinceDrop =
                    time < 10 ? VizUniforms.farAway : Float((time - 10) * 2) - (time < 10.9 ? 0 : correction)
            }
            return (time, ride.advance(u))
        }
    }

    /// The camera jumps once.
    @Test func aCorrectionIsNoDrop() {
        let heights = [Float(0), 0.2].map { drop(rate: 60, correction: $0).map(\.frame.height) }
        #expect(heights[0] == heights[1])
    }

    /// Without a Song Map a Drop comes when `build` is at about a half. By then the sun is gone too, and the light
    /// with it.
    @Test(arguments: [0.5, 1] as [Float])
    func theSunSinksInABuildAndIsBackWithTheDrop(top: Float) throws {
        let frames = drop(rate: 60, top: top)
        func at(_ time: Double) throws -> NightRide.Frame {
            try #require(frames.last { $0.time <= time }).frame
        }
        #expect(try at(1.9).sun == NightRide.sun)
        // Its top is below the horizon, or nearly.
        #expect(try at(9.9).sun < -0.2)
        #expect(try at(9.9).dark > 0.85)
        #expect(try at(9.9).lens > NightRide.lens + 0.2)
        #expect(try at(9.9).height < NightRide.height - 0.5)
        // Within a beat, and beyond where it belongs.
        #expect(try at(10.5).sun > NightRide.sun)
        #expect(try at(10.5).dark < 0.1)
        #expect(frames.map(\.frame.height).max()! > NightRide.height + 0.2)
        #expect(frames.map(\.frame.lens).min()! < NightRide.lens - 0.1)
        #expect(try abs(at(13.9).sun - NightRide.sun) < 0.01)
        #expect(try abs(at(13.9).height - NightRide.height) < 0.05)
    }

    /// Without a Build the camera is up already, and the whole push took the lines of the road past the same places so often
    /// that they flashed. The frame of the Drop has some of the dark gone already, and the longer it took the more, so what
    /// counts is what was there before it.
    @Test(arguments: [240.0, 30, 10])
    func aDropWithoutABuildPushesLess(rate: Double) {
        func jump(build: Double) -> Float {
            var drive = Drive()
            drive.moment.build = build
            for _ in 0..<(6 * 64) { drive.go() }
            let before = drive.frame.height
            (drive.moment.build, drive.moment.sinceDrop) = (0, 0)
            drive.go(1 / rate)
            return drive.frame.height - before
        }
        let (with, without) = (jump(build: 0.4), jump(build: 0))
        #expect(without > 0 && without < 0.75 * with, "\(without) and \(with)")
    }

    /// The same at 30 and at 120 frames a second.
    @Test func aDropIsTheSameAtAnyFrameRate() {
        let (slow, fast) = (drop(rate: 30), drop(rate: 120))
        for (index, moment) in slow.enumerated() {
            // The step at a Drop falls into the frame that has it, so for one frame they are apart.
            guard abs(moment.time - 10) > 0.1 else { continue }
            let other = fast[index * 4 + 3].frame
            #expect(abs(moment.frame.sun - other.sun) < 0.06, "\(moment.time)")
            #expect(abs(moment.frame.height - other.height) < 0.2, "\(moment.time)")
            #expect(abs(moment.frame.dark - other.dark) < 0.12, "\(moment.time)")
        }
    }

    /// With a Song Map a gate stands across the road. It stays on its row over the Drop, until the car is through.
    @Test(arguments: [0.5, 1, 2])
    func theGateStandsUntilTheCarIsThrough(speed: Double) throws {
        var drive = Drive()
        (drive.speed, drive.drop) = (speed, 80)
        var rows = Set<Double>()
        var through: Double?
        for _ in 0..<(120 * 32) {
            drive.go()
            let (frame, beats) = (drive.frame, drive.moment.beats)
            if frame.gateLight > 0 {
                rows.insert((drive.way - Double(frame.along) + Double(frame.gate)).rounded())
                #expect(abs(Double(frame.gateLeft) - (80 - beats)) < 0.05)
            } else if beats > 80, through == nil {
                through = beats
            }
            if (4...80).contains(beats) { #expect(frame.gateLight == 1) }
        }
        #expect(rows.count == 1, "\(rows)")
        // As many units ahead as it is on the Drop, at so many a beat.
        let expected = 80 + NightRide.gate / (NightRide.rowLength * speed)
        #expect(try abs(#require(through) - expected) < 1.6)
    }

    /// Somebody jumps to another place in the song. The gate doesn't jump with them: it goes out where it stands,
    /// and then there is another.
    @Test func afterAJumpThereIsAnotherGate() {
        var drive = Drive()
        drive.drop = 60
        for _ in 0..<(20 * 32) { drive.go() }
        #expect(drive.frame.gateLight == 1)
        let row = drive.way - Double(drive.frame.along) + Double(drive.frame.gate)
        drive.drop = 120
        var lights: [Float] = []
        for _ in 0..<(8 * 32) {
            drive.go()
            let now = drive.way - Double(drive.frame.along) + Double(drive.frame.gate)
            if drive.frame.gateLight > 0 { #expect(abs(now - row) < 0.01 || abs(now - row - 60) < 0.01) }
            lights.append(drive.frame.gateLight)
        }
        #expect(lights.min()! < 0.05 && lights.last == 1)
    }

    /// On the Drop all four outlines are in the picture, with the long lens that a full Build leaves behind, in the
    /// usual window and in a square one. They used to be so close that all but the legs of the last was outside.
    @Test(arguments: [SIMD2<Float>(1920, 1200), SIMD2(480, 480)])
    func theGateFramesThePictureOnTheDrop(resolution: SIMD2<Float>) throws {
        var onDrop: [Drive] = []
        for speed in [0.5, 1, 1.6, 3] {
            var drive = Drive()
            (drive.speed, drive.drop, drive.resolution) = (speed, 80, resolution)
            while drive.moment.beats < 79.99 { drive.go() }
            #expect(drive.frame.lens > NightRide.lens + 0.25 && drive.frame.gateLight == 1)
            onDrop.append(drive)
        }
        // The top and a shoulder of the outermost, from nightGateFragment.
        for point in ["0.0, 7.5", "5.2, 4.5", "-5.2, 4.5"] {
            let places = try Self.seen("float3(\(point), (f.gate - f.along) * f.rowLength)", onDrop)
            for (drive, place) in zip(onDrop, places) {
                #expect(abs(place.x) < 0.97 && place.y < 0.97, "\(point) at Speed \(drive.speed): \(place)")
            }
        }
    }

    /// The ripple of a Drop starts beside the car, reaches the horizon and is gone.
    @Test func aDropRunsToTheHorizon() {
        var drive = Drive()
        drive.drop = 40
        while drive.moment.beats < 40 { drive.go() }
        #expect(drive.frame.rippleStrength > 0.95 && (3...6).contains(drive.frame.ripple))
        while drive.moment.beats < 46 {
            let before = drive.frame
            drive.go()
            #expect(drive.frame.ripple > before.ripple && drive.frame.rippleStrength < before.rippleStrength)
        }
        #expect(drive.frame.ripple > 0.9 * NightRide.end)
        #expect(drive.frame.rippleStrength > 0.03 && drive.frame.rippleStrength < 0.1)
    }

    // MARK: - The hours

    /// Dusk, night, dawn, and dusk again. The first one is there from the first frame.
    @Test func aSectionIsAnHour() {
        var ride = NightRide()
        let first = ride.advance(Self.uniforms(beats: 0) { $0.section = 4 })
        #expect(first.night == 1 && first.dusk == 0)
        var frame = first
        for step in 0..<600 {
            frame = ride.advance(Self.uniforms(beats: Double(step) / 30) { $0.section = 5 })
        }
        #expect(frame.dawn > 0.99)
        // On the way it is some of both and never darker or brighter than either.
        frame = ride.advance(Self.uniforms(beats: 21) { $0.section = 6 })
        #expect(abs(frame.dusk + frame.night + frame.dawn - 1) < 1e-4)
        #expect(frame.dusk > 0 && frame.dusk < 0.1)
    }

    /// On a Drop the change is over before anybody sees the gray between a blue sun and a golden one. Without one it takes
    /// its time.
    @Test(arguments: [true, false])
    func onADropTheHourChangesAtOnce(isDrop: Bool) {
        var ride = NightRide()
        var frame = NightRide.Frame()
        for step in 0..<(3 * 60) {
            // The new Section begins two seconds in, and this ends a second later.
            let since = Float(step - 120) / 30
            frame = ride.advance(
                Self.uniforms(beats: Double(step) / 30) {
                    $0.section = since < 0 ? 0 : 1
                    if since >= 0, isDrop { $0.sinceDrop = since }
                })
            // 0.3 s after it.
            if step == 138 { #expect(isDrop ? frame.night > 0.9 : frame.night < 0.3) }
        }
        #expect(frame.night > 0.55)
    }

    /// Who sings is known some seconds late, so nobody may see the moment in which it comes.
    @Test func aVoiceComesSlowly() {
        var ride = NightRide()
        let voices = (0..<360).map { step in
            ride.advance(Self.uniforms(beats: Double(step) / 30) { $0.vocal = 1 }).voice
        }
        #expect(voices[24] < 0.3 && voices[359] > 0.95)
    }

    /// The rails beside the road are large, so they mustn't jump with every hi-hat. But they are there
    /// within a second.
    @Test func theRailsGlowSteadily() {
        var ride = NightRide()
        let glow = (0..<240).map { step in
            // Eight hi-hats a second.
            ride.advance(Self.uniforms(beats: Double(step) / 30) { $0.treble = step % 7 < 3 ? 0.6 : 0.1 })
                .shimmer
        }
        #expect(glow[60] > 0.4)
        #expect(glow.suffix(120).max()! - glow.suffix(120).min()! < 0.2)
    }

    // MARK: - The land

    /// The land reaches as far as a window can see before the haze has swallowed it.
    @Test func aWiderWindowHasMoreLand() throws {
        let aspects: [Float] = [0.5, 1, 1.6, 2.4, 32.0 / 9]
        let columns = aspects.map { NightRide.columns(aspect: $0) }
        let places = try SharedShader.answers(
            "float4(columnAt(x))", columns.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("NightDrive.metal", "NightFrame", [NightRide.Frame()])
        ).map(\.x)
        for (index, aspect) in aspects.enumerated() {
            // At 100 there is still some of it, and the picture is this wide there.
            #expect(places[index] > 100 * aspect / NightRide.lens * 0.98, "\(aspect)")
            #expect(columns[index] <= 100)
        }
    }

    /// And forward to where nothing but haze is left, also where the rows are short.
    @Test(arguments: [0.2, 0.5, 1, 3])
    func theLandGoesOnToTheHaze(speed: Double) {
        var drive = Drive()
        drive.speed = speed
        for _ in 0..<64 {
            drive.go()
            #expect((Float(drive.frame.rows) - drive.frame.along) * drive.frame.rowLength >= NightRide.end)
        }
    }

    /// They used to be where the time times their speed says. Hours into the music, a little more energy threw them
    /// across the sky.
    @Test func theCloudsDoNotJump() {
        var ride = NightRide()
        var last: Float?
        for step in 0..<600 {
            let drift = ride.advance(
                Self.uniforms(beats: Double(step) / 30) {
                    ($0.time, $0.energy) = (100_000 + Float(step) / 60, step % 60 < 30 ? 0 : 1)
                }
            ).drift
            if let last { #expect(drift > last && drift - last < 0.001) }
            last = drift
        }
    }

    // MARK: - The spring

    /// In one step or in a hundred, it is the same swing.
    @Test(arguments: [0, 0.32, 0.999_999, 1] as [Float])
    func aSpringDoesNotCareAboutTheSteps(damping: Float) {
        var (one, many) = (Spring(value: 0, velocity: 2), Spring(value: 0, velocity: 2))
        one.go(to: 1, pace: 9, damping: damping, dt: 0.4)
        for _ in 0..<100 { many.go(to: 1, pace: 9, damping: damping, dt: 0.004) }
        #expect(abs(one.value - many.value) < 1e-3)
        #expect(abs(one.velocity - many.velocity) < 1e-2)
    }

    @Test func aSpringEndsAtItsTarget() {
        var loose = Spring(value: 0)
        var highest: Float = 0
        for _ in 0..<600 {
            loose.go(to: 1, pace: 10, damping: 0.3, dt: 1 / 60)
            highest = max(highest, loose.value)
        }
        #expect(abs(loose.value - 1) < 1e-3 && highest > 1.2)
        var tight = Spring(value: 0)
        for _ in 0..<600 {
            tight.go(to: 1, pace: 10, dt: 1 / 60)
            #expect(tight.value <= 1 + 1e-5)
        }
        // Nothing happens in no time.
        let before = tight
        tight.go(to: 5, pace: 10, dt: 0)
        #expect(tight == before)
    }
}
