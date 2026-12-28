import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the desk that runs Laser Show, and for what the shaders make of it.
@MainActor
@Suite(.takesTurns)
struct LaserDeskTests {

    /// A show as the app has it: frame by frame, with the uniforms that `FrameComposer` makes and the beats that
    /// `MusicTextures` counts.
    private struct Show {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var bands = [Float](repeating: 0.5, count: AudioSnapshot.bandCount)
        var (level, bass, mid): (Float, Float, Float) = (0.5, 0.5, 0.5)
        var tuning = VisualizerTuning.defaults(for: LaserShowVisualizer.descriptor)
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        /// Whether the beats have Pulses. A song that has just begun has a Count and none of those.
        var hasPulses = true
        /// The beat with a Drop on it that a Song Map knows of, and how long the Build before it is.
        var drop: Double?
        var building = 16.0
        /// How many beats `build` takes to let go after that. It isn't back at 0 in the frame of the Drop.
        var easing = 0.0
        /// The cover that is showing, for the Palette Cover.
        var cover: CoverColors?

        private(set) var u = VizUniforms()
        private(set) var frame = LaserDesk.Frame()
        private(set) var heads: [LaserDesk.Head] = []
        /// The bands that the shaders get.
        private(set) var heard: [Float] = []
        /// How far the lasers have moved in this frame, all of them together, about in radians.
        private(set) var turned: Float = 0
        /// Whether all of them have started anew in this frame, on a bar line for example.
        private(set) var isCut = false
        private var (desk, composer, follower) = (LaserDesk(), FrameComposer(), SongFollower())
        private let music: MusicTextures
        private var time = 0.0

        /// 120 beats a minute, and everybody knows it. The first frame has the first beat of a bar, or another one that
        /// the canvas comes up on.
        init(at beat: Double = 0) throws {
            music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
            moment.beats = beat - 1.0 / 32
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
            (moment.energy, moment.drum) = (0.8, 0.8)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.bar = Int(beat) / moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before && hasPulses {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                moment.toDrop = left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                moment.build = max(left > 0 ? 1 - left / building : easing > 0 ? 1 + left / easing : 0, 0)
            }
            draw(dt)
        }

        /// So many beats of it, and what `look` makes of every frame.
        mutating func go<Value>(beats: Int, _ look: (Show) -> Value) -> [Value] {
            (0..<beats * 32).map { _ in
                go()
                return look(self)
            }
        }

        mutating func go(beats: Int) { _ = go(beats: beats) { _ in 0 } }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            let energy = moment.energy
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            moment.energy = energy
            draw(dt)
        }

        /// So many seconds of that, with a Hit every half a second.
        mutating func roll<Value>(seconds: Int, _ look: (Show) -> Value) -> [Value] {
            (0..<seconds * 64).map { index in
                roll(sinceHit: Double(index % 32) / 64)
                return look(self)
            }
        }

        /// As if it had been on for that many beats already.
        mutating func skip(beats: Int) {
            var moment = moment
            for _ in 0..<beats {
                moment.beats += 1
                music.advance(to: moment, hearing: AudioSnapshot(), passed: 0)
            }
            self.moment.beats = moment.beats
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.level, snapshot.bass, snapshot.mid) = (level, bass, mid)
            composer.advance(
                snapshot: snapshot, moment: moment, cover: cover, time: 0, dt: Float(dt),
                reduceMotion: isCalm,
                music: music)
            u = composer.uniforms(
                tuning: tuning, descriptor: LaserShowVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            let before = heads
            (frame, heads) = desk.advance(u, bands, u.paletteWave, now: music.now, beats: music.beats)
            heard = desk.heard
            isCut = before.isEmpty || heads[0].reach < before[0].reach
            turned = zip(before, heads).reduce(0) { sum, pair in
                let (a, b) = pair
                let turn = simd_distance(a.aim, b.aim) + simd_distance(a.across, b.across)
                return sum + turn + 2 * .pi * abs(a.turn - b.turn) + abs(a.wave - b.wave)
            }
        }

