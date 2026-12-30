import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Nebula that has a memory: which part of the cloud is there, what falls together and what a
/// Drop blows clear, and how the light of the beats gets around. And for the structs that it hands to the shaders.
@MainActor @Suite(.takesTurns)
struct StarNurseryTests {

    /// A cloud as the app has it: frame by frame, with the uniforms that `FrameComposer` makes. The next part is
    /// there two seconds after the last one was needed, unless `makes` says otherwise.
    private struct Sky {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var swirl = 1.0
        var isCalm = false
        var level: Float = 0.6
        /// The beat with a Drop on it. A Song Map knows of it, unless it is a first play.
        var drop: Double?
        var isFirstPlay = false
        /// Without one, how far the song says that it is with a Build.
        var build = 0.0
        var makes = true

        private(set) var u = VizUniforms()
        private(set) var frame = StarNursery.Frame()
        private(set) var nursery = StarNursery()
        private(set) var time = 0.0
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var sinceOther = 0.0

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
            moment.build = build
            if let drop {
                let left = drop - moment.beats
                moment.toDrop = left > 0 && !isFirstPlay ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                moment.build = left > 0 ? max(1 - left / 16, 0) : 0
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time + dt, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        mutating func run(seconds: Double, _ dt: Double = 1.0 / 64) {
            for _ in 0..<Int((seconds / dt).rounded()) { go(dt) }
        }

        private mutating func draw(_ dt: Double) {
            time += dt
            sinceOther += dt
            if makes, sinceOther > 2, !nursery.isCrossing { nursery.hasNext = true }
            var snapshot = AudioSnapshot()
            snapshot.bands = snapshot.bands.map { _ in level }
            (snapshot.level, snapshot.bass, snapshot.mid) = (level, level, level)
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: NebulaVisualizer.descriptor)
            tuning.speed = speed
            tuning.options["swirl"] = swirl
            u = composer.uniforms(
                tuning: tuning, descriptor: NebulaVisualizer.descriptor, resolution: SIMD2(1920, 1200),
                sinceBuild: 1)
            let here = nursery.here
            frame = nursery.advance(u, bands: snapshot.bands)
            if nursery.here != here { sinceOther = 0 }
        }
    }

