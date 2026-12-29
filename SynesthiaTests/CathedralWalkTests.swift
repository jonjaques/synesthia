import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Cathedral that has a memory, and for what the shaders make of it.
@MainActor
@Suite(.takesTurns)
struct CathedralWalkTests {

    /// A walk as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Walk {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var sensitivity = 1.0
        var isCalm = false
        /// How loud it is, and how large the picture.
        var level: Float = 0.7
        var size = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var u = VizUniforms()
        private(set) var frame = CathedralWalk.Frame()
        /// How many bays have gone by. It is `bay` and `along` without the circle.
        private(set) var way: Double
        private var walk: CathedralWalk
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on in a loud part, and everybody knows it. The camera has
        /// already gone so many bays.
        init(way: Double = 0) {
            (self.way, walk) = (way, CathedralWalk(way: way))
            moment.energy = 0.7
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength) = (4, 1)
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
                moment.build = left > 0 && left < 16 ? 1 - left / 16 : 0
            }
            draw(dt)
        }

        /// On to a place in the song, in beats.
        mutating func go(to beat: Double) { while moment.beats < beat { go() } }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long
        /// ago the last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            snapshot.level = level
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: CathedralVisualizer.descriptor)
            (tuning.speed, tuning.sensitivity) = (speed, sensitivity)
            u = composer.uniforms(
                tuning: tuning, descriptor: CathedralVisualizer.descriptor, resolution: size, sinceBuild: 1)
            frame = walk.advance(u)
            let now = Double(frame.bay) + Double(frame.along)
            way += (now - way).remainder(dividingBy: CathedralWalk.circle)
        }
    }

    /// The uniforms of a song in which only the Hits lead, at 120 of them a minute and 60 frames a second.
    private static func hits(_ frame: Int, energy: Float, bass: Float = 0.9) -> VizUniforms {
        var u = VizUniforms()
        (u.dt, u.bpm, u.speed, u.sensitivity, u.level) = (1 / 60, 120, 1, 1, 0.7)
        (u.clockConfidence, u.sinceDrop) = (0, Float(SongMoment.farAway))
        (u.energy, u.bass) = (energy, bass)
        (u.beatHit, u.beat) = (frame.isMultiple(of: 30) ? 1 : 0, exp(-Float(frame % 30) / 8))
        return u
    }

    private static func file(_ frames: [CathedralWalk.Frame]) -> SharedShader.File {
        SharedShader.File("Cathedral.metal", "CathedralFrame", frames)
    }

    /// What a function of the shader says that hands back more than four numbers at once.
    private static func ask(
        _ body: String, _ numbers: [Float], _ frames: [CathedralWalk.Frame] = [CathedralWalk.Frame()],
        palette: Int = Palettes.own
    ) throws -> [SIMD4<Float>] {
        var u = VizUniforms()
        (u.palette, u.resolution) = (Float(palette), SIMD2(1920, 1200))
        return try SharedShader.answers(
            "[&]() -> float4 { \(body) }()", numbers.map { (u, $0) }, in: file(frames))
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<CathedralWalk.Frame>.stride == 176)
        var frame = CathedralWalk.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            for (index, float) in bytes.bindMemory(to: Float.self).indices.enumerated() {
                bytes.bindMemory(to: Float.self)[float] = Float(index + 1)
            }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) }, in: Self.file([frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    @Test func aCornerIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<CathedralStone.Corner>.stride == 52)
        var corner = CathedralStone.Corner()
        withUnsafeMutableBytes(of: &corner) { bytes in
            for index in 0..<13 { bytes.bindMemory(to: Float.self)[index] = Float(index + 1) }
        }
        let answers = try SharedShader.answers(
            "x == 0 ? float4(float3(f.place), f.normal[0]) : x == 1 ? float4(f.normal[1], f.normal[2], float2(f.cut)) "
                + ": x == 2 ? float4(float3(f.fold), f.shade) : float4(f.broad)",
            (0..<4).map { (VizUniforms(), Float($0)) },
            in: .init("Cathedral.metal", "CathedralCorner", [corner]))
        #expect(answers == [[1, 2, 3, 4], [5, 6, 7, 8], [9, 10, 11, 12], [13, 13, 13, 13]])
        // In Swift the same numbers have these names.
        #expect(
            [corner.x, corner.y, corner.z, corner.nx, corner.ny, corner.nz, corner.u, corner.v] == [
                1, 2, 3, 4, 5, 6, 7, 8,
            ])
        #expect([corner.fx, corner.fy, corner.fz, corner.shade, corner.broad] == [9, 10, 11, 12, 13])
    }

    /// The camera is in the nave that the stone is built around, wherever a Section puts it, and the light comes
    /// from the other side every time.
    @Test func everyPoseIsInTheNave() {
        let poses = CathedralWalk.poses
        #expect(Set(poses.map(\.height)).count == poses.count)
        for (index, pose) in poses.enumerated() {
            #expect(pose.height - pose.climb > 2 && pose.height + pose.climb < 17 && abs(pose.aside) < 2)
            #expect(abs(pose.sun) == 1 && pose.sun == -poses[(index + 1) % poses.count].sun)
        }
    }

    // MARK: - The way

    @Test(arguments: [0.5, 1, 2])
    func aBeatIsAlwaysAsLong(speed: Double) {
        #expect(CathedralWalk.step(speed: speed) > 0.87 * speed * CathedralWalk.step)
        var walk = Walk()
        walk.speed = speed
        for _ in 0..<(8 * 32) { walk.go() }
        let start = walk.way
        for beat in 1...100 {
            for _ in 0..<32 { walk.go() }
            #expect(abs(walk.way - start - Double(beat) * CathedralWalk.step(speed: speed)) < 1e-3)
        }
    }

    /// Above 1 the piers next to the camera would flicker.
    @Test func aHighSpeedHoldsBack() {
        #expect(CathedralWalk.step(speed: 0.5) == 0.5 * CathedralWalk.step)
        #expect(CathedralWalk.step(speed: 3) < 2.6 * CathedralWalk.step)
    }

    /// Every beat gives the camera a push, unless Reduce Motion is on.
    @Test(arguments: [false, true])
    func itLeapsWithTheBeat(isCalm: Bool) {
        var walk = Walk()
        walk.isCalm = isCalm
        for _ in 0..<(8 * 32) { walk.go() }
        let start = walk.way
        for _ in 0..<12 { walk.go() }
        let first = walk.way - start
        for _ in 0..<8 { walk.go() }
        let middle = walk.way
        for _ in 0..<12 { walk.go() }
        let last = walk.way - middle
        #expect(isCalm ? abs(first / last - 1) < 0.02 : first > 1.5 * last, "\(first) and \(last)")
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat, and that can take a
    /// second. The camera goes on in every frame.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func itGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var walk = Walk()
        walk.isCalm = isCalm
        var waits = 0
        for step in 0..<Int(20 * 64) {
            let (time, before) = (Double(step) / 64, walk)
            walk.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += walk.moment.beats == before.moment.beats ? 1 : 0
            let bays = (walk.way - before.way) * 64
            #expect((0.12...1.1).contains(bays), "\(bays) bays a second at \(time) s")
        }
        #expect(distance == 0.5 || waits > 100)
    }

    /// The Count can jump when the Beat Clock finds a better grid. The camera doesn't.
    @Test func aJumpOfTheCountIsOneBeatAtTheMost() {
        var walk = Walk()
        walk.go(to: 8)
        let start = walk.way
        walk.moment.beats += 40
        walk.go()
        #expect((0...1.01 * CathedralWalk.step).contains(walk.way - start), "\(walk.way - start) bays")
    }

    /// The shaders hold back what goes by close to the camera, and for that they have to know how fast that is.
    @Test(arguments: [(0.2, 0.5), (1, 0.5), (1, 0.35), (3, 0.5)])
    func theShadersKnowHowFastItIs(speed: Double, period: Double) {
        var walk = Walk()
        (walk.speed, walk.moment.period) = (speed, period)
        walk.go(to: 8)
        let start = walk.way
        walk.go(to: 16)
        let meters = (walk.way - start) * Double(CathedralStone.bay) / (8 * period)
        #expect(abs(Double(walk.frame.quick) / meters - 1) < 0.03, "\(walk.frame.quick) and \(meters)")
    }

    /// Every Hit does as well, where nobody knows the beat.
    @Test func itLeapsWithAHit() {
        func gone(isCalm: Bool) -> (first: Double, last: Double) {
            var walk = Walk()
            walk.isCalm = isCalm
            var (first, last) = (0.0, 0.0)
            for step in 0..<(12 * 64) {
                let (since, before) = ((Double(step) / 64).truncatingRemainder(dividingBy: 1), walk.way)
                walk.roll(sinceHit: since)
                guard step > 6 * 64 else { continue }
                if (0.02...0.2).contains(since) { first += walk.way - before }
                if (0.8...0.98).contains(since) { last += walk.way - before }
            }
            return (first, last)
        }
        let (loud, calm) = (gone(isCalm: false), gone(isCalm: true))
        #expect(loud.first > 1.5 * loud.last && abs(calm.first / calm.last - 1) < 0.05, "\(loud) and \(calm)")
    }

    /// A Float can't tell the frames of a beat apart after a day. The bays start over instead, and with them the
    /// numbers of the windows and the great roses.
    @Test func itIsAsSmoothAfterADay() throws {
        let start = 25 * CathedralWalk.circle - 8
        var (fresh, late, bays) = (Walk(way: CathedralWalk.circle - 8), Walk(way: start), Set<Float>())
        late.moment.beats = 200_000
        late.go()
        fresh.go()
        var eye = late.frame.eye
        for _ in 0..<4_000 {
            fresh.go()
            late.go()
            #expect(abs((fresh.way - CathedralWalk.circle) - (late.way - 25 * CathedralWalk.circle)) < 1e-3)
            #expect(late.frame.roseAt == fresh.frame.roseAt && simd_distance(late.frame.eye, eye) < 0.05)
            eye = late.frame.eye
            #expect((0..<Float(CathedralWalk.circle)).contains(late.frame.bay))
            #expect((0...1).contains(late.frame.along))
            bays.insert(late.frame.bay)
        }
        #expect(bays.contains(4079) && bays.contains(0) && bays.contains(4))
        #expect(CathedralWalk.circle.truncatingRemainder(dividingBy: CathedralWalk.roses) == 0)
        // From the last bays one sees the first ones.
        var frame = CathedralWalk.Frame()
        frame.bay = 4079
        let numbers = try SharedShader.answers(
            "float4(float(cathedralBay(f, x)))", [-1, 0, 1, 5].map { (VizUniforms(), $0) },
            in: Self.file([frame]))
        #expect(numbers.map(\.x) == [4078, 4079, 0, 4])
    }

    /// The dust turns by whole circles until its number starts over.
    @Test func theDustGoesAroundInACircle() {
        var (walk, most) = (Walk(), Float(0))
        walk.speed = 3
        for _ in 0..<14_000 {
            walk.go(0.1)
            #expect((0..<4096).contains(walk.frame.drift))
            most = max(most, walk.frame.drift)
        }
        #expect(most > 4090 && walk.frame.drift < 200)
    }

    /// Within a Section it goes from one side to the other and up and down, with an eye for where it goes.
    @Test func itNeverStaysOnOneLine() {
        var (walk, eyes) = (Walk(way: 20), [SIMD4<Float>]())
        // As far as from one great rose to the next.
        for _ in 0..<(110 * 32) {
            walk.go()
            eyes.append(walk.frame.eye)
        }
        let (sides, heights) = (eyes.map(\.x), eyes.map(\.y))
        #expect(sides.min()! < -1 && sides.max()! > 1)
        #expect(heights.max()! - heights.min()! > 2.5)
    }

    /// The great rose stands in a wall across the nave, and there is only an arch under it to go through.
    @Test func itFliesUnderTheGreatRose() {
        let arch = CathedralStone.passage
        for section in CathedralWalk.poses.indices {
            var walk = Walk()
            walk.moment.section = section
            var isPast = false
            while walk.way < 30 {
                walk.go()
                let (frame, eye) = (walk.frame, walk.frame.eye)
                // Between the shafts on both walls, over the floor and under the vault, in a Section of any kind.
                #expect(abs(eye.x) < 3.5 && (1.8...17).contains(eye.y), "\(section): \(eye)")
                let ahead = Double(frame.roseAt - frame.along)
                #expect(
                    (walk.way + ahead - CathedralWalk.firstRose).remainder(dividingBy: CathedralWalk.roses)
                        .magnitude < 1e-3)
                #expect((-1...48).contains(ahead))
                guard abs(walk.way - CathedralWalk.firstRose) < 0.3 else { continue }
                isPast = true
                let foot = arch.half + abs(eye.x) + 1
                #expect(
                    eye.y < arch.spring + (4 * arch.half * arch.half - foot * foot).squareRoot() - 1,
                    "\(section): \(eye)")
            }
            #expect(isPast)
        }
    }

    /// Where a shaft falls in front of the camera and where a great rose is near there is more light, so the picture
    /// is made darker. Far from a rose it stays as it is on the average.
    @Test func theEyeGetsUsedToTheLight() {
        let bays = (0..<4800).map { 24 + Double($0) / 10 }
        let sun = bays.map(CathedralWalk.sun)
        #expect(abs(sun.reduce(0, +) / Float(sun.count) - 0.21) < 0.01)
        let pupil = bays.map(CathedralWalk.pupil)
        #expect(pupil.min()! > 0.4 && pupil.max()! < 1.22)
        #expect(zip(pupil, pupil.dropFirst()).allSatisfy { abs($0 - $1) < 0.08 })
        for ahead in [4.0, 6] {
            let way = CathedralWalk.firstRose + CathedralWalk.roses - ahead
            #expect(abs(CathedralWalk.pupil(at: way) / (1.21 - CathedralWalk.sun(at: way + 1)) - 0.78) < 0.01)
        }
    }

    /// How far up and down it goes is up to the Section.
    @Test func someSectionsStayOnOneHeight() {
        func range(_ section: Int) -> Float {
            var (walk, heights) = (Walk(way: 18), [Float]())
            walk.go(to: 2)
            walk.moment.section = section
            walk.go(to: 20)
            for _ in 0..<(90 * 32) {
                walk.go()
                heights.append(walk.frame.eye.y)
            }
            return heights.max()! - heights.min()!
        }
        for section in [2, 4] {
            #expect(abs(range(section) / (2 * CathedralWalk.poses[section].climb) - 1) < 0.1, "\(section)")
        }
    }

    /// The nave never stays the same bend for long, unless Reduce Motion is on.
    @Test(arguments: [false, true])
    func theBendWanders(isCalm: Bool) {
        var (walk, bends) = (Walk(way: 20), [SIMD2<Float>]())
        walk.isCalm = isCalm
        for _ in 0..<(100 * 32) {
            walk.go()
            bends.append(SIMD2(walk.frame.above.w, walk.frame.ahead.w))
        }
        for axis in 0..<2 {
            let range = bends.map { $0[axis] }.max()! - bends.map { $0[axis] }.min()!
            #expect(isCalm ? range < 1e-6 : range > 0.005, "\(range)")
        }
    }

    /// In a wide window the walls would be drawn out to the sides, and in a narrow one there would be none.
    @Test func theLensGoesWithTheWindow() {
        func lens(_ width: Float, _ height: Float) -> Float {
            var walk = Walk()
            walk.size = [width, height]
            walk.go()
            return walk.frame.eye.w
        }
        let usual = lens(1920, 1200)
        #expect(abs(usual - CathedralWalk.poses[0].lens) < 1e-3)
        #expect(
            (1.3...1.7).contains(lens(3840, 1080) / usual) && (0.75...0.95).contains(lens(700, 700) / usual))
        // At the edge of a wide picture it still looks no further to the side than three times as far as ahead.
        #expect((3840 / 1080) / lens(3840, 1080) < 3)
    }

    /// The camera leans into the turn of the nave on a Drop. When it did so at once, the picture jumped.
    @Test func itLeansIntoADropWithoutAJump() {
        var (walk, least, most) = (Walk(way: 24), Float(1), Float(-1))
        walk.drop = 40
        walk.go(to: 39.9)
        while walk.moment.beats < 42 {
            let before = walk.frame.right.y
            walk.go()
            #expect(abs(walk.frame.right.y - before) < 0.008, "\(walk.moment.beats)")
            (least, most) = (min(least, walk.frame.right.y), max(most, walk.frame.right.y))
        }
        #expect(most - least > 0.02, "\(least)...\(most)")
    }

    // MARK: - Light

    /// Every Pulse sends one light, which begins at the camera and runs away from it.
    @Test func aPulseSendsLight() {
        var walk = Walk()
        var sent = 0
        for _ in 0..<(16 * 32) {
            let before = walk
            walk.go()
            if walk.u.beatHit > 0.5 {
                sent += 1
                #expect(walk.frame.ringAt[0] == CathedralWalk.reach(0) && walk.frame.ringLight[0] > 0.5)
            } else if sent > 0 {
                #expect(walk.frame.ringAt[0] > before.frame.ringAt[0])
                #expect(walk.frame.ringLight[0] < before.frame.ringLight[0])
            }
        }
        #expect((15...16).contains(sent))
    }

    /// A beat later it is as far as the sound has come, whatever the tempo, and there is less left of it.
    @Test(arguments: [0.35, 0.5, 0.75])
    func aLightGoesAsFarInEveryBeat(period: Double) {
        var walk = Walk()
        walk.moment.period = period
        walk.go(to: 16.02)
        let frame = walk.frame
        for beat in 0..<3 {
            #expect(abs(frame.ringAt[beat + 1] - frame.ringAt[beat] - 5) < 0.3, "\(frame.ringAt)")
        }
        // The one of the bar before, which had as much light.
        walk.go(to: 19.9)
        #expect(walk.frame.ringLight[3] < 0.2 * frame.ringLight[0])
    }

    /// Where only the Hits lead, all of them are strong ones. So how loud it is says how much light they send, and
    /// every fourth one has more, as if it began a bar.
    @Test func aSoftHitSendsLess() {
        func lights(energy: Float) -> [Float] {
            var (walk, lights) = (CathedralWalk(), [Float]())
            for step in 0..<(20 * 60) {
                let u = Self.hits(step, energy: energy)
                let frame = walk.advance(u)
                if u.beatHit > 0.5, step > 12 * 60 { lights.append(frame.ringLight[0]) }
            }
            return lights
        }
        let (loud, soft) = (lights(energy: 0.95), lights(energy: 0.3))
        #expect(soft.max()! < 0.55 * loud.max()! && soft.min()! > 0.2 * loud.min()!)
        for light in [loud, soft] {
            let strong = light.indices.filter { light[$0] > 1.1 * light.min()! }
            #expect(strong.count == light.count / 4)
            #expect(zip(strong, strong.dropFirst()).allSatisfy { $1 - $0 == 4 }, "\(light)")
        }
    }

    /// 1 is a loud part and 0 a quiet one, by the clock and by the Hits, although `energy` is another number then.
    /// These are what the test songs have. The automatic gain leaves the level where it is, except in silence.
    @Test func itKnowsALoudPartFromAQuietOne() {
        func lively(_ energy: Float, isClock: Bool, level: Float = 0.7) -> Float {
            var u = VizUniforms()
            (u.energy, u.level, u.clockConfidence, u.sensitivity) = (energy, level, isClock ? 0.6 : 0, 1)
            return CathedralWalk.lively(u)
        }
        #expect(lively(0.65, isClock: true) > 0.95 && lively(0.95, isClock: false) > 0.95)
        #expect(lively(0.25, isClock: true) < 0.25 && lively(0.45, isClock: false) < 0.1)
        #expect(lively(0.12, isClock: true) < 0.05 && lively(0.25, isClock: false) == 0)
        #expect(lively(0.65, isClock: true, level: 0) == 0 && lively(1, isClock: false, level: 0.02) < 0.05)
    }

    /// A quiet part gets dark within a few seconds, and a loud one is light within one. In silence it is dark as well.
    @Test func aQuietPartGetsDark() {
        var walk = Walk()
        walk.go(to: 16)
        #expect(walk.frame.glow > 0.9 && walk.frame.fan > 0.9)
        walk.moment.energy = 0.1
        walk.go(to: 17)
        #expect((0.4...0.85).contains(walk.frame.glow))
        walk.go(to: 32)
        // Then the ribs are folded up.
        #expect(walk.frame.glow < 0.05 && walk.frame.fan < 0.1)
        walk.moment.energy = 0.7
        walk.go(to: 34)
        #expect(walk.frame.glow > 0.9)
        walk.level = 0
        walk.go(to: 50)
        #expect(walk.frame.glow < 0.05)
    }

    /// The first beat of a bar has more light. With Reduce Motion there are only two of them in a bar.
    @Test(arguments: [false, true])
    func aBarBeginsWithMoreLight(isCalm: Bool) {
        var (walk, lights) = (Walk(), [Int: Float]())
        walk.isCalm = isCalm
        while walk.moment.beats < 24 {
            walk.go()
            if walk.moment.beats > 16, walk.frame.ringAt[0] == CathedralWalk.reach(0) {
                lights[walk.moment.beatInBar] = walk.frame.ringLight[0]
            }
        }
        #expect(lights.keys.sorted() == (isCalm ? [0, 2] : [0, 1, 2, 3]))
        #expect(lights[0]! > 1.15 * lights[2]!)
    }

    /// The light of a beat is as far as the sound that was heard on it.
    @Test func theLightIsWhereTheSoundIs() throws {
        let pace = try SharedShader.answers(
            "float4(kPace)", [(VizUniforms(), 0)], in: Self.file([CathedralWalk.Frame()]))
        #expect(CathedralWalk.reach(3) - CathedralWalk.reach(1) == 2 * pace[0].x)
    }

    /// It goes before a Drop and is all back a moment later, but not at once.
    @Test func aDropComesOutOfTheDark() {
        var walk = Walk()
        walk.drop = 40
        while walk.moment.beats < 38.9 { walk.go() }
        #expect(walk.frame.dark > 0.9 && walk.frame.waveLight < 0.01)
        let usual = walk.frame.exposure / CathedralWalk.pupil(at: walk.way)
        walk.go(to: 40.02)
        #expect(walk.frame.dark > 0.7)
        // The eye opens for the light of a Drop, but not from one frame to the next.
        #expect(walk.frame.exposure / CathedralWalk.pupil(at: walk.way) < 1.1 * usual)
        walk.go(to: 41.5)
        #expect((0.1...0.6).contains(walk.frame.dark) && walk.frame.waveLight > 0.3)
        #expect(walk.frame.waveAt > 4)
        #expect(walk.frame.exposure / CathedralWalk.pupil(at: walk.way) > 1.25 * usual)
        walk.go(to: 48)
        #expect(walk.frame.dark < 0.05)
    }

    /// The light of a Drop is all there is for a moment. The beats get theirs back after it.
    @Test func aDropIsBrighterThanItsBeats() {
        var walk = Walk()
        func ring(at beat: Double) -> Float {
            walk.go(to: beat + 0.05)
            return walk.frame.ringLight[0]
        }
        walk.drop = 40
        let usual = ring(at: 16)
        #expect(ring(at: 36) < 0.45 * usual, "They leave the Build its dark.")
        #expect(ring(at: 40) < 0.5 * usual)
        #expect(ring(at: 72) > 0.95 * usual)
    }

    /// If somebody knows when the Drop comes, the windows go out from the far end of the nave on, and all of them
    /// are there again soon after it. Without a Build nothing that is drawn is as far away as that.
    @Test func theWindowsGoOutBeforeADrop() throws {
        var (walk, before) = (Walk(), CathedralWalk.nowhere)
        #expect(CathedralWalk.nowhere > Float(CathedralVisualizer.bays) + 1)
        walk.drop = 40
        walk.go(to: 31)
        #expect(walk.frame.nightAt == CathedralWalk.nowhere)
        for beat in stride(from: 34.0, through: 39.5, by: 1.1) {
            walk.go(to: beat)
            #expect(walk.frame.nightAt < before)
            before = walk.frame.nightAt
        }
        #expect((2.5...5).contains(before))
        let light = try SharedShader.answers(
            "float4(cathedralNight(f, x))", [0, 12].map { (VizUniforms(), $0) }, in: Self.file([walk.frame]))
        #expect(light[0].x == 1 && light[1].x < 0.1)
        // They come back one after the other.
        walk.go(to: 40.5)
        #expect((before...before + 6).contains(walk.frame.nightAt))
        walk.go(to: 45)
        #expect(walk.frame.nightAt == CathedralWalk.nowhere)
    }

    /// The nave is straight and closes over the camera, and a Drop throws that ahead.
    @Test func aDropThrowsTheCamera() {
        func bend(_ frame: CathedralWalk.Frame) -> Float { simd_length(SIMD2(frame.above.w, frame.ahead.w)) }
        /// `opened` is how far the lens has opened an eighth of a second later.
        func drop(
            isCalm: Bool
        ) -> (usual: CathedralWalk.Frame, last: CathedralWalk.Frame, opened: Float, thrown: Double) {
            var walk = Walk(way: 24)
            (walk.isCalm, walk.drop) = (isCalm, 40)
            walk.go(to: 22)
            let usual = walk.frame
            walk.go(to: 39.98)
            let (last, start) = (walk.frame, walk.way)
            walk.go(to: 40.25)
            let opened = last.eye.w - walk.frame.eye.w
            walk.go(to: 43.98)
            // With Reduce Motion everything goes at half the Speed.
            let thrown = walk.way - start - 4 * CathedralWalk.step(speed: isCalm ? 0.5 : 1)
            return (usual, last, opened, thrown)
        }
        let (loud, calm) = (drop(isCalm: false), drop(isCalm: true))
        #expect(bend(loud.last) < 0.5 * bend(loud.usual))
        #expect(loud.last.eye.y < 0.75 * CathedralWalk.poses[0].height)
        #expect(loud.last.eye.w > 1.3 * loud.usual.eye.w)
        #expect(loud.opened > 0.1, "\(loud.opened)")
        #expect((0.4...0.55).contains(loud.thrown), "\(loud.thrown) bays")
        #expect(abs(calm.last.eye.w - calm.usual.eye.w) < 0.01 && abs(calm.thrown) < 0.01)
    }

    /// Where only the Hits lead, nobody says that there is a Drop. The bass that comes back does, for a smaller one,
    /// and that is brighter than its beats as well.
    @Test func theBassComesBackLikeADrop() {
        func rise(knowsTheBeat: Bool) -> (wave: Float, rings: (first: Float, later: Float)) {
            var (walk, ear, wave, rings) = (CathedralWalk(), Rise(), Float(0), [Float]())
            for step in 0..<(24 * 60) {
                let isBack = step >= 14 * 60
                var u = Self.hits(step, energy: isBack ? 0.9 : 0.3, bass: isBack ? 0.9 : 0.2)
                u.clockConfidence = knowsTheBeat ? 1 : 0
                // As `FrameComposer` says it.
                u.riseHit = ear.comes(u.bass, energy: u.energy, u.dt) && !knowsTheBeat ? 1 : 0
                let frame = walk.advance(u)
                guard isBack else { continue }
                wave = max(wave, frame.waveLight)
                if u.beatHit > 0.5 { rings.append(frame.ringLight[0]) }
            }
            // Four beats and their bar apart, so they are as strong.
            return (wave, (rings[1], rings[17]))
        }
        var walk = Walk()
        walk.drop = 40
        walk.go(to: 41)
        let (known, heard) = (rise(knowsTheBeat: true), rise(knowsTheBeat: false))
        #expect(known.wave < 1e-6 && abs(known.rings.first / known.rings.later - 1) < 0.05)
        #expect((0.3...0.8).contains(heard.wave / walk.frame.waveLight))
        #expect(heard.rings.first < 0.85 * heard.rings.later, "\(heard.rings)")
    }

    /// Where there is little light anyway, a Build takes less of it, and a beat and a Drop bring less, or both
    /// would flash.
    @Test func aLowSensitivityMakesLessOfEverything() {
        func drop(at sensitivity: Double) -> (ring: Float, dark: Float, light: Float) {
            var walk = Walk()
            (walk.sensitivity, walk.drop) = (sensitivity, 40)
            while walk.moment.beats < 12.1 { walk.go() }
            let ring = walk.frame.ringLight.max()
            while walk.moment.beats < 39.9 { walk.go() }
            let dark = walk.frame.dark
            while walk.moment.beats < 41 { walk.go() }
            return (ring, dark, walk.frame.waveLight)
        }
        let (usual, low, high) = (drop(at: 1), drop(at: 0.2), drop(at: 3))
        #expect(usual.ring > 0.3 && low.ring < 0.6 * usual.ring)
        #expect(low.dark < 0.6 * usual.dark && low.light < 0.5 * usual.light)
        #expect(high == usual)
    }

    /// The nave closes over the camera in a Build, and springs open to one side on one Drop and to the other
    /// on the next.
    @Test func noDropIsTheLastOneAgain() {
        var (walk, twists) = (Walk(), [Float]())
        for drop in [40.0, 80] {
            walk.drop = drop
            while walk.moment.beats < drop - 0.1 { walk.go() }
            #expect(walk.frame.fan < 0.05)
            let before = walk.frame.twist
            while walk.moment.beats < drop + 0.6 { walk.go() }
            twists.append(walk.frame.twist - before)
        }
        #expect(twists[0] * twists[1] < 0 && twists.allSatisfy { abs($0) > 0.005 }, "\(twists)")
    }

    /// Another Section looks from somewhere else, and its light comes down the nave from the camera on.
    @Test func aSectionHasALightOfItsOwn() {
        var walk = Walk()
        for _ in 0..<(16 * 32) { walk.go() }
        let before = walk.frame
        walk.moment.section += 1
        walk.go()
        #expect(walk.frame.mood != before.mood && walk.frame.moodBefore == before.mood)
        #expect(walk.frame.moodAt < 0.5)
        for _ in 0..<(16 * 32) { walk.go() }
        #expect(walk.frame.moodAt > 30)
    }

    /// Two of them in a second would leave two fronts in the nave. The second one waits.
    @Test func theNextSectionWaitsForTheLight() {
        var walk = Walk()
        walk.go(to: 8)
        walk.moment.section = 1
        walk.go(to: 9)
        walk.moment.section = 2
        // At 9 bays a second the front has gone through all of them at 14.1.
        walk.go(to: 14)
        #expect(walk.frame.mood == 1)
        walk.go(to: 14.3)
        #expect(walk.frame.mood == 2 && walk.frame.moodBefore == 1)
    }

    /// By then even the last window that is drawn has changed. If one hadn't, it would jump.
    @Test func theFrontIsAsLongAsTheShadersHaveIt() throws {
        var frame = CathedralWalk.Frame()
        frame.moodAt = Float(CathedralVisualizer.bays) + CathedralWalk.frontLength
        let windows = 200
        let answers = try SharedShader.answers(
            "float4(cathedralTurned(f, uint(x), \(CathedralVisualizer.bays).0), kTurnLate + kTurnLong, 0.0, 0.0)",
            (0..<windows).map { (VizUniforms(), Float($0)) }, in: Self.file([frame]))
        #expect(answers.allSatisfy { $0.x == 1 && $0.y == CathedralWalk.frontLength })
    }

    /// Without a jump, its camera and its sun come to where the Section has them.
    @Test func everySectionIsAnotherPlace() {
        var walk = Walk()
        walk.isCalm = true
        for (section, pose) in CathedralWalk.poses.enumerated() {
            walk.moment.section = section
            let start = walk.moment.beats
            while walk.moment.beats < start + 64 || !(12...36).contains(walk.frame.roseAt) {
                let before = walk.frame
                walk.go()
                guard walk.moment.beats > 1 else { continue }
                #expect(
                    simd_distance(walk.frame.eye, before.eye) < 0.1 && abs(walk.frame.sun - before.sun) < 0.02
                )
            }
            let frame = walk.frame
            #expect(
                abs(frame.eye.x - pose.aside) < 0.02 && abs(frame.eye.y - pose.height) < 0.05, "\(section)")
            #expect(
                abs(frame.ahead.y - sin(pose.pitch)) < 0.02 && abs(frame.sun - pose.sun) < 0.02, "\(section)")
            #expect(
                abs(frame.ahead.x - sin(pose.yaw) * cos(pose.pitch)) < 0.005
                    && abs(frame.eye.w - pose.lens) < 0.01, "\(section)")
            #expect(
                abs(frame.above.w - pose.bend.x) < 1e-3 && abs(frame.ahead.w - pose.bend.y) < 1e-3,
                "\(section)")
            #expect(
                frame.folds == pose.folds
                    && abs(frame.exposure / CathedralWalk.pupil(at: walk.way) - pose.exposure) < 0.02,
                "\(section)")
        }
    }

    /// A window has the light of a new Section after a third of a second, and not from one frame to the next.
    @Test func theNewLightComesThroughSoftly() throws {
        var frames: [CathedralWalk.Frame] = []
        for step in 0..<90 {
            var frame = CathedralWalk.Frame()
            frame.moodAt = CathedralWalk.front(Float(step) / 60)
            frames.append(frame)
        }
        let turned = try SharedShader.answers(
            "float4(cathedralTurned(f, 0u, 3.0), cathedralTurned(f, 1u, 3.0), cathedralTurned(f, 2u, 3.0), "
                + "cathedralTurned(f, 3u, 12.0))",
            frames.map { _ in (VizUniforms(), 0) }, in: Self.file(frames))
        #expect(turned[0] == .zero && turned[89] == [1, 1, 1, 0])
        for (now, before) in zip(turned.dropFirst(), turned) { #expect((now - before).max() < 0.1) }
    }

    /// Halfway between two colors is gray. So a place changes quickly and at a time of its own, near ones pane by pane
    /// and far ones from the sill up, and all of a window loses no light on the way.
    @Test(arguments: [0, 1])
    func noWindowIsGrayInBetween(fine: Float) throws {
        for share in [Float(0), 0.2, 0.5, 0.8, 1] {
            let places = try Self.ask(
                "return float4(cathedralTurnedAt(\(share), uint(x), \(fine), x / 400.0));",
                (0..<400).map(Float.init)
            ).map(\.x)
            let half = places.count { (0.05...0.95).contains($0) }
            #expect(half < 80 && abs(places.reduce(0, +) / 400 - share) < 0.12, "\(half) at \(share)")
            if share == 0 || share == 1 { #expect(places.allSatisfy { $0 == share }) }
        }
    }

    /// Some Palettes are nearly black in one place, and a window can have that color.
    @Test(arguments: Palettes.names.indices)
    func noGlassIsBlack(palette: Int) throws {
        let light = try Self.ask(
            "int n = int(x); return float4(cathedralLuminance(cathedralGlassIn(u, n % 3, n / 3 % 3, n / 9)));",
            (0..<36).map(Float.init), palette: palette
        ).map(\.x)
        #expect(light.min()! > 0.13 && light.max()! < 0.45, "\(light.min()!) to \(light.max()!)")
    }

    /// What is close to the camera goes by several times a second, and must not be bright to the eye for that. What
    /// is far away is as bright as it is.
    @Test func whatGoesByCloseIsHeldBack() throws {
        var frame = CathedralWalk.Frame()
        (frame.eye, frame.quick) = (SIMD4(0, 9.6, 0, 1.2), 2.6)
        let light = try Self.ask(
            "return float4(cathedralLuminance(cathedralHeld(u, f, float3(8.0), float3(5.2, 9.0, x))));",
            [2, 4, 40], [frame]
        ).map(\.x)
        #expect(light[0] < 0.1 && light[1] < 0.2 && light[2] > 7.9, "\(light)")
        // It doesn't get darker the brighter it is.
        let steps = try Self.ask(
            "return float4(cathedralLuminance(cathedralHeld(u, f, float3(x), float3(5.2, 9.0, 3.0))));",
            [0.1, 0.5, 2, 8], [frame]
        ).map(\.x)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// The light of a Drop comes from the camera, that of a beat is a ring, and one side of the nave has the sun.
    @Test func theLightIsWhereItShouldBe() throws {
        var frame = CathedralWalk.Frame()
        (frame.waveAt, frame.waveLight, frame.sun) = (6, 1, 1)
        (frame.ringAt, frame.ringLight) = (SIMD4(5, 10, 15, 20), SIMD4(1, 0.5, 0, 0))
        let answers = try Self.ask(
            "return float4(cathedralWave(f, x), cathedralRing(f, x), cathedralGain(f, 1.0), cathedralGain(f, -1.0));",
            [0, 5, 7.5, 10, 12], [frame])
        #expect(answers[0].x > 0.9 && answers[1].x > 0.7 && answers[4].x == 0)
        #expect(
            answers[1].y == 1 && abs(answers[3].y - 0.5) < 0.01 && answers[0].y < 0.01 && answers[2].y < 0.01)
        #expect(answers[0].z == 1 && (0.1...0.25).contains(answers[0].w))
    }

    /// The table of what the windows play goes back as far as the light runs in the picture of the wall.
    @Test func theNotesAreRememberedForLongEnough() throws {
        let numbers = try Self.ask(
            "return float4(kBeats * kPace, kLightBays - kLightBehind, 0.0, 0.0);", [0])[0]
        #expect(numbers.x >= numbers.y && numbers.y >= Float(CathedralVisualizer.bays))
    }

    /// A hand goes around the great rose once in four beats, and every petal says how long ago it was there: none at
    /// the top on the first of them, one beat on the right.
    @Test func theRoseIsAClock() throws {
        var frame = CathedralWalk.Frame()
        frame.now = 9
        let ago = try Self.ask(
            "float pitch, ago; float way = x * 6.2831853 / 16.0 + 0.1; "
                + "cathedralRose(u, f, 0.66 * float2(sin(way), cos(way)), 0.002, pitch, ago); "
                + "return float4(ago, pitch, 0.0, 0.0);",
            (0..<16).map(Float.init), [frame])
        // The hand is a quarter of the way around, between the fourth petal and the fifth.
        for (petal, answer) in ago.enumerated() {
            let since = (Float(petal) + 0.5) / 4
            #expect(abs(answer.x - (since < 1 ? 1 - since : 5 - since)) < 0.01, "\(petal): \(answer.x)")
            #expect((0.35...0.65).contains(answer.y))
        }
    }

    /// Bass is in the aisles, the middle in the gallery and treble under the vault, and no two of them have the
    /// same notes.
    @Test func everyRowHasItsNotes() throws {
        let notes = try SharedShader.answers(
            "float4(cathedralPitch(int(x), kSill[int(x)]), cathedralPitch(int(x), kTop[int(x)]), 0.0, 0.0)",
            (0..<3).map { (VizUniforms(), Float($0)) }, in: Self.file([CathedralWalk.Frame()]))
        #expect(notes[0].x == 0 && notes[2].y > 0.95)
        #expect(notes.allSatisfy { $0.y > $0.x + 0.1 })
        #expect(notes[0].y < notes[1].x && notes[1].y < notes[2].x)
    }

    /// Between two shafts of light the air is dark, and no part of the church has more of them than another.
    @Test(arguments: [1, 2])
    func oneBayInThreeIsInTheSun(row: Int) throws {
        let sun = try SharedShader.answers(
            "float4(cathedralIsSunny(int(x), \(row)) ? 1.0 : 0.0)",
            (0..<4080).map { (VizUniforms(), Float($0)) }, in: Self.file([CathedralWalk.Frame()])
        ).map { $0.x > 0.5 }
        #expect((0..<4080).allSatisfy { !sun[$0] || !sun[($0 + 1) % 4080] })
        #expect((0..<4080).allSatisfy { sun[$0] == CathedralWalk.isSunny($0, row: row) })
        #expect(CathedralWalk.isSunny(4080 + 7, row: row) == sun[7])
        for start in 0..<4080 {
            #expect((2...4).contains((start..<(start + 9)).count { sun[$0 % 4080] }))
        }
        // Not every third one either, or it would be a pattern.
        #expect(!(0..<4000).contains { start in (0..<12).allSatisfy { sun[start + 3 * $0] } })
    }

    /// A picture after so many frames of the same sound with these bands in it.
    private static func draw(
        _ visualizer: any Visualizer, _ context: MetalRenderContext, _ width: Int, _ height: Int,
        section: Int = 0, frames: Int, with bands: ClosedRange<Int>
    ) throws -> [UInt8] {
        let descriptor = CathedralVisualizer.descriptor
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        let music = try MusicTextures(device: context.device)
        var (snapshot, moment, composer) = (AudioSnapshot(), SongMoment(), FrameComposer())
        snapshot.bands = snapshot.bands.indices.map { bands.contains($0) ? 0.7 : 0 }
        snapshot.level = 0.7
        (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
        (moment.energy, moment.section) = (0.7, section)
        for frame in 0..<frames {
            moment.beats += 0.1
            composer.advance(
                snapshot: snapshot, moment: moment, time: Float(frame) / 20, dt: 1 / 20, reduceMotion: false,
                music: music)
            let uniforms = composer.uniforms(
                tuning: .defaults(for: descriptor), descriptor: descriptor,
                resolution: SIMD2(Float(width), Float(height)), sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: snapshot, music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        canvas.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes
    }

    /// The church is lit by all of the music: without any third of it a part of its light is gone.
    @Test func everyThirdOfTheMusicLightsTheChurch() async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        /// How bright the picture is, from 0 to 1.
        func light(_ bands: ClosedRange<Int>) async throws -> Float {
            let (width, height) = (320, 200)
            let visualizer = try #require(
                await workshop.build(CathedralVisualizer.descriptor.make, width: width, height: height))
            let picture = try Self.draw(visualizer, context, width, height, frames: 60, with: bands)
            // The fourth of every four is how opaque it is.
            let light = picture.indices.reduce(0) { $0 + ($1 % 4 == 3 ? 0 : Int(picture[$1])) }
            return Float(light) / Float(3 * width * height * 255)
        }
        let all = try await light(0...63)
        let without = [
            try await light(16...63), try await light(42...63), try await light(0...41),
        ]
        #expect(all > 0.1 && without.allSatisfy { $0 < 0.95 * all }, "\(all) and \(without)")
    }

    /// The shaders with a black church in front of a green end: where one can see through the stone, it is green.
    private static func shadersOfHoles(_ device: any MTLDevice) throws -> any MTLLibrary {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers")
        let files = try ["Shared.h", "MildRed.h", "Shared.metal", "HDRFinish.metal", "Cathedral.metal"].map {
            try String(contentsOf: folder.appending(path: $0), encoding: .utf8)
        }
        var source = files.joined(separator: "\n").replacing("#pragma once", with: "")
            .replacing(/#include "[A-Za-z]+\.h"/, with: "")
        for (times, was, now) in [
            (4, "return float4(color * haze.a + haze.rgb, 1.0);", "return float4(0.0, 0.0, 0.0, 1.0);"),
            (1, "return float4(in.color * saturate(1.0 - r) * exp(-1.5 * r), 0.0);", "return 0.0;"),
            (
                1, "return float4(cathedralFarLight(light, f) * haze.a + haze.rgb, 1.0);",
                "return float4(0.0, 2.0, 0.0, 1.0);"
            ),
        ] {
            try #require(source.components(separatedBy: was).count == times + 1, "\(was)")
            source = source.replacing(was, with: now)
        }
        return try device.makeLibrary(source: source, options: nil)
    }

    /// Glass is a hundred times as bright as stone, so a hole in the church is a spark. One sees out of it only at
    /// the far end of a nave that doesn't curve, and that is a small patch.
    @Test func nobodySeesThroughTheStone() async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: try Self.shadersOfHoles(context.device), pixelFormat: .bgra8Unorm
        )
        let (width, height) = (1280, 800)
        var ends = 0
        for section in CathedralWalk.poses.indices {
            let visualizer = try #require(
                await workshop.build(CathedralVisualizer.descriptor.make, width: width, height: height))
            let picture = try Self.draw(
                visualizer, context, width, height, section: section, frames: 5, with: 0...63)
            let open = (0..<width * height).filter { picture[4 * $0 + 1] > 40 }
            let (x, y) = (open.map { $0 % width }, open.map { $0 / width })
            let (wide, high) = ((x.max() ?? 0) - (x.min() ?? 0), (y.max() ?? 0) - (y.min() ?? 0))
            #expect(max(wide, high) < height / 5, "Section \(section): \(open.count) in \(wide) by \(high)")
            ends += open.count
        }
        // Or it wouldn't have been green.
        #expect(ends > 100)
    }

    // MARK: - Calm

    @Test func withReduceMotionNothingTurns() {
        var walk = Walk()
        (walk.isCalm, walk.drop) = (true, 60)
        for step in 0..<(120 * 32) {
            if step % 600 == 0 { walk.moment.section += 1 }
            walk.go()
            let frame = walk.frame
            #expect(frame.twist == 0 && frame.right.y == 0 && frame.waveLight < 0.3)
            #expect(frame.eye.y >= CathedralWalk.poses.map(\.height).min()! - 0.01)
            #expect(abs(frame.eye.x) <= CathedralWalk.poses.map { abs($0.aside) }.max()! + 0.01)
        }
    }

    // MARK: - The nave on its circle

    /// The dust asks for the place in the nave behind a point of the picture, and everything else goes the
    /// other way.
    @Test func unbendingIsTheOppositeOfBending() throws {
        var frames: [CathedralWalk.Frame] = []
        for pose in CathedralWalk.poses {
            var frame = CathedralWalk.Frame()
            (frame.above.w, frame.ahead.w, frame.twist) = (pose.bend.x, pose.bend.y, pose.twist)
            frames.append(frame)
        }
        // A straight one as well.
        frames.append(CathedralWalk.Frame())
        let questions = (0..<(20 * frames.count)).map { (u: VizUniforms(), x: Float($0)) }
        let place = "float3(fmod(x * 3.7, 22.0) - 11.0, fmod(x * 5.3, 27.0), fmod(x * 1.9, 90.0) - 5.0)"
        let answers = try SharedShader.answers(
            "float4(cathedralUnbend(f, cathedralBend(f, \(place))) - \(place), "
                + "length(cathedralBend(f, \(place)) - \(place)))",
            questions, in: Self.file(frames))
        for (question, off) in zip(questions, answers) {
            #expect(simd_length(SIMD3(off.x, off.y, off.z)) < 0.02, "\(question.x): \(off)")
        }
        #expect(answers.contains { $0.w > 5 })
    }

    // MARK: - The church

    /// The shaders look for the windows and the walls where `CathedralStone` has built them.
    @Test func theShadersKnowTheChurch() throws {
        let answers = try SharedShader.answers(
            "x == 0 ? float4(kBay, kWide, kWall, kOuter) : x == 1 ? float4(kSpring, kRise, kAxis, float(kDustBays)) "
                + ": x < 5 ? float4(kHalf[int(x) - 2], kSill[int(x) - 2], kHead[int(x) - 2], kStretch[int(x) - 2]) "
                + ": x == 5 ? float4(kTop, 0.0) : x == 6 ? float4(kGlass, kPair) "
                + ": x == 7 ? float4(kArcade, float(kCircle), kLightBays) "
                + ": float4(kRoseHigh, kRoseWide, kRoseGlass, kRoseEdge)",
            (0..<9).map { (VizUniforms(), Float($0)) }, in: Self.file([CathedralWalk.Frame()]))
        typealias Stone = CathedralStone
        #expect(answers[0] == SIMD4(Stone.bay, Stone.wide, Stone.wall, Stone.outer))
        #expect(answers[1].x == Stone.spring && answers[1].y == Stone.rise)
        #expect(CathedralWalk.circle.truncatingRemainder(dividingBy: Double(answers[1].w)) == 0)
        for (row, arch) in [Stone.lower, Stone.gallery[0], Stone.upper].enumerated() {
            #expect(answers[2 + row] == SIMD4(arch.half, arch.sill, arch.spring, arch.stretch))
            #expect(abs(answers[5][row] - arch.top) < 0.01)
        }
        #expect(SIMD3(answers[6].x, answers[6].y, answers[6].z) == Stone.glass)
        for (arch, side) in zip(Stone.gallery, [Float(-1), 1]) {
            #expect(abs(arch.middle - Stone.bay / 2 - side * answers[6].w) < 1e-5)
        }
        #expect(answers[7].x == Stone.arcade.spring && answers[7].y == Stone.arcade.half)
        #expect(answers[7].z == Float(CathedralWalk.circle))
        #expect(answers[8] == SIMD4(Stone.rose.middle, Stone.rose.radius, Stone.rose.glass, answers[8].w))
        // The glass of the rose goes on until it is in the stone around it, or there would be a slit.
        let ring = Stone.screen().corners.map { (z: $0.z, r: simd_length(SIMD2($0.x, $0.y - answers[8].x))) }
        let behind = try #require(ring.filter { $0.z > answers[8].z && $0.r < 4.3 }.min { $0.z < $1.z })
        let before = try #require(ring.filter { $0.z < answers[8].z && $0.r < 4.3 }.max { $0.z < $1.z })
        let there = simd_mix(before.r, behind.r, (answers[8].z - before.z) / (behind.z - before.z))
        #expect(answers[8].w * answers[8].y > there, "\(there)")
        // When the picture of the light moves on by a bay, its coarse mipmaps have to stay what they were. The
        // sixth one is the coarsest that anybody asks for.
        #expect(CathedralVisualizer.lightSize.width == Int(answers[7].w) * 64)
    }

    @Test func theStoneIsSound() {
        let (near, far) = (CathedralStone(), CathedralStone(fineness: 0.5))
        for stone in [near, far] {
            #expect(stone.indices.count.isMultiple(of: 3) && stone.floorStart.isMultiple(of: 3))
            #expect(stone.indices.allSatisfy { $0 < stone.corners.count })
            let isSound = stone.corners.allSatisfy { corner in
                let numbers = [corner.u, corner.v, corner.fx, corner.fy, corner.fz]
                return abs(simd_length(corner.normal) - 1) < 1e-3 && numbers.allSatisfy(\.isFinite)
                    && (0...1).contains(corner.shade) && (-0.6...12.5).contains(corner.x)
                    && (-0.01...28).contains(corner.y) && (-1.5...7.5).contains(corner.z)
            }
            #expect(isSound)
            // The floor lies level and is seen from above.
            #expect(stone.indices[stone.floorStart...].allSatisfy { stone.corners[Int($0)].ny > 0.9999 })
        }
        // Twice for every bay that is drawn: this is most of what the picture costs beside its pixels.
        #expect(near.indices.count / 3 < 40_000, "\(near.indices.count / 3) triangles")
        #expect(far.indices.count < near.indices.count / 2)
    }

    /// A normal that is turned over at the edge of a molding was a dotted line of light on every ledge, and so was
    /// a strip of stone of a few millimeters.
    @Test func noEdgeIsTurnedOver() {
        for stone in [CathedralStone(), CathedralStone(fineness: 0.5), .screen()] {
            #expect(stone.corners.map(\.broad).min()! > 0.015)
            for start in stride(from: 0, to: stone.indices.count, by: 3) {
                let normals = (0..<3).map { stone.corners[Int(stone.indices[start + $0])].normal }
                let least = min(
                    simd_dot(normals[0], normals[1]), simd_dot(normals[1], normals[2]),
                    simd_dot(normals[0], normals[2]))
                #expect(least > -0.5, "\(stone.corners[Int(stone.indices[start])].place)")
            }
        }
    }

    /// The back of the stone isn't drawn, so a triangle that is wound the wrong way would be a hole.
    @Test func everyTriangleIsSeenFromTheAir() {
        for stone in [CathedralStone(), CathedralStone(fineness: 0.5), .screen()] {
            var (wrong, all) = (Float(0), Float(0))
            for start in stride(from: 0, to: stone.indices.count, by: 3) {
                let corners = (0..<3).map { stone.corners[Int(stone.indices[start + $0])] }
                let way = simd_cross(corners[1].place - corners[0].place, corners[2].place - corners[0].place)
                let out = corners.reduce(SIMD3<Float>.zero) { $0 + $1.normal }
                all += simd_length(way)
                // In a tight hollow a sliver of it can face away.
                if simd_dot(way, out) < 0 { wrong += simd_length(way) }
            }
            #expect(wrong < 0.002 * all, "\(wrong) of \(all) square meters")
        }
    }

    /// Next to the foot of its molding one could look past the sill of a window and out of the church. So there is
    /// stone behind the lower corners of every window, wider than the molding, and the floor goes on under the wall.
    @Test func theLowerCornersOfTheWindowsAreClosed() {
        typealias Stone = CathedralStone
        let sills = Stone().corners.filter { $0.ny > 0.7 && $0.y > 1 }
        for (row, (arch, molding)) in zip(
            [Stone.lower, Stone.gallery[0], Stone.gallery[1], Stone.upper], [Float(0.72), 0.24, 0.24, 0.38]
        ).enumerated() {
            let glass = [Stone.glass.x, Stone.glass.y, Stone.glass.y, Stone.glass.z][row]
            let there = sills.filter { abs($0.y - arch.sill) < 0.3 && abs($0.x - glass) < 1 }
            let along = there.filter { abs($0.z - arch.middle) < arch.half + molding + 0.2 }.map(\.z)
            #expect(along.min()! < arch.middle - arch.half - molding - 0.05, "\(row)")
            #expect(along.max()! > arch.middle + arch.half + molding + 0.05, "\(row)")
        }
        #expect(Stone().corners.filter { $0.ny > 0.99 && $0.y == 0 }.map(\.x).max()! > Stone.outer + 0.1)
    }

    /// The wall with the great rose: a hole for the glass and one to fly through, and no floor.
    @Test func theRoseHasAWallOfItsOwn() {
        let (stone, rose, arch) = (CathedralStone.screen(), CathedralStone.rose, CathedralStone.passage)
        #expect(
            stone.floorStart == stone.indices.count && stone.indices.allSatisfy { $0 < stone.corners.count })
        for corner in stone.corners {
            #expect(abs(simd_length(corner.normal) - 1) < 1e-3)
            #expect(simd_length(SIMD2(corner.x, corner.y - rose.middle)) > rose.radius - 0.1)
            let foot = SIMD2(abs(corner.x) + arch.half, corner.y - arch.spring)
            #expect(simd_length(foot) > 2 * arch.half - 0.05 || corner.y < arch.spring)
        }
    }

    /// The ribs stand on the capitals in front of the wall, which are wider than they are.
    @Test func theRibsStandOnTheirCapitals() {
        let stone = CathedralStone()
        let ribs = stone.corners.filter { $0.fx != 0 || $0.fz != 0 }
        #expect(abs(ribs.map(\.y).min()! - 20) < 0.06, "\(ribs.map(\.y).min()!)")
        let feet = ribs.filter { $0.y < 20.3 }
        let top = stone.corners.filter { $0.y == 20 && $0.x < 5.25 && abs($0.z) < 1.5 }
        #expect(!feet.isEmpty && !top.isEmpty)
        #expect(top.map(\.x).min()! < feet.map(\.x).min()!)
    }

    /// The ribs that come out of the others when the vault unfolds begin where those are.
    @Test func theVaultFoldsUpIntoFewerRibs() {
        let stone = CathedralStone(fineness: 0.5)
        let folding = stone.corners.filter { $0.fx != 0 || $0.fz != 0 }
        #expect(!folding.isEmpty)
        for corner in folding {
            #expect(corner.y > CathedralStone.spring - 1)
            // Folded up they are still under the vault.
            #expect(corner.y + corner.fy < CathedralStone.spring + CathedralStone.rise + 0.1)
        }
    }

    /// Where one part of a pointed arch meets the next, and how high it is.
    @Test func anArchIsOneLine() {
        for arch in [
            CathedralStone.arcade, .init(middle: 0, half: 1, sill: 2, spring: 5), CathedralStone.upper,
        ] {
            for side in [Float(-1), 1] {
                #expect(
                    abs(arch.edge(0, side).x - arch.middle) < 1e-3
                        && abs(arch.edge(0, side).y - arch.top) < 1e-3)
                #expect(arch.edge(1, side) == SIMD2(arch.middle + side * arch.half, arch.sill))
                for step in 1...200 {
                    let (way, before) = (Float(step) / 200, Float(step - 1) / 200)
                    #expect(simd_distance(arch.edge(way, side), arch.edge(before, side)) < 0.12)
                    #expect(arch.way(up: way) <= arch.way(up: before))
                }
            }
        }
    }
}
