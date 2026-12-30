import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Mycelium that knows the music, for the size of its field, and for what the shaders make of
/// both: whether threads are there from the first frame on, run together, fly apart and get their light.
@MainActor
@Suite(.takesTurns)
struct MyceliumGrowthTests {
    /// Uniforms of a song that is loud enough, with the Options at their defaults.
    private static func uniforms(
        dt: Float = 1 / 60, _ change: (inout VizUniforms) -> Void = { _ in }
    ) -> VizUniforms {
        var u = VizUniforms()
        u.resolution = SIMD2(1920, 1200)
        (u.dt, u.speed, u.sensitivity) = (dt, 1, 1)
        (u.p0, u.p1, u.p2, u.p3) = (2, 1, 0.5, 1)
        (u.bass, u.mid, u.treble, u.level, u.energy) = (0.5, 0.5, 0.3, 0.5, 0.7)
        u.beatStrength = 1
        change(&u)
        return u
    }

    /// The last frame after so many seconds of the same.
    @discardableResult private static func pass(
        _ seconds: Double, _ growth: inout MyceliumGrowth, dt: Float = 1 / 60,
        _ change: (inout VizUniforms) -> Void = { _ in }
    ) -> MyceliumGrowth.Frame {
        let u = uniforms(dt: dt, change)
        var frame = MyceliumGrowth.Frame()
        for _ in 0..<Int((seconds / Double(dt)).rounded()) { frame = growth.advance(u, now: 0) }
        return frame
    }