        var upper: [LaserDesk.Head] { heads.filter { $0.isUpper > 0.5 } }
        var lower: [LaserDesk.Head] { heads.filter { $0.isUpper < 0.5 } }
        var lit: [LaserDesk.Head] { heads.filter { $0.beamLight > 0.01 } }
        /// How much light all beams have together.
        var beams: Float { heads.reduce(0) { $0 + $1.beams * $1.beamLight } }
    }

    // MARK: - The shaders

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes are
    /// checked on the other side, by a `static_assert`.
    @Test func whatTheShadersGetIsLaidOutAsTheyThink() throws {
        #expect(MemoryLayout<LaserDesk.Frame>.stride == 208)
        #expect(MemoryLayout<LaserDesk.Head>.stride == 144)
        try checkLayout(LaserDesk.Frame(), "LaserFrame")
        try checkLayout(LaserDesk.Head(), "LaserHead")
    }

    private func checkLayout<Value: BitwiseCopyable>(_ value: Value, _ type: String) throws {
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.map { $0.1 is Float ? "f.\($0.0)" : "float4(f.\($0.0), 0.0)" }
        let answers = try ask(named, SharedShader.File("LaserShow.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected =
                try (value as? SIMD3<Float>).map { SIMD4($0, 0) }
                ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    /// The value of several expressions in LaserShow.metal, compiled once.
    private func ask(
        _ expressions: [String], _ file: SharedShader.File, u: VizUniforms = VizUniforms()
    ) throws -> [SIMD4<Float>] {
        let one = expressions.enumerated().map { "x == \($0) ? float4(\($1)) : " }.joined()
        return try SharedShader.answers(
            one + "float4(0.0)", expressions.indices.map { (u, Float($0)) }, in: file)
    }

    /// Everything that the shaders get, in one piece, so that a test can ask them about any of it.
    private struct Rig {
        static let most = 320

        var frames: InlineArray<320, LaserDesk.Frame>
        var heads: InlineArray<9, LaserDesk.Head>
        var bands: InlineArray<64, Float>
        /// The crowd, and whoever plays.
        var rows: InlineArray<10, LaserShowVisualizer.Row>

        init(_ show: Show, _ frames: [LaserDesk.Frame]? = nil) {
            let crowd = LaserShowVisualizer.rows(aspect: 1.6) + [LaserShowVisualizer.dj]
            let all = frames ?? [show.frame]
            self.frames = InlineArray { all[min($0, all.count - 1)] }
            heads = InlineArray { show.heads[$0] }
            bands = InlineArray { show.heard[$0] }
            rows = InlineArray { crowd[$0] }
        }
    }

    /// What some lines of Metal return for every `i` up to `count`. Beside `u` they have the `frames`, the `heads`, the
    /// bands as `heard`, and the `rows` of a rig.
    private func ask(_ lines: String, _ count: Int, _ rig: Rig, u: VizUniforms) throws -> [SIMD4<Float>] {
        let inside = """
            [&] {
                constant LaserFrame* frames = &f;
                constant LaserHead* heads = (constant LaserHead*)(frames + \(Rig.most));
                constant float* heard = (constant float*)(heads + 9);
                constant LaserRow* rows = (constant LaserRow*)(heard + 64);
                int i = int(x);
                \(lines)
            }()
            """
        return try SharedShader.answers(
            inside, (0..<count).map { (u, Float($0)) },
            in: SharedShader.File("LaserShow.metal", "LaserFrame", [rig]))
    }

    /// The desk hands out as many beams as the shaders draw, and knows where their wall is.
    @Test func bothSidesHaveTheSameNumbers() throws {
        let answers = try ask(
            [
                "kLaserWallAt", "kLaserWallTall", "kLaserBeamsEach", "kLaserStripsEach", "kLaserTurns",
                "kLaserSheetTurns",
            ],
            SharedShader.File("LaserShow.metal", "LaserFrame", [LaserDesk.Frame()]))
        #expect(
            answers.map(\.x) == [
                LaserDesk.wallAt, LaserDesk.wallTall, Float(LaserDesk.beamsEach), Float(LaserDesk.stripsEach),
                Float(LaserDesk.beamTurns), Float(LaserDesk.sheetTurns),
            ])
    }

    /// How far a beam goes. One that points straight up has nothing to divide by, and used to end behind its laser.
    @Test func everyBeamEndsAtAWall() throws {
        var show = try Show()
        show.go()
        let ways = [
            "1, 0, 0", "-1, 0, 0", "0, 1, 0", "0, -1, 0", "0, 0, 1", "0, 0, -1", "-1e-7, 1, 0",
            "0.6, 0, -0.8",
        ]
        let beams = ["0, 6.30, 7.9", "-5.6, 2.25, 6.6"].flatMap { place in
            ways.map { "laserReach(f, float3(\(place)), float3(\($0)))" }
        }
        let answers = try ask(
            beams, SharedShader.File("LaserShow.metal", "LaserFrame", [show.frame]), u: show.u)
        for (beam, answer) in zip(beams, answers) {
            #expect(answer.x > 1 && answer.x < 20, "\(answer.x) m in \(beam)")
        }
    }

    /// Beams come over the heads of the crowd, so parts of them are nearer than some of the people. Drawn there they
    /// were windows into their backs. The same goes for the spots where they meet a wall.
    @Test func noBeamIsInFrontOfTheCrowd() throws {
        var show = try Show()
        show.go(beats: 5)
        let last = 0.1 / (1.05 * LaserShowVisualizer.rows(aspect: 1.6)[0].away)
        // Every bar has another cue, and in some of them the lasers point at the crowd.
        var near = 0
        for _ in 0..<4 {
            let strips = try ask(
                """
                int corners[5] = {0, 30, 60, 90, 128};
                float3 p = 0.0;
                LaserBeamOut out = laserStrip(u, f, heads[i / 90], heard, i / 5 % 18, corners[i % 5], p);
                return float4(out.position.z / out.position.w, p.z, 0.0, 0.0);
                """, 9 * 90, Rig(show), u: show.u)
            let dots = try ask(
                """
                LaserDotOut out = laserDot(u, f, heads[i / 64], heard, i / 4 % 16, i % 4);
                return float4(out.position.z / out.position.w, out.position.w, 0.0, 0.0);
                """, 9 * 64, Rig(show), u: show.u)
            // The ones that aren't drawn are nowhere.
            let drawn = (strips + dots).filter { $0.x < 1 }
            #expect(drawn.count > 100 && drawn.allSatisfy { $0.x > 0 && $0.x <= last })
            near += drawn.count { $0.y < 4 }
            show.go(beats: 4)
        }
        #expect(near > 100, "\(near)")
    }

    /// The bass is in the beams from below and the treble in those from above.
    @Test func eachBeamFollowsItsPartOfTheSpectrum() throws {
        func light(_ part: ClosedRange<Float>) throws -> [SIMD4<Float>] {
            var show = try Show()
            show.bands = (0..<64).map { part.contains(Float($0) / 63) ? 0.8 : 0.05 }
            show.go(beats: 9)
            return try ask(
                """
                float s = float(i) * 0.5 - 1.0;
                return float4(laserBeamLight(heads[2], heard, s), laserBeamLight(heads[6], heard, s), 0.0, 0.0);
                """, 5, Rig(show), u: show.u)
        }
        let (bass, treble) = (try light(0...0.14), try light(0.65...1))
        for (bass, treble) in zip(bass, treble) {
            #expect(treble.x > 3 * bass.x && bass.y > 3 * treble.y, "\(bass) and \(treble)")
        }
    }

    /// The fog repeats, so what is at one side of it goes on at the other.
    @Test func theFogHasNoSeam() throws {
        var show = try Show()
        show.go()
        let answers = try ask(
            """
            float3 p = float3(scatter(uint(3 * i)), scatter(uint(3 * i + 1)), scatter(uint(3 * i + 2)));
            return float4(laserPuffs(p), laserPuffs(p + float3(1.0, 0.0, 0.0)),
                          laserPuffs(p - float3(0.0, 1.0, 0.0)), laserPuffs(p + float3(0.0, 0.0, 1.0)));
            """, 200, Rig(show, [show.frame]), u: show.u)
        for one in answers {
            #expect(simd_reduce_max(abs(one - SIMD4(repeating: one.x))) < 0.002, "\(one)")
        }
        #expect(answers.map(\.x).max()! - answers.map(\.x).min()! > 0.3)
    }

    /// People are as large as the rectangles they are drawn in, or larger: hands and phones used to end in a straight
    /// line. Below they go on, as far as the picture does.
    @Test func nobodyIsCutOff() throws {
        var show = try Show()
        // With fewer, the ones who aren't there stand below the picture.
        show.tuning.options["crowd"] = 1
        show.go(beats: 5)
        let frames = (0..<8).map { index in
            var frame = show.frame
            // Some of them are just raising an arm.
            (frame.hype, frame.groove, frame.jump) = (0.125 * Float(index + 1), 1, 1)
            (frame.beatAge, frame.sway) = (0.06 * Float(index), 3.3 * Float(index))
            (frame.riders, frame.riding) = (Float(index), index.isMultiple(of: 2) ? 1 : 0.5)
            return frame
        }
        // 14 people of each row, at 16 places along the upper edge and along either side.
        let answers = try ask(
            """
            int side = i % 48 / 16;
            float t = float(i % 16) / 7.5 - 1.0;
            float2 corner = side == 0 ? float2(t, 1.0) : float2(side == 1 ? -1.0 : 1.0, t), screen;
            LaserPersonOut in = laserCorner(u, frames[i / 6720], rows[i / 672 % 10], uint(i / 48 % 14), corner);
            float d = laserOutline(laserParts(in.place, in));
            if (in.hands.x == 2.0 && in.hands.w > 0.3) d = min(d, laserPhone(in.place, in, screen));
            return float4(d - 0.5 * in.seen.x * in.seen.y, in.place, in.hands.x);
            """, 8 * 6720, Rig(show, frames), u: show.u)
        let cut = answers.indices.filter { answers[$0].x <= 0 }
        let what = cut.first.map { "\(cut.count): \(answers[$0]) in row \($0 / 672 % 10)" }
        #expect(cut.isEmpty, "\(what ?? "")")
        #expect(Set(answers.map(\.w)).count == 5, "all that they do with their hands")
    }

    /// Someone who is cut off by the edge of the picture has corners of their own there, and what they are came back as
    /// 1.9999999. So they had other hair and no phone from one pixel to the next.
    @Test func aWholeNumberStaysOne() throws {
        var show = try Show()
        show.go()
        let answers = try ask(
            """
            LaserPersonOut in = {};
            in.head.z = 1.9999999;
            in.hands.x = 2.0000002;
            in.seen.w = 76.999992;
            in = laserWhole(in);
            return float4(in.head.z, in.hands.x, in.seen.w, 0.0);
            """, 1, Rig(show, [show.frame]), u: show.u)
        #expect(answers == [SIMD4(2, 2, 77, 0)])
    }

    /// Each of the three has something to say in the picture, from one end to the other.
    @Test func fogWallAndCrowdAreOptions() async throws {
        let size = SIMD2(320, 200)
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let descriptor = LaserShowVisualizer.descriptor

        func picture(_ visualizer: any Visualizer, _ option: String, _ value: Double) throws -> [UInt8] {
            let format = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size.x, height: size.y, mipmapped: false)
            (format.usage, format.storageMode) = (.renderTarget, .shared)
            let canvas = try #require(context.device.makeTexture(descriptor: format))
            var tuning = VisualizerTuning.defaults(for: descriptor)
            tuning.options[option] = value
            var snapshot = AudioSnapshot()
            snapshot.bands = snapshot.bands.map { _ in 0.6 }
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.6, 0.6, 0.6, 0.6)
            var moment = SongMoment()
            moment.energy = 0.8
            var composer = FrameComposer()
            let music = try MusicTextures(device: context.device)
            for frame in 0..<30 {
                composer.advance(
                    snapshot: snapshot, moment: moment, time: Float(frame) / 20, dt: 1 / 20,
                    reduceMotion: false, music: music)
                let uniforms = composer.uniforms(
                    tuning: tuning, descriptor: descriptor, resolution: SIMD2<Float>(size), sinceBuild: 10)
                let commands = try #require(context.queue.makeCommandBuffer())
                visualizer.draw(
                    VisualizerFrame(
                        target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                        snapshot: snapshot, music: music))
                commands.commit()
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
            }
            var bytes = [UInt8](repeating: 0, count: size.x * size.y * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: size.x * 4, from: MTLRegionMake2D(0, 0, size.x, size.y), mipmapLevel: 0)
            return bytes
        }

        for (option, low, high) in [("fog", 0.0, 2.0), ("wall", 0, 1.5), ("crowd", 0, 1)] {
            let one = try #require(await workshop.build(descriptor.make, width: size.x, height: size.y))
            let other = try #require(await workshop.build(descriptor.make, width: size.x, height: size.y))
            let (low, high) = (try picture(one, option, low), try picture(other, option, high))
            let apart = zip(low, high).count { abs(Int($0) - Int($1)) > 10 }
            #expect(apart > size.x * size.y / 5, "\(option): \(apart) bytes")
        }
    }

    // MARK: - The rig

    @Test func anAimAndItsLineAreAtRightAngles() {
        for yaw in stride(from: -Float.pi, through: .pi, by: 0.7) {
            for lift in stride(from: -Float(1.5), through: 1.5, by: 0.5) {
                for roll in stride(from: -Float(1.6), through: 1.6, by: 0.8) {
                    let axes = LaserDesk.Pose(yaw: yaw, lift: lift, roll: roll, lean: 0.3).axes
                    #expect(abs(simd_length(axes.aim) - 1) < 1e-5 && abs(simd_length(axes.across) - 1) < 1e-5)
                    #expect(abs(simd_dot(axes.aim, axes.across)) < 1e-5)
                }
            }
        }
    }

    @Test func aLaserPointsAtWhatItLooksAt() {
        let (place, point) = (SIMD3<Float>(-3, 6.8, 7.9), SIMD3<Float>(1.5, 2, 0.5))
        var pose = LaserDesk.Pose()
        pose.look(from: place, at: point)
        #expect(simd_distance(pose.axes.aim, simd_normalize(point - place)) < 1e-5)
    }

    /// Fewer and thicker things in a small window, and a stage as wide as a wide one.
    @Test func theRigFitsTheWindow() throws {
        var (counts, beams): ([Int], [Float]) = ([], [])
        for size in [SIMD2<Float>(480, 480), SIMD2(1920, 1200), SIMD2(3840, 1080)] {
            var show = try Show()
            show.resolution = size
            show.go(beats: 9)
            counts.append(show.heads.count)
            beams.append(show.lower.reduce(0) { $0 + $1.beams } / Float(show.lower.count))
            // Bytes for a buffer without a buffer go up to 4 KB.
            #expect(show.heads.count * MemoryLayout<LaserDesk.Head>.stride <= 4096)
            // The wall's texture has no more texels than that.
            #expect(show.frame.ledsAcross <= 384 && show.frame.ledsUp <= 64 && show.frame.ledsUp >= 12)
            #expect(Int(show.frame.ledsAcross).isMultiple(of: 2), "the middle is between two LEDs")
            for head in show.heads {
                #expect(abs(head.place.x) < show.frame.room && head.beams >= 1 && head.beams <= 16)
            }
        }
        #expect(counts == [5, 9, 13])
        #expect([0.5, 1, 1.6, 3.6].map(LaserDesk.jets) == [4, 4, 6, 8])
        #expect(beams[0] < 0.75 * beams[1])
    }

    /// The Render Scale can change twice a second while the GPU is busy. Every fan would open or close by a beam, and
    /// the LEDs would get another grid.
    @Test func anotherSizeWaitsForTheBarLine() throws {
        var show = try Show()
        show.go(beats: 9)
        func look() -> [Float] { show.heads.map(\.beams) + [show.frame.ledsUp, show.frame.ledsAcross] }
        let before = look()
        show.resolution *= 0.5
        show.go(beats: 2)
        #expect(look() == before)
        show.go(beats: 4)
        #expect(show.frame.ledsUp < before[9])
    }

    @Test func beamsAreAnOption() throws {
        func beams(_ value: Double) throws -> Float {
            var show = try Show()
            show.tuning.options["beams"] = value
            show.go(beats: 9)
            return show.heads.reduce(0) { $0 + $1.beams }
        }
        let usual = try beams(1)
        #expect(try beams(0.4) < 0.6 * usual)
        #expect(try beams(1.6) > 1.4 * usual)
    }

    // MARK: - The beat

    /// They sweep one step on the beat, and until the next one they stand still.
    @Test func theLasersMoveOnTheBeat() throws {
        var show = try Show()
        show.go(beats: 8)
        for beat in 8..<40 {
            let turned = show.go(beats: 1) { $0.turned }
            #expect(turned[0..<8].reduce(0, +) > 0.3, "beat \(beat)")
            #expect(turned[16...].reduce(0, +) < 0.02, "beat \(beat)")
        }
    }

    /// Speed is how far they sweep.
    @Test func speedMakesTheStepsLarger() throws {
        func turned(_ speed: Double) throws -> Float {
            var show = try Show()
            show.tuning.speed = speed
            show.go(beats: 9)
            return show.go(beats: 3) { $0.turned }.reduce(0, +)
        }
        #expect(try turned(1.3) > 2 * turned(0.3))
    }

    /// A new picture on every bar line, and the four of a Section aren't the same.
    @Test func everyBarHasACueOfItsOwn() throws {
        var show = try Show()
        show.go(beats: 4)
        var looks: [[LaserDesk.Head]] = []
        for _ in 0..<4 {
            let reach = show.go(beats: 1) { $0.heads[0].reach }
            looks.append(show.heads)
            #expect(
                reach[0] < 3 && reach[4] > reach[0] && reach[31] > 40, "the beams shoot out of the lasers")
            show.go(beats: 3)
        }
        for a in 0..<4 {
            for b in 0..<a {
                let apart = zip(looks[a], looks[b]).map {
                    abs($0.spread - $1.spread) + simd_distance($0.aim, $1.aim)
                }
                #expect(apart.reduce(0, +) > 1, "bars \(b) and \(a)")
            }
        }
    }

    @Test func everyBeatSendsAShotAlongTheBeams() throws {
        var show = try Show()
        show.go(beats: 4)
        let shots = show.go(beats: 1) { $0.frame.shot }
        #expect(shots[0] < 1.5 && shots[31] > 15)
        #expect(zip(shots.dropFirst(), shots).allSatisfy { $0 > $1 })
        #expect(show.frame.shotLight > 0.5)
    }

    /// It drifts, and the beat gives it a push.
    @Test func theBeatPushesTheFog() throws {
        var show = try Show()
        show.go(beats: 8)
        let drift = show.go(beats: 1) { $0.frame.driftFine }
        func way(_ frames: Range<Int>) -> Float {
            let off = drift[frames.upperBound] - drift[frames.lowerBound]
            return simd_length(off - off.rounded(.toNearestOrEven))
        }
        #expect(way(0..<8) > 1.5 * way(23..<31) && way(23..<31) > 0)
    }

    /// Lines and hexagons set out on the wall with every beat. What counts those here began whenever the canvas came
    /// up, so the wall was off by as much as that.
    @Test(arguments: [0, 0.4, 0.7])
    func theWallIsOnTheBeat(from beat: Double) throws {
        var show = try Show(at: beat)
        show.go(beats: 7)
        let sway = show.go(beats: 4) { ($0.frame.sway, $0.frame.sway - $0.u.beatPhase) }
        for (sway, beats) in sway {
            #expect(abs(beats - beats.rounded()) < 0.01, "\(sway)")
        }
        // It gets there without anything on the wall ever going backward.
        var late = try Show(at: beat)
        let all = late.go(beats: 8) { $0.frame.sway }
        #expect(zip(all.dropFirst(), all).allSatisfy { $0 > $1 })
    }

    /// The same where only the Hits lead: it goes by the last one.
    @Test func theWallIsOnTheHits() throws {
        var show = try Show()
        for index in 0..<11 { show.roll(sinceHit: 1 + Double(index) / 64) }
        _ = show.roll(seconds: 10) { _ in 0 }
        let hits = show.roll(seconds: 4) { $0.u.beatHit > 0.5 ? $0.frame.sway : nil }.compactMap(\.self)
        #expect(hits.count > 6)
        for sway in hits { #expect(abs(sway - sway.rounded()) < 0.05, "\(sway)") }
    }

    /// The crowd goes along with the beat, more of it the more is going on, and stops when there is none.
    @Test func theCrowdFollowsTheBeat() throws {
        func groove(energy: Double, strength: Double) throws -> Float {
            var show = try Show()
            (show.moment.energy, show.moment.drum) = (energy, energy)
            (show.moment.strength, show.moment.pulseStrength) = (strength, strength)
            show.go(beats: 12)
            let ages = show.go(beats: 1) { $0.frame.beatAge }
            if strength > 0 { #expect(ages[0] < 0.03 && abs(ages[31] - ages[0] - 31.0 / 64) < 0.01) }
            return show.frame.groove
        }
        let party = try groove(energy: 1, strength: 1)
        #expect(party > 0.8)
        #expect(try groove(energy: 0.1, strength: 1) < 0.6 * party)
        #expect(try groove(energy: 1, strength: 0) == 0)
    }

    /// Where the beat isn't known, the Hits lead, and those can be far apart or stay away. The Count waits for them,
    /// and the show doesn't.
    @Test(arguments: [1.0, 1.5, 100])
    func theShowGoesOnBetweenTheHits(apart: Double) throws {
        var show = try Show()
        var since = 0.0
        var (sway, turned) = ([Float](), [Float]())
        for _ in 0..<64 * 24 {
            since = since + 1.0 / 64 > apart ? 0 : since + 1.0 / 64
            show.roll(sinceHit: since)
            sway.append(show.frame.sway)
            turned.append(show.turned)
        }
        #expect(zip(sway.dropFirst(), sway).allSatisfy { $0 > $1 && $0 - $1 < 0.2 }, "the crowd sways")
        for second in stride(from: 4, to: 24, by: 4) {
            #expect(turned[second * 64 - 256..<second * 64].reduce(0, +) > 0.2, "until \(second) s")
        }
    }

    /// Hits come when they like, also while people are in the air. They used to be back on the floor in the next frame,
    /// or up in the air out of nowhere.
    @Test(arguments: [false, true])
    func nobodyLeaps(byHits: Bool) throws {
        var show = try Show()
        (show.moment.energy, show.bass) = (0.4, 0.1)
        var frames: [LaserDesk.Frame] = []
        if byHits {
            _ = show.roll(seconds: 12) { _ in 0 }
            (show.moment.energy, show.bass) = (0.9, 0.7)
            let hits = [0.5, 0.36, 0.5, 0.42, 0.7]
            var (since, next) = (0.0, 0)
            while frames.count < Rig.most {
                since += 1.0 / 64
                if since > hits[next % hits.count] { (since, next) = (0, next + 1) }
                show.roll(sinceHit: since)
                frames.append(show.frame)
            }
        } else {
            show.drop = 16
            show.go(beats: 16)
            show.moment.energy = 0.9
            frames = show.go(beats: Rig.most / 32) { $0.frame }
        }
        #expect(frames.map(\.jump).max()! > 0.5)
        for (a, b) in zip(frames, frames.dropFirst()) {
            #expect(a.jump == b.jump || b.beatAge < 0.02, "in the middle of a beat")
        }
        let answers = try ask(
            "return float4(laserStand(u, frames[i / 126], rows[i / 14 % 9], uint(i % 14)).place, 0.0);",
            126 * Rig.most, Rig(show, frames), u: show.u)
        let steps = zip(answers, answers.dropFirst(126)).map { $1.y - $0.y }
        #expect(steps.max()! > 0.015, "they do jump")
        #expect(steps.allSatisfy { abs($0) < 0.045 }, "\(steps.map(abs).max()!) m in one frame")
    }

    /// Between four beams and seven there is nothing to glide through, nor between one color and the other. So a laser
    /// gets others with a cut, or while it is out. Only with another cover do the colors change while it is on, and then
    /// they take a moment.
    @Test(arguments: [false, true])
    func nothingJumpsWhileItIsLit(isCalm: Bool) throws {
        var show = try Show()
        (show.isCalm, show.hasPulses) = (isCalm, isCalm)
        show.tuning.paletteIndex = Palettes.cover
        let covers = [
            CoverColors(
                SIMD3(0.9, 0.2, 0.1), SIMD3(0.1, 0.8, 0.9), SIMD3(0.9, 0.8, 0.2), SIMD3(0.2, 0.2, 0.7)),
            CoverColors(
                SIMD3(0.2, 0.5, 0.3), SIMD3(0.8, 0.5, 0.6), SIMD3(0.3, 0.3, 0.5), SIMD3(0.8, 0.8, 0.7)),
        ]
        var (changes, before, frame) = (0, show.heads, show.frame)
        for index in 0..<64 * 60 {
            show.cover = covers[index / 270 % 2]
            show.moment.section = index / 400
            show.moment.energy = index / 1200 % 2 == 0 ? 0.9 : 0.2
            show.go()
            defer { (before, frame) = (show.heads, show.frame) }
            guard !show.isCut else { continue }
            let apart = max(
                simd_distance(show.frame.first, frame.first), simd_distance(show.frame.second, frame.second))
            #expect(index == 0 || apart < 0.12, "the wall and the booth at \(Double(index) / 64) s")
            for (a, b) in zip(before, show.heads) {
                if a.beams != b.beams || simd_distance(a.color, b.color) > 0.12 {
                    changes += 1
                    #expect(max(a.beamLight, a.sheetLight) < 0.02, "at \(Double(index) / 64) s")
                }
            }
        }
        #expect(changes > 5)
    }

    @Test func withReducedMotionOnlyTheShotsRun() throws {
        var show = try Show()
        show.isCalm = true
        show.go(beats: 9)
        let frames = show.go(beats: 16) { ($0.turned, $0.frame.shot, $0.frame.jump, $0.frame.aside) }
        #expect(frames.map(\.0).reduce(0, +) < 0.01, "the lasers stand still")
        #expect(frames.allSatisfy { $0.2 == 0 && $0.3 == 0 }, "nobody jumps, and the camera stands")
        #expect(frames.map(\.1).max()! > 15)
    }

    /// A Section can last a minute, and a song doesn't stay as quiet as it began.
    @Test func withReducedMotionTheShowStillFollowsTheSong() throws {
        var show = try Show()
        show.isCalm = true
        show.moment.energy = 0.2
        show.go(beats: 8)
        let (quiet, aims) = (show, show.heads.map(\.aim))
        show.moment.energy = 0.9
        show.go(beats: 16)
        #expect(quiet.lit.count < 9 && show.lit.count == 9)
        #expect(show.frame.haze > 1.5 * quiet.frame.haze)
        // The next Section has another picture, and the lasers glide there.
        show.moment.section = 1
        let turned = show.go(beats: 12) { $0.turned }
        #expect(zip(aims, show.heads).map { simd_distance($0, $1.aim) }.max()! > 0.3)
        #expect(turned.max()! < 0.4)
    }

    /// Nothing cuts there, and a Drop still has to be one. All of the lasers used to go out and come back.
    @Test func withReducedMotionADropDissolves() throws {
        var show = try Show()
        (show.isCalm, show.moment.energy) = (true, 0.4)
        show.go(beats: 8)
        show.drop = 32
        show.go(beats: 22)
        let build = show
        show.go(beats: 2)
        show.moment.energy = 0.9
        let after = show.go(beats: 4) { $0 }
        #expect(after.allSatisfy { $0.beams > 0.4 * build.beams })
        #expect(after[26].beams > 1.4 * build.beams && after[26].lit.count == 9)
        #expect(after[64].lit.map(\.spread).max()! > 0.35)
        for (a, b) in zip(after, after.dropFirst()) {
            for (a, b) in zip(a.heads, b.heads) where min(a.beamLight, b.beamLight) > 0.02 {
                #expect(simd_distance(a.aim, b.aim) < 0.05, "what is on glides")
            }
        }
    }

    // MARK: - The Drop

    /// All beams close in the Build, the wall with them, and the lights go out for the last beat.
    @Test func aBuildClosesAndTheDropOpens() throws {
        var show = try Show()
        show.go(beats: 8)
        let open = show.lit.map(\.spread).max()!
        show.drop = 32
        let closed = show.go(beats: 22) { $0.frame.closed }
        #expect(zip(closed.dropFirst(), closed).allSatisfy { $0 >= $1 })
        #expect(show.frame.closed > 0.85 && show.lit.allSatisfy { $0.spread < 0.12 }, "closed")
        #expect(show.heads.allSatisfy { $0.sheetLight < 0.15 })
        #expect(open > 0.25)
        #expect(show.frame.light > 0.9)
        show.go(beats: 2)
        #expect(show.frame.light < 0.2, "the last beat is dark")
        let after = show.go(beats: 1) { $0 }
        #expect(after[0].frame.closed == 0 && after[0].frame.light > 0.95 && after[0].frame.blast < 0.05)
        #expect(after[8].lit.map(\.spread).max()! > 0.35, "open")
        #expect(after[8].frame.jump > 0.5 && after[31].frame.hype > 0.7, "everybody jumps")
    }

    /// `build` takes a moment to go down, and in that moment the next beat can come: the Count is a little behind a Song
    /// Map after somebody has clicked on the Drop. The lasers used to close again, right on it.
    @Test func aBeatAfterTheDropDoesNotCloseItAgain() throws {
        var show = try Show()
        // Two frames before a beat.
        (show.drop, show.easing) = (32 - 2.0 / 32, 0.25)
        show.go(beats: 31)
        let after = show.go(beats: 2) { $0 }.filter { $0.frame.blast < 1 }
        #expect(after.contains { $0.u.beatHit > 0.5 && $0.u.build > 0.5 })
        #expect(after.allSatisfy { $0.frame.closed == 0 })
    }

    /// Closed as they are, the lasers used to stand still for the last eight beats. They hop on every beat up to the
    /// dark one, whichever way they close, and the light still runs along them.
    @Test(arguments: 0..<3)
    func aBuildKeepsTheBeatToTheEnd(way: Int) throws {
        var show = try Show()
        for number in 0...way {
            let drop = Double(32 * (number + 1))
            show.drop = drop
            show.go(beats: number == way ? 16 : 32)
        }
        for beat in 16..<31 {
            let frames = show.go(beats: 1) { ($0.turned, $0.frame.shotLight) }
            #expect(frames[0..<8].map(\.0).reduce(0, +) > 0.5, "beat \(beat)")
            #expect(frames[16...].map(\.0).reduce(0, +) < 0.05, "beat \(beat)")
            #expect(frames[8].1 > 0.5, "beat \(beat)")
        }
    }

    @Test func theLasersCloseInAnotherWayEachTime() {
        let aims = (0..<3).map { way in
            LaserDesk.closing(
                way, isUpper: true, side: -0.5, place: SIMD3(-2.7, 6.9, 7.9), stage: 5.8, hop: 0, closed: 1
            ).axes.aim
        }
        for (a, b) in [(0, 1), (1, 2), (0, 2)] {
            #expect(simd_distance(aims[a], aims[b]) > 0.3, "\(a) and \(b)")
        }
    }

    /// The energy of a song goes up a moment after its Drop, and dips once more before it stays. The Drop used to have
    /// fewer lasers for it than the Build, and dimmer ones.
    @Test func aDropIsLargerThanItsBuild() throws {
        var show = try Show()
        show.moment.energy = 0.3
        show.drop = 32
        show.go(beats: 30)
        let build = show
        show.go(beats: 2)
        // Half a beat after it, and two bars.
        for (beats, energy) in [(1, 0.3), (8, 0.6)] {
            show.moment.energy = energy
            show.go(beats: beats)
            #expect(show.lit.count == 9 && show.lit.count >= build.lit.count)
            #expect(show.beams > 1.5 * build.beams, "\(show.beams) after \(build.beams)")
        }
        // Then it is the song's again, on the next bar line.
        show.moment.energy = 0.2
        show.go(beats: 16)
        #expect(show.lit.count < 9)
    }

    /// The beams are there with the Drop. What is large comes up after them, in about half a second, or the room would
    /// flash.
    @Test func theAirLightsUpAfterTheBeams() throws {
        var show = try Show()
        show.moment.energy = 0.3
        show.go(beats: 8)
        show.drop = 32
        show.go(beats: 24)
        let before = show
        show.moment.section = 1
        let after = show.go(beats: 4) { $0 }
        #expect(after[0].lit.count == 9 && after[0].heads[0].reach < 5)
        let haze = [before.frame.haze] + after.map(\.frame.haze)
        #expect(after[63].frame.haze > 1.2 * before.frame.haze)
        #expect(zip(haze.dropFirst(), haze).allSatisfy { $0 - $1 < 0.06 * haze.last! })
        #expect(after[0].frame.wall < 0.1 && after[32].frame.wall > 0.8)
        // Another Section has other colors, and the fog gets them slowly. For the last beat before the Drop it was dark.
        let (first, later) = (after[0], after[100])
        #expect(simd_distance(first.heads[0].color, before.heads[0].color) > 0.4)
        for index in 0..<9 {
            #expect(simd_distance(first.heads[index].air, before.heads[index].air) < 0.1, "\(index)")
            let head = later.heads[index]
            #expect(
                simd_distance(head.air, head.color * (head.beamLight + 0.8 * head.sheetLight)) < 0.05,
                "\(index)")
        }
        #expect(simd_distance(first.frame.airFirst, first.frame.first) > 0.3)
        #expect(simd_distance(later.frame.airFirst, later.frame.first) < 0.05)
    }

    /// The energy of a song comes a moment after the bar line that it goes up on. The lasers of that bar are the ones that
    /// it has then.
    @Test func aBarIsAsLoudAsItIsAMomentLater() throws {
        var show = try Show()
        show.moment.energy = 0.3
        show.go(beats: 8)
        show.go()
        #expect(show.isCut && show.lit.count <= 5)
        show.go()
        show.moment.energy = 0.9
        show.go(beats: 1)
        #expect(show.lit.count == 9)
    }

    /// Without a Drop it gets loud on a bar line as well, with twice as many lasers from one frame to the next. Together
    /// with the shot of that beat and with the air around them, all at once, that was a flash.
    @Test func moreLasersDoNotBringAllTheirLightAtOnce() throws {
        var show = try Show()
        show.moment.energy = 0.3
        show.go(beats: 8)
        let before = show
        show.moment.energy = 0.9
        let after = show.go(beats: 1) { $0 }
        #expect(before.lit.count <= 5 && after[0].lit.count == 9 && after[0].isCut)
        #expect(after[0].frame.shotLight < 0.2 && after[8].frame.shotLight > 0.9)
        for index in 0..<9 where before.heads[index].beamLight < 0.01 {
            let air = after.map { $0.heads[index].air.max() }
            #expect(air[0] < 0.1 * air[31] && air[16] > 0.5 * air[31], "\(index)")
        }
        // On a beat without a cut the shot is there from its first frame.
        show.go()
        #expect(!show.isCut && show.frame.shotLight > 0.9)
    }

    /// Three Drops in a row, three pictures.
    @Test func noDropLooksLikeTheLast() throws {
        var show = try Show()
        var looks: [(aims: [SIMD3<Float>], jets: Float)] = []
        for drop in stride(from: 32.0, to: 128, by: 32) {
            show.drop = drop
            while show.moment.beats < drop + 0.5 { show.go() }
            looks.append((show.heads.map(\.aim), show.frame.blastNumber))
        }
        for (a, b) in [(0, 1), (1, 2), (0, 2)] {
            #expect(zip(looks[a].aims, looks[b].aims).map(simd_distance).max()! > 0.3, "\(a) and \(b)")
            #expect(looks[a].jets != looks[b].jets)
        }
        #expect(Set((0..<5).map(LaserDesk.opening)).count == 5)
    }

    /// How far a laser fans out tells one cue from another.
    @Test func aDropOpensWithAnotherCueThanTheOneBefore() throws {
        for bar in 0..<20 {
            var show = try Show(at: Double(4 * bar))
            show.go(beats: 6)
            let before = show.heads.map(\.spread)
            show.moment.sinceDrop = 0
            show.go()
            #expect(show.isCut)
            let after = show.heads.map(\.spread)
            #expect(zip(before, after).contains { abs($0 - $1) > 0.05 }, "bar \(bar)")
        }
    }

    /// What a Drop opened with stays for the bar after it, also when it came just before the bar line.
    @Test func aDropIsNotCutShort() throws {
        var show = try Show()
        show.go(beats: 7)
        for _ in 0..<26 { show.go() }
        show.moment.sinceDrop = 0
        show.go()
        #expect(show.isCut)
        #expect(show.go(beats: 4) { $0.isCut }.allSatisfy { !$0 })
        #expect(show.go(beats: 1) { $0.isCut }.contains(true))
    }

    /// Whoever lets the Director choose sees mostly first Drops, because every canvas has a new desk. They used to open
    /// with the same cue and the same jets, after a Build that closed in the same way.
    @Test func theFirstDropDependsOnTheSong() throws {
        var (aims, jets) = (Set<[Float]>(), Set<Float>())
        for bar in 0..<5 {
            var show = try Show(at: Double(4 * bar))
            show.moment.sinceDrop = SongMoment.farAway
            show.go(beats: 6)
            show.moment.sinceDrop = 0
            show.go()
            aims.insert(show.heads.map(\.spread))
            jets.insert(show.frame.blastNumber)
        }
        #expect(aims.count >= 4 && jets.count == 3)
    }

    /// A Build that comes to nothing lets go of the lasers again.
    @Test func aBuildWithoutADropLetsGo() throws {
        var show = try Show()
        show.go(beats: 4)
        show.moment.build = 0.6
        show.go(beats: 8)
        #expect(show.frame.closed > 0.8)
        show.moment.build = 0
        show.go(beats: 2)
        #expect(show.frame.closed < 0.02)
    }

    /// The jets belong to a Drop. A loud Section that begins isn't one, and neither is a Build.
    @Test func theJetsWaitForADrop() throws {
        var show = try Show()
        show.moment.energy = 1
        for section in 0..<4 {
            show.moment.section = section
            show.go(beats: 16)
        }
        show.drop = 96
        let build = show.go(beats: 32) { $0.frame.blast }
        #expect(build.allSatisfy { $0 >= 99 })
        show.go()
        #expect(show.frame.blast < 0.05 && show.frame.blastLight == 1)
    }

    /// With system audio in a shipped app nobody knows of a Drop, but one hears the bass come back.
    @Test func whereOnlyTheHitsLeadTheJetsGoOffWithTheBass() throws {
        var show = try Show()
        (show.moment.energy, show.bass) = (0.4, 0.1)
        let quiet = show.roll(seconds: 12) { $0.frame.blast }
        #expect(quiet.allSatisfy { $0 >= 99 }, "nothing to make a show of")
        let small = show
        (show.moment.energy, show.bass) = (0.8, 0.7)
        let loud = show.roll(seconds: 4) { $0.frame }
        let start = try #require(loud.firstIndex { $0.blast < 0.05 })
        #expect(start < 32, "\(start) frames after the bass")
        #expect(loud.filter { $0.blast < 0.02 }.count == 1, "once")
        #expect(loud[start + 8].blastLight > 0.5)
        #expect(small.lit.count < 9 && show.lit.count == 9)
        // After a Build the wall is closed and comes back. Here it is on, and stays on.
        #expect(loud.allSatisfy { $0.wall >= 0.95 * small.frame.wall })
        // With a clock there would be a Drop in the song, or there is none.
        var known = try Show()
        (known.moment.energy, known.bass) = (0.4, 0.1)
        known.go(beats: 24)
        (known.moment.energy, known.bass) = (0.8, 0.7)
        #expect(known.go(beats: 8) { $0.frame.blast }.allSatisfy { $0 >= 99 })
    }

    /// Two of them are ten seconds apart at the least. A bass that comes back in that time used to be kept, and the
    /// jets went off in the tenth second, between two beats.
    @Test func aBassThatCameTooSoonIsNotMadeUpFor() throws {
        var show = try Show()
        func quiet(_ seconds: Int) {
            (show.moment.energy, show.bass) = (0.4, 0.1)
            _ = show.roll(seconds: seconds) { _ in 0 }
            (show.moment.energy, show.bass) = (0.8, 0.7)
        }
        quiet(4)
        #expect(show.roll(seconds: 1) { $0.frame.blast }.contains { $0 < 0.05 })
        quiet(4)
        let blasts = show.roll(seconds: 14) { $0.frame.blast }
        #expect(zip(blasts, blasts.dropFirst()).allSatisfy { $0 < $1 })
        // The next time it does.
        quiet(12)
        #expect(show.roll(seconds: 2) { $0.frame.blast }.contains { $0 < 0.05 })
    }

    // MARK: - The sound

    /// The ones above follow the treble and those below the bass. The middle has neither.
    @Test func eachRowOfLasersHasItsPartOfTheSpectrum() throws {
        func glow(_ part: ClosedRange<Float>) throws -> (upper: Float, lower: Float) {
            var show = try Show()
            show.bands = (0..<64).map { part.contains(Float($0) / 63) ? 0.8 : 0.05 }
            show.go(beats: 9)
            #expect(show.upper.allSatisfy { $0.low >= 0.6 } && show.lower.allSatisfy { $0.high <= 0.14 })
            return (show.upper[0].glow, show.lower[0].glow)
        }
        let (bass, middle, treble) = (try glow(0...0.14), try glow(0.2...0.6), try glow(0.65...1))
        #expect(treble.upper > 2 * bass.upper && bass.lower > 2 * treble.lower)
        #expect(middle.lower < 1.05 * treble.lower && middle.upper < 1.05 * bass.upper)
    }

    /// The light around the lasers is large, so it is slower than what it follows.
    @Test func theLightAroundThemTakesAMoment() throws {
        var show = try Show()
        show.bands = [Float](repeating: 0.1, count: 64)
        show.go(beats: 8)
        let low = show.upper[0].glow
        show.bands = [Float](repeating: 0.9, count: 64)
        let up = show.go(beats: 1) { $0.upper[0].glow }
        #expect(up[31] > 2 * low && up[0] - low < 0.4 * (up[31] - low))
        show.bands = [Float](repeating: 0.1, count: 64)
        let down = show.go(beats: 1) { $0.upper[0].glow }
        #expect(down[6] - low > 0.6 * (up[31] - low))
    }

    /// The haze is the middle's.
    @Test func theHazeFollowsTheMiddle() throws {
        func haze(_ mid: Float) throws -> Float {
            var show = try Show()
            show.mid = mid
            show.go(beats: 9)
            return show.frame.haze
        }
        #expect(try haze(0.8) > 1.7 * haze(0.1))
    }

    /// A quiet part has fewer lasers with fewer beams, and less light in the air and on the wall.
    @Test func aQuietPartIsASmallShow() throws {
        var (quiet, loud) = (try Show(), try Show())
        quiet.moment.energy = 0.3
        quiet.go(beats: 9)
        loud.go(beats: 9)
        #expect(quiet.lit.count <= 5 && loud.lit.count == 9)
        #expect(quiet.beams < 0.5 * loud.beams)
        #expect(quiet.frame.haze < 0.7 * loud.frame.haze && quiet.frame.wall < 0.7 * loud.frame.wall)
    }

    /// Nobody plays anything. The whole rig is on, its lasers move now and then, and a slow wave goes through the bands
    /// that the wall and the beams get.
    @Test func inSilenceTheRigStaysOn() throws {
        var show = try Show()
        (show.level, show.mid, show.bass) = (0, 0, 0)
        show.bands = [Float](repeating: 0, count: 64)
        show.moment.energy = 0
        var (turned, early) = (Float(0), [Float]())
        for index in 0..<64 * 20 {
            show.roll(sinceHit: 100)
            if index > 64 * 10 { turned += show.turned }
            if index == 64 * 18 { early = show.heard }
        }
        #expect(show.lit.count == 9 && show.frame.haze > 0.3 && show.frame.wall > 0.7)
        #expect(show.frame.idle > 0.99)
        #expect(turned > 0.2)
        #expect(show.heard.max()! > 0.4 && show.heard.min()! < 0.2)
        #expect(zip(early, show.heard).map { abs($0 - $1) }.max()! > 0.1)
        // As soon as there is something to hear it is gone.
        (show.level, show.bands) = (0.5, [Float](repeating: 0.01, count: 64))
        _ = show.roll(seconds: 1) { _ in 0 }
        #expect(show.heard.max()! < 0.03 && show.frame.idle < 0.01)
    }

    // MARK: - The Sections

    /// Cues, clips and colors come together again after 60 Sections and not before.
    @Test func noTwoSectionsOfASongLookTheSame() {
        for palette in [Palettes.own, 0] {
            var u = VizUniforms()
            u.palette = Float(palette)
            func look(_ section: Int) -> [Float] {
                let (first, second) = LaserDesk.colors(section: section, u, u.paletteWave)
                return [first.x, first.y, first.z, second.x, second.y, second.z]
                    + [Float(LaserDesk.clip(section: section))]
                    + LaserDesk.cues(section: section, isLoud: true).map { Float($0.rawValue) }
            }
            #expect(Set((0..<60).map(look)).count == 60)
            #expect(look(60) == look(0))
        }
        for section in 0..<12 {
            for isLoud in [true, false] {
                let cues = LaserDesk.cues(section: section, isLoud: isLoud)
                #expect(zip(cues, cues.dropFirst() + cues.prefix(1)).allSatisfy(!=), "\(cues)")
            }
        }
    }

    /// What a Section has, it has from its first bar line to its last.
    @Test func aSectionHasItsOwnColorsClipAndRiders() throws {
        var show = try Show()
        show.go(beats: 2)
        let before = show.frame
        // The Section goes up in the middle of a bar, and the show waits for the line.
        show.moment.section = 1
        show.go(beats: 1)
        #expect(show.frame.clip == before.clip && show.frame.first == before.first)
        show.go(beats: 2)
        #expect(show.frame.clip != before.clip && show.frame.riders != before.riders)
        #expect(simd_distance(show.frame.first, before.first) > 0.3)
    }

    /// Light can cut, and people can't. Those on somebody's shoulders get down before others get up.
    @Test func theRidersTakeTheirTime() throws {
        var show = try Show()
        show.go(beats: 4)
        #expect(show.frame.riding == 1)
        show.moment.section = 1
        var before = show.frame
        let after = show.go(beats: 4) { $0.frame }
        for frame in after {
            #expect(abs(frame.riding - before.riding) < 0.07)
            #expect(frame.riders == before.riders || frame.riding == 0)
            before = frame
        }
        #expect(before.riding == 1 && before.riders != after[0].riders)
    }

    /// A green has four times the light of a violet that looks as strong, and a Section must not be much darker than
    /// the last. Two colors that are opposite are gray where they meet in the fog.
    @Test func theTwoColorsOfASectionFit() {
        let covers = [
            CoverColors(
                SIMD3(0.9, 0.2, 0.1), SIMD3(0.1, 0.8, 0.9), SIMD3(0.9, 0.8, 0.2), SIMD3(0.2, 0.2, 0.7)),
            CoverColors(
                SIMD3(0.1, 0.1, 0.5), SIMD3(0.8, 0.7, 0.1), SIMD3(0.2, 0.2, 0.6), SIMD3(0.6, 0.6, 0.9)),
        ]
        for palette in 0...Palettes.cover {
            for cover in palette == Palettes.cover ? covers : covers.suffix(1) {
                for section in 0..<5 {
                    var u = VizUniforms()
                    (u.palette, u.cover) = (Float(palette), cover)
                    let (first, second) = LaserDesk.colors(section: section, u, u.paletteWave)
                    let light = [first, second].map { simd_dot($0, LaserDesk.luminance) }
                    let place = "Palette \(palette), Section \(section)"
                    #expect(light.allSatisfy { $0 > 0.19 && $0 < 0.65 }, "\(place): \(light)")
                    let apart = LaserDesk.hueApart(first, second)
                    #expect(apart < 125, "\(place): \(apart)°")
                }
            }
        }
    }

    // MARK: - For a whole evening

    /// What sways begins anew after 4,096 beats, and nobody sees it.
    @Test func afterHoursItIsStillTheSameShow() throws {
        var show = try Show()
        show.skip(beats: 4094)
        let frames = show.go(beats: 4) { $0 }
        let sways = frames.map(\.frame.sway)
        #expect(sways.max()! > 4095 && sways.last! < 3 && sways.allSatisfy { $0 < 4096 })
        for (a, b) in zip(frames, frames.dropFirst()) {
            #expect(abs(a.frame.aside - b.frame.aside) < 0.01 && abs(a.frame.now - b.frame.now) < 65)
        }
        show.go(beats: 4)
        let turned = show.go(beats: 1) { $0.turned }
        #expect(turned[0..<8].reduce(0, +) > 0.3 && turned[16...].reduce(0, +) < 0.02)
        for drift in [show.frame.drift, show.frame.driftFine] {
            #expect(drift.min() >= 0 && drift.max() <= 1, "in turns of the fog")
        }
    }

    /// The same in the shaders. What uses `sway` there has gone around a whole number of times by then.
    @Test func nothingInTheShadersJumpsAfterHours() throws {
        var (last, next) = (LaserDesk.Frame(), LaserDesk.Frame())
        (last.first, last.second, last.sway) = (SIMD3(1, 0.5, 0), SIMD3(0, 0.5, 1), 4096)
        (next.first, next.second, next.sway) = (last.first, last.second, 0)
        (last.clip, next.clip) = (1, 1)
        // A wave goes through the bands when there is nothing to hear.
        (last.idle, next.idle) = (1, 1)
        let moods = [0, 5, 77].map { "laserMood(\($0)u, f.sway / 16.0 + 0.3)" }
        // Hexagons that turn. For the bands any numbers will do.
        let leds = stride(from: -0.75, through: 0.75, by: 0.125).map {
            "laserClip(u, f, (constant float*)&u, past, float2(\($0), 0.7), 2.9, float2(0.02)), 0.0"
        }
        // Every other question is about the other frame.
        let all = moods + leds
        let answers = try ask(
            all.flatMap { [$0, $0] }, SharedShader.File("LaserShow.metal", "LaserFrame", [last, next]))
        for (index, name) in all.enumerated() {
            #expect(simd_distance(answers[2 * index], answers[2 * index + 1]) < 0.01, "\(name)")
        }
        #expect(answers.dropFirst(6).filter { $0.y > 0.01 }.count > 4, "some of the LEDs are on")
    }
}