    // MARK: - What the shaders get

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size of the
    /// frame is checked on the other side as well, by a `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<StarNursery.Frame>.stride == 400)
        try check(StarNursery.Frame(), "NebulaFrame", leaving: [])
        try check(NebulaVisualizer.Part(), "NebulaPart", leaving: ["padding"])
    }

    private func check<Value: BitwiseCopyable>(
        _ empty: Value, _ type: String, leaving: Set<String>
    ) throws {
        var value = empty
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
            .filter { !leaving.contains($0.0) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Nebula.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    /// Everything that Nebula.metal has a number of its own for.
    @Test func theShaderHasTheSameNumbers() throws {
        func ask(_ expression: String) throws -> SIMD4<Float> {
            try SharedShader.answers(
                expression, [(VizUniforms(), 0)],
                in: SharedShader.File("Nebula.metal", "NebulaFrame", [StarNursery.Frame()]))[0]
        }
        typealias Opt = NebulaVisualizer.Opt
        #expect(
            try ask("float4(kNebulaGlow, kNebulaStars, kNebulaField, kNebulaLens)")
                == SIMD4(Float(Opt.glow), Float(Opt.stars), Float(NebulaVisualizer.field), StarNursery.lens))
        #expect(try ask("float4(kNebulaDensity)").x == Float(Opt.density))
        // A part without colors would be drawn in those of another one.
        let others = try ask("float4(sizeof(kNebulaOwn) / sizeof(NebulaMix), kNebulaYoung, 0.0, 0.0)")
        #expect(others.x == Float(StarNursery.sites.count) && others.y == Float(NebulaVisualizer.young))
        // The volume goes on for longer than anything that is seen in it.
        let depth = try ask("float4(kNebulaNear * exp(kNebulaDeep), kNebulaFar, kNebulaHigh, 0.0)")
        #expect(abs(depth.x - depth.y) < 1e-3 && depth.z > 1.15)
    }

    /// Every part has four stars, and the first of them has the light. All of them are where the camera looks.
    @Test func everyPartHasItsStars() {
        for (index, stars) in StarNursery.sites.enumerated() {
            #expect(stars.count == 4 && stars[0].w == 1, "\(index)")
            for star in stars {
                #expect((2...3.5).contains(star.z))
                #expect(abs(star.y) * StarNursery.lens / star.z < 1, "\(index) at \(star)")
                #expect(abs(star.x) * StarNursery.lens / star.z < 1.6, "\(index) at \(star)")
            }
            for star in stars.dropFirst() { #expect((0.01...0.15).contains(star.w)) }
        }
    }

    /// Where a voxel is, and which voxel is there.
    @Test func aPlaceInTheVolumeIsWhereItsVoxelIs() throws {
        let answers = try SharedShader.answers(
            "float4(nebulaVoxel(nebulaPlace(float3(x, 0.8 - 0.6 * x, 0.3 + 0.5 * x), 2.0), 2.0), x)",
            [0.05, 0.3, 0.5, 0.95].map { (VizUniforms(), $0) },
            in: SharedShader.File("Nebula.metal", "NebulaFrame", [StarNursery.Frame()]))
        for answer in answers {
            let x = answer.w
            #expect(simd_distance(answer, SIMD4(x, 0.8 - 0.6 * x, 0.3 + 0.5 * x, x)) < 1e-4)
        }
    }

    /// What falls together comes from further out, and the middle gets a few times as dense and no more, or it would be
    /// a point with rays around it. Nothing that was apart ends up in the same place.
    @Test(arguments: [-0.5, 0, 0.5])
    func whatFallsTogetherStaysACloud(rough: Float) throws {
        let ways = (1...40).map { Float($0) * 0.075 }
        let answers = try SharedShader.answers(
            "float4(nebulaDrawn(float3(x, 0.0, 0.0), 1.0, \(rough)), length(nebulaDrawn(float3(x, 0.0, 0.0), 0.0, 0.0)))",
            ways.map { (VizUniforms(), $0) },
            in: SharedShader.File("Nebula.metal", "NebulaFrame", [StarNursery.Frame()]))
        let sources = answers.map { simd_length(SIMD3($0.x, $0.y, $0.z)) }
        #expect(sources == sources.sorted() && Set(sources).count == ways.count)
        for (way, (source, answer)) in zip(ways, zip(sources, answers)) {
            #expect(source > way && source < 6 * way)
            #expect(abs(answer.w - way) < 1e-5, "Before that it is where it is.")
        }
    }

    /// Where something was in the last frame, after the camera has gone on.
    @Test func theLastPictureIsLookedForWhereItWas() throws {
        var sky = Sky()
        sky.speed = 3
        sky.run(seconds: 3)
        let frame = sky.frame
        #expect(frame.eye != frame.eyeBefore)
        // A place is seen in the direction from which it is computed, in this frame's camera and in the last one's.
        // It is nearer than what the camera goes around, or that way would hardly show.
        let point = SIMD3<Float>(0.4, -0.3, 1.5)
        typealias Axis = SIMD4<Float>
        func seen(_ eye: Axis, _ right: Axis, _ up: Axis, _ ahead: Axis) -> SIMD2<Float> {
            let from = point - SIMD3(eye.x, eye.y, eye.z)
            func along(_ axis: Axis) -> Float { simd_dot(from, SIMD3(axis.x, axis.y, axis.z)) }
            let ndc = SIMD2(along(right) / right.w, along(up) / up.w) * eye.w / along(ahead)
            return SIMD2(0.5 + 0.5 * ndc.x, 0.5 - 0.5 * ndc.y)
        }
        let answers = try SharedShader.answers(
            "float4(nebulaBefore(float3(0.4, -0.3, 1.5), f), 0.0, 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Nebula.metal", "NebulaFrame", [frame]))
        let before = seen(frame.eyeBefore, frame.rightBefore, frame.upBefore, frame.aheadBefore)
        #expect(simd_distance(SIMD2(answers[0].x, answers[0].y), before) < 1e-5)
        #expect(simd_distance(seen(frame.eye, frame.right, frame.up, frame.ahead), before) > 1e-5)
    }

    // MARK: - The window

    /// A part is made wide enough for the window and the way of the camera, whatever shape the window has.
    @Test func aPartIsAsWideAsTheWindow() {
        for aspect: Float in [0.5, 1, 1.6, 1.78, 2.4, 32 / 9, 5] {
            let high = StarNursery.high(aspect: aspect)
            #expect(high <= 1 && high > 0.5)
            #expect(StarNursery.width(aspect: aspect) > 1.2 * aspect * high)
        }
        #expect(StarNursery.high(aspect: 1.6) == 1)
    }

    /// A window that gets a little narrower keeps the part that it has. One that gets wider needs another, and so does
    /// one that is only a small piece of it.
    @Test func aPartIsMadeAgainOnlyWhenItHasToBe() {
        let made = StarNursery.width(aspect: 1.78)
        #expect(StarNursery.width(aspect: 1.78, made: made) == made)
        #expect(StarNursery.width(aspect: 1.6, made: made) == made)
        #expect(StarNursery.width(aspect: 2.4, made: made) == StarNursery.width(aspect: 2.4))
        #expect(StarNursery.width(aspect: 1, made: made) < 0.72 * made)
        // And then it stays.
        for aspect in stride(from: Float(0.4), through: 5, by: 0.05) {
            let wide = StarNursery.width(aspect: aspect, made: made)
            #expect(StarNursery.width(aspect: aspect, made: wide) == wide, "\(aspect)")
        }
    }

    /// One pixel out of four is drawn at a time, so there has to be an even number of them each way.
    @Test func theDustHasAnEvenSize() {
        for (width, height) in [(1920, 1200), (2880, 1800), (5120, 2880), (333, 481), (1, 1), (5120, 1440)] {
            let size = NebulaVisualizer.dustSize(width, height)
            #expect(size.width % 2 == 0 && size.height % 2 == 0 && size.width > 0 && size.height > 0)
            #expect(size.height <= NebulaVisualizer.lines && size.height <= height + 1)
            guard height > 100 else { continue }
            let (aspect, own) = (Double(width) / Double(height), Double(size.width) / Double(size.height))
            #expect(abs(own / aspect - 1) < 0.01)
        }
    }

    // MARK: - The beat

    /// On every beat light sets out from the star, and it gets further all the time.
    @Test func lightSetsOutOnEveryBeat() {
        var sky = Sky()
        sky.run(seconds: 4)
        var (sent, frames) = (0, 100)
        for _ in 0..<(8 * 32) {
            let before = sky.frame
            sky.go()
            let sends = sky.frame.waveAt[0] < before.waveAt[0]
            #expect(sends == (sky.u.beatHit > 0.5))
            if sends {
                (sent, frames) = (sent + 1, 0)
                #expect(sky.frame.waveAt[0] < 0.25)
                #expect(sky.frame.waveAt[1] > before.waveAt[0], "The one before it goes on.")
            } else {
                // It comes up within three frames and not in one, which would be a flicker.
                frames += 1
                if frames < 4 { #expect(sky.frame.waveFlash[0] > before.waveFlash[0]) }
                if frames == 4 { #expect(sky.frame.waveFlash[0] > 0.3) }
                for wave in 0..<4 {
                    #expect(sky.frame.waveAt[wave] > before.waveAt[wave])
                    #expect(sky.frame.waveLight[wave] < before.waveLight[wave])
                }
            }
        }
        #expect(sent == 8)
    }

    /// Close to three beats a second are close to a flicker, so each of them has less light.
    @Test func aFastSongHasLessLightInABeat() {
        func light(perMinute: Double) -> Float {
            var sky = Sky()
            sky.moment.period = 60 / perMinute
            while sky.moment.beats < 9 { sky.go() }
            return sky.frame.waveLight.max()
        }
        #expect(light(perMinute: 175) < 0.8 * light(perMinute: 120))
    }

    /// With Reduce Motion every other beat is enough: the first of a bar, and the third where there is one.
    @Test(arguments: [3, 4])
    func fewerBeatsSendLightWithReduceMotion(perBar: Int) {
        var sky = Sky(perBar: perBar)
        sky.isCalm = true
        // Until the first light is on its way.
        sky.run(seconds: 2)
        var on: [Int] = []
        for _ in 0..<(2 * perBar * 32) {
            let before = sky.frame.waveAt[0]
            sky.go()
            if sky.frame.waveAt[0] < before { on.append(Int(sky.u.beatInBar)) }
        }
        #expect(on.count == (perBar == 3 ? 2 : 4))
        #expect(on.allSatisfy { NightRide.isLitInCalm($0, of: perBar) })
    }

    /// Where only the Hits lead, the Count waits for the next one for up to a second. The camera has to go on
    /// meanwhile, and every Hit sends light.
    @Test(arguments: [1, 1.5])
    func itGoesOnWhileTheCountWaits(every distance: Double) {
        var sky = Sky()
        for step in 0..<(8 * 64) {
            sky.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: distance))
        }
        var (waits, sent) = (0, 0)
        for step in (8 * 64)..<(20 * 64) {
            let (count, before) = (sky.moment.beats, sky.frame)
            sky.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: distance))
            waits += sky.moment.beats == count ? 1 : 0
            sent += sky.frame.waveAt[0] < before.waveAt[0] ? 1 : 0
            #expect(sky.frame.eye != before.eye, "at \(sky.time) s")
        }
        #expect(waits > 30)
        #expect(sent == Int((12 / distance).rounded()))
    }

    /// Only by its parallax does anybody see that the camera moves: it takes seconds to get anywhere.
    @Test func theCameraIsSlow() {
        var sky = Sky()
        sky.run(seconds: 5)
        for _ in 0..<(60 * 64) {
            let before = sky.frame.eye
            sky.go()
            let way = simd_distance(before, sky.frame.eye) * 64
            #expect(way < 0.2, "\(way) in a second")
            #expect(simd_length(SIMD3(sky.frame.eye.x, sky.frame.eye.y, sky.frame.eye.z)) < 0.4)
        }
    }

    // MARK: - Builds, Drops and Sections

    /// Before a Drop everything falls toward the place where the next star will be, further with every beat. On the
    /// Drop that star lights up: its part of the cloud pushes the old one out, and it blows a cavity.
    @Test func aStarIsBornOnTheDrop() {
        var sky = Sky()
        sky.drop = 24
        sky.run(seconds: 4)
        #expect(sky.frame.fall == .zero)
        var before = sky.frame
        while sky.moment.beats < 23.9 {
            sky.go()
            #expect(sky.frame.fall.x >= before.fall.x && sky.frame.fall.z >= before.fall.z)
            #expect(sky.frame.birth.w == 0 && sky.frame.outer.w == 0)
            before = sky.frame
        }
        #expect(sky.frame.fall.x > 0.7 && sky.frame.fall.z > 0.9 && sky.frame.fall.w > 0.6)
        #expect(sky.frame.eye.z > 0.2, "It has leaned in.")
        let place = sky.frame.birth
        sky.run(seconds: 0.2)
        #expect(sky.moment.sinceDrop < 1)
        #expect(sky.frame.birth.w > 0.3 && sky.frame.inner.w == 1 && sky.frame.outer.w == 0)
        #expect(simd_distance(sky.frame.birth * SIMD4(1, 1, 1, 0), place * SIMD4(1, 1, 1, 0)) == 0)
        #expect(sky.frame.blaze > 0.6 && sky.frame.inner.x > 0.1)
        #expect(sky.frame.shock.w > 0.2 && sky.frame.shock.x == 0, "Its light runs ahead.")
        sky.run(seconds: 0.3)
        #expect(sky.frame.fall.z < 0.1 && sky.frame.dark > 0.7, "Only what is new is bright.")
        #expect(sky.frame.fall.x > 0.7, "And only that has found its place.")
        sky.run(seconds: 0.06)
        #expect(sky.frame.shock.y > 2.2 && sky.frame.shock.w == 0, "It is gone where it leaves the picture.")
        sky.run(seconds: 1.64)
        #expect(sky.nursery.here == 1 && !sky.nursery.isCrossing && sky.frame.outer.w == 1)
        #expect(sky.frame.fall.x == 0 && sky.frame.shock.w < 0.05)
        // It stays clear for as long as the Section goes on.
        sky.run(seconds: 30)
        #expect(sky.nursery.here == 1 && sky.frame.outer.x > 0.95 * StarNursery.room)
    }

    /// Where somebody knows of the Drop, half of the way is left for the last bars, and the star that is there goes out in
    /// them. On a first play the Drop comes in the middle of what looks like a Build, so most of it comes early.
    @Test func theLastBarsHaveSomethingLeft() {
        func atBeat(_ beat: Double, isFirstPlay: Bool) -> StarNursery.Frame {
            var sky = Sky()
            (sky.drop, sky.isFirstPlay) = (40, isFirstPlay)
            while sky.moment.beats < beat { sky.go() }
            return sky.frame
        }
        let (half, end) = (atBeat(32, isFirstPlay: false), atBeat(39.9, isFirstPlay: false))
        #expect(half.fall.z > 0.4 && half.fall.z < 0.7 && half.late < 0.3)
        #expect(end.fall.z > 0.9 && end.late > 0.8)
        let first = atBeat(33, isFirstPlay: true)
        #expect(first.fall.z > 0.7 && first.late == 0)
    }

    /// Where nothing has fallen together the old part is still bright. All of the light on top of it flashed.
    @Test func aDropWithoutABuildIsSmaller() {
        func blaze(build: Double) -> Float {
            var sky = Sky()
            sky.build = build
            sky.run(seconds: 6)
            (sky.build, sky.moment.sinceDrop) = (0, 0)
            var most: Float = 0
            for _ in 0..<32 {
                sky.go()
                most = max(most, sky.frame.blaze)
            }
            return most
        }
        let (with, without) = (blaze(build: 0.5), blaze(build: 0))
        #expect(abs(without / with - 0.7) < 0.02, "\(without) and \(with)")
    }

    /// The light of a Drop comes up over a few frames. All of it at once would be a flash.
    @Test func theLightOfADropComesUp() {
        var sky = Sky()
        sky.drop = 24
        while sky.moment.beats < 24.5 {
            let before = sky.frame.blaze
            sky.go(1.0 / 60)
            #expect(sky.frame.blaze - before < 0.3)
        }
        #expect(sky.frame.blaze > 0.6)
    }

    /// A Build that comes to nothing lets go of everything, and nothing jumps on the way.
    @Test func aBuildWithoutADropLetsGo() {
        var sky = Sky()
        sky.run(seconds: 3)
        sky.build = 0.5
        sky.run(seconds: 12)
        let held = sky.frame.fall
        #expect(held.x > 0.5 && held.w > 0.4)
        sky.build = 0
        for _ in 0..<(8 * 64) {
            let before = sky.frame.fall
            sky.go()
            #expect(before.x - sky.frame.fall.x < 0.06 && before.z - sky.frame.fall.z < 0.05)
        }
        #expect(sky.frame.fall.x < 1e-3 && sky.frame.fall.z < 1e-3 && sky.nursery.here == 0)
    }

    /// There is always an answer to a Drop, also when the next part isn't there yet. Then the star that is there
    /// already blows the cavity.
    @Test func aDropDoesNotWaitForTheNextPart() {
        var sky = Sky()
        sky.makes = false
        sky.drop = 8
        sky.run(seconds: 5)
        #expect(sky.nursery.here == 0 && !sky.nursery.isCrossing)
        #expect(sky.frame.outer.x > 0.8 * StarNursery.room)
    }

    /// Another Section is another part of the cloud. It comes slowly, and it comes when somebody has made it.
    @Test func aSectionBringsAnotherPart() {
        var sky = Sky()
        sky.makes = false
        sky.run(seconds: 10)
        sky.moment.section += 1
        sky.run(seconds: 3)
        #expect(!sky.nursery.isCrossing && sky.nursery.here == 0)
        sky.makes = true
        sky.run(seconds: 0.5)
        #expect(sky.nursery.isCrossing && sky.frame.birth.w < 1)
        for _ in 0..<(9 * 64) {
            sky.go()
            #expect(sky.frame.blaze == 0 && sky.frame.shock.w == 0, "It has no light of its own.")
        }
        #expect(!sky.nursery.isCrossing && sky.nursery.here == 1)
        #expect(sky.frame.outer.x == 0, "Only a Drop blows one.")
        // They go around.
        for _ in 0..<StarNursery.sites.count {
            sky.moment.section += 1
            sky.run(seconds: 12)
        }
        #expect(sky.nursery.here == 1)
    }

    /// The Section that a Drop begins can be counted a second before it or after it. That is one change and not two.
    @Test(arguments: [-0.4, 1.5])
    func aDropAndItsSectionAreOneChange(apart: Double) {
        var sky = Sky()
        sky.drop = 24
        var isCounted = false
        while sky.moment.beats < 48 {
            if !isCounted, sky.moment.beats > 24 + 2 * apart {
                sky.moment.section += 1
                isCounted = true
            }
            sky.go()
        }
        #expect(sky.nursery.here == 1)
        #expect(sky.frame.outer.x > 0.9 * StarNursery.room)
    }

    /// A Section can begin in the middle of a Build, 7.5 s before the Drop in two of the test songs. If it brought its
    /// part right away, there would be nothing left to fall together, and no other part when the Drop comes.
    @Test(arguments: [1, 5, 7.6, 8.5], [false, true])
    func aSectionLeavesTheDropItsPart(before: Double, isFirstPlay: Bool) {
        var sky = Sky()
        (sky.drop, sky.isFirstPlay) = (40, isFirstPlay)
        while sky.moment.beats < 39.9 {
            if sky.moment.section == 0, sky.moment.beats > 40 - 2 * before { sky.moment.section = 1 }
            sky.go()
            // On a first play nobody knows of the Drop before its Build begins.
            #expect(!sky.nursery.isCrossing || (isFirstPlay && before > 8))
        }
        #expect(sky.frame.fall.x > (before > 8 && isFirstPlay ? 0.4 : 0.7))
        let here = sky.nursery.here
        sky.run(seconds: 0.25)
        #expect(sky.frame.birth.w > 0.3 && sky.frame.inner.w == Float(here + 1))
        // The Section was that change as well.
        sky.run(seconds: 12)
        #expect(sky.nursery.here == here + 1 && !sky.nursery.isCrossing)
    }

    /// A part that is still on its way when a Build begins arrives in the middle of it. The next place of birth is
    /// another one, so what has fallen together begins anew there, and it takes its time.
    @Test func nothingJumpsWhenAPartArrivesInABuild() {
        var sky = Sky()
        sky.isFirstPlay = true
        sky.drop = 44
        var arrived: Double?
        while sky.moment.beats < 43.9 {
            if sky.moment.beats > 24 { sky.moment.section = 1 }
            let (before, here) = (sky.frame, sky.nursery.here)
            sky.go()
            if sky.nursery.here != here { arrived = sky.moment.build }
            #expect(
                sky.frame.fall.x - (sky.frame.outer.w == before.outer.w ? before.fall.x : 0) < 0.3 / 64 + 1e-4
            )
            #expect(abs(sky.frame.fall.z - before.fall.z) < 0.05 && sky.frame.fall.w - before.fall.w < 0.06)
            #expect(sky.frame.fall.y == (sky.frame.outer.w == before.outer.w ? before.fall.x : 0))
        }
        #expect(arrived.map { $0 > 0 && $0 < 0.6 } == true, "\(String(describing: arrived))")
        #expect(sky.frame.fall.x > 0.5)
    }

    /// With Reduce Motion a Drop is a slow one: no light that runs, no leaning in, and it takes seconds.
    @Test func aDropIsSlowWithReduceMotion() {
        var sky = Sky()
        (sky.isCalm, sky.drop) = (true, 24)
        while sky.moment.beats < 24.1 {
            sky.go()
            #expect(abs(sky.frame.eye.z) < 0.1, "The camera doesn't lean in.")
        }
        for _ in 0..<(3 * 64) {
            sky.go()
            #expect(sky.nursery.isCrossing && sky.frame.shock.w == 0 && sky.frame.blaze < 0.5)
        }
        sky.run(seconds: 5)
        #expect(!sky.nursery.isCrossing && sky.nursery.here == 1)
    }

    /// Swirl is how fast the gas drifts, and above 1 how far it is wound around its star.
    @Test func swirlTurnsTheGas() {
        func after(_ swirl: Double) -> StarNursery.Frame {
            var sky = Sky()
            sky.swirl = swirl
            sky.run(seconds: 4)
            return sky.frame
        }
        #expect(after(0).flow == 0 && after(0).swirl == 0)
        #expect(after(1).flow > 3 && after(1).swirl == 0)
        #expect(after(2.5).flow > 2 * after(1).flow && after(2.5).swirl > 1)
    }

    /// By the Hits alone nobody says that it is a Drop. When a lot of sound and bass comes after little, that brings a
    /// star as well, and a smaller one. Where somebody knows the song, only a Drop does.
    @Test(arguments: [0, 1])
    func aRiseIsASmallerDrop(confidence: Float) {
        var quiet = Quiet(confidence: confidence)
        #expect(quiet.run(12, bass: 0.1, energy: 0.3).birth.w == 0 && !quiet.nursery.isCrossing)
        let after = quiet.run(1, bass: 0.8, energy: 0.8)
        #expect(quiet.nursery.isCrossing == (confidence == 0))
        #expect(
            confidence == 1 ? after.inner.x == 0 : (0.2...0.71 * StarNursery.room).contains(after.inner.x))
        #expect((after.blaze > 0.1) == (confidence == 0))
    }

    /// The clock can find the beat after that and hear the same Drop once more, many beats late. The part for its Section is
    /// there already.
    @Test(arguments: [true, false]) func theClockLeavesThePartOfARiseAlone(hadRise: Bool) {
        var quiet = Quiet(confidence: 0)
        _ = quiet.run(12, bass: 0.1, energy: 0.3)
        _ = quiet.run(8, bass: 0.8, energy: 0.8)
        #expect(quiet.nursery.here == 1 && !quiet.nursery.isCrossing)
        (quiet.confidence, quiet.listens, quiet.section) = (1, true, 1)
        (quiet.sinceDrop, quiet.hadRise) = (16, hadRise)
        _ = quiet.run(8, bass: 0.8, energy: 0.8)
        #expect(quiet.nursery.here == (hadRise ? 1 : 2))
    }

    /// By the Hits a Build is only a quiet stretch. A Section in it waits, so that there is still a part to come when
    /// the bass does. It doesn't wait forever, and in a loud stretch not at all.
    @Test func aSectionWaitsInAQuietStretch() {
        var quiet = Quiet(confidence: 0)
        _ = quiet.run(8, bass: 0.5, energy: 0.9)
        quiet.section += 1
        #expect(quiet.run(1, bass: 0.5, energy: 0.9).birth.w > 0.5)
        _ = quiet.run(8, bass: 0.1, energy: 0.3)
        #expect(quiet.nursery.here == 1)
        quiet.section += 1
        #expect(quiet.run(8, bass: 0.1, energy: 0.3).birth.w == 0)
        let after = quiet.run(1, bass: 0.8, energy: 0.8)
        #expect(after.blaze > 0.1 && after.birth.w > 1 && after.inner.w == 2)
        _ = quiet.run(8, bass: 0.1, energy: 0.3)
        quiet.section += 1
        _ = quiet.run(40, bass: 0.1, energy: 0.3)
        #expect(quiet.nursery.here == 3)
    }

    /// By the Hits nothing falls together before a Drop. So a quiet stretch is darker there, or the Drop would be no more
    /// than another part.
    @Test func whatIsQuietIsDarkerByTheHits() {
        let glow = [Float(0), 1].map { confidence in
            var quiet = Quiet(confidence: confidence)
            _ = quiet.run(8, bass: 0.5, energy: 0.9)
            return quiet.run(8, bass: 0.1, energy: 0.3).glow
        }
        #expect(glow[0] > 0.05 && glow[0] < 0.65 * glow[1], "\(glow)")
    }

    /// Where somebody listens, a song has half of its Energy at the most until the drums are heard. After a loud song the
    /// next one was in the dark for so long, and the part of the cloud for it had to wait.
    @Test func theNextSongIsNotDarkWhileItsBeatIsLookedFor() {
        var night = Quiet(confidence: 1)
        _ = night.run(20, bass: 0.5, energy: 0.95)
        let (before, known) = (night.nursery.here, night.run(6, bass: 0.5, energy: 0.45))
        (night.confidence, night.listens, night.section) = (0, true, night.section + 1)
        let next = night.run(6, bass: 0.5, energy: 0.45)
        #expect(next.glow > 0.95 * known.glow, "\(next.glow), \(known.glow) with a beat")
        #expect(night.nursery.here != before)
    }

    /// A song of which nobody knows more than how loud it is.
    private struct Quiet {
        var confidence: Float
        var listens: Bool
        var section: Float = 0
        var sinceDrop = VizUniforms.farAway
        var hadRise = false
        private(set) var nursery = StarNursery()
        private var ear = Rise()
        private var sinceRise = VizUniforms.farAway

        init(confidence: Float) { (self.confidence, listens) = (confidence, confidence > 0) }

        mutating func run(_ seconds: Int, bass: Float, energy: Float) -> StarNursery.Frame {
            var (u, last) = (VizUniforms(), StarNursery.Frame())
            (u.dt, u.bpm, u.resolution) = (1.0 / 60, 120, SIMD2(1920, 1200))
            (u.bass, u.energy, u.clockConfidence, u.section) = (bass, energy, confidence, section)
            u.listens = listens ? 1 : 0
            (u.speed, u.sinceDrop, u.toDrop) = (1, sinceDrop, VizUniforms.farAway)
            u.hadRise = hadRise ? 1 : 0
            for _ in 0..<(seconds * 60) {
                nursery.hasNext = true
                u.riseHit = ear.comes(bass, energy: energy, u.dt) && confidence == 0 ? 1 : 0
                sinceRise = u.riseHit > 0.5 ? 0 : sinceRise + u.dt
                u.sinceRise = sinceRise
                last = nursery.advance(u, bands: [])
            }
            return last
        }
    }

    // MARK: - Any frame rate, any length

    /// At 30 frames a second it is the same picture as at 120.
    @Test func theFrameRateDoesNotMatter() {
        func after(_ rate: Double) -> [StarNursery.Frame] {
            var sky = Sky()
            sky.drop = 24
            // None of these is on a beat, which another rate would reach a frame earlier or later.
            return [6.2, 5.4, 3].map {
                sky.run(seconds: $0, 1 / rate)
                return sky.frame
            }
        }
        let expected = after(60)
        for rate in [30.0, 120] {
            for (frame, expected) in zip(after(rate), expected) {
                #expect(simd_distance(frame.eye, expected.eye) < 0.01, "\(rate)")
                #expect(simd_distance(frame.fall, expected.fall) < 0.15, "\(rate)")
                #expect(simd_distance(frame.outer, expected.outer) < 0.05, "\(rate)")
                #expect(simd_distance(frame.waveAt, expected.waveAt) < 0.2, "\(rate)")
                #expect(abs(frame.glow - expected.glow) < 0.02 && abs(frame.flow - expected.flow) < 0.1)
            }
        }
    }

    /// An hour later nothing has run away, and it moves as far in a frame as at the start.
    @Test func itIsTheSameAfterAnHour() {
        var sky = Sky()
        (sky.speed, sky.swirl) = (3, 2.5)
        sky.run(seconds: 3600, 0.1)
        for _ in 0..<640 {
            let before = sky.frame
            sky.go()
            #expect(abs(sky.frame.flow) <= 1000)
            #expect(simd_distance(sky.frame.eye, before.eye) < 0.015)
            #expect(simd_length(SIMD3(sky.frame.eye.x, sky.frame.eye.y, sky.frame.eye.z)) < 0.4)
        }
    }

    /// Without any sound the gas goes on breathing, or a window would look as if the app had stopped.
    @Test func silenceIsNotStandstill() {
        var sky = Sky()
        sky.level = 0
        sky.run(seconds: 10)
        var seen: [Float] = []
        for _ in 0..<(6 * 64) {
            sky.go()
            seen.append(sky.frame.bass)
        }
        #expect(seen.max()! - seen.min()! > 0.15)
        // Something is playing, and the gas has its bass to follow.
        sky.level = 0.6
        sky.run(seconds: 5)
        let before = sky.frame.bass
        sky.run(seconds: 1.5)
        #expect(abs(sky.frame.bass - before) < 0.02)
    }

    // MARK: - The spectrum

    /// The edges of the dust have the middle of it in eight parts, from the lowest to the highest.
    @Test func theMiddleHasEightParts() {
        var bands = [Float](repeating: 0, count: AudioSnapshot.bandCount)
        #expect(StarNursery.middle(of: bands) == [Float](repeating: 0, count: 8))
        var before = -1
        for band in stride(from: 22, through: 46, by: 3) {
            bands = bands.map { _ in 0 }
            bands[band] = 1
            let parts = StarNursery.middle(of: bands)
            let loudest = parts.firstIndex(of: parts.max()!)!
            #expect(parts.max()! > 0.5 && loudest >= before)
            before = loudest
        }
        #expect(before == 7)
        #expect(StarNursery.middle(of: bands.map { _ in 1 }).allSatisfy { $0 == 1 })
        #expect(StarNursery.middle(of: []).count == 8)
    }

    /// The small stars light the gas around them, and in the bowl that is a third of a small window. A hi-hat comes four
    /// times a second and more, so it must not be seen in there, only that there is one.
    @Test func aHiHatDoesNotFlickerInTheGas() {
        var (nursery, u) = (StarNursery(), VizUniforms())
        (u.dt, u.bpm, u.resolution) = (1.0 / 60, 120, SIMD2(1920, 1200))
        let light = (0..<240).map { step in
            let hat = exp(-20 * Float(step % 15) / 60)
            let bands = (0..<AudioSnapshot.bandCount).map { $0 < 40 ? 0 : hat }
            return nursery.advance(u, bands: bands).glints
        }.suffix(60)
        for star in 0..<4 {
            let (low, high) = (light.map { $0[star] }.min()!, light.map { $0[star] }.max()!)
            #expect(high > 0.4 && low > 0.75 * high)
        }
        #expect(StarNursery.glints(of: []) == .zero)
    }

    /// The gas around a star has the band that the star itself has.
    @Test func aStarAndItsGasHearTheSame() throws {
        let bands = (0..<AudioSnapshot.bandCount).map { Float($0 * $0 % 17) / 17 }
        let each = (0..<4).map { "nebulaOwnBand(numbers, \($0))" }.joined(separator: ", ")
        let stars = try SharedShader.answers(
            "float4(\(each))", bands.map { (VizUniforms(), $0) },
            in: SharedShader.File("Nebula.metal", "NebulaFrame", [StarNursery.Frame()]))[0]
        #expect(simd_distance(stars, StarNursery.glints(of: bands)) < 1e-5)
    }

    // MARK: - The picture

    /// The app begins with any of the six parts, and each has to be a picture: not black, not white, and not that of
    /// another one.
    @Test func everyPartCanBeTheFirst() throws {
        var pictures: [[UInt8]] = []
        for part in StarNursery.sites.indices {
            let picture = try Canvas(part: part).run(20)
            let light = Self.light(picture)
            #expect(light > 0.12 && light < 0.6, "Part \(part): \(light)")
            for (other, before) in pictures.enumerated() {
                #expect(Self.apart(picture, before, by: 20) > 0.2, "Parts \(part) and \(other)")
            }
            pictures.append(picture)
        }
    }

    /// Every Option changes something that is seen.
    @Test func everyOptionDoesSomething() throws {
        for option in NebulaVisualizer.descriptor.options {
            let ends = try [option.range.lowerBound, option.range.upperBound].map {
                let canvas = try Canvas()
                canvas.tuning.options[option.id] = $0
                return try canvas.run(60)
            }
            let share = Self.apart(ends[0], ends[1], by: 8)
            #expect(share > (option.id == "stars" ? 0.004 : 0.1), "\(option.id): \(share)")
        }
    }

    /// Bass, middle and treble each have something in the picture.
    @Test func everythingInTheMusicIsSeen() throws {
        func picture(_ change: (inout AudioSnapshot, inout SongMoment) -> Void) throws -> [UInt8] {
            let canvas = try Canvas()
            _ = try canvas.run(30)
            change(&canvas.snapshot, &canvas.moment)
            return try canvas.run(24)
        }
        let all = try picture { _, _ in }
        let least = [("bass", 0..<21, 0.05), ("middle", 21..<43, 0.02), ("treble", 43..<64, 0.002)]
        for (name, bands, share) in least {
            let without = try picture { snapshot, _ in
                for band in bands { snapshot.bands[band] = 0 }
                if name == "bass" { snapshot.bass = 0 }
                if name == "middle" { snapshot.mid = 0 }
                if name == "treble" { snapshot.treble = 0 }
            }
            #expect(Self.apart(all, without, by: 6) > share, "\(name): \(Self.apart(all, without, by: 6))")
        }
    }

    /// Five frames after a beat all of the picture is brighter, whatever part of the cloud it is. For a while the light only
    /// went from one place to another, and nobody could have told where the beat was.
    @Test(arguments: StarNursery.sites.indices)
    func everyBeatIsSeen(part: Int) throws {
        func picture(hasBeat: Bool) throws -> [UInt8] {
            let canvas = try Canvas(part: part)
            _ = try canvas.run(48)
            if hasBeat { canvas.beat() }
            return try canvas.run(5)
        }
        let (before, after) = (
            Self.light(try picture(hasBeat: false)), Self.light(try picture(hasBeat: true))
        )
        #expect(after > 1.05 * before, "\(after) after \(before)")
    }

    /// A quarter of a second after a beat its light has left the star and has got to what is further away. It hadn't been
    /// there before.
    @Test func theLightOfABeatTravels() throws {
        func light(hasBeat: Bool) throws -> [Double] {
            let canvas = try Canvas()
            _ = try canvas.run(48)
            if hasBeat { canvas.beat() }
            return try [3, 12, 12, 12].flatMap {
                let picture = try canvas.run($0)
                return [Float(0), 0.4, 0.8, 1.2, 1.6].map {
                    canvas.light(picture, around: StarNursery.sites[0][0], from: $0, to: $0 + 0.4)
                }
            }
        }
        let gain = zip(try light(hasBeat: true), try light(hasBeat: false)).map { $0 / $1 }
        // In the second ring after a quarter of a second, and in the fourth 0.4 s after that
        #expect(gain[6] > 1.15 && gain[6] > gain[8] + 0.05, "\(gain)")
        #expect(gain[18] > 1.15 && gain[18] > gain[16] + 0.15, "\(gain)")
    }

    /// Before a Drop the picture goes dark, except for the place where the next star will be, which glows.
    @Test func aBuildIsSeen() throws {
        let place = StarNursery.sites[1][0]
        func picture(isBuild: Bool) throws -> (place: Double, rest: Double) {
            let canvas = try Canvas()
            _ = try canvas.run(24)
            if isBuild { (canvas.moment.build, canvas.moment.toDrop) = (0.97, 0.5) }
            let picture = try canvas.run(180)
            return (
                canvas.light(picture, around: place, from: 0, to: 0.15),
                canvas.light(picture, around: place, from: 1.2, to: 4)
            )
        }
        let (without, with) = (try picture(isBuild: false), try picture(isBuild: true))
        #expect(with.place > 3 * without.place && with.rest < 0.4 * without.rest, "\(with), \(without)")
    }

    /// On the Drop something bright runs out from the new star, through a cloud that is still dark.
    @Test func aDropIsSeen() throws {
        let place = StarNursery.sites[1][0]
        func picture(isDrop: Bool) throws -> [(near: Double, front: Double, far: Double)] {
            let canvas = try Canvas()
            _ = try canvas.run(2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices + 10)
            (canvas.moment.build, canvas.moment.toDrop) = (0.97, 0.5)
            _ = try canvas.run(180)
            if isDrop {
                (canvas.moment.build, canvas.moment.toDrop) = (0, SongMoment.farAway)
                canvas.moment.sinceDrop = 0
            }
            return try [6, 12].map {
                let picture = try canvas.run($0)
                canvas.moment.sinceDrop = isDrop ? 0.3 : SongMoment.farAway
                return (
                    canvas.light(picture, around: place, from: 0, to: 0.3),
                    canvas.light(picture, around: place, from: 1.0, to: 1.3),
                    canvas.light(picture, around: place, from: 2, to: 3)
                )
            }
        }
        let (without, with) = (try picture(isDrop: false), try picture(isDrop: true))
        #expect(with[0].near > 1.1 * without[0].near, "It lights up: \(with[0].near), \(without[0].near)")
        #expect(
            with[1].front > 2 * without[1].front, "Its shell gets on: \(with[1].front), \(without[1].front)")
        #expect(with[1].far < 0.12 * with[1].front, "What is ahead of it is dark: \(with[1].far)")
    }

    /// Only one pixel in four is new in every frame. Where a Drop changes everything at once, the other three would be
    /// a screen of dots over the picture.
    @Test func aDropMakesNoDots() throws {
        let canvas = try Canvas(part: 1, width: 640, height: 400)
        _ = try canvas.run(2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices + 10)
        (canvas.moment.build, canvas.moment.toDrop) = (0.97, 0.5)
        _ = try canvas.run(180)
        (canvas.moment.build, canvas.moment.toDrop) = (0, SongMoment.farAway)
        canvas.moment.sinceDrop = 0
        let picture = try canvas.run(1)
        var dots = 0
        for y in 100..<300 {
            for x in 160..<480 {
                let four = [(0, 0), (1, 0), (0, 1), (1, 1)].map {
                    Int(picture[((y + $0.1) * 640 + x + $0.0) * 4 + 1])
                }
                if abs(four[0] - four[1] - four[2] + four[3]) > 16 { dots += 1 }
            }
        }
        #expect(dots < 40, "\(dots) in the middle of the picture")
    }

    /// What a Drop has blown clear is still there when it is over, also the smaller hole of one without a Build. Another
    /// part that comes without a Drop has none.
    @Test func aDropLeavesACavity() throws {
        func picture(isDrop: Bool) throws -> [UInt8] {
            let canvas = try Canvas(part: 1)
            _ = try canvas.run(2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices + 10)
            if isDrop { canvas.moment.sinceDrop = 0 } else { canvas.moment.section += 1 }
            _ = try canvas.run(300)
            return try canvas.run(120)
        }
        let share = Self.apart(try picture(isDrop: true), try picture(isDrop: false), by: 16)
        #expect(share > 0.04, "\(share)")
    }

    /// The near side of a hill is its dark side, and in the cliffs that was a black third of the picture. So the hill
    /// was made to face us, and even far under its crest there is some light.
    @Test func theHillOfTheCliffsFacesUs() throws {
        let picture = try Canvas(part: 1).run(20)
        var (sum, count) = (0, 0)
        for y in 160..<200 {
            for byte in (y * 320 + 160) * 4..<(y * 320 + 256) * 4 where byte % 4 != 3 {
                sum += Int(picture[byte])
                count += 1
            }
        }
        #expect(sum > 4 * count, "\(sum / count) of 255")
    }

    /// The edges of the dust follow the middle of the spectrum. In the ring they are most of the light that is far from
    /// its star.
    @Test func theEdgesFollowTheMiddle() throws {
        let light = try [Float(0), 0.6].map { middle in
            let canvas = try Canvas(part: 4)
            for band in 21..<43 { canvas.snapshot.bands[band] = middle }
            return canvas.light(try canvas.run(60), around: StarNursery.sites[4][0], from: 0.9, to: 1.3)
        }
        #expect(light[1] > 1.5 * light[0], "\(light)")
    }

    /// The gas around each of the smaller stars has the band of that star.
    @Test func theGasAroundTheStarsFollowsTheTreble() throws {
        let light = try [Float(0), 0.6].map { treble in
            let canvas = try Canvas()
            canvas.tuning.options["stars"] = 0
            for band in 43..<64 { canvas.snapshot.bands[band] = treble }
            return canvas.light(try canvas.run(60), around: StarNursery.sites[0][1], from: 0.1, to: 0.4)
        }
        #expect(light[1] > 1.6 * light[0], "\(light)")
    }

    /// The treble is in the stars themselves and not only in the gas around some of them: more of the picture is as
    /// bright as only a star is.
    @Test func theStarsFollowTheTreble() throws {
        let counts = try [Float(0), 0.9].map { treble in
            let canvas = try Canvas()
            canvas.tuning.options["glow"] = 0.4
            for band in 43..<64 { canvas.snapshot.bands[band] = treble }
            canvas.tuning.options["density"] = 0.1
            let picture = try canvas.run(60)
            return picture.count { $0 > 150 } - picture.count / 4
        }
        #expect(counts[1] > 2 * counts[0], "\(counts)")
    }

    /// When a Section has brought another part, it is the same as if the app had begun with that one, and nothing jumps
    /// while it comes: not when its front sets out, and not when it is done and the volumes change places. Then the
    /// stars around the first one have to stay where they are, although they are drawn as others.
    @Test func anotherPartArrivesWithoutAJump() throws {
        let canvas = try Canvas(part: 2)
        let making = 2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices
        var before = try canvas.run(making + 20)
        canvas.moment.section += 1
        let near = canvas.bytes(around: StarNursery.sites[3][0], from: 0, to: 0.6)
        var (most, mostAtTheEnd, mostOfAStar) = (0.0, 0.0, 0)
        for frame in 0..<310 {
            let after = try canvas.run(1)
            most = max(most, Self.difference(before, after))
            // By then the front has left them behind.
            if frame > 180 {
                mostOfAStar = near.reduce(mostOfAStar) { max($0, abs(Int(before[$1]) - Int(after[$1]))) }
                mostAtTheEnd = max(mostAtTheEnd, Self.difference(before, after))
            }
            before = after
        }
        #expect(mostAtTheEnd < 0.5, "\(mostAtTheEnd) of 255 on average when it is done")
        #expect(mostOfAStar < 30, "\(mostOfAStar) of 255 from one frame to the next")
        #expect(most < 4, "\(most) of 255 on average from one frame to the next")
        let expected = try Canvas(part: 3).run(330 + making)
        #expect(Self.difference(before, expected) < 6, "\(Self.difference(before, expected))")
    }

    /// Dust gathers behind the front of another part, over a whole unit. If it were there at once, one would look at the
    /// face of a block. In the middle of a pillar one sees through it when the front has just gone by, and later not.
    @Test func dustGathersBehindAFront() throws {
        let canvas = try Canvas(part: 5)
        canvas.tuning.options["stars"] = 0
        _ = try canvas.run(2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices + 20)
        canvas.moment.section += 1
        let pillar = SIMD4<Float>(-0.10, -0.55, 2.2, 0)
        // The front is 0.4 behind the pillar by then, and 1.1.
        let light = try [80, 30, 90].map {
            canvas.light(try canvas.run($0), around: pillar, from: 0, to: 0.12)
        }
        #expect(light[0] > 3 * light[2] && light[1] < 1.5 * light[2], "\(light)")
    }

    /// A window that gets wider needs more of the cloud than there is. A few seconds later there is as much of it as if
    /// the window had been like that from the start.
    @Test func aWiderWindowGetsMoreOfTheCloud() throws {
        let frames = 2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices + 60
        let grown = try Canvas(width: 192, height: 120)
        _ = try grown.run(20)
        grown.width = 480
        let right = try Canvas(width: 480, height: 120)
        let (seen, expected) = (try grown.run(frames), try right.run(frames + 20))
        #expect(Self.apart(seen, expected, by: 24) < 0.02)
    }

    /// Wider for a moment and then as it was: what has been made of the wide part by then lies where the next part was,
    /// and must not be taken for it.
    @Test func aWindowThatChangesItsMindKeepsItsCloud() throws {
        let making = 2 * NebulaVisualizer.world.depth / NebulaVisualizer.slices
        func after(_ wide: Int) throws -> [UInt8] {
            let canvas = try Canvas(width: 192, height: 120)
            _ = try canvas.run(making + 10)
            canvas.width = 480
            _ = try canvas.run(wide)
            canvas.width = 192
            _ = try canvas.run(2 * making - wide)
            canvas.moment.section += 1
            return try canvas.run(290)
        }
        let expected = try after(0)
        for wide in [making / 4, making * 3 / 4] {
            #expect(Self.apart(try after(wide), expected, by: 24) < 0.02, "after \(wide) frames")
        }
    }

    /// Frames of a sound that stays as it is, on a canvas of its own.
    private final class Canvas {
        var width: Int
        let height: Int
        var snapshot = AudioSnapshot()
        var moment = SongMoment()
        var tuning = VisualizerTuning.defaults(for: NebulaVisualizer.descriptor)
        private let context: MetalRenderContext
        private let visualizer: any Visualizer
        private let music: MusicTextures
        private var composer = FrameComposer()

        init(part: Int = 0, width: Int = 320, height: Int = 200) throws {
            context = try #require(MetalRenderContext.shared)
            (self.width, self.height) = (width, height)
            visualizer = try NebulaVisualizer.Pipelines(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm
            ).prepare(part: part, device: context.device, width: width, height: height)
            music = try MusicTextures(device: context.device)
            snapshot.bands = snapshot.bands.map { _ in 0.3 }
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.3, 0.3, 0.3, 0.3)
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
        }

        func beat() {
            moment.pulses += 1
            (moment.sincePulse, moment.pulseStrength) = (0, 1)
        }

        /// How bright a picture is around a place in the cloud, in units of the cloud at that distance. The camera hardly
        /// moves here, because the Count stands still.
        func light(_ picture: [UInt8], around place: SIMD4<Float>, from: Float, to: Float) -> Double {
            let bytes = bytes(around: place, from: from, to: to)
            return bytes.reduce(0) { $0 + Double(picture[$1]) } / Double(max(bytes.count, 1)) / 255
        }

        /// Where the blue, the green and the red of all the pixels in such a ring are.
        func bytes(around place: SIMD4<Float>, from: Float, to: Float) -> [Int] {
            let high = place.z / StarNursery.lens, aspect = Float(width) / Float(height)
            return (0..<(width * height)).filter { pixel in
                let at = SIMD2(
                    (2 * (Float(pixel % width) + 0.5) / Float(width) - 1) * aspect * high,
                    (1 - 2 * (Float(pixel / width) + 0.5) / Float(height)) * high)
                return (from..<to).contains(simd_distance(at, SIMD2(place.x, place.y)))
            }.flatMap { [4 * $0, 4 * $0 + 1, 4 * $0 + 2] }
        }

        /// Draws so many frames. The last of them, as BGRA bytes.
        func run(_ frames: Int) throws -> [UInt8] {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: descriptor))
            for _ in 0..<frames {
                moment.sincePulse += 1.0 / 60
                composer.advance(
                    snapshot: snapshot, moment: moment, time: 0, dt: 1.0 / 60, reduceMotion: false,
                    music: music)
                let uniforms = composer.uniforms(
                    tuning: tuning, descriptor: NebulaVisualizer.descriptor,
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
    }

    /// The mean of all bytes, 0 to 1. A quarter of it is alpha.
    private static func light(_ picture: [UInt8]) -> Double {
        (picture.reduce(0) { $0 + Double($1) } / Double(picture.count) / 255 - 0.25) / 0.75
    }

    /// How many of the bytes are further apart than `least`, 0 to 1.
    private static func apart(_ one: [UInt8], _ other: [UInt8], by least: Int) -> Double {
        Double(zip(one, other).count { abs(Int($0) - Int($1)) > least }) / Double(one.count)
    }

    private static func difference(_ one: [UInt8], _ other: [UInt8]) -> Double {
        Double(zip(one, other).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(one.count) / 0.75
    }
}
