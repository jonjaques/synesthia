import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the smack of jellyfish: when they stroke, where they are, and what the shaders get of it.
@MainActor
@Suite(.takesTurns)
struct MedusaSmackTests {

    /// A smack as in the app: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Tank {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var bands = [Float](repeating: 0.5, count: 64)
        var level: Float = 0.5
        var bass: Float = 0.5
        var treble: Float = 0
        var tuning = VisualizerTuning.defaults(for: MedusaVisualizer.descriptor)
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var picture: MedusaSmack.Picture!
        private(set) var smack = MedusaSmack()
        private(set) var time = 0.0
        /// Who took a stroke and when, since the last call of `forget`.
        private(set) var strokes: [(who: Int, time: Double, beat: Double)] = []
        /// How far each has got through the water since then.
        private(set) var ways = [SIMD3<Double>](repeating: .zero, count: MedusaSmack.cast)
        /// The knots as the shaders have them, and how high the large one was in every frame.
        private(set) var ring = [MedusaSmack.Knot](
            repeating: MedusaSmack.Knot(), count: MedusaSmack.cast * MedusaSmack.room)
        private(set) var heights: [(time: Double, height: Double)] = []
        /// Those whose light still comes up.
        private var rising: Set<Int> = []
        private var composer = FrameComposer()
        private var follower = SongFollower()

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
            moment.beatsPerBar = perBar
        }

        mutating func forget() {
            strokes = []
            ways = [SIMD3<Double>](repeating: .zero, count: MedusaSmack.cast)
        }

        /// So many seconds of a song whose beat is known.
        mutating func go(_ seconds: Double, rate: Double = 60) {
            for _ in 0..<Int((seconds * rate).rounded()) {
                let (dt, before) = (1 / rate, (moment.beats + 1e-9).rounded(.down))
                moment.beats += dt / moment.period
                let beat = (moment.beats + 1e-9).rounded(.down)
                moment.beatInBar = Int(beat) % moment.beatsPerBar
                moment.bar = Int(beat) / moment.beatsPerBar
                moment.sincePulse += dt
                if beat > before {
                    moment.pulses += 1
                    moment.sincePulse = max(moment.beats - beat, 0) * moment.period
                }
                if let drop {
                    let left = drop - moment.beats
                    moment.toDrop = left > 1e-9 ? left : SongMoment.farAway
                    moment.sinceDrop = left > 1e-9 ? SongMoment.farAway : -left
                    moment.build = left > 1e-9 ? max(1 - left / 16, 0) : 0
                }
                draw(dt)
            }
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.beat, snapshot.level) = (Float(exp(-8 * sinceHit)), level)
            follower.advance(to: time + 1.0 / 60, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(1.0 / 60)
        }

        /// A frame in which the song doesn't go on.
        mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.level, snapshot.bass, snapshot.treble) = (level, bass, treble)
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            let u = composer.uniforms(
                tuning: tuning, descriptor: MedusaVisualizer.descriptor, resolution: resolution, sinceBuild: 1
            )
            let before = picture?.knots
            picture = smack.advance(u, bands, MedusaSmackTests.dyes(u))
            ring.withUnsafeMutableBufferPointer { smack.write(into: $0.baseAddress!) }
            time += dt
            let rose = before.map { Double(picture.knots[0].y &- $0[0].y) / 65_536 } ?? 0
            heights.append((time, (heights.last?.height ?? 0) + rose))
            guard let before else { return }
            for (who, (old, new)) in zip(before, picture.knots).enumerated() {
                let rises = new.pulse > old.pulse + 0.01
                if rises, !rising.contains(who) { strokes.append((who, time, moment.beats)) }
                if rises { rising.insert(who) } else { rising.remove(who) }
                ways[who] +=
                    SIMD3(Double(new.x &- old.x), Double(new.y &- old.y), Double(new.z &- old.z)) / 65_536
            }
        }

        /// How far the large one has got in the last seconds.
        func rose(in seconds: Double) -> Double {
            let index = heights.lastIndex { $0.time <= time - seconds }!
            let (old, new) = (heights[index], heights[index + 1])
            let part = (time - seconds - old.time) / (new.time - old.time)
            return heights.last!.height - old.height - part * (new.height - old.height)
        }

        func beats(_ who: Int) -> [Int] {
            strokes.filter { $0.who == who }.map { Int(($0.beat + 1e-6).rounded(.down)) }
        }

        func body(_ who: Int) -> MedusaSmack.Body? { picture.cast.first { Int($0.life.x) == who } }

        /// Where one is in the picture, from -1 to 1 both ways, and the radius of its bell as a share of half the height.
        func place(_ who: Int) -> SIMD3<Float>? {
            guard let place = body(who)?.place else { return nil }
            let (x, y) = (place.x * MedusaSmack.lens / place.z, place.y * MedusaSmack.lens / place.z)
            return SIMD3(x * resolution.y / resolution.x, y, place.w * MedusaSmack.lens / place.z)
        }
    }

    private static func dyes(_ u: VizUniforms) -> MedusaDyes {
        MedusaDyes(
            isOwn: Int(u.palette + 0.5) == Palettes.own, own: MedusaVisualizer.colors, palette: u.paletteWave)
    }

    // MARK: - The shaders

    /// What Swift writes into a field is what the shader reads out of the one with the same name.
    private static func compare<Value: BitwiseCopyable>(_ value: Value, _ type: String, size: Int) throws {
        #expect(MemoryLayout<Value>.stride == size)
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Medusa.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch value {
                case let four as SIMD4<Float>: four
                case let whole as Int32: SIMD4(repeating: Float(whole))
                default: try SIMD4(repeating: #require(value as? Float))
                }
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    /// Every field a number of its own.
    private static func numbered<Value: BitwiseCopyable>(_ value: Value) -> Value {
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        return value
    }

    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        try Self.compare(Self.numbered(MedusaSmack.Frame()), "MedusaFrame", size: 240)
        try Self.compare(Self.numbered(MedusaSmack.Body()), "MedusaBody", size: 112)
        let knot = MedusaSmack.Knot(
            x: 1, y: -2, z: 3, squeeze: 4, upX: 5, upY: 6, upZ: 7, low: 8, middle: 9, high: 10, pulse: 11,
            slack: 12)
        try Self.compare(knot, "MedusaKnot", size: 48)
        let numbers = try SharedShader.answers(
            "float4(kMedusaRoom, kMedusaRate, kMedusaOldest, 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Medusa.metal", "MedusaFrame", [MedusaSmack.Frame()]))[0]
        #expect(numbers.x == Float(MedusaSmack.room) && numbers.y == Float(MedusaSmack.rate))
        // The oldest of them, and the half second or so that one can be behind
        #expect(numbers.z + 0.7 < Float(MedusaSmack.oldest))
        #expect(MedusaSmack.oldest * MedusaSmack.rate < Double(MedusaSmack.room))
    }

    /// Everything that hangs from a bell is where that was a moment ago. No frame of a display comes exactly with a
    /// step, and it was off by up to one of them, another part in each frame. All tentacles shook.
    @Test(arguments: [120.0, 144, 59.94])
    func theShadersFindThePast(rate: Double) throws {
        var tank = Tank()
        tank.go(5, rate: 60)
        for step in 0..<Int(rate) {
            // Neither do they come evenly.
            let dt = 1 / rate + (step.isMultiple(of: 2) ? 1 : -1) * 0.0004
            tank.go(dt, rate: 1 / dt)
        }
        // The bell itself moves on in every frame, by as much as the frame is long.
        let last = tank.heights.suffix(Int(rate))
        let speeds = zip(last, last.dropFirst()).map { ($1.height - $0.height) / ($1.time - $0.time) }
        #expect(zip(speeds, speeds.dropFirst()).allSatisfy { abs($1 - $0) < 0.6 }, "\(speeds)")
        let ages: [Float] = [0.003, 0.02, 0.4, 1, 1.013, 3.7]
        let (picture, room) = (tank.picture!, MedusaSmack.cast * MedusaSmack.room)
        let past =
            "medusaPast(structs, structs + \(room), \(picture.frame.newest), \(picture.frame.ahead), 0, x)"
        let answers = try SharedShader.answers(
            "float4(\(past).moved, \(past).squeeze)", ages.map { (VizUniforms(), $0) },
            in: SharedShader.File("Medusa.metal", "MedusaKnot", tank.ring + picture.knots))
        for (age, answer) in zip(ages, answers) {
            let rose = tank.rose(in: Double(age))
            #expect(abs(Double(answer.y) + rose) < 0.004, "\(age) s ago it was \(rose) below, not \(answer)")
        }
    }

    /// The numbers that go around in a circle do so where the shaders don't notice, or the light would jump. This asks
    /// them about the end of each circle and about its beginning.
    @Test func theLightDoesNotJumpWhenACircleIsFull() throws {
        let circles = MedusaSmack.circles
        var frames = [MedusaSmack.Frame](repeating: MedusaSmack.Frame(), count: 5)
        frames[1].drift = Float(circles.drift)
        frames[2].sway = Float(circles.sway)
        frames[3].way = SIMD4(repeating: Float(circles.way))
        (frames[4].drift, frames[4].sway) = (0.1, 0.1)  // so that something changes at all
        func answers(_ question: String) throws -> [SIMD4<Float>] {
            try SharedShader.answers(
                question, frames.map { _ in (VizUniforms(), 0.37) },
                in: SharedShader.File("Medusa.metal", "MedusaFrame", frames))
        }
        // The texture repeats after 1, so only what is behind the point counts. The rest is a sine already.
        for layers in ["medusaRoof(f, float3(1.3, x, 5.1))", "medusaLayers(f, float2(x), float2(1.7 * x))"] {
            let places = try answers(layers)
            for place in places[1...3] {
                let away = place - places[0]
                #expect(simd_reduce_max(simd_abs(away - away.rounded(.toNearestOrEven))) < 1e-3, "\(away)")
            }
            #expect(simd_reduce_min(simd_abs(places[4] - places[0])) > 0.02)
        }
        for floats in [
            "float4(medusaSway(f, 1.7, x, 2.0), 0.0)", "medusaFloat(f, x)", "medusaFloat(f, 2.7 * x)",
        ] {
            let places = try answers(floats)
            for place in places[1...3] { #expect(simd_distance(place, places[0]) < 1e-3) }
            #expect(simd_distance(places[4], places[0]) > 1e-3)
        }
        // And they do go around there.
        var smack = MedusaSmack(startingAt: circles.way - 0.05)
        var u = VizUniforms()
        u.dt = 1.0 / 60
        let ways = (0..<30).map { _ in smack.advance(u, [], Self.dyes(u)).frame.way.y }
        #expect(ways.first! > 63.9 && ways.last! < 1 && ways.allSatisfy { 0..<Float(circles.way) ~= $0 })
    }

    // MARK: - Strokes

    /// The first group leads, the second answers, and the small ones never miss a beat.
    @Test func everyBeatHasItsStrokes() {
        var tank = Tank()
        tank.go(3.9)
        tank.forget()
        tank.go(8)
        #expect(tank.beats(0) == Array(stride(from: 8, to: 24, by: 2)))
        #expect(tank.beats(1) == Array(stride(from: 9, to: 24, by: 2)))
        #expect(tank.beats(2) == tank.beats(1))
        for who in 3..<MedusaSmack.cast { #expect(tank.beats(who) == Array(8..<24)) }
        #expect(tank.strokes.allSatisfy { abs($0.beat - $0.beat.rounded()) < 0.05 })
    }

    @Test func aWaltzIsDancedByAll() {
        var tank = Tank(perBar: 3)
        tank.go(2.9)
        tank.forget()
        tank.go(6)
        #expect(tank.beats(0) == Array(6..<18))
        #expect(tank.beats(1) == (6..<18).filter { $0 % 3 != 0 })
    }

    /// The deepest stroke of the large one, and how far it closes in one frame at the most.
    private static func deepest(perBar: Int = 4, isCalm: Bool = false) -> (squeeze: Float, step: Float) {
        var tank = Tank(perBar: perBar)
        tank.isCalm = isCalm
        tank.go(1)
        var (deepest, step, last) = (Float(0), Float(0), tank.picture.knots[0].squeeze)
        for _ in 0..<(5 * 60) {
            tank.go(1.0 / 60)
            let now = tank.picture.knots[0].squeeze
            (deepest, step, last) = (max(deepest, now), max(step, now - last), now)
        }
        return (deepest, step)
    }

    /// Where the large one strokes twice as often its strokes are half as deep. With Reduce Motion they are half as deep
    /// as well, and slow.
    @Test func someStrokesAreShallow() {
        let (full, waltz, calm) = (Self.deepest(), Self.deepest(perBar: 3), Self.deepest(isCalm: true))
        #expect(full.squeeze > 0.9 && full.step > 0.2)
        #expect((0.3...0.6).contains(waltz.squeeze))
        #expect((0.3...0.55).contains(calm.squeeze) && calm.step < 0.09, "\(calm)")
    }

    /// The bell closes within a seventh of a second, and takes its time to open.
    @Test func aStrokeIsFastAndTheWayBackIsSlow() {
        let stroke = MedusaSmack.Stroke(began: 0, from: 0.1, depth: 1, closes: 0.13, opens: 0.8)
        #expect(stroke.squeeze(at: 0) == 0.1)
        #expect(stroke.squeeze(at: 0.05) > 0.7)
        #expect(abs(stroke.squeeze(at: 0.13) - 1) < 1e-3)
        #expect(stroke.squeeze(at: 0.45) > 0.5)
        #expect(stroke.squeeze(at: 0.85) < 0)
        #expect(abs(stroke.squeeze(at: 2)) < 1e-3)
        let steps = (0..<200).map { stroke.squeeze(at: Double($0) / 100) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { abs($1 - $0) < 0.25 })
    }

    /// Without a clock the Count waits for the next Hit. The water goes by all the same, and every Hit is a stroke for
    /// the small ones. Nobody takes one right before a Hit, however loud it is.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func theyGoOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var tank = Tank()
        tank.isCalm = isCalm
        tank.bands = [Float](repeating: 1, count: 64)
        var sinceHit = 0.0
        for step in 0..<(16 * 60) {
            if step == 240 { tank.forget() }
            let (before, strokes) = (tank.ways, tank.strokes.count)
            sinceHit = (Double(step) / 60).truncatingRemainder(dividingBy: distance)
            tank.roll(sinceHit: sinceHit)
            guard step > 240 else { continue }
            for (old, new) in zip(before, tank.ways) { #expect((new.y - old.y) * 60 > 0.3) }
            #expect(tank.strokes.count == strokes || sinceHit < 0.1, "\(sinceHit) s after a Hit")
        }
        let hits = Int(12 / distance) / (isCalm ? 2 : 1)
        #expect(abs(tank.strokes.filter { $0.who == 5 }.count - hits) <= 1)
    }

    /// A roll of the snare has more Hits than the large ones can follow. Their edges would flash.
    @Test func aRollOfTheSnareDoesNotShakeThem() {
        var tank = Tank()
        for step in 0..<(12 * 60) {
            tank.roll(sinceHit: (Double(step) / 60).truncatingRemainder(dividingBy: 0.35))
        }
        for who in 0..<MedusaSmack.cast {
            let times = tank.strokes.filter { $0.who == who }.map(\.time)
            let least = zip(times, times.dropFirst()).map { $1 - $0 }.min()!
            #expect(least > (who < 3 ? 0.79 : 0.29), "\(who) after \(least) s")
            #expect(times.count > 5)
        }
    }

    /// Nobody tells them when, so each has its own time, and none of them stops.
    @Test(arguments: [false, true])
    func inSilenceEachTakesItsTime(isCalm: Bool) {
        var tank = Tank()
        (tank.isCalm, tank.level) = (isCalm, 0)
        tank.bands = [Float](repeating: 0, count: 64)
        tank.moment = SongMoment()
        for _ in 0..<(30 * 60) { tank.draw(1.0 / 60) }
        for who in 0..<MedusaSmack.cast {
            #expect((4...20).contains(tank.beats(who).count), "\(who) took \(tank.beats(who).count) strokes")
        }
        let together = Dictionary(grouping: tank.strokes) { $0.time }.values.map(\.count).max()
        #expect(together! <= 3)
    }

    // MARK: - Builds and Drops

    @Test func theyHoldTheirBreathAndTakeOneStrokeTogether() throws {
        var tank = Tank()
        tank.drop = 32
        tank.go(8)
        let light = tank.picture.frame.light
        tank.go(7.1)
        #expect(tank.picture.frame.light < 0.4 * light)
        tank.forget()
        tank.go(0.85)
        #expect(tank.strokes.isEmpty)
        // Spread wide
        #expect(tank.picture.knots.allSatisfy { $0.squeeze < -0.15 })
        tank.go(0.15)
        #expect(Set(tank.strokes.map(\.who)).count == MedusaSmack.cast)
        #expect(Set(tank.strokes.map(\.time)).count == 1)
        #expect(tank.picture.knots.allSatisfy { $0.squeeze > 1 })
        // The light comes back from above, so it isn't there yet.
        #expect(tank.picture.frame.reach > 1 && tank.picture.frame.dark < 0.3)
        // What a Drop has on top of the daylight takes its time. Both at once were a flash to macOS.
        #expect(tank.picture.frame.flood < 0.15)
        // They stay in a picture that the eye knows, and nobody cuts this stroke short.
        tank.forget()
        let up = tank.picture.frame.up
        tank.moment.section = 1
        tank.go(0.8)
        #expect(tank.picture.frame.flood > 0.7)
        #expect(tank.strokes.isEmpty)
        #expect(simd_distance(tank.picture.frame.up, up) < 0.03)
        #expect(tank.picture.frame.light > 0.95 * light)
        tank.go(1.1)
        #expect(tank.beats(3) == [34, 35])
        tank.go(1)
        #expect(simd_distance(tank.picture.frame.up, up) > 0.2)
        #expect(tank.picture.frame.reach < -8)
    }

    /// Before a Drop they come together, sink and dim. With Reduce Motion they only dim.
    @Test(arguments: [false, true])
    func inABuildTheyComeTogether(isCalm: Bool) throws {
        func smack(_ drop: Double?) -> Tank {
            var tank = Tank()
            (tank.isCalm, tank.drop) = (isCalm, drop)
            tank.go(isCalm ? 15.8 : 14.5)
            return tank
        }
        let (still, build) = (smack(nil), smack(32))
        for who in 0..<6 {
            let (here, there) = try (#require(build.place(who)), #require(still.place(who)))
            #expect(build.body(who)!.core.w < 0.6 * still.body(who)!.core.w)
            if isCalm {
                #expect(simd_distance(here, there) < 0.1, "\(who)")
                // Nor do they hold their breath, right to the end.
                #expect(build.picture.knots[who].squeeze > -0.13)
                #expect(build.beats(who).filter { $0 >= 24 } == still.beats(who).filter { $0 >= 24 })
            } else {
                #expect(abs(here.x) < 0.9 * abs(there.x) && here.z < 0.9 * there.z, "\(who)")
                #expect(here.y < there.y - 0.08, "\(who)")
            }
        }
    }

    /// `build` is smooth, so it takes a few frames to go when a Drop comes. The light doesn't wait for it, and it gets no
    /// darker on the way.
    @Test func aDropIsNeverDarkerThanWhatWasBefore() {
        var tank = Tank()
        tank.moment.build = 0.9
        tank.go(5)
        func light() -> Float { tank.picture.frame.light * tank.picture.frame.dark }
        var last = light()
        tank.moment.sinceDrop = 0
        for step in 0..<8 {
            tank.moment.build = max(0.9 - 0.2 * Double(step), 0)
            tank.go(1.0 / 60)
            #expect(light() > 0.99 * last, "\(step)")
            last = light()
        }
        #expect(tank.picture.frame.light > 5 * last)
    }

    /// Somebody pauses a song right before its Drop.
    @Test func aSongThatStopsLetsThemGo() {
        var tank = Tank()
        tank.drop = 32
        tank.go(15.5)
        tank.level = 0
        tank.forget()
        for _ in 0..<(9 * 60) { tank.draw(1.0 / 60) }
        #expect(Set(tank.strokes.map(\.who)).count == MedusaSmack.cast)
        #expect(tank.picture.frame.light > 0.3)
    }

    /// Many songs are silent for a bar before the Drop. The dark has to last until then, or the light has nothing left
    /// to do.
    @Test func aSilentBarBeforeTheDropIsNoPause() {
        var tank = Tank()
        tank.drop = 32
        tank.go(14)
        let light = tank.picture.frame.light
        tank.level = 0
        tank.go(1.05)
        tank.forget()
        tank.go(0.9)
        #expect(tank.picture.frame.light < 1.1 * light)
        #expect(tank.strokes.isEmpty)
        #expect(tank.picture.knots.allSatisfy { $0.squeeze < -0.15 })
        tank.level = 0.5
        tank.go(0.1)
        #expect(tank.picture.frame.light > 4 * light)
    }

    /// The light of a Drop comes down through the water. From below one sees far up, and there all of it was in the
    /// picture in a single frame.
    @Test(arguments: 0..<5)
    func theLightOfADropTakesItsTime(section: Int) {
        var tank = Tank()
        tank.moment.section = section
        (tank.drop, tank.moment.build) = (16, 1)
        tank.go(8 - 1.0 / 60)
        // From the top of the picture to its bottom, a few units away.
        func light() -> [Float] {
            let frame = tank.picture.frame
            return stride(from: Float(-1), through: 1, by: 0.25).map { y in
                let way = simd_normalize(SIMD3(0, y, MedusaSmack.lens))
                let past =
                    5 * way.x * frame.across.y + 5 * way.y * frame.up.y + 5 * way.z * frame.up.z - frame.reach
                return frame.light * (frame.dark + (1 - frame.dark) * simd_smoothstep(-1.1, 0.6, past))
            }
        }
        var steps = [light()]
        for _ in 0..<72 {
            tank.go(1.0 / 60)
            steps.append(light())
        }
        let whole = zip(steps[0], steps.last!).map { $1 - $0 }
        #expect(whole.allSatisfy { $0 > 0.1 }, "\(whole)")
        for (old, new) in zip(steps, steps.dropFirst()) {
            let share = zip(zip(old, new), whole).map { ($0.1 - $0.0) / $1 }
            #expect(share.reduce(0, +) / Float(share.count) < 0.25, "\(share)")
        }
        // But it doesn't wait either.
        let early = zip(zip(steps[0], steps[15]), whole).map { ($0.1 - $0.0) / $1 }
        #expect(early.max()! > 0.7, "\(early)")
    }

    /// A map finds out better where in the song the music is.
    @Test(arguments: [(Double(1), true), (0.2, false)])
    func aCorrectionIsNoDrop(by correction: Double, isDrop: Bool) {
        var tank = Tank()
        tank.moment.sinceDrop = 61
        tank.go(2)
        #expect(tank.picture.bloom.isEmpty)
        tank.moment.sinceDrop = isDrop ? 0 : 61 - correction
        tank.go(2)
        #expect(tank.picture.bloom.isEmpty != isDrop)
    }

    @Test func everyDropBringsAnotherBloom() {
        var tank = Tank()
        var blooms: [[SIMD4<Float>]] = []
        for _ in 0..<4 {
            tank.moment.sinceDrop = 0
            tank.go(1.0 / 60)
            #expect(tank.picture.bloom.count < 10)
            tank.moment.sinceDrop = 5
            tank.go(3)
            #expect(tank.picture.bloom.count > 30)
            blooms.append(tank.picture.bloom.map(\.place))
            tank.moment.sinceDrop = 60
            tank.go(24)
            #expect(tank.picture.bloom.isEmpty)
        }
        #expect(Set(blooms).count == 4)
    }

    /// The next one is another one, and from none of them does it always go on in the same way.
    @Test func aBloomIsNeverLikeTheOneBefore() {
        for formation in MedusaSmack.Formation.allCases {
            let next = (-4..<8).map { formation.next(bar: $0) }
            #expect(!next.contains(formation))
            #expect(Set(next).count == MedusaSmack.Formation.allCases.count - 1)
        }
    }

    /// A smack in a shipped app with system audio. Nobody listens there, so there is no clock, no Build and no Drop.
    private static func byTheHits(energy: Double, bass: Float = 0.5) -> Tank {
        var tank = Tank()
        (tank.moment.hasGrid, tank.moment.confidence, tank.moment.energy) = (false, 0, energy)
        tank.bass = bass
        return tank
    }

    /// The bass comes back after a quiet part. In most songs that is the Drop.
    @Test(arguments: [false, true])
    func byTheHitsTheBassThatComesBackIsADrop(comesBack: Bool) {
        var tank = Self.byTheHits(energy: 0.1, bass: 0.05)
        tank.go(12)
        #expect(tank.picture.bloom.isEmpty)
        let (before, up) = (tank.picture.frame.light, tank.picture.frame.up)
        tank.forget()
        if comesBack { (tank.moment.energy, tank.bass) = (0.8, 0.8) }
        tank.go(0.9)
        let together = Dictionary(grouping: tank.strokes) { $0.time }.values.map(\.count).max() ?? 0
        #expect((together == MedusaSmack.cast) == comesBack)
        #expect((tank.picture.frame.light > 2 * before) == comesBack)
        #expect(simd_distance(tank.picture.frame.up, up) < 0.03)
        tank.go(3)
        #expect((tank.picture.bloom.count > 20) == comesBack, "\(tank.picture.bloom.count)")
        #expect((simd_distance(tank.picture.frame.up, up) > 0.2) == comesBack)
    }

    /// A quiet part is darker, and they are closer together, because there is no Build to do that.
    @Test func byTheHitsAQuietPartIsDark() {
        func smack(_ energy: Double, isCalm: Bool = false) -> Tank {
            var tank = Self.byTheHits(energy: energy)
            tank.isCalm = isCalm
            tank.go(5)
            return tank
        }
        let (quiet, loud) = (smack(0.1), smack(0.8))
        #expect(quiet.picture.frame.light < 0.5 * loud.picture.frame.light)
        #expect(quiet.body(0)!.core.w < 0.8 * loud.body(0)!.core.w)
        #expect(abs(quiet.place(1)!.x) < 0.95 * abs(loud.place(1)!.x))
        #expect(simd_distance(smack(0.1, isCalm: true).place(1)!, smack(0.8, isCalm: true).place(1)!) < 0.01)
    }

    /// The music gets louder in the bars before a Drop, and a new Section often begins there. The light waits for the
    /// bass all the same, and nobody comes up before that.
    @Test func byTheHitsNothingIsGivenAway() {
        var tank = Self.byTheHits(energy: 0.3, bass: 0.3)
        tank.go(12)
        let light = tank.picture.frame.light
        tank.moment.section += 1
        for step in 0..<240 {
            tank.moment.energy = 0.3 + 0.4 * Double(step) / 240
            tank.go(1.0 / 60)
            #expect(tank.picture.bloom.isEmpty)
        }
        let before = tank.picture.frame.light
        #expect(before < 1.8 * light)
        tank.bass = 0.75
        tank.go(0.5)
        #expect(tank.picture.frame.light > 1.6 * before)
        tank.go(1)
        #expect(tank.picture.bloom.count > 20)
    }

    /// Without the bass it is as light as ever after a while.
    @Test func byTheHitsANightEndsByItself() {
        var tank = Self.byTheHits(energy: 0.95)
        tank.go(5)
        let day = tank.picture.frame.light
        tank.moment.energy = 0.2
        tank.go(5)
        #expect(tank.picture.frame.light < 0.6 * day)
        tank.moment.energy = 0.95
        tank.go(2)
        #expect(tank.picture.frame.light < 0.75 * day)
        tank.go(16)
        #expect(tank.picture.frame.light > 0.9 * day)
        #expect(tank.picture.bloom.isEmpty)
    }

    /// A new Section in a song where the bass never goes away brings a few of them, some time later and without any
    /// light. In a quiet part they stay away.
    @Test(arguments: [(0.95, 12...30), (0.2, 0...0)])
    func byTheHitsASectionBringsAFew(energy: Double, count: ClosedRange<Int>) {
        var tank = Self.byTheHits(energy: energy)
        tank.go(3)
        tank.moment.section += 1
        tank.go(7.9)
        #expect(tank.picture.bloom.isEmpty)
        let light = tank.picture.frame.light
        tank.go(4)
        #expect(count.contains(tank.picture.bloom.count))
        #expect(abs(tank.picture.frame.light - light) < 0.03 && tank.picture.frame.flood == 0)
    }

    /// Where the small ones are in the picture, both ways as a share of half its height.
    private static func places(_ tank: Tank) -> [SIMD2<Float>] {
        tank.picture.bloom.map { SIMD2($0.place.x, $0.place.y) / $0.place.z * MedusaSmack.lens }
    }

    /// They go all the way around, also where there are fewer of them. A very wide window doesn't pull the ring apart
    /// into a stack of plates at either side.
    @Test(arguments: [SIMD2<Float>(1920, 1200), SIMD2(2560, 720)], [1, 0.6])
    func aRingIsClosed(resolution: SIMD2<Float>, strength: Float) throws {
        var tank = strength < 1 ? Self.byTheHits(energy: 0.1, bass: 0.05) : Tank()
        tank.resolution = resolution
        tank.go(12)
        // From the carpet, with which it begins, it goes on to the ring in a bar like this one.
        tank.moment.beats = 4 * 32
        if strength < 1 { (tank.moment.energy, tank.bass) = (0.8, 0.8) } else { tank.moment.sinceDrop = 0 }
        tank.go(2.4)
        let places = Self.places(tank)
        try #require(places.count > 15)
        let middle = places.reduce(.zero, +) / Float(places.count)
        let angles = places.map { atan2($0.y - middle.y, $0.x - middle.x) }.sorted()
        let gaps = zip(angles, angles.dropFirst() + [angles[0] + 2 * .pi]).map { $1 - $0 }
        #expect(gaps.max()! < 1.3, "\(gaps)")
        #expect(places.allSatisfy { abs($0.x) < 1.4 })
    }

    /// After a few seconds each of them has water around it, wherever that is, and none is where a larger one is.
    @Test(arguments: [SIMD2<Float>(1920, 1200), SIMD2(480, 480), SIMD2(2560, 720)], 0..<4)
    func theSmallOnesPart(resolution: SIMD2<Float>, drops: Int) {
        var tank = Tank()
        tank.resolution = resolution
        for _ in 0...drops {
            tank.moment.sinceDrop = 0
            tank.go(1.0 / 60)
            tank.moment.sinceDrop = 5
            tank.go(1)
        }
        tank.go(6.3)
        let places = zip(Self.places(tank), tank.picture.bloom).map {
            ($0, $1.place.w / $1.place.z * MedusaSmack.lens)
        }
        #expect(places.count > 45)
        for (index, (place, size)) in places.enumerated() {
            for (other, theirs) in places.dropFirst(index + 1) {
                #expect(
                    simd_distance(place, other) > 1.5 * (size + theirs),
                    "\(place) \(size) and \(other) \(theirs)")
            }
            for who in 0..<3 {
                let large = tank.place(who)!
                let away = simd_distance(place, SIMD2(large.x * resolution.x / resolution.y, large.y))
                #expect(away > 0.85 * large.z, "\(place) is in front of \(who)")
            }
        }
        // All over the picture
        for half in [SIMD2<Float>(1, 0), SIMD2(-1, 0), SIMD2(0, 1), SIMD2(0, -1)] {
            #expect(places.filter { simd_dot($0.0, half) > 0 }.count > places.count / 5)
        }
    }

    /// Somebody who picks it by hand some time after a Drop sees what one does who was there.
    @Test func whoComesInLaterSeesTheSame() {
        func bloom(_ start: Double) -> Int {
            var tank = Tank()
            tank.moment.sinceDrop = start
            tank.go(1.0 / 60)
            return tank.picture.bloom.count
        }
        // 120 beats a minute, and they stay for 24 seconds.
        #expect(bloom(2 * 7) > 45)
        #expect((15...45).contains(bloom(2 * 17)), "\(bloom(2 * 17))")
        #expect(bloom(2 * 25) == 0)
    }

    /// With Reduce Motion nothing shoots up, and they stay where they are in every Section, also in the one that it
    /// begins with.
    @Test func withReduceMotionTheyStay() throws {
        var tank = Tank()
        tank.isCalm = true
        tank.moment.section = 1
        tank.go(1.0 / 60)
        let (places, up) = ((0..<3).map { tank.place($0)! }, tank.picture.frame.up)
        #expect(tank.smack.fresh.allSatisfy { $0.allSatisfy { $0.squeeze < 0.55 } })
        tank.go(2)
        tank.moment.section = 3
        tank.moment.sinceDrop = 0
        tank.go(0.5)
        let early = tank.picture.bloom.map(\.place.y)
        tank.moment.sinceDrop = 5
        tank.go(4)
        #expect(zip(early, tank.picture.bloom.map(\.place.y)).allSatisfy { abs($0 - $1) < 0.01 })
        for who in 0..<3 { #expect(simd_distance(places[who], tank.place(who)!) < 0.12) }
        #expect(simd_distance(tank.picture.frame.up, up) < 0.02)
    }

    /// Whatever goes on goes on more slowly with it: their way through the water, the camera, and the light of a Drop,
    /// of which there is half as much.
    @Test func withReduceMotionAllIsSlower() {
        func smack(_ isCalm: Bool) -> Tank {
            var tank = Tank()
            (tank.isCalm, tank.drop) = (isCalm, 16)
            tank.go(8.5)
            return tank
        }
        let (calm, usual) = (smack(true), smack(false))
        #expect(calm.picture.frame.flood < 0.6 * usual.picture.frame.flood)
        #expect(calm.picture.frame.reach > usual.picture.frame.reach + 1)
        #expect(abs(calm.picture.frame.across.z) < 0.4 * abs(usual.picture.frame.across.z))
        #expect(calm.ways[0].y < 0.85 * usual.ways[0].y)
        /// Between two frames, in units per second
        func fastest(_ tank: Tank) -> Double {
            zip(tank.heights, tank.heights.dropFirst()).map { ($1.height - $0.height) * 60 }.max()!
        }
        #expect(fastest(calm) < 0.9 && fastest(usual) > 1.7, "\(fastest(calm)) and \(fastest(usual))")
    }

    // MARK: - The picture

    /// The large one is never cut off by more than a part of its bell, and no two Sections look alike.
    @Test(arguments: [SIMD2<Float>(1920, 1200), SIMD2(480, 480), SIMD2(2560, 720)])
    func everySectionIsAnotherPicture(resolution: SIMD2<Float>) {
        var seen: [SIMD3<Float>] = []
        for section in 0..<5 {
            var tank = Tank()
            tank.resolution = resolution
            tank.moment.section = section
            tank.go(4)
            let place = tank.place(0)!
            #expect(abs(place.x) < 0.75 && abs(place.y) < 0.75, "Section \(section)")
            #expect((0.3...0.8).contains(place.z), "Section \(section)")
            #expect(seen.allSatisfy { simd_distance($0, place) > 0.15 }, "Section \(section)")
            seen.append(place)
            #expect(tank.picture.cast.allSatisfy { $0.place.z > 1.2 })
        }
    }

    /// The clock can find the beat after the bass has come back and hear the same Drop once more, some beats late. The view
    /// has turned for its Section already.
    @Test(arguments: [1, 3.4, 8]) func theClockLeavesTheViewOfARiseAlone(sinceDrop: Double) throws {
        func places(section: Int) throws -> [SIMD3<Float>] {
            var tank = Tank()
            tank.moment.hasGrid = false
            for (seconds, bass, energy) in [(10, 0.7, 0.9), (10, 0.05, 0.4), (sinceDrop / 2, 0.7, 0.9)] {
                (tank.bass, tank.moment.energy) = (Float(bass), energy)
                tank.go(seconds)
            }
            tank.moment.hasGrid = true
            tank.moment.section += section
            tank.drop = tank.moment.beats - sinceDrop
            return try (0..<6).map { _ in
                tank.go(1)
                return try #require(tank.place(0))
            }
        }
        for (one, other) in zip(try places(section: 1), try places(section: 0)) {
            #expect(simd_distance(one, other) < 0.01)
        }
    }

    /// From one view to another nobody goes through the large one. Those that would have to vanish and come back.
    @Test(arguments: 0..<5, [SIMD2<Float>(1920, 1200), SIMD2(480, 480), SIMD2(2560, 720)])
    func nobodySwimsThroughTheLargeOne(from section: Int, resolution: SIMD2<Float>) {
        var start = Tank()
        (start.resolution, start.moment.section, start.tuning.options["count"]) = (resolution, section, 9)
        start.go(0.5)
        for step in 1..<5 {
            var tank = start
            tank.moment.section += step
            var vanished: Set<Int> = []
            for _ in 0..<(5 * 60) {
                tank.go(1.0 / 60)
                let large = tank.place(0)!
                for who in 1..<MedusaSmack.cast {
                    guard let place = tank.place(who), tank.body(who)!.haze.x < 0.7 else {
                        vanished.insert(who)
                        continue
                    }
                    let away = SIMD2((place.x - large.x) * resolution.x / resolution.y, place.y - large.y)
                    #expect(
                        simd_length(away) > 0.8 * (large.z + 0.6 * place.z),
                        "\(who) on the way from \(section) to \(tank.moment.section)")
                }
            }
            // One view or its mirror image has room for the others.
            #expect(vanished.count <= 3, "\(vanished)")
            #expect((0..<MedusaSmack.cast).allSatisfy { (tank.body($0)?.haze.x ?? 1) < 0.7 })
        }
    }

    /// Whoever vanishes for that comes back, also in the middle of a Build, when all of them are closer together, and in
    /// a window where there is no room beside the large one.
    @Test(arguments: [Float(0.5), 1, 1.6, 1.8], [0, 0.5])
    func whoVanishesComesBack(shape: Float, build: Double) {
        for from in 0..<5 {
            var start = Tank()
            (start.resolution, start.tuning.options["count"]) = (SIMD2(1000 * shape, 1000), 9)
            (start.moment.section, start.moment.build) = (from, build)
            start.go(2, rate: 30)
            for step in 1..<5 {
                var tank = start
                tank.moment.section += step
                tank.go(8, rate: 30)
                let missing = (0..<MedusaSmack.cast).filter { (tank.body($0)?.haze.x ?? 1) > 0.9 }
                #expect(missing.isEmpty, "\(missing) from \(from) to \(tank.moment.section)")
            }
        }
    }

    // MARK: - What keeps it from flashing

    /// `make visualizers` moves the sliders in a small window only, and these flash in a large one.
    ///
    /// When the view turned twice as fast after a Drop, while all of them stroke, 26% of a 10° field flashed.
    @Test func theViewTurnsNoFasterAfterADrop() {
        func turn(_ isDrop: Bool) -> Float {
            var tank = Tank()
            tank.go(3)
            tank.moment.section = 1
            if isDrop { tank.moment.sinceDrop = 0 }
            var (fastest, last) = (Float(0), tank.picture.frame.up)
            for _ in 0..<(5 * 60) {
                tank.go(1.0 / 60)
                (fastest, last) = (
                    max(fastest, simd_distance(tank.picture.frame.up, last)), tank.picture.frame.up
                )
            }
            return fastest
        }
        let (drop, usual) = (turn(true), turn(false))
        #expect(usual > 0.001 && drop < 1.05 * usual, "\(drop) and \(usual)")
    }

    /// The edge of the large one flashes as soon as it gets larger, and dozens of small ones that rise at once do too.
    @Test func depthMakesNobodyLarger() throws {
        func sizes(_ depth: Double) throws -> (large: Float, small: [Float]) {
            var tank = Tank()
            (tank.tuning.options["depth"], tank.moment.sinceDrop) = (depth, 0)
            tank.go(1.0 / 60)
            tank.moment.sinceDrop = 5
            tank.go(2)
            return (
                try #require(tank.place(0)).z, tank.picture.bloom.map { $0.place.w / $0.place.z }.sorted()
            )
        }
        let (none, less, usual, more) = try (sizes(0), sizes(0.7), sizes(1), sizes(2))
        #expect(more.large < 1.01 * usual.large)
        #expect(none.small.count > 40 && none.small.count == less.small.count)
        #expect(zip(none.small, less.small).allSatisfy { $0 < 1.01 * $1 })
    }

    // MARK: - Who is there

    /// Whoever comes or goes does so by the water, and nobody is there from one frame to the next.
    @Test func nobodyPops() {
        var tank = Tank()
        tank.tuning.options["count"] = 9
        tank.go(3)
        func seen() -> [Float] {
            let shown = (0..<MedusaSmack.cast).map { 1 - (tank.body($0)?.haze.x ?? 1) }
            return shown + [1 - (tank.picture.near.first?.haze.x ?? 1)]
        }
        var last = seen()
        #expect(last.allSatisfy { $0 > 0.5 })
        for step in 0..<(20 * 60) {
            if step % 240 == 60 { tank.moment.section += 1 }
            if step == 480 { tank.tuning.options["count"] = 1 }
            if step == 780 { tank.tuning.options["count"] = 6 }
            tank.go(1.0 / 60)
            let now = seen()
            for (who, (old, new)) in zip(last, now).enumerated() {
                #expect(abs(new - old) < 0.12, "\(who) at \(tank.time) s")
            }
            last = now
        }
        #expect(tank.picture.cast.count == 6)
    }

    /// The slider says how many there are, in any window. What a wide one has more of is far away.
    @Test func theCountIsTheCount() {
        let tanks = [SIMD2<Float>(1920, 1200), SIMD2(480, 480), SIMD2(2560, 720)].map { resolution in
            var tank = Tank()
            (tank.resolution, tank.tuning.options["count"]) = (resolution, 4)
            tank.go(1)
            return tank
        }
        #expect(tanks.allSatisfy { $0.picture.cast.count == 4 })
        #expect(tanks[2].picture.far.count > 2 * tanks[0].picture.far.count)
    }

    /// Whoever looks at it first sees tentacles that are as long as they ever get.
    @Test func thePastIsThereInTheFirstFrame() {
        var tank = Tank()
        tank.go(1.0 / 60)
        #expect(tank.smack.fresh.count >= Int(MedusaSmack.oldest * MedusaSmack.rate))
        #expect(tank.smack.tick <= MedusaSmack.room)
        let (old, new) = (tank.smack.fresh.first!, tank.smack.fresh.last!)
        for (old, new) in zip(old, new) { #expect(Double(new.y &- old.y) / 65_536 > 6) }
    }

    @Test func aFrameRateIsNoSpeed() {
        let ends = [30.0, 60, 120].map { rate -> [SIMD3<Double>] in
            var tank = Tank()
            tank.go(1.1, rate: rate)
            tank.forget()
            tank.go(8, rate: rate)
            return tank.ways
        }
        for end in ends {
            for (way, usual) in zip(end, ends[1]) {
                #expect(simd_distance(way, usual) < 0.25, "\(way) and \(usual)")
            }
        }
    }

    /// After a night the places have gone around many times. What counts is how far apart two of them are.
    @Test func aNightChangesNothing() {
        func way(from start: Double) -> Double {
            var smack = MedusaSmack(startingAt: start)
            var u = VizUniforms()
            u.dt = 1.0 / 60
            let bands = [Float](repeating: 0.5, count: 64)
            let first = smack.advance(u, bands, Self.dyes(u)).knots[0]
            var last = first
            for _ in 0..<120 { last = smack.advance(u, bands, Self.dyes(u)).knots[0] }
            return Double(last.y &- first.y) / 65_536
        }
        #expect(abs(way(from: 0) - way(from: 32_767)) < 0.01)
        #expect(way(from: 10_000_000) > 0.5)
    }

    /// Room for all of them is made once.
    @Test func thereAreNeverMoreThanFit() {
        var tank = Tank()
        (tank.tuning.options["count"], tank.tuning.options["depth"]) = (9, 2)
        for section in 0..<5 {
            (tank.moment.section, tank.moment.sinceDrop) = (section, 0)
            tank.go(1.0 / 60)
            tank.moment.sinceDrop = 5
            tank.go(5)
            let picture = tank.picture!
            let all = picture.far + picture.bloom + picture.cast + picture.near
            #expect(all.count <= MedusaSmack.mostBodies)
            #expect(all.count > 60)
        }
    }

    // MARK: - The bands and the Options

    /// What one of them has of the bands: how it glows, and the three parts of them that run down its tentacles.
    private static func bands(of who: Int, in tank: Tank) -> SIMD4<Float> {
        let knot = tank.picture.knots[who]
        return SIMD4(tank.body(who)!.glass.w, knot.low, knot.middle, knot.high)
    }

    /// Every one of them has a part of the spectrum that is its alone, and together they have all of it.
    @Test(arguments: [1, 3, 6, 9])
    func everyOneHasItsBand(count: Int) throws {
        var silent = Tank()
        silent.tuning.options["count"] = Double(count)
        silent.bands = [Float](repeating: 0, count: 64)
        silent.go(0.1)
        #expect(silent.picture.cast.count == count)
        var heard: Set<Int> = []
        for band in stride(from: 0, to: 64, by: 2) {
            var tank = silent
            (tank.bands[band], tank.bands[band + 1]) = (1, 1)
            tank.go(0.25)
            let who = (0..<count).filter { Self.bands(of: $0, in: tank).max() > 0.2 }
            #expect((1...2).contains(who.count), "band \(band) is heard by \(who)")
            heard.formUnion(who)
        }
        #expect(heard.count == count)
    }

    /// The large one glows with the bass and with nothing else, also where it is alone. The rest of its bands is in its
    /// tentacles.
    @Test(arguments: [1, 6])
    func theLargeOneIsTheBass(count: Int) {
        func hears(_ loud: Range<Int>) -> SIMD4<Float> {
            var tank = Tank()
            tank.tuning.options["count"] = Double(count)
            tank.bands = (0..<64).map { loud.contains($0) ? 0.9 : 0.05 }
            tank.go(1)
            return Self.bands(of: 0, in: tank)
        }
        let (bass, rest) = (hears(0..<14), hears(22..<64))
        #expect(bass.x > 0.9 && rest.x < 0.1)
        if count == 1 {
            #expect(bass.y > 0.6 && bass.w < 0.1)
            #expect(rest.y < 0.1 && rest.w > 0.6)
        }
    }

    /// A band that never gets quiet still goes up and down for whoever glows with it.
    @Test func whatIsAlwaysLoudIsNotAlwaysBright() {
        var tank = Tank()
        var levels: [Float] = []
        for step in 0..<(6 * 60) {
            tank.bands = [Float](repeating: step % 30 < 8 ? 0.85 : 0.6, count: 64)
            tank.go(1.0 / 60)
            if step > 180 { levels.append(tank.picture.knots[2].middle) }
        }
        #expect(levels.max()! > 0.7 && levels.min()! < 0.35)
    }

    /// Sensitivity is for the bands and for what glimmers with the treble, at both ends of its slider.
    @Test func sensitivityIsForAllThatListens() {
        let (few, usual, many) = (0.2, 1.0, 3.0)
        let heard = [few, usual, many].map { sensitivity -> SIMD2<Float> in
            var tank = Tank()
            (tank.treble, tank.tuning.sensitivity) = (0.3, sensitivity)
            tank.bands = [Float](repeating: 0.4, count: 64)
            tank.go(1)
            return SIMD2(tank.body(2)!.glass.w, tank.picture.frame.sparkle)
        }
        for index in 0..<2 {
            let (less, usual, more) = (heard[0][index], heard[1][index], heard[2][index])
            #expect(usual > 0.3 && less < 0.4 * usual && more > 1.4 * usual && more <= 1, "\(heard)")
        }
        var tank = Tank()
        tank.go(1)
        #expect(tank.picture.frame.sparkle < 0.01)
    }

    @Test func everyOptionChangesItsOwn() throws {
        func tank(_ id: String, _ value: Double) -> Tank {
            var tank = Tank()
            tank.tuning.options[id] = value
            tank.go(1)
            return tank
        }
        #expect(tank("count", 1).picture.cast.count == 1 && tank("count", 9).picture.cast.count == 9)
        #expect(tank("tentacles", 1.6).body(0)!.more.x > 7 * tank("tentacles", 0.2).body(0)!.more.x)
        #expect(tank("light", 0).picture.frame.light == 0 && tank("light", 2).picture.frame.light > 0.8)
        #expect(tank("depth", 0).picture.near.isEmpty || tank("depth", 0).picture.near[0].haze.x == 1)
        #expect(tank("depth", 2).picture.far.count > tank("depth", 0).picture.far.count + 10)
        // The large one is how many times larger than one far behind it
        let sizes = [0, 1, 2].map { tank("depth", $0) }.map { $0.place(0)!.z / $0.place(5)!.z }
        #expect(sizes[1] > 1.4 * sizes[0] && sizes[2] > 1.4 * sizes[1], "\(sizes)")
    }

    /// The water takes the other colors first, so the far ones all look alike, whichever Palette it is.
    @Test func whatIsFarAwayHasTheColorOfTheWater() {
        func spread(_ depth: Double) -> Float {
            var tank = Tank()
            tank.tuning.options["depth"] = depth
            tank.go(1)
            let colors = tank.picture.far.map { SIMD3($0.core.x, $0.core.y, $0.core.z) }
            return colors.flatMap { one in colors.map { simd_distance(one, $0) } }.max()!
        }
        #expect(spread(1) < 0.5 * spread(0), "\(spread(1)) and \(spread(0))")
    }

    /// The water is the darkest part of a Palette, and the large one the part that is least like it.
    @Test(arguments: Palettes.names.indices)
    func theLargeOneStandsOutFromTheWater(palette: Int) {
        var u = VizUniforms()
        u.palette = Float(palette)
        u.cover = CoverColors(
            [0.85, 0.62, 0.55], [0.55, 0.78, 0.60], [0.52, 0.60, 0.85], [0.80, 0.80, 0.55])
        let dyes = Self.dyes(u)
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        #expect(simd_dot(dyes.top, weights) < 0.13)
        #expect(simd_dot(dyes.deep, weights) < 0.01)
        let (core, water) = (dyes.core(0.80), dyes.top / dyes.top.max())
        #expect(simd_dot(core, weights) > 2 * simd_dot(dyes.top, weights))
        guard palette != Palettes.names.firstIndex(of: "Mono") else { return }
        #expect(simd_distance(core / core.max(), water) > 0.4)
        // Neither a bone nor a ghost
        #expect(1 - core.min() / core.max() > 0.35, "\(core)")
    }

    // MARK: - The picture itself

    /// Draws so many frames as the app does, and hands over what is on the canvas after each of them.
    private static func pictures(
        _ width: Int, _ height: Int, frames: Int, dt: Double, _ options: [String: Double] = [:],
        bands: Float = 0.6, moment: (Int) -> SongMoment = { _ in SongMoment() },
        _ look: (Int, [UInt8]) throws -> Void
    ) throws {
        let descriptor = MedusaVisualizer.descriptor
        let context = try #require(MetalRenderContext.shared)
        let visualizer = try descriptor.make(context.device, context.library, .bgra8Unorm)
            .prepare(device: context.device, width: width, height: height)
        let music = try MusicTextures(device: context.device)
        var (composer, tuning) = (FrameComposer(), VisualizerTuning.defaults(for: descriptor))
        for (id, value) in options { tuning.options[id] = value }
        var snapshot = AudioSnapshot()
        snapshot.bands = [Float](repeating: bands, count: 64)
        snapshot.level = 0.5
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for frame in 0..<frames {
            composer.advance(
                snapshot: snapshot, moment: moment(frame), time: 0, dt: Float(dt), reduceMotion: false,
                music: music)
            let uniforms = composer.uniforms(
                tuning: tuning, descriptor: descriptor, resolution: SIMD2(Float(width), Float(height)),
                sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: snapshot, music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            try look(frame, bytes)
        }
    }

    /// The tests above ask the smack. This one looks at the picture, at both ends of every Option.
    @Test(arguments: ["count", "tentacles", "light", "depth"])
    func theShadersMakeSomethingOfEveryOption(id: String) throws {
        let option = try #require(MedusaVisualizer.descriptor.options.first { $0.id == id })
        let ends = try [option.range.lowerBound, option.range.upperBound].map { value -> [UInt8] in
            var last: [UInt8] = []
            try Self.pictures(320, 200, frames: 20, dt: 0.05, [id: value]) { _, bytes in last = bytes }
            return last
        }
        let apart = zip(ends[0], ends[1]).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(Double(apart) / Double(ends[0].count) / 255 > 0.01)
    }

    /// The large one alone, with short tentacles, so that nothing else is red where its organs and its arms are.
    @Test func theLargeOneHasOrgansAndArms() throws {
        try Self.pictures(640, 400, frames: 20, dt: 0.05, ["count": 1, "tentacles": 0.2], bands: 0.1) {
            frame, bytes in
            guard frame == 19 else { return }
            func red(_ columns: Range<Int>, _ rows: Range<Int>) -> Double {
                let sums = rows.map { y in columns.reduce(0) { $0 + Int(bytes[(y * 640 + $1) * 4 + 2]) } }
                return Double(sums.reduce(0, +)) / Double(columns.count * rows.count)
            }
            let (organs, glass) = (red(375..<440, 95..<135), red(330..<360, 110..<150))
            let (arms, water) = (red(380..<440, 240..<300), red(520..<580, 240..<300))
            #expect(organs > 1.5 * glass, "\(organs) and \(glass)")
            #expect(arms > 1.3 * water, "\(arms) and \(water)")
        }
    }

    /// Triangles that are thinner than a pixel took light away from what is behind them, one black pixel at a time. No
    /// pixel is much darker than every one of its neighbors.
    @Test func noPixelIsAHole() throws {
        let (width, height) = (640, 400)
        var (holes, seen) = (0, 0)
        try Self.pictures(width, height, frames: 90, dt: 1.0 / 30, ["count": 9]) { frame in
            var moment = SongMoment()
            moment.sinceDrop = frame < 10 ? SongMoment.farAway : Double(frame - 10) / 15
            return moment
        } _: { frame, bytes in
            guard frame > 20 else { return }
            func green(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 1]) }
            for y in 1..<(height - 1) {
                for x in 1..<(width - 1) {
                    let here = green(x, y)
                    guard here < 20 else { continue }
                    seen += 1
                    let least = (0..<9).filter { $0 != 4 }.map { green(x + $0 % 3 - 1, y + $0 / 3 - 1) }
                        .min()!
                    if least > 2 * here + 12 { holes += 1 }
                }
            }
        }
        #expect(seen > 1000)
        #expect(holes == 0)
    }
}
