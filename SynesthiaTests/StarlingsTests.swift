import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the birds of Murmuration, which are on the GPU, and for whether they follow what `StarlingFlight` says.
///
/// They wait for the GPU without holding up the main actor, so they don't stand in line with the suites that play
/// songs.
@MainActor @Suite(.serialized)
struct StarlingsTests {

    // MARK: - The shaders read what Swift has written

    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        try LaidOut.check(StarlingFlight.Step(), "StarlingStep", 144, in: "Murmuration.metal")
        try LaidOut.check(
            StarlingFlight.Anchor(at: .zero, across: .zero), "StarlingAnchor", 32, in: "Murmuration.metal")
        #expect(MemoryLayout<StarlingFlight.Frame>.stride == 112)
        var frame = StarlingFlight.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index) }
        }
        let names = ["f.waves[0]", "f.waves[1]", "f.waves[2]", "f.strengths", "f.falcon", "f.falconWay"]
        let rest = "float4(f.heart, f.ruffle, f.clock, f.bank)"
        let asked = (names + [rest]).enumerated().map { "x == \($0) ? \($1) : " }.joined()
        let answers = try SharedShader.answers(
            asked + "float4(-1.0)", (0...names.count).map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Murmuration.metal", "StarlingFrame", [frame]))
        for (index, answer) in answers.enumerated() {
            let first = Float(4 * index)
            #expect(answer == SIMD4(first, first + 1, first + 2, first + 3))
        }
        #expect((frame.waves[2].x, frame.strengths.x, frame.bank) == (8, 12, 27))
    }

    /// The camera and the horizon are in the shader as well.
    @Test func theShaderSeesFromTheSamePlace() throws {
        let answer = try #require(
            try SharedShader.answers(
                "float4(kDistance, kHorizon, float(kAnchors), 0.0)", [(VizUniforms(), 0)],
                in: SharedShader.File("Murmuration.metal", "StarlingStep", [StarlingFlight.Step()])
            ).first)
        #expect(answer.x == StarlingFlight.distance && answer.z == Float(StarlingFlight.anchors))
        // What is above the horizon has to hold the highest place there is.
        #expect(StarlingFlight.walls(aspect: 1.6).z < 1 - answer.y)
    }

    /// A bird is drawn between its last two steps, and the pond mirrors it there. All of the wave functions go by it.
    @Test func aBirdIsDrawnBetweenItsSteps() throws {
        var frame = StarlingFlight.Frame()
        frame.strengths.w = 0.25
        let bird = "Starling { float4(1.0, 2.0, 3.0, 0.0), float4(4.0, 0.0, -8.0, 1.0), float4(0.0) }"
        let answers = try SharedShader.answers(
            "float4(starlingPlace(\(bird), f), 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Murmuration.metal", "StarlingFrame", [frame]))
        #expect(answers == [SIMD4(0, 2, 5, 0)])
    }

    /// Where the flock is thin a wave is dark, and where it is black already the light comes through. A wave is a
    /// narrow band, and in a coil as in a ribbon it is somewhere else a moment later.
    @Test func aWaveIsDarkWhereItIsThinAndLightWhereItIsCrowded() throws {
        var frame = StarlingFlight.Frame()
        (frame.waves[0], frame.strengths.x) = (SIMD4(0.1, 0.3, 0, 0.3), 0.8)
        func banks(_ crowded: Float) throws -> [SIMD2<Float>] {
            // From where it set out to the right.
            let places = (0..<12).map { (u: VizUniforms(), x: 0.1 + 0.05 * Float($0)) }
            return try SharedShader.answers(
                "float4(starlingBanks(float3(x, 0.3, 0.0), \(crowded), f), 0.0, 0.0)", places,
                in: SharedShader.File("Murmuration.metal", "StarlingFrame", [frame])
            ).map { SIMD2($0.x, $0.y) }
        }
        let (thin, crowded) = (try banks(0), try banks(1))
        #expect(thin[6].x > 0.7 && thin.allSatisfy { $0.y == 0 })
        #expect(crowded[6].y > 0.7 && crowded.allSatisfy { $0.x == 0 })
        for index in [0, 1, 2, 9, 10, 11] {
            #expect(thin[index].x < 0.05 && crowded[index].y < 0.05, "\(index)")
        }
    }

    // MARK: - The birds

    /// 16,000 birds that follow a flight.
    private struct Birds {
        let context: MetalRenderContext
        let flock: MurmurationVisualizer.Flock
        var count = 16_000
        private var isNew = true
        private let copy: any MTLBuffer

        init() throws {
            context = try #require(MetalRenderContext.shared)
            flock = try MurmurationVisualizer.Flock(
                MurmurationVisualizer.Pipelines(
                    device: context.device, library: context.library, pixelFormat: .bgra8Unorm),
                device: context.device)
            copy = try #require(context.device.makeBuffer(length: 16_000 * 48, options: .storageModeShared))
        }

        /// The flock of a visualizer that is on, with as many birds as there can be.
        init(of visualizer: MurmurationVisualizer) throws {
            context = try #require(MetalRenderContext.shared)
            (flock, count) = (visualizer.flock, MurmurationVisualizer.capacity)
            copy = try #require(context.device.makeBuffer(length: count * 48, options: .storageModeShared))
        }

        private func run(_ encode: (any MTLCommandBuffer) -> Void) async throws {
            let commands = try #require(context.queue.makeCommandBuffer())
            encode(commands)
            await withCheckedContinuation { done in
                commands.addCompletedHandler { @Sendable _ in done.resume() }
                commands.commit()
            }
            try #require(commands.status == .completed)
        }

        /// So many frames, each of which `next` moves the evening on by.
        mutating func fly(
            _ evening: inout StarlingEvening, frames: Int, _ next: (inout StarlingEvening) -> Void
        ) async throws {
            var isNew = isNew
            try await run { commands in
                for _ in 0..<frames {
                    next(&evening)
                    flock.fly(evening.flight, count, isNew: isNew, commands)
                    if !evening.flight.steps.isEmpty { isNew = false }
                }
            }
            self.isNew = isNew
        }

        mutating func fly(_ evening: inout StarlingEvening, to beat: Double) async throws {
            while evening.moment.beats < beat {
                try await fly(&evening, frames: min(Int((beat - evening.moment.beats) * 30) + 1, 20)) {
                    $0.go(1.0 / 60)
                }
            }
        }

        mutating func grow(to count: Int) async throws {
            try await run { flock.grow(from: self.count, to: count, $0) }
            self.count = count
        }

        /// Where they are, or one of every so many of them.
        func places(oneOf every: Int = 1) async throws -> [SIMD3<Float>] {
            let all = try await read()
            return stride(from: 0, to: count, by: every).map { all[3 * $0].xyz }
        }

        /// Which half of the flock each of them belongs to, and how crowded it is around it, 0 to 1.
        func belongings() async throws -> [(half: Int, crowded: Float)] {
            let all = try await read()
            return (0..<count).map {
                let both = all[3 * $0 + 1].w
                return (Int(both), (both - both.rounded(.down)) / 0.9)
            }
        }

        /// Where they are and which way they fly.
        func ways() async throws -> [(at: SIMD3<Float>, way: SIMD3<Float>)] {
            let all = try await read()
            return (0..<count).map { (all[3 * $0].xyz, all[3 * $0 + 1].xyz) }
        }

        private func read() async throws -> UnsafeMutablePointer<SIMD4<Float>> {
            try await run { commands in
                guard let encoder = commands.makeBlitCommandEncoder() else { return }
                encoder.copy(
                    from: flock.birds, sourceOffset: 0, to: copy, destinationOffset: 0, size: count * 48)
                encoder.endEncoding()
            }
            return copy.contents().bindMemory(to: SIMD4<Float>.self, capacity: count * 3)
        }
    }

    private func spread(_ places: [SIMD3<Float>]) -> (middle: SIMD3<Float>, most: Float) {
        let middle = places.reduce(SIMD3(repeating: 0), +) / Float(places.count)
        // Nineteen of twenty birds are nearer than that.
        return (middle, places.map { simd_distance($0, middle) }.sorted()[places.count * 19 / 20])
    }

    /// Numbers of a flock, from one of every sixteen birds.
    private struct Look: CustomStringConvertible {
        /// How far their neighbors fly the same way, -1 to 1: for all of them, and for those that have few.
        var (alike, alikeAtTheRim): (Float, Float) = (0, 0)
        /// How many birds are in reach of one, in the middle of the flock and at its rim.
        var (heart, rim): (Float, Float) = (0, 0)
        var description: String { "alike \(alike), \(heart) in the heart and \(rim) at the rim" }

        init(_ birds: [(at: SIMD3<Float>, way: SIMD3<Float>)]) {
            var (crowds, few): ([Float], Float) = ([], 0)
            for index in stride(from: 0, to: birds.count, by: birds.count / 400) {
                let one = birds[index]
                var (way, crowd) = (SIMD3<Float>(repeating: 0), Float(0))
                for other in birds where simd_distance_squared(one.at, other.at) < 0.03 * 0.03 {
                    way += simd_normalize(other.way)
                    crowd += 1
                }
                // Without the bird itself.
                way -= simd_normalize(one.way)
                crowds.append(crowd - 1)
                guard crowd > 1 else { continue }
                let same = simd_dot(way / (crowd - 1), simd_normalize(one.way))
                alike += same
                if crowd < 20 { (alikeAtTheRim, few) = (alikeAtTheRim + same, few + 1) }
            }
            (alike, alikeAtTheRim) = (alike / Float(crowds.count), alikeAtTheRim / max(few, 1))
            crowds.sort()
            (rim, heart) = (crowds[crowds.count / 10], crowds[crowds.count * 9 / 10])
        }
    }

    /// Every bird flies as its neighbors do, and they keep apart: closer together the nearer to the heart of the flock
    /// they belong. Without the first rule it is a swarm of flies, and without the second one a black string.
    @Test func neighborsFlyAlikeAndKeepApart() async throws {
        var (evening, birds, looks) = (StarlingEvening(), try Birds(), [Look]())
        for beat in [12.0, 20, 28] {
            try await birds.fly(&evening, to: beat)
            looks.append(Look(try await birds.ways()))
        }
        func mean(_ value: (Look) -> Float) -> Float { looks.map(value).reduce(0, +) / Float(looks.count) }
        #expect(mean(\.alike) > 0.8, "\(looks)")
        #expect((75...180).contains(mean(\.heart)) && mean(\.heart) > 5 * mean(\.rim), "\(looks)")
    }

    /// Where the flock is thin the treble throws single birds about.
    @Test func trebleFraysTheRim() async throws {
        func alike(_ treble: Float) async throws -> Float {
            var (evening, birds, sum) = (StarlingEvening(), try Birds(), Float(0))
            evening.snapshot.treble = treble
            for beat in [12.0, 16, 20] {
                try await birds.fly(&evening, to: beat)
                sum += Look(try await birds.ways()).alikeAtTheRim / 3
            }
            return sum
        }
        let (without, with) = (try await alike(0), try await alike(1))
        #expect(with < without - 0.05, "\(without) and \(with)")
    }

    /// They make way for the falcon, the more so the farther the slider is to the right.
    @Test func theyFearTheFalcon() async throws {
        func gap(_ option: Double) async throws -> Float {
            var (evening, birds, gaps) = (StarlingEvening(), try Birds(), [Float]())
            evening.falconry = option
            while evening.moment.beats < 34 {
                try await birds.fly(&evening, frames: 4) { $0.go(1.0 / 60) }
                // Only while it is among them.
                guard evening.moment.beats > 4, simd_distance(evening.falcon, evening.middle) < 0.1 else {
                    continue
                }
                let falcon = evening.falcon
                gaps.append(try await birds.places().map { simd_distance($0, falcon) }.sorted()[20])
            }
            return gaps.sorted()[gaps.count / 2]
        }
        let gaps = [try await gap(0), try await gap(1), try await gap(2)]
        #expect(gaps[1] > 0.05 && gaps[1] > 1.6 * gaps[0] && gaps[2] > 1.1 * gaps[1], "\(gaps)")
    }

    /// 25 seconds in which everything changes, with a Drop, by the clock and by the Hits. All of the flock is in the
    /// picture in every moment of it, it is where it is led to, and the falcon is among the birds when it is meant to
    /// be.
    @Test(arguments: [(Float(1.6), true), (3.56, true), (1, false), (3.56, false)])
    func noBirdLeavesThePicture(_ aspect: Float, _ hasClock: Bool) async throws {
        var (evening, birds) = (StarlingEvening(), try Birds())
        evening.resolution = SIMD2(1200 * aspect, 1200)
        evening.drop = 28
        var (time, sinceHit, parted) = (0.0, 0.0, -10.0)
        var outside = (0, ""), lags: [Float] = []
        var hunts: [Float] = []
        while time < 25 {
            try await birds.fly(&evening, frames: 10) { evening in
                time += 1.0 / 60
                if evening.flight.mood.parted > 0 { parted = time }
                evening.change(at: Float(time))
                if hasClock { return evening.go(1.0 / 60) }
                // Kicks that stop for a second now and then, and a quiet stretch in which there are none.
                sinceHit += 1.0 / 60
                let isQuiet = 10..<16 ~= time
                evening.snapshot.loudness = isQuiet ? -26 : -14
                if isQuiet { (evening.snapshot.bass, evening.snapshot.level) = (0.05, 0.2) }
                // It hears a Drop when the bass comes back.
                if 16..<18 ~= time { evening.snapshot.bass = 0.8 }
                if !isQuiet, sinceHit >= (time.truncatingRemainder(dividingBy: 7) < 1 ? 1 : 0.45) {
                    sinceHit = 0
                }
                evening.roll(sinceHit: sinceHit, 1.0 / 60)
            }
            let places = try await birds.places(oneOf: 5)
            var (out, middle, near) = (0, SIMD3<Float>(repeating: 0), Float.infinity)
            for place in places {
                let seen = StarlingFlight.seen(place)
                if abs(seen.x) > evening.side || seen.y < 0 || seen.y > 0.78 { out += 1 }
                middle += place / Float(places.count)
                near = min(near, simd_distance_squared(evening.falcon, place))
            }
            // While there are two of them, one can have more birds than the other.
            if time - parted > 6 { lags.append(simd_distance(middle, evening.middle)) }
            if out > outside.0 { outside = (out, "at \(time) s") }
            if evening.hasFalcon, evening.flight.mood.tight < 0.1,
                simd_distance(evening.falcon, evening.middle) < 0.12
            {
                hunts.append(near.squareRoot())
            }
        }
        #expect(!evening.partings.isEmpty)
        #expect(outside.0 == 0, "\(outside)")
        // It was a picture's height and a half in the widest window once, and the falcon hunted where nobody was. Another
        // GPU rounds in another way, and then every bird flies elsewhere: here it is between 0.06 and 0.155.
        lags.sort()
        #expect(lags[lags.count / 2] < 0.2 && lags.last! < 0.45, "\(lags[lags.count / 2]), \(lags.last!)")
        // They keep about a tenth away from it.
        #expect(hunts.count > 2 && hunts.sorted()[hunts.count * 3 / 4] < 0.22, "\(hunts)")
    }

    /// Every way in which a Drop can part them, in a Build that somebody knows the end of and out of nowhere, as in a
    /// First Play. Both halves are whole, apart from each other and in the picture, and neither is flat against its
    /// edge.
    @Test(arguments: [Float(1), 1.6]) func aDropPartsTheBirds(_ aspect: Float) async throws {
        let walls = StarlingFlight.walls(aspect: aspect)
        for (turn, start) in [14.0, 19, 24, 29].enumerated() {
            let isKnown = (turn % 2 == 0) == (aspect == 1)
            var (evening, birds) = (StarlingEvening(), try Birds())
            evening.resolution = SIMD2(1200 * aspect, 1200)
            evening.moment.section = turn
            if isKnown { evening.drop = start }
            try await birds.fly(&evening, to: start)
            evening.drop = start
            let before = try await birds.places()
            for beats in [0.5, 1, 2, 3] {
                try await birds.fly(&evening, to: start + beats)
                let places = try await birds.places(oneOf: 4)
                let seen = places.map(StarlingFlight.seen)
                let out = seen.filter { abs($0.x) > evening.side || $0.y > 0.78 || $0.y < 0 }.count
                // A hundredth of the width at the edge would hold a third of a flock that is pressed against it.
                let flat = seen.filter { abs($0.x) > walls.x - 0.03 || $0.y > walls.z - 0.03 }.count
                let what = "\(turn), known: \(isKnown), \(beats) beats after it"
                #expect(out == 0, "\(what)")
                #expect(flat < places.count / 20, "\(flat), \(what)")
            }
            let after = try await birds.places(), belongings = try await birds.belongings()
            let halves = [0, 1].map { half in after.indices.filter { belongings[$0].half == half } }
            #expect(halves.allSatisfy { $0.count > birds.count / 5 }, "\(halves.map(\.count))")
            // Each of them went with the side that it was on.
            let line = try #require(evening.partings.last), center = spread(before).middle
            let same = halves[0].count { simd_dot(before[$0] - center, line) > 0 }
            #expect(same > halves[0].count * 18 / 25, "\(same) of \(halves[0].count)")
            let middles = halves.map { half in spread(half.map { after[$0] }).middle }
            let gap = simd_distance(middles[0], middles[1])
            #expect(gap > 0.55 * simd_length(StarlingFlight.parting(0, walls: walls)), "\(gap)")
            let (way, between) = ((middles[0] - middles[1]) / gap, (middles[0] + middles[1]) / 2)
            let left = after.count { abs(simd_dot($0 - between, way)) < 0.03 }
            #expect(left < birds.count / 10, "\(left)")
        }
    }

    /// Half a minute with a Build and a Drop. They are together, a coil that turns before the Drop and is tighter at
    /// the end of the Build than in the middle of it, and one flock again some bars after it.
    @Test func theBirdsFollow() async throws {
        var (evening, birds) = (StarlingEvening(), try Birds())
        evening.drop = 32
        for beat in stride(from: 4.0, through: 16, by: 4) {
            try await birds.fly(&evening, to: beat)
            let most = spread(try await birds.places()).most
            #expect(most > 0.1 && most < 0.75, "\(most) on beat \(beat)")
            // It is smoke in most places and black in some, and a wave is dark in the one and light in the other.
            let crowds = try await birds.belongings().map(\.crowded).sorted()
            #expect(crowds[8_000] < 0.1 && crowds[14_400] > 0.1, "\(crowds[8_000]) and \(crowds[14_400])")
        }
        try await birds.fly(&evening, to: 25)
        let half = spread(try await birds.places()).most
        // All of them fly round its eye.
        var round: Float = 0
        for beat in [26.0, 27, 28] {
            try await birds.fly(&evening, to: beat)
            let step = try #require(evening.flight.steps.last), ways = try await birds.ways()
            for bird in ways {
                let around = simd_cross(step.spin.xyz, bird.at - step.eye.xyz)
                round += simd_dot(simd_normalize(around), simd_normalize(bird.way)) / Float(3 * ways.count)
            }
        }
        #expect(round > 0.86, "\(round)")
        try await birds.fly(&evening, to: 31)
        #expect(try await spread(birds.places()).most < min(0.8 * half, 0.24), "\(half)")
        // Black everywhere, so every wave is light.
        #expect(try await birds.belongings().allSatisfy { $0.crowded > 0.9 })
        try await birds.fly(&evening, to: 48)
        #expect(try await spread(birds.places()).most < 0.7)
    }

    /// Somebody moves the slider to the right. The new birds come out of the flock and not from where they were left.
    @Test func moreBirdsComeOutOfTheFlock() async throws {
        var (evening, birds) = (StarlingEvening(), try Birds())
        birds.count = 4_000
        try await birds.fly(&evening, to: 24)
        let before = try await birds.places()
        try await birds.grow(to: 16_000)
        let after = try await birds.places()
        #expect(Array(after.prefix(4_000)) == before)
        for index in stride(from: 4_000, to: 16_000, by: 97) {
            let near = before.map { simd_distance_squared($0, after[index]) }.min() ?? 1
            #expect(near < 0.015 * 0.015, "\(index)")
        }
        try await birds.fly(&evening, to: 25)
        #expect(try await abs(spread(birds.places()).most - spread(before).most) < 0.25)
    }

    // MARK: - On the canvas

    /// As many as the slider says, and at its right end there is room for all of them.
    @Test func theOptionIsHowManyThereAre() {
        let counts = [Float(0), 0.3, 1, 1.6].map(MurmurationVisualizer.count)
        #expect(counts == [1, 39_000, 130_000, 208_000] && counts[3] == MurmurationVisualizer.capacity)
    }

    /// What `VisualizerWorkshop` hands over is a flock already, and not birds that still look for their places. Then
    /// somebody has only a few of them for some seconds, and all of them after that.
    @Test func itDrawsAFlockFromTheFirstFrameOn() async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let visualizer = try #require(
            await workshop.build(MurmurationVisualizer.descriptor.make, width: 320, height: 200)
                as? MurmurationVisualizer)
        let birds = try Birds(of: visualizer)
        func look() async throws -> (Look, spread: Float) {
            let ways = try await birds.ways()
            // As many as in the other tests, from the first one to the last.
            return (
                Look(stride(from: 0, to: ways.count, by: 13).map { ways[$0] }), spread(ways.map(\.at)).most
            )
        }
        let first = try await look()
        #expect(first.0.heart < 250 && first.0.alike > 0.8 && first.spread > 0.2, "\(first)")

        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 320, height: 200, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .private
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        let music = try MusicTextures(device: context.device)
        var evening = StarlingEvening()
        for frame in 0..<200 {
            evening.go(1.0 / 60)
            var uniforms = evening.u
            uniforms[parameter: MurmurationVisualizer.Opt.birds] = frame < 190 ? 0.3 : 1.6
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: evening.snapshot, music: music))
            commands.commit()
            #expect(visualizer.flying == (frame < 190 ? 39_000 : 208_000))
        }
        let ways = try await birds.ways()
        let old = spread(ways.prefix(39_000).map(\.at))
        let new = spread(ways.dropFirst(39_000).map(\.at))
        #expect(simd_distance(old.middle, new.middle) < 0.03, "\(old) and \(new)")
        #expect(abs(old.most - new.most) < 0.05, "\(old) and \(new)")
    }
}

/// Whether a struct that Swift hands to a shader has the same fields there, in the same places.
@MainActor
enum LaidOut {
    static func check<Value: BitwiseCopyable>(
        _ value: Value, _ name: String, _ size: Int, in file: String
    ) throws {
        #expect(MemoryLayout<Value>.stride == size)
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let asked = fields.enumerated().map { index, field in
            let value =
                switch field.1 {
                case is SIMD4<Float>: "f.\(field.0)"
                case is SIMD2<Float>: "f.\(field.0).xyxy"
                default: "float4(f.\(field.0))"
                }
            return "x == \(index) ? \(value) : "
        }
        let answers = try SharedShader.answers(
            asked.joined() + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File(file, name, [value]))
        for (field, answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch field.1 {
                case let four as SIMD4<Float>: four
                case let two as SIMD2<Float>: SIMD4(two.x, two.y, two.x, two.y)
                default: SIMD4(repeating: try #require(field.1 as? Float))
                }
            #expect(answer == expected, "\(name).\(field.0)")
        }
    }
}