    // MARK: - What both sides have

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<MyceliumGrowth.Frame>.stride == 208)
        var frame = MyceliumGrowth.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }
        // Whatever it is, as four floats
        func shader(_ name: String, _ value: Any) -> String {
            switch value {
            case is SIMD3<Float>: "float4(f.\(name), 0.0)"
            case is SIMD2<Float>: "float4(f.\(name), 0.0, 0.0)"
            default: "float4(f.\(name))"
            }
        }
        let named = fields.enumerated().map { "x == \($0) ? \(shader($1.0, $1.1)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Mycelium.metal", "MyceliumFrame", [frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch value {
                case let value as SIMD4<Float>: value
                case let value as SIMD3<Float>: SIMD4(value, 0)
                case let value as SIMD2<Float>: SIMD4(lowHalf: value, highHalf: SIMD2(0, 0))
                default: SIMD4(repeating: try #require(value as? Float))
                }
            #expect(answer == expected, "\(name)")
        }
    }

    // MARK: - Steps

    /// They grow at one pace, however many frames there are, and Speed sets it. Fewer than thirty steps a
    /// second would jerk, so below a half it is the steps that get shorter.
    @Test(arguments: [24, 30, 60, 90, 120, 240], [0.2, 1, 3] as [Float])
    func theyGrowAtOnePace(fps: Int, speed: Float) {
        var growth = MyceliumGrowth()
        let u = Self.uniforms(dt: 1 / Float(fps)) { $0.speed = speed }
        var (steps, most) = (0, 0)
        for _ in 0..<(10 * fps) {
            _ = growth.advance(u, now: 0)
            // The shaders roll their dice with the number of the step, so none may be left out or come twice.
            #expect(Int(growth.tick) == steps)
            steps += growth.steps
            most = max(most, growth.steps)
        }
        let wanted = min(600 * Double(max(speed, 0.5)), Double(10 * fps * MyceliumGrowth.mostSteps))
        #expect(abs(Double(steps) - wanted) <= 2)
        #expect(most <= MyceliumGrowth.mostSteps)
    }

    /// After a hitch it goes on. Catching up would only make the next one.
    @Test func aHitchIsNotCaughtUpOn() {
        var growth = MyceliumGrowth()
        Self.pass(1, &growth)
        _ = growth.advance(Self.uniforms(dt: 30), now: 0)
        #expect(growth.steps == MyceliumGrowth.mostSteps)
        _ = growth.advance(Self.uniforms(), now: 0)
        #expect(growth.steps <= 2)
    }

    /// The Drop leaves an empty middle, and something has to grow there soon, however slow the rest is.
    @Test func afterADropTheyAreFastEvenWithALowSpeed() {
        var growth = MyceliumGrowth()
        let before = Self.pass(2, &growth) { $0.speed = 0.2 }
        let after = Self.pass(0.1, &growth) { ($0.speed, $0.sinceDrop) = (0.2, 0) }
        #expect(after.stroke > 0.9)
        #expect(before.stroke < 0.45)
        let later = Self.pass(12, &growth) { ($0.speed, $0.sinceDrop) = (0.2, 30) }
        #expect(abs(later.stroke - before.stroke) < 1e-5)
    }

    /// Builds and Drops are as strong at every Speed: more steps, and each of them takes less. How far a tip gets by
    /// itself is what Speed is about.
    @Test(arguments: [0.2, 0.5, 1, 2, 3] as [Float])
    func speedDoesNotChangeHowHardTheyArePushed(speed: Float) {
        var growth = MyceliumGrowth()
        let frame = Self.pass(10, &growth) { $0.speed = speed }
        let steps = Float(growth.tick) / 600
        #expect(abs(frame.force * steps - 1) < 0.02)
        #expect(abs(frame.stroke * steps - speed) < 0.02 * speed)
    }

    /// Fast threads nearly flash by themselves, so there one sees them more smoothly, under dimmer rings. A Speed
    /// below 1 changes neither.
    @Test func aHighSpeedCalmsWhatLightsUp() {
        func beat(_ speed: Float) -> MyceliumGrowth.Frame {
            var growth = MyceliumGrowth()
            return growth.advance(Self.uniforms { ($0.speed, $0.beatHit, $0.beat) = (speed, 1, 1) }, now: 0)
        }
        #expect(beat(1).waveLight[0] == 1 && beat(0.5).waveLight[0] == 1)
        #expect(beat(0.5).share == beat(1).share)
        #expect(abs(beat(3).waveLight[0] - 0.5) < 0.01)
        #expect(beat(3).share < 0.7 * beat(1).share)
    }

    /// Threads that turn around each other in a knot flash the most, so there a high Speed counts for less.
    @Test func inAKnotAHighSpeedCountsForLess() {
        func steps(_ speed: Float, _ build: Float) -> UInt32 {
            var growth = MyceliumGrowth()
            Self.pass(3, &growth) { ($0.speed, $0.build) = (speed, build) }
            let before = growth.tick
            Self.pass(2, &growth) { ($0.speed, $0.build) = (speed, build) }
            return growth.tick - before
        }
        #expect(steps(3, 0) >= 358)
        #expect(steps(3, 0.4) < 240)
        // Up to the usual Speed nothing is held back.
        #expect(steps(1, 0.4) == steps(1, 0) && steps(0.6, 0.4) == steps(0.6, 0))
    }

    // MARK: - Rings

    /// With a low Sensitivity the threads are dim, and rings that aren't would flash on them. With a high one all of them
    /// are bright, and what a ring adds to that flashed as well.
    @Test func sensitivityDimsTheRingsOnEitherSide() {
        func ring(_ sensitivity: Float) -> Float {
            var growth = MyceliumGrowth()
            let u = Self.uniforms { ($0.sensitivity, $0.beatHit, $0.beat) = (sensitivity, 1, 1) }
            return growth.advance(u, now: 0).waveLight[0]
        }
        #expect(ring(1) == 1 && ring(3) < 0.8 && ring(3) > 0.6)
        #expect(ring(0.2) < 0.65 && ring(0.2) > 0.4)
    }

    /// A long Reach makes broad sheets of the threads, and all of a sheet lights up. So do flat threads, over which the
    /// music would flash once more between two rings.
    @Test func whatLightsUpAllOverIsDimmer() {
        func beat(reach: Float = 1, relief: Float = 1) -> MyceliumGrowth.Frame {
            var growth = MyceliumGrowth()
            let u = Self.uniforms {
                ($0.beatHit, $0.beat) = (1, 1)
                $0[parameter: MyceliumVisualizer.Opt.reach] = reach
                $0[parameter: MyceliumVisualizer.Opt.relief] = relief
            }
            return growth.advance(u, now: 0)
        }
        for usual in [beat(), beat(reach: 0.5), beat(relief: 2)] {
            #expect(usual.waveLight[0] == 1 && usual.flow == 1)
        }
        let (broad, flat) = (beat(reach: 2), beat(relief: 0))
        #expect(broad.waveLight[0] < 0.75 && broad.waveLight[0] > 0.6 && broad.flow < 0.75)
        #expect(flat.waveLight[0] == 1 && flat.flow == 0.5)
    }

    /// On a first play a Drop is known some frames after its beat, whose ring is on its way by then. With the two beats
    /// before it, one more would be the fourth flash on the knot within a second. So in a fast song that ring gets the
    /// light of the Drop. In a slow one there is room for another. `length` is that of a beat in frames.
    @Test(arguments: [22, 26, 28, 30, 36, 41], [0.5, 1] as [Float])
    func aDropNeverHasTheFourthRingOfASecond(length: Int, pulse: Float) {
        var growth = MyceliumGrowth()
        Self.pass(4, &growth) { $0.build = 0.4 }
        let drop = 5 * length + 3
        var starts: [Int] = []
        var last = MyceliumGrowth.Frame()
        for frame in 0..<10 * length {
            let isLate = frame >= drop
            let u = Self.uniforms {
                ($0.beatHit, $0.beat) = frame % length == 0 ? (1, isLate ? 1 : pulse) : (0, 0)
                ($0.build, $0.beatStrength) = isLate ? (0, 1) : (0.4, pulse)
                $0.sinceDrop = isLate ? Float(frame - drop) / Float(length) + 0.1 : 1000
            }
            let now = growth.advance(u, now: 0)
            if now.waveAge[0] == 0 { starts.append(frame) }
            if frame == drop {
                let isFast = length < 33
                #expect(now.burst == 1 && now.ember == (isFast ? 1 : 0) && now.waveLight[0] > 1)
                #expect(now.waveAge[0] == (isFast ? last.waveAge[0] + 1 / 60 : 0))
                #expect(now.waveAge[1] > (isFast ? 0.3 : 0))
            }
            last = now
        }
        // Every beat has one, also right after the Drop.
        #expect(starts.count == (length < 33 ? 10 : 11))
        for (first, fourth) in zip(starts, starts.dropFirst(3)) { #expect(fourth - first >= 60) }
    }

    /// If its beat is long gone, a Drop has a ring of its own.
    @Test func aDropThatComesByItselfHasARing() {
        var growth = MyceliumGrowth()
        _ = growth.advance(Self.uniforms { ($0.beatHit, $0.beat) = (1, 1) }, now: 0)
        Self.pass(0.4, &growth)
        let drop = growth.advance(Self.uniforms { $0.sinceDrop = 0 }, now: 0)
        #expect(drop.waveAge[0] == 0 && drop.waveLight[0] > 1 && drop.waveLight[1] == 1 && drop.ember == 0)
    }

    /// They run on by the time. Where only the Hits lead, the Count waits for the next one, and a ring that
    /// waited with it would stand still in the picture.
    @Test(arguments: [1, 1.5])
    func theRingsRunOnWhileTheCountWaits(apart: Double) {
        var (growth, composer, follower) = (MyceliumGrowth(), FrameComposer(), SongFollower())
        var before = MyceliumGrowth.Frame()
        var (rings, time) = (0, 0.0)
        while time < 12 {
            time += 1.0 / 60
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * time.truncatingRemainder(dividingBy: apart)))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            composer.advance(
                snapshot: snapshot, moment: follower.moment, time: 0, dt: 1 / 60, reduceMotion: false,
                music: nil)
            let u = composer.uniforms(
                tuning: .defaults(for: MyceliumVisualizer.descriptor),
                descriptor: MyceliumVisualizer.descriptor,
                resolution: SIMD2(1920, 1200), sinceBuild: 1)
            let frame = growth.advance(u, now: 0)
            if u.beatHit > 0.5 {
                rings += 1
                #expect(frame.waveAge[0] == 0 && frame.waveLight[0] > 0)
            } else if before.waveAge[0] < MyceliumGrowth.lifetime - 0.05 {
                #expect(abs(frame.waveAge[0] - before.waveAge[0] - 1.0 / 60) < 1e-4)
            }
            before = frame
        }
        #expect(rings >= Int(12 / apart) - 2)
    }

    /// The newest comes first, and an old one is gone before it could be there twice.
    @Test func thereAreFourRingsAtMost() {
        var growth = MyceliumGrowth()
        for beat in 1...6 {
            let frame = growth.advance(Self.uniforms { ($0.beatHit, $0.beat) = (1, Float(beat) / 6) }, now: 0)
            #expect(frame.waveLight[0] == Float(beat) / 6)
            Self.pass(Pulse.distance, &growth)
        }
        let frame = Self.pass(0.02, &growth)
        for index in 1..<4 { #expect(frame.waveAge[index] > frame.waveAge[index - 1]) }
        let quiet = Self.pass(2, &growth)
        #expect(quiet.waveLight == SIMD4(repeating: 0))
        #expect(quiet.waveAge == SIMD4(repeating: MyceliumGrowth.gone))
    }

    /// The first pixels of a ring are there in the frame of its beat, and its area grows evenly.
    @Test func aRingCoversAsMuchInEveryMoment() throws {
        let ages: [Float] = [0, 0.1, 0.2, 0.3, 0.4]
        let radii = try SharedShader.answers(
            "float4(myceliumRun(x))", ages.map { (VizUniforms(), $0) },
            in: SharedShader.File("Mycelium.metal", "MyceliumFrame", [MyceliumGrowth.Frame()])
        ).map(\.x)
        #expect(radii[0] > 0.05)
        let areas = zip(radii.dropFirst(), radii).map { $0 * $0 - $1 * $1 }
        for area in areas { #expect(abs(area - areas[0]) < 1e-3) }
    }

    // MARK: - The song

    @Test func aBuildDrawsThemTogetherAndADropThrowsThem() {
        var growth = MyceliumGrowth()
        let before = Self.pass(2, &growth)
        #expect(before.gather < 0.01 && before.burst < 0.01)
        // On a first play it doesn't get to 1.
        let build = Self.pass(4, &growth) { $0.build = 0.4 }
        #expect(build.gather > 0.7)
        #expect(build.knot == 1 && build.whirl == 0 && build.heat == 0)
        // All of the light is in one place, so there the rings are dimmer.
        var other = growth
        let beat = other.advance(Self.uniforms { ($0.build, $0.beatHit, $0.beat) = (0.4, 1, 1) }, now: 0)
        #expect(beat.waveLight[0] < 0.8 && beat.waveLight[0] > 0.6)
        let drop = growth.advance(
            Self.uniforms { ($0.sinceDrop, $0.beatHit, $0.beat) = (0.07, 1, 1) }, now: 0)
        #expect(drop.burst == 1)
        // One ring for the Drop and its beat, brighter than any other
        #expect(drop.waveLight[0] > 1 && drop.waveLight[1] == 0)
        // Many that begin now begin at the heart, so something new grows there.
        #expect(drop.reborn > 2 * before.reborn)
        let after = Self.pass(0.5, &growth) { $0.sinceDrop = 1 }
        #expect(after.gather < 0.01 && after.burst > 0.1 && after.burst < 0.3)
        let later = Self.pass(20, &growth) { $0.sinceDrop = 40 }
        #expect(abs(later.reborn - before.reborn) < 0.01 && later.burst < 1e-6)
    }

    /// With a map everybody knows when the Drop comes. Then the knot is tighter, turns, and winds up over the last
    /// four beats, while its heart gets hot and the rings get dimmer.
    @Test func whatIsKnownAheadWindsUp() {
        var growth = MyceliumGrowth()
        let first = Self.pass(4, &growth) { $0.build = 0.4 }
        let build = Self.pass(4, &growth) { ($0.build, $0.toDrop) = (1, 8) }
        #expect(build.gather > first.gather + 0.3)
        #expect(build.whirl > 0 && build.knot == 1 && build.heat == 0)
        let two = Self.pass(0.5, &growth) { ($0.build, $0.toDrop) = (1, 2) }
        let last = Self.pass(0.5, &growth) { ($0.build, $0.toDrop, $0.beatHit, $0.beat) = (1, 0.1, 1, 1) }
        #expect(two.knot < 0.9 && last.knot < 0.6 * two.knot)
        #expect(last.gather > two.gather && last.whirl > 2 * two.whirl && last.heat > 2 * two.heat)
        #expect(last.waveLight[0] < 0.7)
        // The other way in the next Section, and not at all with Reduce Motion
        #expect(Self.pass(1, &growth) { ($0.build, $0.toDrop, $0.section) = (1, 2, 1) }.whirl < 0)
        #expect(
            abs(Self.pass(1, &growth) { ($0.build, $0.toDrop, $0.reduceMotion) = (1, 2, 1) }.whirl) < 1e-5)
        // And it is let go at once.
        _ = growth.advance(Self.uniforms { $0.sinceDrop = 0 }, now: 0)
        let after = Self.pass(0.3, &growth) { $0.sinceDrop = 0.6 }
        #expect(after.gather < 0.01 && after.knot > 0.95)
        // With Reduce Motion the Drop is too weak to open a small knot again, so it stays large.
        let calm = Self.pass(4, &growth) { ($0.build, $0.toDrop, $0.reduceMotion) = (1, 0.5, 1) }
        #expect(calm.gather > 1 && calm.knot > 1.5)
    }

    /// What the last test asked for, in the shader: everything is carried toward the heart, faster where the knot is
    /// smaller, and around it. In a small window it stays larger, because threads are as thick there.
    @Test func theKnotIsWhereTheShaderCarriesThem() throws {
        var (loose, tight) = (MyceliumGrowth.Frame(), MyceliumGrowth.Frame())
        (loose.gather, tight.gather, tight.knot, tight.whirl) = (1, 1, 0.4, 0.01)
        let file = SharedShader.File("Mycelium.metal", "MyceliumFrame", [loose, tight])
        let ask =
            "float4(myceliumPull(float2(x, 0.0), f, float2(1536.0, 960.0)), myceliumKnot(f, float2(1536.0, 960.0)), "
            + "myceliumKnot(f, float2(560.0, 560.0)))"
        let pulls = try SharedShader.answers(
            ask, [0.01, 0.01, 0.2, 0.2].map { (VizUniforms(), $0) }, in: file)
        #expect(pulls[0].x == 0 && pulls[0].y == 0)
        #expect(pulls[2].x < 0 && pulls[2].y == 0)
        #expect(pulls[3].x < 2 * pulls[2].x && pulls[3].y > 0)
        #expect(pulls[2].z == 1 && abs(pulls[3].z - 0.44) < 0.001 && pulls[3].w > 0.8)
    }

    /// With Reduce Motion, when macOS is to dim flashing lights and while the clock isn't sure, a Drop hardly lights
    /// anything up.
    @Test(arguments: [false, true])
    func aDropIsAsBrightAsABeatMayBe(isFast: Bool) {
        var growth = MyceliumGrowth()
        Self.pass(1, &growth)
        for _ in 0..<(isFast ? 3 : 0) {
            Self.pass(0.35, &growth)
            _ = growth.advance(
                Self.uniforms { ($0.beatHit, $0.beat, $0.reduceMotion) = (1, 0.25, 1) }, now: 0)
        }
        let drop = growth.advance(
            Self.uniforms { ($0.sinceDrop, $0.beatStrength, $0.reduceMotion) = (0, 0.25, 1) }, now: 0)
        #expect(drop.waveLight[0] > 0 && drop.waveLight[0] <= 0.3)
        #expect(isFast ? drop.ember > 0 && drop.ember <= 0.25 : drop.ember == 0)
    }

    /// It is one Drop until `sinceDrop` begins again. With a map it can go back a little, when somebody finds out
    /// where in the song it is.
    @Test func aDropComesOnce() {
        var growth = MyceliumGrowth()
        var bursts = 0
        for beat in 0..<200 {
            let since = Float(beat % 100) * 0.03 + 0.05 - (beat % 7 == 3 ? 0.05 : 0)
            if growth.advance(Self.uniforms { $0.sinceDrop = since }, now: 0).burst == 1 { bursts += 1 }
        }
        #expect(bursts == 2)
    }

    /// Four bars later they grow another way, and in another Section the picture is lit from elsewhere, runs together
    /// somewhere else and has its clearings in other places.
    @Test func everyFourBarsTheyGrowAnotherWay() {
        var growth = MyceliumGrowth()
        let bars = (0..<4).map { four in Self.pass(6, &growth) { $0.bar = Float(4 * four) } }
        for (index, frame) in bars.enumerated() {
            for other in bars[..<index] {
                #expect(distance(frame.lean, other.lean) + distance(frame.slant, other.slant) > 0.05)
            }
        }
        let sections = (0..<4).map { section in Self.pass(15, &growth) { $0.section = Float(section) } }
        for (index, frame) in sections.enumerated() {
            for other in sections[..<index] {
                #expect(distance(frame.heart, other.heart) > 0.05)
                #expect(distance(frame.light, other.light) > 0.3)
                #expect(distance(frame.clearing, other.clearing) > 5)
            }
        }
    }

    /// Each colony is fed by its own third.
    @Test(arguments: 0..<3)
    func eachIsFedByItsThird(colony: Int) {
        var growth = MyceliumGrowth()
        let all = Self.pass(3, &growth).feed
        let without = Self.pass(3, &growth) {
            switch colony {
            case 0: $0.bass = 0
            case 1: $0.mid = 0
            default: $0.treble = 0
            }
        }.feed
        for other in 0..<3 {
            #expect(other == colony ? without[other] < 0.01 : abs(without[other] - all[other]) < 0.01)
        }
    }

    /// In a quiet song fewer of them are awake, and Sensitivity neither overfeeds them nor makes them jump.
    @Test func aQuietSongHasFewerThreads() {
        var growth = MyceliumGrowth()
        let loud = Self.pass(6, &growth)
        let quiet = Self.pass(6, &growth) { ($0.energy, $0.level) = (0.1, 0.2) }
        #expect(quiet.awake < 0.7 * loud.awake && quiet.glow < 0.5 * loud.glow)
        let sensitive = Self.pass(3, &growth) { $0.sensitivity = 3 }
        #expect(sensitive.feed.max() <= 1 && sensitive.feed.min() > loud.feed.min())
    }

    /// Without music they live on, all of them as well as the others.
    @Test func inSilenceTheyAreFedALittle() {
        var growth = MyceliumGrowth()
        Self.pass(2, &growth)
        let quiet = Self.pass(6, &growth) {
            ($0.bass, $0.mid, $0.treble, $0.level, $0.energy) = (0, 0, 0, 0, 0)
        }
        #expect(quiet.feed.min() > 0.2 && quiet.feed.max() - quiet.feed.min() < 0.01)
        #expect(quiet.awake > 0.4)
    }

    /// Relief is the one that the shader reads by itself.
    @Test func theOptionsAreWhereTheirSlotsSay() {
        func grown(_ slot: Int, _ value: Float) -> MyceliumGrowth.Frame {
            var growth = MyceliumGrowth()
            return growth.advance(Self.uniforms { $0[parameter: slot] = value }, now: 0.75)
        }
        #expect(grown(MyceliumVisualizer.Opt.colonies, 0).colonies == 1)
        #expect(grown(MyceliumVisualizer.Opt.colonies, 2).colonies == 3)
        #expect(grown(MyceliumVisualizer.Opt.reach, 2).reach == 2 * MyceliumGrowth.Frame().reach)
        #expect(grown(MyceliumVisualizer.Opt.wander, 1.5).wander == 1.5)
        // What wanders more keeps less to the way out.
        #expect(
            grown(MyceliumVisualizer.Opt.wander, 2).lean.x < grown(MyceliumVisualizer.Opt.wander, 0).lean.x)
        // Not an Option, but it has to get through as well.
        #expect(grown(MyceliumVisualizer.Opt.relief, 0).now == 0.75)
    }

    /// The heart stays where it is, and a Drop throws them less far.
    @Test func withReduceMotionLessMoves() {
        var growth = MyceliumGrowth()
        let calm = Self.pass(10, &growth) { ($0.reduceMotion, $0.section) = (1, 1) }
        #expect(calm.calm == 1)
        #expect(calm.heart == MyceliumGrowth.places[0])
        let drop = growth.advance(Self.uniforms { ($0.reduceMotion, $0.sinceDrop) = (1, 0) }, now: 0)
        #expect(drop.burst < 0.5)
    }

    /// Somebody may leave it on for days.
    @Test(arguments: [0, 40_000, 5_000_000, 100_000_000, UInt32.max - 1])
    func theClearingsNeitherJumpNorDriftAway(tick: UInt32) {
        let (now, next) = (MyceliumGrowth.clearing(3, tick), MyceliumGrowth.clearing(3, tick + 1))
        #expect(distance(now, next) < 0.001)
        #expect(abs(now.y) <= 12)
        #expect(MyceliumGrowth.clearing(100_003, tick).x < 250)
    }

    // MARK: - The clearings

    /// The CPU asks the noise how high it is on the canvas, and the shader compares its own with that.
    @Test func theNoiseIsTheSameOnBothSides() throws {
        let numbers = (0..<200).map { Float($0) * 1.137 - 40 }
        let answers = try SharedShader.answers(
            "float4(myceliumNoise(float2(x, 3.0 - 0.37 * x)))", numbers.map { (VizUniforms(), $0) },
            in: SharedShader.File("Mycelium.metal", "MyceliumFrame", [MyceliumGrowth.Frame()]))
        for (x, answer) in zip(numbers, answers) {
            #expect(abs(MyceliumGrowth.noise(SIMD2(x, 3 - 0.37 * x)) - answer.x) < 1e-3)
        }
        let heights = answers.map(\.x)
        #expect(heights.min()! < 0.15 && heights.max()! > 0.85)
    }

    /// Whichever clearings a canvas gets, wherever the heart is and however wide it is, both thin colonies have room
    /// on it, and there is a place for the eye to rest.
    @Test(arguments: MyceliumVisualizer.nets)
    func everyClearingLeavesRoomForBoth(net: UInt32) {
        for section in 0..<4 {
            for (width, height) in [(480, 480), (1920, 1200), (3840, 1080)] as [(Float, Float)] {
                var growth = MyceliumGrowth(net: net)
                let frame = Self.pass(15, &growth, dt: 0.1) {
                    ($0.section, $0.resolution) = (Float(section), SIMD2(width, height))
                }
                /// How much of the canvas a colony grows on. The shader has the same two lines.
                func room(_ aside: SIMD2<Float>, _ from: Float, _ to: Float) -> Float {
                    var sum: Float = 0
                    for y in 0..<30 {
                        for x in 0..<48 {
                            let q =
                                (SIMD2(Float(x) + 0.5, Float(y) + 0.5) / SIMD2(48, 30) - frame.heart)
                                * SIMD2(width / height, 1)
                            sum += simd_smoothstep(from, to, MyceliumGrowth.noise(2.3 * q + aside))
                        }
                    }
                    return sum / (48 * 30)
                }
                let middle = room(frame.clearing, frame.edges.x, frame.edges.y)
                let treble = room(
                    SIMD2(frame.clearing.y, frame.clearing.x) + 31, frame.edges.z, frame.edges.w)
                #expect(middle > 0.6 && middle < 0.9, "\(section) \(width) \(middle)")
                #expect(treble > 0.35 && treble < 0.65, "\(section) \(width) \(treble)")
            }
        }
    }

    // MARK: - The field

    @Test(arguments: [
        (2880, 1800), (5120, 2880), (1920, 1200), (480, 480), (320, 200), (3840, 1080), (5120, 1440),
        (800, 1400),
        (200, 2000), (1, 1),
    ])
    func theFieldFitsTheCanvas(width: Int, height: Int) {
        let field = MyceliumVisualizer.field(width, height)
        #expect(field.width * field.height <= MyceliumVisualizer.mostTexels)
        #expect(field.height <= MyceliumVisualizer.fieldHeights.upperBound)
        #expect(field.width % 16 == 0 && field.height % 8 == 0)
        // As wide as the canvas, but for the steps it goes in
        let (wanted, aspect) = (Double(width) / Double(height), Double(field.width) / Double(field.height))
        #expect(abs(aspect / wanted - 1) < 0.17)
        #expect(MyceliumVisualizer.tips(for: field) > 0)
    }

    /// On a large canvas the field is two thirds of it, or less.
    @Test func theFieldIsSmallerThanALargeCanvas() {
        #expect(MyceliumVisualizer.field(2880, 1800).width * 3 <= 2880 * 2)
        #expect(MyceliumVisualizer.field(5120, 2880).width * 5 <= 5120 * 2)
    }

    // MARK: - The picture

    /// Draws one on canvases of any size and says what is on them.
    private struct Stage {
        let context: MetalRenderContext
        let music: MusicTextures
        let visualizer: any Visualizer

        init(_ width: Int, _ height: Int, net: UInt32? = nil) throws {
            context = try #require(MetalRenderContext.shared)
            music = try MusicTextures(device: context.device)
            let pipelines = try MyceliumVisualizer.Pipelines(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer =
                if let net {
                    try pipelines.prepare(net: net, device: context.device, width: width, height: height)
                } else { try pipelines.prepare(device: context.device, width: width, height: height) }
        }

        /// The canvas after a frame.
        @discardableResult func draw(
            _ width: Int, _ height: Int, _ uniforms: VizUniforms
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: descriptor))
            let commands = try #require(context.queue.makeCommandBuffer())
            var u = uniforms
            (u.palette, u.resolution) = (Float(Palettes.own), SIMD2(Float(width), Float(height)))
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: u,
                    snapshot: AudioSnapshot(),
                    music: music))
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            return canvas
        }

        /// How bright the green is at each of 480 × 300 places on the canvas after a frame, 0...1.
        func picture(_ width: Int, _ height: Int, _ uniforms: VizUniforms) throws -> [Float] {
            try colors(width, height, uniforms).map(\.y)
        }

        /// The color at each of those places.
        func colors(_ width: Int, _ height: Int, _ uniforms: VizUniforms) throws -> [SIMD3<Float>] {
            let canvas = try draw(width, height, uniforms)
            var row = [UInt8](repeating: 0, count: width * 4)
            var picture: [SIMD3<Float>] = []
            for y in 0..<300 {
                let region = MTLRegionMake2D(0, (2 * y + 1) * height / 600, width, 1)
                canvas.getBytes(&row, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
                for x in 0..<480 {
                    let at = (2 * x + 1) * width / 960 * 4
                    picture.append(SIMD3(Float(row[at + 2]), Float(row[at + 1]), Float(row[at])) / 255)
                }
            }
            return picture
        }
    }

    /// In the first frame there are threads in every part of the canvas. The bare ground alone is never as bright as
    /// they are.
    @Test func itBeginsGrown() throws {
        let picture = try Stage(480, 300).picture(480, 300, Self.uniforms(dt: 0))
        var threads = [Int](repeating: 0, count: 24)
        for (index, light) in picture.enumerated() where light > 0.15 {
            threads[index / 480 / 75 * 6 + index % 480 / 80] += 1
        }
        // Of the 6000 places in each part
        #expect(threads.allSatisfy { $0 > 12 }, "\(threads)")
        #expect(threads.reduce(0, +) / 24 > 200 && threads.reduce(0, +) / 24 < 3000, "\(threads)")
    }

    /// Its threads are still the same ones when the canvas gets another size, which happens on every frame while
    /// somebody drags the window's corner. A larger field has more tips, and those don't draw threads of their own
    /// where there were none.
    @Test func itStaysWhenTheCanvasChanges() throws {
        let stage = try Stage(480, 300)
        for _ in 0..<150 { try stage.draw(480, 300, Self.uniforms()) }
        let before = try stage.picture(480, 300, Self.uniforms())
        /// How many of the places with a thread are nowhere near one from before, and the other way round.
        func changed(_ after: [Float]) -> (new: Float, gone: Float) {
            func alone(_ some: [Float], _ others: [Float]) -> Float {
                var (threads, alone) = (0, 0)
                for y in 4..<296 {
                    for x in 4..<476 where some[y * 480 + x] > 0.2 {
                        threads += 1
                        let isNear = (-4...4).contains { dy in
                            others[((y + dy) * 480 + x - 4)...((y + dy) * 480 + x + 4)].contains { $0 > 0.1 }
                        }
                        if !isNear { alone += 1 }
                    }
                }
                return Float(alone) / Float(max(threads, 1))
            }
            return (alone(after, before), alone(before, after))
        }
        let first = changed(try stage.picture(1536, 960, Self.uniforms()))
        for _ in 0..<14 { try stage.draw(1536, 960, Self.uniforms()) }
        let later = changed(try stage.picture(1536, 960, Self.uniforms()))
        #expect(first.new < 0.005 && first.gone < 0.005, "\(first)")
        #expect(later.new < 0.03 && later.gone < 0.03, "\(later)")
    }

    /// Nothing drives them in silence. The tips smell a picture at half the size, and when that was half a texel off,
    /// all threads crept toward the lower right. Then what was there before fits better there than on the other side.
    @Test func theyDoNotCreepToOneSide() throws {
        let stage = try Stage(480, 300, net: 1)
        let quiet = Self.uniforms { ($0.bass, $0.mid, $0.treble, $0.level, $0.energy) = (0, 0, 0, 0, 0) }
        for _ in 0..<30 { try stage.draw(480, 300, quiet) }
        let before = try stage.picture(480, 300, quiet)
        for _ in 0..<30 { try stage.draw(480, 300, quiet) }
        let after = try stage.picture(480, 300, quiet)
        /// How much is different when the picture from before is moved by so many pixels.
        func off(_ dx: Int, _ dy: Int) -> Float {
            var sum: Float = 0
            for y in 20..<280 {
                for x in 20..<460 { sum += abs(after[y * 480 + x] - before[(y - dy) * 480 + x - dx]) }
            }
            return sum
        }
        #expect(abs(off(1, 1) / off(-1, -1) - 1) < 0.08)
        #expect(abs(off(1, -1) / off(-1, 1) - 1) < 0.08)
    }

    /// Where the canvas asks for it, it is another one each time. Tests and `make visualizers` always get the same.
    @Test func everyNetIsAnother() throws {
        let u = Self.uniforms(dt: 0)
        let first = try Stage(480, 300).picture(480, 300, u)
        #expect(try Stage(480, 300, net: 0).picture(480, 300, u) == first)
        // This one has the same clearings, so what is different are the threads.
        let other = try Stage(480, 300, net: 16).picture(480, 300, u)
        let changed = zip(first, other).count { abs($0 - $1) > 0.1 }
        #expect(changed > 10_000)
        #expect(MyceliumGrowth(net: 16).frame.clearing == MyceliumGrowth().frame.clearing)
        // The canvas gets one of those that have been measured, and no two of them have the same clearings.
        let clearings = MyceliumVisualizer.nets.map { MyceliumGrowth(net: $0).frame.clearing.x }
        #expect(clearings.count == 16 && Set(clearings).count == clearings.count)
    }

    // MARK: - What one gets to see

    /// How many of the 480 × 300 places have a thread, among those that are so far from a heart in the middle, in
    /// heights of the canvas.
    private static func threads(_ picture: [SIMD3<Float>], _ away: ClosedRange<Float>) -> Float {
        var (threads, places) = (0, 0)
        for (index, color) in picture.enumerated() {
            let q = SIMD2(Float(index % 480) - 239.5, Float(index / 480) - 149.5) / 300
            guard away.contains(length(q)) else { continue }
            places += 1
            if color.max() > 0.25 { threads += 1 }
        }
        return Float(threads) / Float(places)
    }

    /// A Build leaves nearly nothing far out. Two thirds of a second after the Drop there is nearly nothing at the
    /// heart, and threads are as far out as the edges of the canvas, also when all of them have to come out of the
    /// coil that a map winds up.
    @Test(arguments: [false, true])
    func aBuildClearsTheEdgesAndADropTheMiddle(hasMap: Bool) throws {
        let stage = try Stage(1536, 960)
        /// The last of so many frames. `change` is told how many of them are left.
        func draw(
            _ frames: Int, _ change: (inout VizUniforms, Float) -> Void = { _, _ in }
        ) throws -> [SIMD3<Float>] {
            var picture: [SIMD3<Float>] = []
            for left in (0..<frames).reversed() {
                let u = Self.uniforms { change(&$0, Float(left)) }
                if left > 0 { try stage.draw(1536, 960, u) } else { picture = try stage.colors(1536, 960, u) }
            }
            return picture
        }
        let before = try draw(10)
        let build = try draw(180) { ($0.build, $0.toDrop) = hasMap ? (1, $1 / 30) : (0.4, 1000) }
        #expect(Self.threads(build, 0.55...0.9) < 0.15 * Self.threads(before, 0.55...0.9))
        #expect(Self.threads(build, 0...0.12) > 0.4)
        let drop = try draw(40) { $0.sinceDrop = (39 - $1) / 30 }
        #expect(Self.threads(drop, 0...0.12) < 0.08)
        #expect(Self.threads(drop, 0.55...0.9) > 0.45 * Self.threads(before, 0.55...0.9))
    }

    /// What is drawn together takes its trail along. When that stayed behind, the threads starved in crumbs.
    @Test func theTrailIsCarriedAlong() throws {
        let context = try #require(MetalRenderContext.shared)
        let spread = try makeComputePipeline(
            device: context.device, library: context.library, function: "myceliumSpread")
        let (width, height) = (160, 100)
        func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            (descriptor.usage, descriptor.storageMode) = ([.shaderRead, .shaderWrite], .shared)
            return try #require(context.device.makeTexture(descriptor: descriptor))
        }
        let (old, new) = (try texture(width, height, .rgba32Float), try texture(width, height, .rgba32Float))
        var trail = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: width * height)
        let start = SIMD2<Float>(120, 50)
        trail[Int(start.y) * width + Int(start.x)] = SIMD4(1, 1, 1, 0)
        let all = MTLRegionMake2D(0, 0, width, height)
        old.replace(region: all, mipmapLevel: 0, withBytes: trail, bytesPerRow: width * 16)
        let marks = try #require(context.device.makeBuffer(length: width * height * 12))
        memset(marks.contents(), 0, marks.length)
        var frame = MyceliumGrowth.Frame()
        (frame.gather, frame.whirl) = (1, 0.1)
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setBuffer(marks, offset: 0, index: 0)
        encoder.setBytes(of: frame, index: 1)
        encoder.setTextures(
            [old, new, try texture(width / 2, height / 2, .rg11b10Float)], range: 0..<3)
        encoder.dispatch(spread, width: width, height: height)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        new.getBytes(&trail, bytesPerRow: width * 16, from: all, mipmapLevel: 0)
        var (sum, middle) = (Float(0), SIMD2<Float>(repeating: 0))
        for (index, value) in trail.enumerated() {
            sum += value.x
            middle += value.x * SIMD2(Float(index % width), Float(index / width))
        }
        let moved = middle / sum - start
        // 0.42 heights to the right of the heart, on 94 of a hundred parts of the field
        let q = (120.5 / 160 - 0.5) / 0.94 * 1.6
        let pull = try SharedShader.answers(
            "float4(myceliumPull(float2(x, 0.0), f, float2(160.0, 100.0)), 0.0, 0.0)",
            [(VizUniforms(), Float(q))], in: SharedShader.File("Mycelium.metal", "MyceliumFrame", [frame]))[0]
        #expect(pull.x < -1 && pull.y > 1)
        #expect(distance(moved, SIMD2(pull.x, pull.y)) < 0.35, "\(moved) \(pull)")
    }

    /// A ring makes the threads brighter that it runs over, and pushes them. With Reduce Motion it only makes them
    /// brighter.
    @Test func aRingLightsThemUpAndPushesThem() throws {
        /// The light at the ring, and how much of the picture is elsewhere when it has gone, against no ring.
        func ring(_ calm: Float) throws -> (light: Float, moved: Float) {
            func run(_ beat: Float) throws -> (at: [SIMD3<Float>], after: [SIMD3<Float>]) {
                let stage = try Stage(480, 300)
                func u(_ hit: Float) -> VizUniforms {
                    Self.uniforms { ($0.reduceMotion, $0.beatHit, $0.beat) = (calm, hit, hit) }
                }
                for _ in 0..<5 { try stage.draw(480, 300, u(0)) }
                try stage.draw(480, 300, u(beat))
                for _ in 0..<5 { try stage.draw(480, 300, u(0)) }
                let at = try stage.colors(480, 300, u(0))
                for _ in 0..<16 { try stage.draw(480, 300, u(0)) }
                return (at, try stage.colors(480, 300, u(0)))
            }
            let (with, without) = (try run(1), try run(0))
            // After a tenth of a second
            let near = (0..<480 * 300).filter { index in
                let q = SIMD2(Float(index % 480) - 239.5, Float(index / 480) - 149.5) / 300
                return abs(length(q) - 0.5) < 0.05
            }
            func light(_ picture: [SIMD3<Float>]) -> Float { near.reduce(0) { $0 + picture[$1].sum() } }
            let threads = without.after.indices.filter { without.after[$0].max() > 0.25 }
            let gone = threads.count { with.after[$0].max() < 0.12 }
            return (light(with.at) / light(without.at), Float(gone) / Float(threads.count))
        }
        let (calm, moving) = (try ring(1), try ring(0))
        #expect(calm.light > 1.3 && moving.light > 1.3)
        #expect(calm.moved < 0.5 * moving.moved, "\(calm) \(moving)")
    }

    /// In a fast song, what a Drop throws out of a knot glows on its way. The knot itself doesn't, because the ring of
    /// the same beat has just run over it.
    @Test func whatADropThrowsOutGlows() throws {
        /// The picture a quarter of a second after a Drop of this strength, when no ring is near any more.
        func drop(_ strength: Float) throws -> [SIMD3<Float>] {
            let stage = try Stage(480, 300)
            // Three beats, of which the last one has just been
            for frame in 0..<155 {
                let isBeat = [100, 126, 152].contains(frame)
                let u = Self.uniforms {
                    ($0.build, $0.beatHit, $0.beat) = (0.4, isBeat ? 1 : 0, isBeat ? 1 : 0)
                }
                try stage.draw(480, 300, u)
            }
            let after = Self.uniforms { ($0.sinceDrop, $0.beatStrength) = (0.1, strength) }
            for _ in 0..<15 { try stage.draw(480, 300, after) }
            return try stage.colors(480, 300, after)
        }
        let (strong, weak) = (try drop(1), try drop(0))
        /// How much more light the threads have that are so far from the heart.
        func more(_ away: ClosedRange<Float>) -> Float {
            let threads = weak.indices.filter { index in
                let q = SIMD2(Float(index % 480) - 239.5, Float(index / 480) - 149.5) / 300
                return away.contains(length(q)) && weak[index].max() > 0.25
            }
            return threads.reduce(0) { $0 + strong[$1].sum() } / threads.reduce(0) { $0 + weak[$1].sum() }
        }
        let (thrown, knot) = (more(0.40...0.60), more(0...0.15))
        #expect(thrown > 1.3 && abs(knot - 1) < 0.15, "\(thrown) \(knot)")
    }

    /// Each third of the spectrum feeds the threads of its own color.
    @Test(arguments: 0..<3)
    func eachThirdHasItsColor(colony: Int) throws {
        /// How much of the picture has the color of this colony: orange, cyan or violet.
        func share(_ thirds: SIMD3<Float>) throws -> Float {
            let stage = try Stage(480, 300)
            let u = Self.uniforms { ($0.bass, $0.mid, $0.treble) = (thirds.x, thirds.y, thirds.z) }
            for _ in 0..<120 { try stage.draw(480, 300, u) }
            let picture = try stage.colors(480, 300, u)
            let own = picture.count { color in
                guard color.max() > 0.25 else { return false }
                return switch colony {
                case 0: color.x > 1.3 * color.z
                case 1: color.y > 1.3 * color.x
                default: color.z > 1.3 * color.y && color.x > color.y
                }
            }
            return Float(own) / Float(picture.count)
        }
        var (only, others) = (SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 0.7))
        (only[colony], others[colony]) = (0.7, 0)
        let (with, without) = (try share(only), try share(others))
        #expect(with > 2 * without, "\(with) \(without)")
    }

    /// Relief is how round they are: with it the side toward the light is the brighter one.
    @Test func reliefIsWhatTheLightFallsOn() throws {
        /// How bright threads are at the edge that faces the light, against the other edge.
        func lit(_ relief: Float) throws -> Float {
            let u = Self.uniforms { $0[parameter: MyceliumVisualizer.Opt.relief] = relief }
            let stage = try Stage(480, 300)
            for _ in 0..<10 { try stage.draw(960, 600, u) }
            let picture = try stage.picture(960, 600, u)
            let (toward, from) = (MyceliumGrowth.toward(MyceliumGrowth.lights[0]), picture)
            let step = (x: Int((2 * toward.x).rounded()), y: Int((2 * toward.y).rounded()))
            var (bright, dark) = (SIMD2<Float>(repeating: 0), SIMD2<Float>(repeating: 0))
            for y in 4..<296 {
                for x in 4..<476 where from[y * 480 + x] > 0.12 {
                    let light = from[y * 480 + x]
                    if from[(y + step.y) * 480 + x + step.x] < 0.08 { bright += SIMD2(light, 1) }
                    if from[(y - step.y) * 480 + x - step.x] < 0.08 { dark += SIMD2(light, 1) }
                }
            }
            return bright.x / bright.y / (dark.x / dark.y)
        }
        let (flat, usual, high) = (try lit(0), try lit(1), try lit(2))
        #expect(flat < 1 && usual > flat + 0.2 && high > flat + 0.2, "\(flat) \(usual) \(high)")
    }

    /// Where a Palette has no colors, the middle ones are black glass, or nobody could tell the colonies apart.
    @Test func withoutColorsTheMiddleOnesAreGlass() throws {
        let palettes = ["Own", "Mono", "Prism", "Ember"].map { Palettes.names.firstIndex(of: $0)! }
        let answers = try SharedShader.answers(
            "float4(myceliumDye(u, MyceliumDye{float3(0.0), float3(0.0), float3(0.0), 0.0}, 0.5, 0.6, 1.0).glass)",
            palettes.map { palette in
                var u = VizUniforms()
                u.palette = Float(palette)
                return (u, 0)
            }, in: SharedShader.File("Mycelium.metal", "MyceliumFrame", [MyceliumGrowth.Frame()])
        ).map(\.x)
        #expect(answers == [0, 1, 0, 0])
    }
}
