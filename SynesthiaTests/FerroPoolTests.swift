import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Ferrofluid that has a memory, for the lattice that its spikes stand on, and for
/// what the shaders make of both.
@MainActor
@Suite(.takesTurns)
struct FerroPoolTests {

    /// A pool as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Pool {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var isCalm = false
        var speed = 1.0
        var sensitivity = 1.0
        var palette = Palettes.own
        var options: [String: Double] = [:]
        var resolution = SIMD2<Float>(1920, 1200)
        var snapshot = AudioSnapshot()

        private(set) var u = VizUniforms()
        private(set) var frame = FerroPool.Frame()
        private(set) var pool = FerroPool()
        /// How far the lamps have gone around, without the circle.
        private(set) var way = 0.0
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init() {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength) = (4, 1)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 60) {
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
            if moment.sinceDrop < SongMoment.farAway { moment.sinceDrop += dt / moment.period }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how
        /// long ago the last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        /// One after its first frame, with nothing in the sound.
        static let first = {
            var pool = Pool()
            pool.moment.pulseStrength = 0
            pool.go()
            return pool
        }()

        /// Its frame without anything that goes by the beat or breathes.
        var still: FerroPool.Frame {
            var still = frame
            (still.waveStrength, still.idle, still.swell, still.lonely) = (.zero, 0, 0, 0)
            return still
        }

        private mutating func draw(_ dt: Double) {
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: FerrofluidVisualizer.descriptor)
            (tuning.speed, tuning.sensitivity, tuning.paletteIndex) = (speed, sensitivity, palette)
            tuning.options.merge(options) { $1 }
            u = composer.uniforms(
                tuning: tuning, descriptor: FerrofluidVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            let last = frame.lampPlace.a
            frame = pool.advance(u, snapshot.bands, palette: u.paletteWave)
            let now = frame.lampPlace.a
            let step = atan2(now.x * last.y - now.y * last.x, now.x * last.x + now.y * last.y)
            if last != .zero { way += Double(step) }
        }
    }

    private static func file(_ frames: [FerroPool.Frame]) -> SharedShader.File {
        SharedShader.File("Ferrofluid.metal", "FerroFrame", frames)
    }

    /// Where a point of the pool is in the picture, from -1 to 1 both ways, as the shader has it.
    private static func seen(_ point: String, _ pools: [Pool]) throws -> [SIMD2<Float>] {
        try SharedShader.answers(
            "ferroProject(u, f, \(point))", pools.map { ($0.u, 0) }, in: file(pools.map(\.frame))
        ).map { SIMD2($0.x, $0.y) / $0.w }
    }

    /// The six places of the lattice around the middle.
    private static let around = [
        "int2(1, 0)", "int2(0, 1)", "int2(-1, 1)", "int2(-1, 0)", "int2(0, -1)", "int2(1, -1)",
    ]

    /// How high the six spikes stand that are so many places from the middle, for every ring of the lattice,
    /// with these bands. The shader works them out as in a frame.
    private static func spikes(
        _ frames: [FerroPool.Frame], _ u: VizUniforms = Pool.first.u, bands: [Float], rings: Int = 7
    ) throws -> [[[Float]]] {
        // Six of them in every ring. `numbers` in `SharedShader` are the bands, so there are at least 64
        // questions.
        let count = max(frames.count * rings * 6, 64)
        let (side, ring) = ("index / \(frames.count) % 6", "int(index / \(frames.count) / 6 % \(rings))")
        let way = around.enumerated().map { "\(side) == \($0) ? \($1) : " }.joined() + "int2(0)"
        let cell = "(\(way)) * \(ring)"
        let answers = try SharedShader.answers(
            "ferroSpike(\(cell), u, numbers, f)", (0..<count).map { (u, bands[$0 % bands.count]) },
            in: file(frames))
        return frames.indices.map { frame in
            (0..<rings).map { ring in (0..<6).map { answers[frame + (ring * 6 + $0) * frames.count].x } }
        }
    }

    /// The same, on average in every ring.
    private static func heights(
        _ frames: [FerroPool.Frame], _ u: VizUniforms = Pool.first.u, bands: [Float], rings: Int = 7
    ) throws -> [[Float]] {
        try spikes(frames, u, bands: bands, rings: rings).map { $0.map { $0.reduce(0, +) / 6 } }
    }

    /// What a place of the liquid sends to the eye, and in `w` how unsharp that is: the side of a spike with
    /// this slope, or what is flat.
    private static func light(
        at place: String, slope: SIMD2<Float> = .zero, _ frames: [FerroPool.Frame],
        numbers: [Float] = [0]
    ) throws -> [SIMD4<Float>] {
        let high: Float = slope == .zero ? 0 : 0.7
        let surface = "FerroSurface{\(high), \(high), float2(\(slope.x), \(slope.y)), \(high), \(high)}"
        return try SharedShader.answers(
            "ferroLiquid(\(place), \(surface), ferroEye(f), float4(0.0), u, f)",
            numbers.flatMap { number in frames.map { _ in (Pool.first.u, number) } }, in: file(frames))
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<FerroPool.Frame>.stride == 384)
        var frame = FerroPool.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: frame).children.flatMap { field -> [(String, Any)] in
            guard let lamps = field.value as? FerroPool.Lamps else { return [(field.label!, field.value)] }
            return Mirror(reflecting: lamps).children.enumerated().map {
                ("\(field.label!)[\($0)]", $1.value)
            }
        }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) }, in: Self.file([frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    // MARK: - The lattice

    /// One cell is a hexagon without holes, and all of its triangles face the same way.
    @Test(arguments: [FerrofluidVisualizer.meshes.near, FerrofluidVisualizer.meshes.far])
    func aCellIsAWholeHexagon(rings: Int, sides: Int) {
        let (points, indices) = FerrofluidVisualizer.patch(rings: rings, sides: sides)
        let areas = stride(from: 0, to: indices.count, by: 3).map { at in
            let (a, b, c) = (
                points[Int(indices[at])], points[Int(indices[at + 1])], points[Int(indices[at + 2])]
            )
            return ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
        }
        #expect(areas.allSatisfy { $0 > 0 })
        // Its neighbors are a whole unit away, and it overlaps them a little.
        let hexagon = Float(3).squareRoot() / 2
        #expect((hexagon...hexagon * 1.01).contains(areas.reduce(0, +)))
    }

    /// Along the edge between a fine mesh and a coarse one both have the same corners. With other ones there
    /// were holes, and what is behind the liquid flickered in them.
    @Test func theTwoMeshesMeet() {
        let meshes = FerrofluidVisualizer.meshes
        let edges = [meshes.near, meshes.far].map {
            Array(FerrofluidVisualizer.patch(rings: $0.rings, sides: $0.sides).points.suffix($0.sides))
        }
        #expect(edges[0] == edges[1])
    }

    /// The spikes come from the middle out. The first 37 get the finer mesh, and those are whole rings.
    @Test func theSpikesComeFromTheMiddleOut() {
        let cells = FerrofluidVisualizer.byDistance
        let distances = cells.map { $0.x * $0.x + $0.x * $0.y + $0.y * $0.y }
        #expect(cells.first == .zero && Set(cells).count == cells.count)
        #expect(distances == distances.sorted())
        #expect(distances[36] < distances[37])
    }

    /// The bass lifts the middle and the treble the rim.
    @Test func theBassLiftsTheMiddleAndTheTrebleTheRim() throws {
        let count = AudioSnapshot.bandCount
        func only(_ loud: Range<Int>) throws -> [Float] {
            try Self.heights([Pool.first.still], bands: (0..<count).map { loud.contains($0) ? 1 : 0 })[0]
        }
        let (bass, middle, treble) = (
            try only(0..<count / 5), try only(count * 2 / 5..<count * 3 / 5), try only(count * 4 / 5..<count)
        )
        #expect(bass[0] > 0.6 && bass[5] < 0.02, "\(bass)")
        #expect(middle[0] < 0.02 && middle.max()! > 0.2, "\(middle)")
        #expect(treble[0] < 0.02 && treble.max()! > 0.1, "\(treble)")
        let highest = try [bass, middle, treble].map { try #require($0.firstIndex(of: $0.max()!)) }
        #expect(highest[0] < highest[1] && highest[1] < highest[2], "\(highest)")
    }

    /// Sensitivity reaches everything that listens: the bands, and what says that something is playing.
    @Test func sensitivityReachesTheSpikesAndTheBreathing() {
        let pools = [0.2, 1, 3].map { sensitivity in
            var pool = Pool()
            (pool.sensitivity, pool.moment.pulseStrength) = (sensitivity, 0)
            (pool.snapshot.bands, pool.snapshot.level) = (.init(repeating: 0.4, count: 64), 0.1)
            for _ in 0..<240 { pool.go() }
            return pool
        }
        for (pool, height) in zip(pools, [0.08, 0.4, 0.784] as [Float]) {
            #expect(pool.pool.bands.allSatisfy { abs($0 - height) < 0.01 })
        }
        #expect(pools[0].frame.idle > pools[1].frame.idle + 0.2)
        #expect(pools[1].frame.idle > pools[2].frame.idle + 0.2)
    }

    /// In a very wide window there are more spikes, and the table that the shaders read has room for all of
    /// them.
    @Test func everyWindowHasRoomForItsSpikes() throws {
        var pools: [Pool] = []
        for size in [SIMD2<Float>(480, 480), SIMD2(1920, 1200), SIMD2(5120, 1440), SIMD2(1200, 1920)] {
            var pool = Pool()
            pool.resolution = size
            pool.go()
            pools.append(pool)
            let rings = pool.frame.rings
            #expect(rings < 41 && Int(3.7 * rings * rings) + 7 <= FerrofluidVisualizer.byDistance.count)
        }
        let answers = try SharedShader.answers(
            "float4(ferroRings(1.12 * max(f.wide, f.deep), f).x + 1.0, ferroRings(ferroRadius(3.0, f), f).x, "
                + "ferroTone(x), ferroTone(x + 0.1))",
            [0, 0.3, 0.6, 0.9].enumerated().map { (pools[$0].u, $1) }, in: Self.file(pools.map(\.frame)))
        for (pool, answer) in zip(pools, answers) {
            #expect(abs(answer.x - pool.frame.rings) < 1e-2)
            #expect(abs(answer.y - 3) < 1e-2)
            #expect(answer.w > answer.z + 0.05)
        }
        #expect(answers[0].z < 0.05 && answers[3].w > 0.95)
    }

    /// The more pool there is, the smaller the island of spikes. With the least of it in the widest
    /// window there is still room for every spike in the table, and the lamps stand behind the last one.
    @Test func poolIsWhatTheSpikesLeaveFree() throws {
        let pools = [0.0, 1, 2].map { amount in
            var pool = Pool()
            pool.resolution = SIMD2(5120, 1440)
            pool.options["pool"] = amount
            pool.go()
            return pool
        }
        let islands = pools.map { $0.frame.wide * $0.frame.deep }
        #expect(islands[0] > islands[1] && islands[1] > 2 * islands[2])
        for pool in pools {
            let rings = pool.frame.rings
            #expect(rings < 41 && Int(3.7 * rings * rings) + 7 <= FerrofluidVisualizer.byDistance.count)
        }
        let rooms = try SharedShader.answers(
            "float4(f.room - 1.12 * f.wide)", pools.map { ($0.u, 0) }, in: Self.file(pools.map(\.frame))
        )
        #expect(rooms.allSatisfy { $0.x > 0 })
    }

    /// Every Option does what its name says, from one end to the other.
    @Test func everyOptionDoesSomething() throws {
        func ends(_ option: String) throws -> [Pool] {
            let range = try #require(
                FerrofluidVisualizer.descriptor.options.first { $0.id == option }
            ).range
            return [range.lowerBound, range.upperBound].map { value in
                var pool = Pool.first
                pool.options[option] = value
                pool.go()
                return pool
            }
        }
        let bands = [Float](repeating: 0.5, count: 64)
        let spikes = try ends("spikes").map { try Self.heights([$0.still], $0.u, bands: bands)[0] }
        for (low, high) in zip(spikes[0], spikes[1]) { #expect(high > 2 * low && low > 0) }
        let lamps = try ends("lamps").map { $0.frame.lampColor.a.max() }
        #expect(lamps[1] > 3 * lamps[0] && lamps[0] > 0)
        let film = try ends("film").map(\.frame)
        #expect(film[0].filmStrength == 0 && film[1].filmStrength > 0.3)
        // Its colors take over from those of the lamps, so it changes the hue and not only how bright it is.
        let hues = try Self.light(at: "float2(0.3, 0.6)", slope: [0.3, -1], film).map {
            simd_normalize(SIMD3($0.x, $0.y, $0.z))
        }
        #expect(simd_distance(hues[0], hues[1]) > 0.1, "\(hues)")
        let pool = try ends("pool").map(\.frame)
        #expect(pool[0].wide > 1.5 * pool[1].wide && pool[0].waves < pool[1].waves)
    }

    // MARK: - The beat

    /// A ring runs from the middle to the rim on every beat, and all of the spikes jump a little.
    @Test func aBeatRunsToTheRim() throws {
        let ages: [Float] = [100, 0, 0.08, 0.2]
        let frames = ages.map { age in
            var frame = Pool.first.still
            (frame.waveAge[0], frame.waveStrength[0]) = (age, 1)
            return frame
        }
        let heights = try Self.heights(frames, bands: .init(repeating: 0.5, count: 64), rings: 6)
        let jumps = heights.dropFirst().map { zip($0, heights[0]).map { $0 / $1 - 1 } }
        #expect(jumps[0].allSatisfy { $0 > 0.05 }, "\(jumps[0])")
        let places = try jumps.map { try #require($0.firstIndex(of: $0.max()!)) }
        #expect(places == places.sorted() && places[0] == 0 && places.last! >= 4, "\(places)")
    }

    /// It shows on the open pool as well, as a ripple that bends what it mirrors.
    @Test func aBeatRipplesTheOpenPool() throws {
        let frames = [0, 1].map { (strength: Float) in
            var frame = Pool.first.still
            (frame.waveAge[0], frame.waveStrength[0]) = (0.3, strength)
            return frame
        }
        let places = (0..<32).map { 1.2 + 0.025 * Float($0) }
        let lights = try Self.light(at: "float2(x, 0.0)", frames, numbers: places)
        let changes = stride(from: 0, to: lights.count, by: 2).map { at in
            abs(lights[at + 1].y / lights[at].y - 1)
        }
        #expect(changes.max()! > 0.02, "\(changes)")
    }

    /// Where a loud part has no beats that anybody could tell, slow waves run through the spikes.
    @Test func withoutBeatsSlowWavesRunThrough() throws {
        let frames = (0..<8).map { step in
            var frame = Pool.first.still
            (frame.lonely, frame.drift) = (0.5, Float(step) * 0.3)
            return frame
        }
        let heights = try Self.heights(frames, bands: .init(repeating: 0.6, count: 64), rings: 5)
        for ring in 0..<5 {
            let through = heights.map { $0[ring] }
            #expect(through.max()! > 1.2 * through.min()!, "\(ring): \(through)")
        }
    }

    /// The colored lamps flare with it, and the pale one doesn't.
    @Test func aBeatMakesTheLampsFlare() {
        var pool = Pool()
        for _ in 0..<61 { pool.go() }
        let start = pool.frame.lampColor
        #expect(pool.frame.waveAge[0] < 0.02)
        for _ in 0..<25 { pool.go() }
        #expect(start.a.max() > 1.15 * pool.frame.lampColor.a.max())
        #expect(abs(start.c.max() / pool.frame.lampColor.c.max() - 1) < 1e-3)
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat, for a second and
    /// longer. Whatever travels has to go on in every frame of that, and every Hit has to send out a
    /// wave.
    @Test(arguments: [0.5, 1, 1.5])
    func itGoesOnWhileTheCountWaits(every distance: Double) {
        var pool = Pool()
        var (waits, waves) = (0, 0)
        for step in 0..<Int(20 * 64) {
            let (time, before) = (Double(step) / 64, pool)
            pool.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += pool.moment.beats == before.moment.beats ? 1 : 0
            waves += pool.frame.waveAge[0] < before.frame.waveAge[0] ? 1 : 0
            #expect(pool.way > before.way)
            #expect(pool.frame.drift != before.frame.drift && pool.frame.film != before.frame.film)
            // The wave of the last Hit is on its way to the rim, and it doesn't wait either.
            let age = pool.frame.waveAge[0] - before.frame.waveAge[0]
            #expect(age < 0 || abs(age - 1 / 64) < 1e-4)
        }
        #expect(distance == 0.5 || waits > 100)
        #expect(abs(Double(waves) - 16 / distance) <= 1.5, "\(waves)")
    }

    /// The lamps jump on a beat and hardly move between two, and they come as far at any frame rate.
    @Test func theLampsGoByTheBeatAtAnyFrameRate() {
        let ways = [30.0, 60, 120].map { rate in
            var pool = Pool()
            var (after, later) = (0.0, 0.0)
            for _ in 0..<Int(16 * rate) {
                let before = pool.way
                pool.go(1 / rate)
                if pool.moment.beatPhase < 0.4 {
                    after += pool.way - before
                } else {
                    later += pool.way - before
                }
            }
            #expect(after > 3 * later)
            return pool.way
        }
        #expect(abs(ways[0] / ways[1] - 1) < 0.02 && abs(ways[2] / ways[1] - 1) < 0.02, "\(ways)")
        #expect(ways[1] > 1)
    }

    /// How far a beat pushes them is up to Speed, and it is much less around a Drop, where the camera takes
    /// them through the picture already.
    @Test func aBeatPushesTheLampsLessAfterADrop() {
        func way(speed: Double, sinceDrop: Double = SongMoment.farAway) -> Double {
            var pool = Pool()
            for _ in 0..<58 { pool.go() }
            (pool.speed, pool.moment.sinceDrop) = (speed, sinceDrop)
            let before = pool.way
            for _ in 0..<30 { pool.go() }
            return pool.way - before
        }
        let ways = [1, 2, 3].map { way(speed: $0) }
        #expect(ways[1] > 1.8 * ways[0] && ways[2] > 2.7 * ways[0], "\(ways)")
        #expect(way(speed: 1, sinceDrop: 0) < 0.6 * ways[0])
    }

    /// Everything wraps around in time, and what adds it up is exact enough. After these two hours a Float
    /// would be a second behind.
    @Test func nothingGrowsForever() {
        var pool = Pool()
        pool.speed = 3
        for _ in 0..<20_000 { pool.go(0.09) }
        let drift = (20_000 * Double(Float(0.09) * 3)).truncatingRemainder(dividingBy: 20 * .pi)
        #expect(abs(Double(pool.frame.drift) - drift) < 0.01)
        for value in [pool.frame.drift, pool.frame.turn, pool.frame.film] {
            #expect((0..<63).contains(value))
        }
        let before = pool
        pool.go()
        #expect(pool.way > before.way && pool.way - before.way < 0.2)
    }

    // MARK: - Build and Drop

    /// Without a Song Map a Drop comes when `build` is at about 0.4. By then the liquid stands in the
    /// middle. With one it goes on to 1, and a crown grows around it.
    @Test func aBuildDrawsTheLiquidToTheMiddle() {
        var pool = Pool()
        for _ in 0..<120 { pool.go() }
        #expect(pool.frame.drawn == 0 && pool.frame.tower == 0)
        for step in 0..<480 {
            pool.moment.build = 0.42 * Double(step) / 480
            pool.go()
        }
        #expect(pool.frame.drawn > 0.75 && pool.frame.tower > 0.6 && pool.frame.crown == 0)
        for step in 0..<240 {
            pool.moment.build = 0.42 + 0.58 * Double(step) / 240
            pool.go()
        }
        #expect(pool.frame.drawn > 0.98 && pool.frame.crown > 0.5)
        // Every beat stretches what stands there.
        var towers: [Float] = []
        for _ in 0..<30 {
            pool.go()
            towers.append(pool.frame.tower)
        }
        #expect(towers.max()! > 1.08 * towers.min()!)
    }

    /// One spike, three of them, or one with six around it, each with more around it at the end. The rest of
    /// the pool is nearly flat however loud it is, but not quite, or a wide window would be empty.
    @Test func everyBuildMakesAnotherFigure() throws {
        let frames = [0.45, 1].flatMap { build in
            (0..<3).map { section in
                var pool = Pool()
                (pool.moment.section, pool.moment.build) = (section, build)
                pool.go()
                return pool.still
            }
        }
        let spikes = try Self.spikes(frames, bands: .init(repeating: 1, count: 64))
        for (index, rings) in spikes.enumerated() {
            let (middle, around, isOver) = (rings[0][0], rings[1].sorted(), index >= 3)
            switch index % 3 {
            case 0: #expect(middle > 1.1 && around[5] < (isOver ? 0.9 : 0.5), "\(rings)")
            case 1:
                #expect(around[3] > 1.1 && around[2] < 0.1, "\(rings)")
                #expect(isOver ? middle > 0.6 : middle < 0.1, "\(rings)")
            default: #expect(middle > 1.1 && around[0] > 0.5, "\(rings)")
            }
            for ring in rings[4...] {
                #expect(ring.allSatisfy { $0 < 0.2 } && ring.max()! > 0.02, "\(ring)")
            }
        }
    }

    /// The wave of a Drop goes over the whole pool within a second, and there is light in it.
    @Test func aDropRunsToTheRim() throws {
        let frames = [100, 0.05, 0.2, 0.45].map { (age: Float) in
            var frame = Pool.first.still
            (frame.dropAge, frame.dropStrength) = (age, age < 100 ? 1 : 0)
            return frame
        }
        let heights = try Self.heights(frames, bands: .init(repeating: 0, count: 64), rings: 6)
        #expect(heights[0].allSatisfy { $0 < 0.02 })
        let places = try heights.dropFirst().map { try #require($0.firstIndex(of: $0.max()!)) }
        #expect(places == places.sorted() && places[0] == 0 && places.last! >= 4, "\(places)")
        #expect(heights.dropFirst().allSatisfy { $0.max()! > 0.1 })

        // It comes up with the wave, because all of it out of a dark Build would be a flash.
        var pool = Pool.first
        #expect(pool.frame.shine < 1e-6)
        pool.moment.sinceDrop = 0
        pool.go()
        #expect(pool.frame.shine < 0.1)
        for _ in 0..<15 { pool.go() }
        #expect(pool.frame.shine > 0.7)
        // Where the wave has been, and not yet at the rim.
        let lit = [0, pool.frame.shine].map { shine in
            var frame = Pool.first.still
            (frame.dropAge, frame.shine) = (0.02, shine)
            return frame
        }
        let (near, far) = (
            try Self.light(at: "float2(0.1, 0.2)", slope: [0.3, -1], lit),
            try Self.light(at: "float2(0.0, 0.95 * f.deep)", slope: [0.3, -1], lit)
        )
        #expect(near[1].y > 1.5 * near[0].y && far[1].y < 1.25 * far[0].y, "\(near) \(far)")
    }

    /// The music changes in the middle of a Build that was held for long, and there is no Drop. It lets go,
    /// and nothing of it is left that would be drawn every frame.
    @Test func aBuildWithoutADropLetsGo() {
        var pool = Pool()
        pool.moment.build = 0.8
        for _ in 0..<600 { pool.go() }
        #expect(pool.frame.drawn > 0.98)
        pool.moment.build = 0
        for _ in 0..<240 { pool.go() }
        #expect(pool.frame.drawn < 0.02 && abs(pool.frame.tower) < 0.05)
        for _ in 0..<120 { pool.go() }
        #expect(pool.frame.drawn == 0 && pool.frame.mirrors == 0)
    }

    /// Three Builds in a row each have another figure, and the waves of their Drops come from other
    /// places. A position that is corrected by half a beat right after a Drop isn't another one.
    @Test func everyDropIsOneAndEveryOneIsAnother() {
        var pool = Pool()
        var (figures, places) = (Set<Float>(), Set<SIMD2<Float>>())
        for _ in 0..<3 {
            for step in 0..<300 {
                pool.moment.build = Double(step) / 300
                pool.go()
            }
            figures.insert(pool.frame.figure)
            (pool.moment.build, pool.moment.sinceDrop) = (0, 0)
            pool.go()
            #expect(pool.frame.dropAge < 0.05 && pool.frame.dropStrength > 0.9)
            let from = SIMD2(pool.frame.dropX, pool.frame.dropY)
            places.insert(from)
            for step in 0..<240 {
                let before = pool.frame.dropAge
                if step == 40 { pool.moment.sinceDrop -= 0.4 }
                pool.go()
                #expect(pool.frame.dropAge > before)
                #expect(SIMD2(pool.frame.dropX, pool.frame.dropY) == from)
                // What the Build has piled up is down again within a second.
                #expect(step < 60 || abs(pool.frame.tower) < 0.1)
            }
            #expect(pool.frame.drawn < 0.02)
        }
        #expect(figures.count == 3 && places.count == 3)
    }

    /// Whoever knows the song knows its Drops. A bass that comes back in the middle of a part isn't one, and
    /// only where the Hits lead it is taken for one.
    @Test(arguments: [true, false]) func theBassComingBackIsADropOnlyByTheHits(knows: Bool) {
        var pool = Pool()
        (pool.moment.hasGrid, pool.moment.energy) = (knows, 0.9)
        (pool.snapshot.bands, pool.snapshot.level) = (.init(repeating: 0.6, count: 64), 0.4)
        var drops = 0
        for step in 0..<1200 {
            let isQuiet = (300..<900).contains(step)
            pool.snapshot.bass = isQuiet ? 0.05 : 0.7
            pool.moment.energy = isQuiet ? 0.4 : 0.9
            let before = pool.frame
            pool.go()
            if step > 0, pool.frame.dropAge < before.dropAge {
                drops += 1
                #expect((900..<930).contains(step))
                #expect(pool.frame.lampShape != before.lampShape)
            }
        }
        #expect(drops == (knows ? 0 : 1))
    }

    /// The clock can find the beat a moment after that and hear the same Drop once more, which begins a Section as well.
    /// That is one new shot and not two.
    @Test(arguments: [1, 3.4, 8]) func theClockLeavesTheShotOfARiseAlone(sinceDrop: Double) {
        var pool = Pool()
        pool.moment.hasGrid = false
        (pool.snapshot.bands, pool.snapshot.level) = (.init(repeating: 0.6, count: 64), 0.4)
        var (shapes, ages): ([SIMD4<Float>], [Float]) = ([], [])
        let known = 900 + Int(sinceDrop * 30)
        for step in 0..<(known + 300) {
            let isQuiet = (300..<900).contains(step)
            (pool.snapshot.bass, pool.moment.energy) = isQuiet ? (0.05, 0.4) : (0.7, 0.9)
            if step == known {
                (pool.moment.hasGrid, pool.moment.sinceDrop) = (true, sinceDrop)
                pool.moment.section += 1
            }
            pool.go()
            if shapes.last != pool.frame.lampShape { shapes.append(pool.frame.lampShape) }
            if step >= known - 1 { ages.append(pool.frame.dropAge) }
        }
        #expect(shapes.count == 2 && ages[0] < Float(sinceDrop / 2) + 0.1, "\(shapes) \(ages[0])")
        #expect(zip(ages, ages.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// The Director brings it on in the middle of a Build. It has to look like one from the first frame on.
    @Test func itComesInWhereTheSongIs() {
        var pool = Pool()
        (pool.moment.build, pool.moment.section) = (0.9, 5)
        pool.go()
        #expect(pool.frame.drawn > 0.98 && pool.frame.tower > 0.8)
        #expect(abs(pool.frame.eyeHeight - FerroPool.low.height) < 0.05)
        #expect(pool.frame.lampShape == FerroPool.looks[0].shape)
    }

    /// Nor does it begin with the breathing of silence when it comes on in the middle of a loud part.
    @Test func itsFirstFrameHearsWhatIsPlaying() {
        var pool = Pool()
        (pool.snapshot.bands, pool.snapshot.level) = (.init(repeating: 0.7, count: 64), 0.6)
        pool.go()
        #expect(pool.frame.idle < 0.05 && pool.pool.bands.allSatisfy { $0 > 0.65 })
    }

    /// Where nothing plays, low spikes rise and sink.
    @Test func inSilenceThePoolBreathes() throws {
        var pool = Pool()
        pool.moment = SongMoment()
        var frames: [FerroPool.Frame] = []
        for step in 0..<240 {
            pool.roll(sinceHit: 100)
            if step % 40 == 39 { frames.append(pool.frame) }
        }
        let heights = try Self.heights(frames, bands: .init(repeating: 0, count: 64), rings: 5)
        for ring in 0..<5 {
            let through = heights.map { $0[ring] }
            #expect(through.min()! > 0.02 && through.max()! > 1.2 * through.min()!, "\(through)")
        }
    }

    // MARK: - The camera

    /// With Reduce Motion it stands still, whatever the song does, and a beat still sends out a wave.
    @Test func withReduceMotionTheCameraStandsStill() {
        var pool = Pool()
        pool.isCalm = true
        pool.go()
        let first = pool.frame
        for step in 0..<1200 {
            pool.moment.section = step / 200
            pool.moment.build = Double(step % 400) / 400
            if step % 400 == 0 { pool.moment.sinceDrop = 0 }
            pool.go()
            #expect(abs(pool.frame.eyeHeight - first.eyeHeight) < 1e-3)
            #expect(abs(pool.frame.eyeBack - first.eyeBack) < 1e-3)
            #expect(abs(pool.frame.lookHeight - first.lookHeight) < 1e-3)
        }
        #expect(pool.frame.waveStrength[0] > 0.1)
    }

    /// As loud as it gets, right on the beat, in every shot and at every height of the spikes, no tip is
    /// above the picture. In a Build neither.
    @Test(arguments: [1, 1.25, 1.5])
    func noTipIsCutOff(spikes: Double) throws {
        var pools: [Pool] = []
        for section in 0..<3 {
            for build in [0, 1] as [Double] {
                var pool = Pool()
                (pool.moment.section, pool.options["spikes"]) = (section, spikes)
                (pool.snapshot.bands, pool.snapshot.level) = (.init(repeating: 1, count: 64), 1)
                (pool.snapshot.bass, pool.moment.energy, pool.moment.build) = (1, 1, build)
                for _ in 0..<301 { pool.go() }
                #expect(pool.frame.waveAge[0] < 0.05)
                pools.append(pool)
            }
        }
        // The one in the middle, and the six around it.
        for cell in ["int2(0, 0)"] + Self.around {
            let heights = try SharedShader.answers(
                "ferroSpike(\(cell), u, numbers, f)",
                (0..<66).map { (pools[$0 % pools.count].u, 1) }, in: Self.file(pools.map(\.frame)))
            // Where the mound and its own lean take the tip of it.
            let place = "ferroPlace(ferroCenter(\(cell)), f)"
            let tips = try SharedShader.answers(
                "ferroProject(u, f, float3(\(place).x, 0.0, \(place).y) + (x + f.mound * "
                    + "exp(-dot(\(place), \(place)) / 1.1)) * float3(ferroLean(\(place), f), 1.0).xzy)",
                zip(pools, heights).map { ($0.u, $1.x) }, in: Self.file(pools.map(\.frame)))
            for tip in tips { #expect(tip.y / tip.w < 1, "\(cell) \(tip.y / tip.w)") }
        }
    }

    /// In a small square window as in a wide one: the middle and the last spikes on both sides are in the
    /// picture, and so is the tower of a Build.
    @Test func nothingThatMattersIsCutOff() throws {
        var (pools, towers) = ([] as [Pool], [] as [Pool])
        for size in [SIMD2<Float>(480, 480), SIMD2(1920, 1200), SIMD2(5120, 1440)] {
            for section in 0..<3 {
                var pool = Pool()
                (pool.resolution, pool.moment.section) = (size, section)
                pool.go()
                pools.append(pool)
                pool.moment.build = 1
                for _ in 0..<600 { pool.go() }
                towers.append(pool)
            }
        }
        for place in try Self.seen("float3(0.0, 0.3, 0.0)", pools) {
            #expect(abs(place.x) < 1e-3 && abs(place.y) < 0.5)
        }
        for place in try Self.seen("float3(f.wide, 0.0, 0.0)", pools) {
            #expect((0.7...1.35).contains(place.x))
        }
        // As high as the highest figure stands: 1.9, and the mound below it.
        let tips = try Self.seen("float3(0.0, 1.9 * f.tower + f.mound, 0.0)", towers)
        for tip in tips { #expect((0.4..<1).contains(tip.y), "\(tip.y)") }
    }

    // MARK: - The lamps

    /// Every Section has another shot, other lamps and other colors, and none repeats the one before it.
    @Test func everySectionLooksDifferent() {
        var frames: [FerroPool.Frame] = []
        for section in 0..<12 {
            var pool = Pool()
            pool.moment.section = section
            pool.go()
            frames.append(pool.frame)
        }
        for (one, next) in zip(frames, frames.dropFirst()) {
            #expect(one.eyeHeight != next.eyeHeight && one.lampColor != next.lampColor)
        }
        #expect(Set(frames.prefix(9).map { [$0.eyeHeight, $0.lampShape.x] }).count == 9)
    }

    /// The new colors and lamps are there on the very frame of a Section, with a Drop or without. A fade went
    /// through gray on the beat that counts, and flashed.
    @Test(arguments: [true, false]) func aSectionChangesTheStudioAtOnce(hasDrop: Bool) {
        var pool = Pool()
        for _ in 0..<60 { pool.go() }
        pool.moment.section = 1
        if hasDrop { pool.moment.sinceDrop = 0 }
        pool.go()
        var fresh = Pool()
        fresh.moment.section = 1
        fresh.go()
        #expect(pool.frame.lampShape == fresh.frame.lampShape && pool.frame.lampFade == fresh.frame.lampFade)
        let (color, wanted) = (pool.frame.lampColor.a / fresh.frame.lampColor.a, SIMD3<Float>(repeating: 1))
        #expect(
            simd_distance(simd_normalize(SIMD3(color.x, color.y, color.z)), simd_normalize(wanted)) < 1e-3)
    }

    /// The colors of another Palette fade in, but the old ones are gone within a second.
    @Test func anotherPaletteFadesIn() {
        var pool = Pool.first
        let old = pool.frame.lampColor.c
        pool.palette = 2
        pool.go()
        let first = pool.frame.lampColor.c
        for _ in 0..<60 { pool.go() }
        let last = pool.frame.lampColor.c
        #expect(simd_distance(first, old) < 0.2 * simd_distance(last, old))
        for _ in 0..<60 { pool.go() }
        #expect(simd_distance(pool.frame.lampColor.c, last) < 0.01 * simd_distance(last, old))
    }

    /// The camera sweeps the lamps behind the pool through the picture on a Drop, and they are dimmer then.
    /// Behind its wave they come up brighter than usual.
    @Test func afterADropTheLampsComeUp() {
        var pool = Pool.first
        let usual = pool.frame.behind
        pool.moment.sinceDrop = 0
        var behind: [Float] = []
        for _ in 0..<600 {
            pool.go()
            behind.append(pool.frame.behind)
        }
        #expect(behind[0] < 0.7 * usual && behind[0] > 0.4 * usual)
        #expect(behind[120] > 1.05 * usual && abs(behind[599] / usual - 1) < 0.01)
        #expect(zip(behind, behind.dropFirst()).allSatisfy { abs($1 - $0) < 0.01 * usual })
    }

    /// The Option makes the lamps brighter and leaves alone what would flash then: the cloth, the light in
    /// the wave of a Drop and the lamps behind the pool just after one.
    @Test func brighterLampsLeaveTheRestAlone() {
        let frames = [1, 1.6].map { (lamps: Double) in
            var pool = Pool.first
            (pool.options["lamps"], pool.moment.sinceDrop) = (lamps, 0)
            for _ in 0..<15 { pool.go() }
            return pool.frame
        }
        #expect(frames[0].shine > 0.7)
        #expect(abs(frames[1].lampColor.a.max() / frames[0].lampColor.a.max() - 1.6) < 1e-3)
        #expect(simd_distance(frames[1].lampColor.top, frames[0].lampColor.top) < 1e-3)
        #expect(abs(1.6 * frames[1].shine - frames[0].shine) < 1e-3)
        #expect(abs(1.6 * frames[1].behind - frames[0].behind) < 1e-2)
    }

    /// Each of the five is where its place says, and one sees nothing of it the other way. Those that stand
    /// up fade out toward the end that is in the picture.
    @Test func everyLampStandsInItsPlace() throws {
        for (index, lamp) in [\FerroPool.Lamps.a, \.b, \.c, \.d, \.e].enumerated() {
            var frame = Pool.first.frame
            (frame.lampColor, frame.wall, frame.lampPlace.top.z) = (.init(), 0, 0)
            let dark = frame
            frame.lampColor[keyPath: lamp] = SIMD4(1, 1, 1, 0)
            let place = "f.lampPlace[\(index)]"
            let lights = try SharedShader.answers(
                "float4(ferroStudio(FerroRay{float3(0.0), normalize(float3(x * \(place).x, 0.25, x * \(place).y)), "
                    + "0.0}, 1.0, f), 0.0)",
                [1, 1, -1, -1].map { (Pool.first.u, $0) }, in: Self.file([frame, dark]))
            #expect(lights[0].x > lights[1].x + 0.3 && abs(lights[2].x - lights[3].x) < 1e-3, "\(index)")
        }
        for look in FerroPool.looks where look.shape.w >= look.shape.x {
            var frame = Pool.first.frame
            (frame.lampShape, frame.lampRound) = (look.shape, look.round)
            (frame.lampFade, frame.lampGlow) = (look.fade, 0)
            let ends = try SharedShader.answers(
                "float4(ferroLamp(FerroRay{float3(0.0), normalize(float3(f.lampPlace[0].x, "
                    + "mix(f.lampShape.y, f.lampShape.z, x) / f.room, f.lampPlace[0].y)), 0.0}, "
                    + "float3(1.0), f.lampPlace[0].xy, f), 0.0)",
                [0.1, 0.95].map { (Pool.first.u, $0) }, in: Self.file([frame]))
            #expect(ends[0].x > 0.8 && ends[1].x < 0.05, "\(ends)")
        }
    }

    /// The ends of the cloth above have the colors of the first two lamps, because a pale light that dim is
    /// gray.
    @Test func theClothHasTheColorsOfTheLamps() throws {
        var frame = Pool.first.frame
        frame.lampColor = .init()
        (frame.lampColor.a, frame.lampColor.b) = (SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0))
        let ends = try SharedShader.answers(
            "float4(ferroTop(FerroRay{float3(0.0), normalize(float3(x * 2.3, 6.0, x * -0.7)), 0.0}, f), 0.0)",
            [-1, 1].map { (Pool.first.u, $0) }, in: Self.file([frame]))
        #expect(ends[0].x > 0.05 && ends[0].z < 0.01 && ends[1].z > 0.05 && ends[1].x < 0.01, "\(ends)")
    }

    /// Between spikes the liquid mirrors the cloth, and where there are none it is black. A pale image as
    /// large as that would lie over all of the near pool.
    @Test func openWaterIsBlack() throws {
        var frame = Pool.first.still
        frame.lampColor = .init()
        frame.lampColor.top = SIMD4(1, 1, 1, 0)
        // `x` is how high the spikes around it are.
        let lights = try SharedShader.answers(
            "ferroLiquid(float2(0.0, 2.8), FerroSurface{0.0, 0.0, float2(0.0), 0.0, x}, ferroEye(f), float4(0.0), "
                + "u, f)",
            [0, 0.3].map { (Pool.first.u, $0) }, in: Self.file([frame]))
        #expect(lights[1].y > 0.01 && lights[0].y < 0.3 * lights[1].y, "\(lights)")
    }

    /// In every shot the spike in the middle is in focus, and so are those beside and in front of it. The
    /// last ones aren't.
    @Test func theCrownIsInFocus() throws {
        let frames = (0..<3).map { section in
            var pool = Pool()
            pool.moment.section = section
            pool.go()
            return pool.still
        }
        for cell in ["int2(0, 0)"] + Self.around.prefix(4) {
            let lights = try Self.light(at: "ferroPlace(ferroCenter(\(cell)), f)", slope: [0.3, -1], frames)
            #expect(lights.allSatisfy { $0.w < 0.05 }, "\(cell) \(lights.map(\.w))")
        }
        for place in ["float2(0.0, f.deep)", "float2(0.0, -2.5 * f.deep)"] {
            #expect(
                try Self.light(at: place, slope: [0.3, -1], frames).allSatisfy { $0.w > 0.08 }, "\(place)")
        }
    }

    /// A blue lamp is darker than an orange one, but no Section is much brighter than another.
    @Test func everySectionIsAsBright() {
        let lights = (0..<4).map { index in
            var pool = Pool()
            // The same shot and the same lamps with other colors.
            pool.moment.section = index * 9
            pool.go()
            let color = pool.frame.lampColor.a + pool.frame.lampColor.b
            return simd_dot(SIMD3(color.x, color.y, color.z), SIMD3(0.2126, 0.7152, 0.0722))
        }
        #expect(lights.max()! / lights.min()! < 1.3, "\(lights)")
    }

    /// The two lights of a Section are neither black nor a glare, also those of a cover that is nearly
    /// white, and those of one that is black and white stay gray.
    @Test func everyPaletteMakesLamps() {
        let paper = SIMD3<Float>(0.96, 0.93, 0.86)
        let covers = [
            CoverColors(paper, SIMD3(0.90, 0.82, 0.84), SIMD3(0.80, 0.86, 0.92), SIMD3(0.93, 0.95, 0.90)),
            CoverColors(
                SIMD3(repeating: 0.02), SIMD3(repeating: 0.9), SIMD3(repeating: 0.4), SIMD3(repeating: 0)),
        ]
        for (index, cover) in covers.enumerated() {
            for section in 0..<4 {
                let colors = FerroPool.colors(.through(cover), section: section)
                #expect(colors.count == 3)
                for color in colors {
                    let light = simd_dot(color, SIMD3(0.2126, 0.7152, 0.0722))
                    #expect(light > 0.05 && light < 0.95)
                    #expect(index == 0 || color.max() - color.min() < 0.02)
                }
            }
        }
    }
}

/// Whole songs through it.
@MainActor
@Suite(.takesTurns)
struct FerroPoolSongTests {
    /// A shipped app has only the Hits for system audio, and nobody says when there is a Build or a Drop. The
    /// house is quiet from 27 seconds on, its Drop comes at 37.9, and at 53 the bass goes away again. Whoever
    /// brings the pool on in the quiet part has that Drop as well, and nothing else is taken for one but the song
    /// that begins.
    @Test func byTheHitsAQuietPartIsAnIslandAndTheBassBringsAllOfItBack() async throws {
        let song = try await SongFrames(TestSong(name: "house"), seconds: 57, hasClock: false)
        let tuning = VisualizerTuning.defaults(for: FerrofluidVisualizer.descriptor)
        func play(from start: Int) -> (frames: [FerroPool.Frame], drops: [Double]) {
            var pool = FerroPool()
            var (frames, drops) = ([] as [FerroPool.Frame], [] as [Double])
            for frame in song.frames[(start * 60)...] {
                var u = frame.uniforms
                (u.p0, u.p1, u.p2, u.p3) = (1, 1, 1, 1)
                u.palette = Float(tuning.paletteIndex)
                let before = frames.last?.dropAge ?? 0
                frames.append(pool.advance(u, frame.snapshot.bands, palette: u.paletteWave))
                if frames.last!.dropAge < before { drops.append(frame.time) }
            }
            return (frames, drops)
        }
        for start in [10, 20, 30] {
            let drops = play(from: start).drops
            #expect(drops.count == 1 && (37.9..<38.4).contains(drops[0]), "from \(start): \(drops)")
        }
        let (frames, drops) = play(from: 0)
        #expect(drops.count == 2 && drops[0] < 5 && (37.9..<38.4).contains(drops[1]), "\(drops)")
        func at(_ time: Double) -> FerroPool.Frame { frames[Int(time * 60)] }
        #expect(at(33).wide < 0.75 * at(24).wide && at(40).wide > 0.98 * at(24).wide)
        #expect(at(56).wide < 0.8 * at(50).wide)
        #expect(at(33).lampColor.top.max() < 0.2 * at(24).lampColor.top.max())
        #expect(at(37.5).lampShape == at(20).lampShape && at(38.5).lampShape != at(37.5).lampShape)
        #expect(at(38.5).lampColor.a != at(37.5).lampColor.a && at(38.5).shine > 0.3)
        // Nobody has heard a Hit for seconds, and still something runs through the spikes.
        #expect(at(43).lonely > 0.3 && at(24).lonely < 0.1)
    }
}
