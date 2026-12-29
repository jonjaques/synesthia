import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Aurora that has a memory, and for what the shaders make of it: folds that a curtain can't cross
/// itself in, light that goes by the music, and a land that is lit by it.
@MainActor
@Suite(.takesTurns)
struct AuroraNightTests {

    /// A night as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Sky {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var isCalm = false
        var tuning = VisualizerTuning.defaults(for: AuroraVisualizer.descriptor)
        /// How loud the bass is, after the automatic gain.
        var bass: Float = 0
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it, and how many beats of a Build there are before it.
        var drop: Double?
        var climb = 16.0
        /// How far a Build gets. A First Play doesn't know when the Drop comes and stops at about a half.
        var top = 1.0
        /// Where nobody listens, and `roll` doesn't know of any.
        var section = 0

        private(set) var u = VizUniforms()
        private(set) var frame = AuroraNight.Frame()
        private(set) var night = AuroraNight()
        /// How far the fifth fold has wandered. It is what the shader gets, without the circle.
        private(set) var way = 0.0
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(energy: Double = 0.5) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength, moment.energy) = (4, 1, energy)
        }

        var beat: Int { Int(moment.beats) }
        var fronts: [AuroraNight.Front] {
            [frame.fronts.0, frame.fronts.1, frame.fronts.2, frame.fronts.3]
        }
        var folds: [AuroraNight.Fold] {
            [
                frame.folds.0, frame.folds.1, frame.folds.2, frame.folds.3, frame.folds.4, frame.folds.5,
            ]
        }
        /// Of all curtains.
        var light: Float { night.curtains.reduce(0) { $0 + $1.light } }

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
            moment.section = section
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            snapshot.bass = bass
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            u = composer.uniforms(
                tuning: tuning, descriptor: AuroraVisualizer.descriptor, resolution: resolution, sinceBuild: 1
            )
            let before = Double(frame.folds.4.cell) + Double(frame.folds.4.rest)
            frame = night.advance(u, palette: u.paletteWave)
            let now = Double(frame.folds.4.cell) + Double(frame.folds.4.rest)
            way += (now - before).remainder(dividingBy: AuroraNight.circle)
        }

        /// Until this beat.
        mutating func go(to beat: Double, _ dt: Double = 1.0 / 64) { while moment.beats < beat { go(dt) } }
    }

    // MARK: - What both sides know

    /// Every number in a struct, by the name that the shader has for it.
    private static func fields(
        of value: Any, _ path: String
    ) -> [(name: String, value: SIMD4<Float>, type: String)] {
        switch value {
        case let one as Float: [(path, SIMD4(one, 0, 0, 0), "float")]
        case let two as SIMD2<Float>: [(path, SIMD4(two.x, two.y, 0, 0), "float2")]
        case let four as SIMD4<Float>: [(path, four, "float4")]
        default:
            Mirror(reflecting: value).children.enumerated().flatMap { index, child in
                let label = child.label ?? ""
                // A tuple is an array over there.
                return fields(
                    of: child.value, label.hasPrefix(".") ? "\(path)[\(index)]" : "\(path).\(label)")
            }
        }
    }

    private func checkLayout<Value: BitwiseCopyable>(
        of blank: Value, _ type: String, in file: String, count: Int
    ) throws {
        var value = blank
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Self.fields(of: value, "f")
        #expect(fields.count == count, "\(type) has \(fields.count)")
        let expression = fields.enumerated().map { index, field in
            let tail = ["float": ", 0.0, 0.0, 0.0", "float2": ", 0.0, 0.0"][field.type] ?? ""
            return "x == \(index) ? float4(\(field.name)\(tail)) : "
        }.joined()
        let answers = try SharedShader.answers(
            expression + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File(file, type, [value]))
        for (field, answer) in zip(fields, answers) {
            #expect(answer == field.value, "\(type): \(field.name)")
        }
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes are
    /// checked on the other side, by a `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<AuroraNight.Frame>.stride == 496 && MemoryLayout<AuroraNight.Land>.stride == 96)
        try checkLayout(of: AuroraNight.Frame(), "AuroraFrame", in: "Aurora.metal", count: 95)
        try checkLayout(of: AuroraNight.Curtain(), "AuroraCurtain", in: "Aurora.metal", count: 12)
        try checkLayout(of: AuroraNight.Tree(), "AuroraTree", in: "Aurora.metal", count: 5)
        try checkLayout(of: AuroraNight.Land(), "AuroraPlace", in: "AuroraLand.metal", count: 11)
    }

    @Test func bothHaveTheSameMap() throws {
        let file = SharedShader.File("Aurora.metal", "AuroraFrame", [AuroraNight.Frame()])
        let answer = try SharedShader.answers(
            """
            x == 0 ? float4(kAuroraPoints, kAuroraMost, kAuroraStars, kSpotPoints)
                   : x == 1 ? float4(kAuroraMap, sizeof(AuroraPoint), sizeof(AuroraSpot)) : float4(kLandBand, 0, 0)
            """,
            [0, 1, 2].map { (VizUniforms(), $0) }, in: file)
        #expect(answer[0].x == Float(AuroraVisualizer.points) && answer[0].y == Float(AuroraVisualizer.most))
        #expect(answer[0].z == Float(AuroraVisualizer.stars))
        #expect(
            answer[1].x == Float(AuroraVisualizer.map.columns)
                && answer[1].y == Float(AuroraVisualizer.map.rows))
        #expect(
            answer[1].z == Float(AuroraVisualizer.bytes.point)
                && answer[1].w == Float(AuroraVisualizer.bytes.spot))
        #expect(answer[0].w == Float(AuroraVisualizer.together))
        let (land, band) = (AuroraNight.Land(), answer[2])
        #expect(band.x == -land.horizon && abs(band.y - (land.size.y - land.horizon)) < 1e-6)
        // Every curtain of every arrangement can hang in the sky.
        #expect(
            (AuroraNight.arrangements + AuroraNight.storms).allSatisfy { $0.count == AuroraVisualizer.most })
    }

    /// The picture of a land ends a little above its highest mountain, and whatever is higher would be cut off flat.
    @Test func everyMountainFitsInItsPicture() throws {
        let lands = AuroraNight.places.map(\.land), columns = 240
        // Four steps away from the camera in each answer, from 5 to 21 km.
        let answers = try SharedShader.answers(
            """
            [&] {
                float4 high = 0.0;
                for (int i = 0; i < 4; i++) {
                    float z = 5.0 + 0.4 * (floor(x / 1000.0) * 4.0 + float(i));
                    float way = landWay(fmod(x, 1000.0), f, \(columns).0);
                    high[i] = (landHeight(float2(way * z, z), f, 11) - kLandEye) / (z * f.zoom);
                }
                return high;
            }()
            """,
            (0..<lands.count * columns * 10).map { index in
                let column = index / lands.count
                return (VizUniforms(), Float(column % columns + 1000 * (column / columns)))
            }, in: SharedShader.File("AuroraLand.metal", "AuroraPlace", lands))
        for (index, land) in lands.enumerated() {
            let highest = stride(from: index, to: answers.count, by: lands.count).map { answers[$0].max() }
                .max()
            let high = try #require(highest)
            #expect(high > 0.1 && high + land.horizon < land.size.y - 0.004, "\(high) in \(index)")
        }
    }

    // MARK: - The folds

    /// A fold moves everything on the map and changes no area of it. So no two places come to lie on one another, however
    /// many folds there are, and no curtain crosses itself, not even in a storm. Each fold is asked by itself, because all
    /// of them together stretch a place so much that a float can't tell its area.
    @Test func noCurtainCrossesItself() throws {
        var frames: [AuroraNight.Frame] = []
        var sky = Sky(energy: 1)
        (sky.bass, sky.drop) = (1, 24)
        while sky.moment.beats < 56 {
            for _ in 0..<13 { sky.go() }
            var frame = sky.frame
            let only = frames.count % 6
            withUnsafeMutableBytes(of: &frame.folds) { bytes in
                let folds = bytes.bindMemory(to: AuroraNight.Fold.self)
                for index in folds.indices where index != only { folds[index].amount = 0 }
            }
            frames.append(frame)
        }
        #expect(frames.contains { $0.folds.0.amount > 0.8 } && frames.contains { $0.folds.5.amount > 0.03 })
        let step: Float = 0.002
        /// Four places around each one, as many as there are frames before the next direction.
        let ways: [SIMD2<Float>] = [[step, 0], [-step, 0], [0, step], [0, -step]]
        let questions = ways.flatMap { way in
            frames.indices.map { i -> (VizUniforms, Float) in
                var u = VizUniforms()
                u.p0 = Float(i * 7 % 31) / 5 - 3 + way.x
                u.p1 = Float(i * 11 % 29) / 6 - 1 + way.y
                return (u, 0)
            }
        }
        let folded = try SharedShader.answers(
            "float4(auroraFold(float2(u.p[0], u.p[1]), 1.0, f), 0.0, 0.0)", questions,
            in: SharedShader.File("Aurora.metal", "AuroraFrame", frames))
        for i in frames.indices {
            let x = (folded[i] - folded[i + frames.count]) / (2 * step)
            let y = (folded[i + 2 * frames.count] - folded[i + 3 * frames.count]) / (2 * step)
            let area = x.x * y.y - x.y * y.x
            #expect(abs(area - 1) < 0.06, "\(area) in frame \(i)")
        }
    }

    /// What wanders does it on a circle, because a float runs out of digits after some hours. Where it closes, nothing
    /// is to be seen of that.
    @Test func theCircleCloses() throws {
        func noise(_ x: Float, _ cell: Float) -> (VizUniforms, Float) {
            var u = VizUniforms()
            (u.p0, u.p1) = (x, cell)
            return (u, 0)
        }
        let last = Float(AuroraNight.circle - 1), almost: Float = 0.9999
        let answers = try SharedShader.answers(
            "float4(auroraNoise(u.p[0], u.p[1], 3u))",
            [noise(0.3, 0), noise(0.3 + almost, last), noise(5.6, 0), noise(5.6 - almost, -last)],
            in: SharedShader.File("Aurora.metal", "AuroraFrame", [AuroraNight.Frame()]))
        #expect(abs(answers[0].x - answers[1].x) < 1e-3 && abs(answers[2].x - answers[3].x) < 1e-3)

        // The waves on the lake have a circle of their own, and three speeds that all have to close.
        let places = (0..<40).map { place -> VizUniforms in
            var u = VizUniforms()
            (u.p0, u.p1) = (Float(place) * 1.7 - 34, Float(place) * -1.3)
            return u
        }
        let lake = try [Float(0), Float(AuroraNight.tide) - 0.002].map { ripple in
            try SharedShader.answers(
                "float4(auroraWaves(float2(u.p[0], u.p[1]), x), 0.0, 0.0)", places.map { ($0, ripple) },
                in: SharedShader.File("Aurora.metal", "AuroraFrame", [AuroraNight.Frame()]))
        }
        let apart = zip(lake[0], lake[1]).map { ($0 - $1).max() }
        #expect(apart.max()! < 0.02 && Set(lake[0].map(\.y)).count > 30, "\(apart)")
    }

    // MARK: - What travels

    /// Where only the Hits lead, the Count waits for the next one, for up to a second. The folds don't.
    @Test(arguments: [0.5, 1, 1.5])
    func itGoesOnWhileTheCountWaits(every distance: Double) {
        var sky = Sky()
        var waits = 0
        for step in 0..<(20 * 32) {
            let (time, before) = (Double(step) / 32, sky)
            sky.roll(sinceHit: time.truncatingRemainder(dividingBy: distance), 1.0 / 32)
            guard time > 4 else { continue }
            waits += sky.moment.beats == before.moment.beats ? 1 : 0
            let pace = (sky.way - before.way) * 32
            #expect((0.05...2).contains(pace), "\(pace) a second at \(time) s")
        }
        #expect(distance == 0.5 || waits > 50)
    }

    /// The two largest folds move whole curtains. At more than their own speed those would go over the same place so often
    /// that it flashes, so only the smaller ones hurry.
    @Test func theLargestFoldsDoNotHurry() {
        func ways(_ speed: Double) -> [Float] {
            var sky = Sky()
            sky.tuning.speed = speed
            sky.go(to: 4)
            let before = sky.folds
            sky.go(to: 8)
            return zip(sky.folds, before).map { $0.cell + $0.rest - $1.cell - $1.rest }
        }
        let (slow, usual, fast) = (ways(0.2), ways(1), ways(3))
        #expect(fast[0] == usual[0] && fast[1] == usual[1] && usual[0] > 0)
        #expect((2...5).allSatisfy { fast[$0] > 1.5 * usual[$0] }, "\(usual), \(fast)")
        #expect(slow.indices.allSatisfy { slow[$0] < 0.4 * usual[$0] }, "\(slow), \(usual)")
    }

    @Test func itIsAsSmoothAfterADay() {
        var late = Sky()
        late.moment.beats = 200_000
        late.go()
        for _ in 0..<600 {
            let before = late.way
            late.go(1.0 / 30)
            #expect(late.way > before && late.way - before < 0.06)
            for fold in late.folds {
                #expect((0..<4096).contains(fold.cell) && fold.cell == fold.cell.rounded())
                #expect((0...1).contains(fold.rest))
            }
        }
    }

    /// At 20 frames a second and at 200 it gets as far.
    @Test func aBeatCountsFromWhereItIsInItsFrame() {
        var (slow, fast) = (Sky(), Sky())
        (slow.moment.period, fast.moment.period) = (0.47, 0.47)
        // The first frame of either goes nowhere, and one of them is longer.
        var apart: [Double] = []
        for _ in 0..<200 {
            slow.go(1.0 / 20)
            for _ in 0..<10 { fast.go(1.0 / 200) }
            apart.append(slow.way - fast.way)
        }
        #expect(apart.max()! - apart.min()! < 0.005, "from \(apart.min()!) to \(apart.max()!)")
        #expect(abs(slow.light - fast.light) < 0.02 * fast.light)
    }

    // MARK: - The beats

    /// Each beat sends light from one end of the curtains to the other, by turns, and the first of a bar does it from
    /// the middle. With Reduce Motion it is every other beat.
    @Test func everyBeatSendsLightAlongTheCurtains() {
        for isCalm in [false, true] {
            var sky = Sky()
            sky.isCalm = isCalm
            sky.go(to: 3.5)
            var ways: [Int: Float] = [:]
            while sky.moment.beats < 11.5 {
                let before = sky.fronts[0].age
                sky.go()
                guard sky.fronts[0].age < before else { continue }
                let front = sky.fronts[0]
                ways[sky.beat] = front.way
                #expect(front.light > (isCalm ? 0.1 : 0.7) && front.age == 0, "beat \(sky.beat)")
                #expect(front.from == -0.75 * front.way)
            }
            let all: [Int: Float] = [4: 0, 5: 1, 6: -1, 7: 1, 8: 0, 9: 1, 10: -1, 11: 1]
            #expect(ways == all.filter { !isCalm || $0.key.isMultiple(of: 2) }, "\(ways)")
        }
        var soft = Sky()
        soft.moment.pulseStrength = 0.3
        soft.go(to: 5.1)
        var loud = Sky()
        loud.go(to: 5.1)
        #expect(soft.fronts[0].light < 0.6 * loud.fronts[0].light)
    }

    /// The light sets out within a frame or two, which is how one sees the beat, and runs to the other end. The sky
    /// never lights up as a whole.
    @Test func theLightRunsAndIsNeverEverywhere() throws {
        let ages: [Float] = [0.03, 0.1, 0.3, 0.6, 1]
        let places = (0..<64).map { Float($0) / 16 - 2 }
        var peaks: [Float] = []
        for age in ages {
            var frame = AuroraNight.Frame()
            frame.fronts.0 = AuroraNight.Front(age: age, light: 1, way: 1, from: -0.75)
            let light = try SharedShader.answers(
                "float4(auroraFronts(x, 0.0, 0.0, 0.16, f))", places.map { (VizUniforms(), $0) },
                in: SharedShader.File("Aurora.metal", "AuroraFrame", [frame])
            ).map(\.x)
            let most = light.max()!
            peaks.append(places[light.firstIndex(of: most)!])
            #expect(most > (age < 0.05 ? 0.5 : 0.15) && light.min()! >= 0, "\(most) after \(age) s")
            #expect(light.count { $0 > 0.3 } < 26, "\(light.count { $0 > 0.3 }) of 64 after \(age) s")
        }
        #expect(abs(peaks[0] + 0.75) < 0.4 && peaks == peaks.sorted() && peaks[3] > 0.6, "\(peaks)")
    }

    // MARK: - Build and Drop

    /// The curtains draw together into the arc, also without a map, and nothing moves in it any more. The beats get
    /// dimmer, or it wouldn't be a quiet one.
    @Test(arguments: [0.5, 1])
    func aBuildGathersThem(top: Double) {
        var sky = Sky(energy: 0.6)
        (sky.drop, sky.top) = (60, top)
        sky.go(to: 41.5)
        let (before, front) = (sky.folds[0].amount, sky.fronts[0].light)
        #expect(before > 0.2 && sky.night.curtains[0].tilt < -0.3)
        sky.go(to: 59.9)
        let first = sky.night.curtains[0], arc = AuroraNight.arc(0)
        let off = abs(first.away - arc.away) + abs(first.tilt - arc.tilt) + abs(first.bow - arc.bow)
        #expect(off < (top == 1 ? 0.05 : 0.5), "\(off)")
        #expect(sky.folds[0].amount < (top == 1 ? 0.15 : 0.6) * before)
        #expect(sky.fronts[0].light < (top == 1 ? 0.3 : 0.6) * front)
        // Nearly all of the light is in the first one.
        #expect(first.light > (top == 1 ? 0.6 : 0.4) * sky.light)
        #expect(sky.light > 0.8)
    }

    /// It breaks out in the middle of the arc and gets over the whole sky within two and a half seconds, with all
    /// rays meeting in the picture. That stays for two bars and is gone after sixteen more.
    @Test func aDropIsAStorm() {
        var sky = Sky(energy: 0.8)
        sky.drop = 60
        sky.go(to: 30)
        let stars = sky.frame.stars
        sky.go(to: 59.95)
        let still = sky.frame
        #expect(still.magnet.y > 1.25 && still.lens > 1.9)
        #expect(still.stars > 1.3 * stars, "They come out in the Build")
        // Nothing jumps: the light swells, the curtains open, and the camera turns.
        var steps: (light: Float, magnet: Float, fold: Float, stars: Float) = (0, 0, 0, 0)
        while sky.moment.beats < 60.6 {
            let before = sky
            sky.go()
            let now = sky.fronts[0].age < before.fronts[0].age ? 0 : before.fronts[0].light
            steps.light = max(steps.light, sky.fronts[0].light - now)
            steps.magnet = max(steps.magnet, before.frame.magnet.y - sky.frame.magnet.y)
            steps.fold = max(steps.fold, abs(sky.folds[0].amount - before.folds[0].amount))
            steps.stars = max(steps.stars, abs(sky.frame.stars - before.frame.stars))
            // The arc is still there. If the camera turned ahead of it, it would go down behind the mountains.
            #expect(sky.frame.magnet.y > still.magnet.y - 0.03)
        }
        #expect(steps.light < 0.35 && steps.magnet < 0.02, "\(steps)")
        #expect(steps.fold < 0.02 && steps.stars < 0.04, "\(steps)")
        #expect(sky.fronts[0].light > 0.95 && sky.frame.flare > 0.85)
        sky.go(to: 65)
        #expect(sky.frame.magnet.y < 0.95 && sky.frame.lens < 1.5)
        let away = sky.night.curtains.map(\.away)
        #expect(away.min()! < -0.1 && away.max()! > 1.5 && sky.folds[0].amount > 0.4)
        #expect(sky.night.curtains.allSatisfy { $0.rim > 0.8 || $0.seed == 8 })
        sky.moment.energy = 0.5
        sky.go(to: 150, 1.0 / 30)
        #expect(sky.frame.magnet.y > 1.2 && sky.frame.lens > 1.9, "\(sky.frame.magnet)")
        #expect(sky.frame.flare < 0.01)
    }

    @Test func noStormIsLikeTheLast() {
        var sky = Sky(energy: 0.8)
        var seen: [[Float]] = []
        for drop in [40.0, 80, 120, 160] {
            sky.drop = drop
            sky.go(to: drop + 6, 1.0 / 30)
            seen.append(sky.night.curtains.prefix(4).map(\.tilt))
        }
        for i in seen.indices {
            for k in 0..<i {
                let apart = zip(seen[i], seen[k]).map { abs($0 - $1) }.max()!
                #expect(apart > 0.3, "\(i) and \(k) are \(apart) apart")
            }
        }
    }

    /// Nor is the first one of a song that is under way always the same.
    @Test func theFirstStormGoesByTheBeat() {
        var sky = Sky()
        sky.go()
        let kinds = [Float(0), 4, 8, 12].map { beats in
            var (u, night) = (sky.u, AuroraNight())
            u.beatCount = beats
            _ = night.advance(u, palette: u.paletteWave)
            return night.kind % 4
        }
        #expect(Set(kinds).count == 4, "\(kinds)")
    }

    /// A map that finds out better where in the song the music is moves the Drop by a moment, and that is no
    /// second one.
    @Test func aCorrectedPositionIsNoDrop() {
        var sky = Sky(energy: 0.8)
        sky.drop = 40
        sky.go(to: 40.6)
        var corrected = sky
        corrected.drop = 40.04
        while sky.moment.beats < 44 {
            sky.go()
            corrected.go()
            #expect(abs(corrected.frame.magnet.y - sky.frame.magnet.y) < 0.01)
        }
        #expect(corrected.night.kind == sky.night.kind)
    }

    /// Where nobody knows of a Drop it is the bass that comes back, and a gentler storm.
    @Test func theBassThatComesBackIsADropByTheHits() {
        func storm(_ bass: Float) -> (magnet: Float, kind: Int) {
            var sky = Sky()
            sky.bass = 0.2
            for step in 0..<(12 * 32) {
                sky.roll(
                    sinceHit: (Double(step) / 32).truncatingRemainder(dividingBy: 0.5), energy: 0.4, 1.0 / 32)
            }
            #expect(sky.frame.magnet.y > 1.25)
            let kind = sky.night.kind
            sky.bass = bass
            var least: Float = 2
            for step in 0..<(4 * 32) {
                // The third goes with the storm alone, and not with the bass as well.
                let before = sky.folds[2].amount
                sky.roll(
                    sinceHit: (Double(step) / 32).truncatingRemainder(dividingBy: 0.5), energy: 0.7, 1.0 / 32)
                least = min(least, sky.frame.magnet.y)
                #expect(abs(sky.folds[2].amount - before) < 0.01, "\(step)")
            }
            return (least, sky.night.kind - kind)
        }
        let (loud, soft) = (storm(0.9), storm(0.25))
        #expect(loud.kind == 1 && (0.95...1.15).contains(loud.magnet), "\(loud)")
        #expect(soft.kind == 0 && soft.magnet > 1.25, "\(soft)")
    }

    // MARK: - Another place

    /// A Section turns to the next place within four seconds and hangs the curtains in another way. One land gives way to
    /// the other only where the mist is so thick that nobody sees it.
    @Test func aSectionTurnsToTheNextPlace() {
        var sky = Sky()
        sky.go(to: 4)
        #expect(sky.night.place == 0 && sky.night.next == 1 && sky.frame.turning == 0)
        let hung = sky.night.curtains[0].tilt
        sky.moment.section = 1
        var way: [(turning: Float, mist: Float, skies: Float)] = []
        while sky.moment.beats < 11 {
            sky.go()
            way.append((sky.frame.turning, sky.frame.mist, sky.frame.skies))
        }
        #expect(way.filter { $0.turning > 0 && $0.turning < 1 }.allSatisfy { $0.mist > 0.98 })
        for part in [way.map(\.turning), way.map(\.skies)] {
            let steps = zip(part.dropFirst(), part).map { $0 - $1 }
            #expect(part.max()! > 0.99 && steps.max()! < 0.08)
            #expect(steps.allSatisfy { $0 >= 0 }, "It goes one way")
        }
        sky.go(to: 12)
        #expect(sky.night.place == 1 && sky.night.next == 2)
        #expect(sky.frame.turning == 0 && sky.frame.mist == 0 && sky.frame.skies == 0)
        #expect(abs(sky.night.curtains[0].tilt - hung) > 0.3)

        // In the order of the places, and around.
        for section in 2...4 {
            sky.moment.section = section
            sky.go(to: sky.moment.beats + 8, 1.0 / 30)
        }
        #expect(sky.night.place == 0)
    }

    /// A storm belongs to the sky. A Section that begins with one gets its place when most of it has passed, on the first
    /// beat of a bar. On a first play the Drop is heard a moment after the Section, and what mist there is draws back.
    @Test(arguments: [0, 0.14, 1])
    func aStormKeepsOneWhereOneIs(late: Double) throws {
        var sky = Sky()
        // A Build that nobody could be sure of
        (sky.drop, sky.top) = (24, 0.2)
        sky.go(to: 24 - late)
        sky.moment.section = 1
        var mist: Float = 0
        while sky.moment.beats < 48 {
            sky.go()
            mist = max(mist, sky.frame.mist)
            #expect(sky.night.place == 0 && sky.frame.turning == 0)
            #expect(sky.moment.beats < 26 || sky.frame.mist == 0, "\(sky.moment.beats)")
        }
        #expect(mist < (late == 0 ? 1e-6 : late < 1 ? 0.05 : 0.5), "\(mist)")
        while sky.frame.veer == 0, sky.moment.beats < 90 { sky.go() }
        #expect((60..<72).contains(sky.moment.beats) && sky.moment.beatInBar == 0, "\(sky.moment.beats)")
        sky.go(to: sky.moment.beats + 9)
        #expect(sky.night.place == 1 && sky.frame.mist == 0)
    }

    /// Where only the Hits lead, the bass has come back some seconds before anybody notices that there is another Section.
    @Test func aRiseKeepsOneWhereOneIsToo() {
        var sky = Sky()
        /// Whether the place turned meanwhile.
        func turns(_ seconds: Int, energy: Double) -> Bool {
            var isTurning = false
            for step in 0..<seconds * 32 {
                sky.roll(
                    sinceHit: (Double(step) / 32).truncatingRemainder(dividingBy: 0.5), energy: energy,
                    1.0 / 32)
                isTurning = isTurning || sky.frame.veer > 0
            }
            return isTurning
        }
        sky.bass = 0.2
        #expect(!turns(12, energy: 0.4))
        sky.bass = 0.9
        #expect(!turns(4, energy: 0.7) && sky.frame.magnet.y < 1.15)
        sky.section = 1
        #expect(!turns(6, energy: 0.7), "Not in the middle of the storm")
        #expect(turns(14, energy: 0.7) && sky.night.place == 1)
    }

    /// Whoever comes in during another Section sees another place, from the first frame on.
    @Test(arguments: 0..<6) func theFirstPlaceGoesByTheSection(section: Int) {
        var sky = Sky()
        sky.moment.section = section
        sky.go()
        let place = section % AuroraNight.places.count
        #expect(sky.night.place == place && sky.frame.turning == 0)
        #expect(sky.frame.horizon == AuroraNight.places[place].horizon)
    }

    /// The firs are in the picture in any window, on the snow and not in the air. When the place changes they leave to both
    /// sides, and those of the next one come in the same way, so nobody ever sees both or sees any come from nowhere.
    @Test(arguments: [[480, 480], [1920, 1200], [5120, 1440], [600, 1400]] as [SIMD2<Float>])
    func theFirsStandInTheCorners(window: SIMD2<Float>) throws {
        var sky = Sky()
        sky.resolution = window
        let wide = 0.5 * window.x / window.y
        /// As the shader has the snow, which hides the foot of every trunk.
        func check(_ when: String) throws {
            let trees = sky.night.trees
            let tops = try SharedShader.answers(
                "float4(auroraBankTop(x, \(wide) + f.aside, f.bank))",
                trees.map { (VizUniforms(), $0.foot.x) },
                in: SharedShader.File("Aurora.metal", "AuroraFrame", [sky.frame]))
            for (tree, top) in zip(trees, tops) {
                let deep = top.x - tree.foot.y
                #expect((0.005...0.035).contains(deep), "\(deep) \(when) in Section \(sky.moment.section)")
            }
        }
        for section in 0..<4 {
            sky.moment.section = section
            if section > 0 {
                sky.go(to: sky.moment.beats + 1.5)
                try check("on the way out")
                var swaps = 0
                while sky.moment.beats.truncatingRemainder(dividingBy: 10) < 6 {
                    let before = sky.night.trees
                    sky.go()
                    let trees = sky.night.trees
                    if trees.count == before.count, zip(trees, before).allSatisfy({ $0.high == $1.high }) {
                        let step = zip(trees, before).map { abs($0.foot.x - $1.foot.x) }.max()!
                        #expect(step < 0.04, "\(step)")
                    } else {
                        swaps += 1
                        #expect((trees + before).allSatisfy { abs($0.foot.x) - 0.2 * $0.high > wide })
                        #expect(sky.frame.mist > 0.98)
                    }
                }
                #expect(swaps == 1)
                try check("on the way in")
            }
            sky.go(to: Double(section + 1) * 10, 1.0 / 30)
            let trees = sky.night.trees
            #expect(sky.night.place == section && sky.frame.aside == 0 && trees.count >= 4)
            #expect(trees.allSatisfy { abs($0.foot.x) < wide && (-0.05...0.12).contains($0.foot.y) })
            #expect(trees.allSatisfy { $0.foot.y + $0.high < 0.62 && $0.high > 0.05 })
            try check("at rest")
        }
    }

    // MARK: - What the music does to the light

    /// The light at every point of the first curtain of a sky, as `auroraCurtains` makes it: of the rim, the lower
    /// edge, the rays and what is far up. `bands` is what has been heard for as long as it can ask.
    private func light(
        of sky: Sky, _ frame: AuroraNight.Frame? = nil, on curtain: AuroraNight.Curtain? = nil,
        bands: (Float) -> Float = { _ in 0.3 }
    ) throws -> [SIMD4<Float>] {
        let context = try #require(MetalRenderContext.shared)
        let music = try MusicTextures(device: context.device)
        var snapshot = AudioSnapshot()
        let count = AudioSnapshot.bandCount
        snapshot.bands = (0..<count).map { bands(Float($0) / Float(count - 1)) }
        for _ in 0..<(4 * MusicTextures.rowsPerBeat) {
            music.advance(to: SongMoment(), hearing: snapshot, passed: 1)
        }
        var frame = frame ?? sky.frame
        frame.now = music.now
        let pipeline = try makeComputePipeline(
            device: context.device, library: context.library, function: "auroraCurtains")
        let size = AuroraVisualizer.points * AuroraVisualizer.bytes.point
        let points = try #require(context.device.makeBuffer(length: size))
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setBytes(of: sky.u, index: 0)
        encoder.setBytes(of: frame, index: 3)
        encoder.setBytes(of: curtain ?? sky.night.curtains[0], index: 4)
        encoder.setBuffer(points, offset: 0, index: 5)
        encoder.setTexture(music.past, index: 0)
        encoder.dispatch(pipeline, width: AuroraVisualizer.points, height: 1)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        let all = points.contents().bindMemory(to: SIMD4<Float>.self, capacity: size / 16)
        return (0..<AuroraVisualizer.points).map { all[2 * $0 + 1] }
    }

    /// What wanders along a curtain goes on where the next whole one begins. There the patches of it went on and off in
    /// one frame.
    @Test func nothingJumpsWhereAWholeOneBegins() throws {
        typealias Field = WritableKeyPath<AuroraNight.Frame, Float>
        let odometers: [(rest: Field, cell: Field)] = [
            (\.bundles, \.bundlesCell), (\.patches, \.patchesCell), (\.fine, \.fineCell),
        ]
        var sky = Sky()
        sky.go(to: 4)
        for (index, (rest, cell)) in odometers.enumerated() {
            var (before, after) = (sky.frame, sky.frame)
            (before[keyPath: rest], before[keyPath: cell]) = (0.9999, 40)
            (after[keyPath: rest], after[keyPath: cell]) = (0.0001, 41)
            let (one, other) = (try light(of: sky, before), try light(of: sky, after))
            for part in 0..<4 {
                let most = one.map { $0[part] }.max()!
                let step = zip(one, other).map { abs($0[part] - $1[part]) }.max()!
                #expect(most > 0 && step < 0.03 * most, "\(step) of \(most) in \(index), \(part)")
            }
        }
    }

    /// The middle notes lift the rays, the treble brings out the fine ones, and the bass is in the green below. All of
    /// them do so by enough to be seen.
    @Test func everyThirdOfTheSpectrumIsInTheLight() throws {
        var sky = Sky()
        sky.go(to: 4.5)
        func sum(_ bass: Float = 0, _ bands: @escaping (Float) -> Float) throws -> SIMD4<Float> {
            var heard = sky
            heard.bass = bass
            heard.go(to: 6.5)
            return try light(of: heard, bands: bands).reduce(.zero, +)
        }
        let quiet = try sum { _ in 0 }
        let middle = try sum { (0.30...0.64).contains($0) ? 0.7 : 0 }
        let treble = try sum { $0 > 0.66 ? 0.7 : 0 }
        let bass = try sum(0.7) { _ in 0 }
        #expect(middle.z > 2 * quiet.z && middle.w > 2 * quiet.w, "\(quiet), \(middle)")
        #expect(treble.x > 1.3 * quiet.x && treble.y > 1.1 * quiet.y, "\(quiet), \(treble)")
        #expect(bass.y > 1.3 * quiet.y, "\(quiet), \(bass)")
    }

    /// The light of a Drop breaks out in the middle of the curtains, gets to every ray by itself, and is everywhere a little
    /// more than half a second later. That of the beats is left out here, because it runs along them as well.
    @Test func theLightOfADropSpreadsFromTheMiddle() throws {
        var sky = Sky(energy: 0.8)
        sky.drop = 40
        sky.go(to: 39.9)
        let arc = try light(of: sky).reduce(.zero, +)
        /// How much brighter it makes the curtains, close to the middle and far from it.
        func gain() throws -> (middle: Float, sides: Float, uneven: Float) {
            var (lit, dark) = (sky.frame, sky.frame)
            lit.fronts = AuroraNight.Frame().fronts
            (dark.fronts, dark.flare) = (lit.fronts, 0)
            let all = zip(try light(of: sky, lit), try light(of: sky, dark)).map {
                ($0.y + $0.z) / ($1.y + $1.z)
            }
            let places = all.indices.map { index in
                let s = 2 * Float(index) / Float(all.count - 1) - 1
                return abs(s * (1.6 + 5.4 * s * s))
            }
            func some(_ range: ClosedRange<Float>) -> [Float] {
                zip(all, places).filter { range.contains($1) }.map(\.0)
            }
            func mean(_ values: [Float]) -> Float { values.reduce(0, +) / Float(values.count) }
            let edge = some(0.4...0.9)
            return (mean(some(0...0.3)), mean(some(1.5...2)), edge.max()! - edge.min()!)
        }
        sky.go(to: 40.2)
        let first = try gain()
        #expect(first.middle > 1.15 && abs(first.sides - 1) < 1e-3, "\(first)")
        #expect(first.uneven > 0.3, "No edge like a ruler: \(first)")
        sky.go(to: 41.3)
        let then = try gain()
        #expect(then.sides > 1.5 && then.middle > 1.5, "\(then)")
        #expect(try light(of: sky).reduce(.zero, +).z > 1.5 * arc.z)
    }

    /// A beat gets to every next curtain a few milliseconds later, and to the lake a tenth of a second after the sky.
    @Test func aBeatIsHereSoonerThanThere() throws {
        var sky = Sky()
        sky.go()
        #expect(
            sky.frame.soften == 1 && sky.frame.lightSoften == 1, "In the first frame they have nothing yet")
        sky.go(1.0 / 60)
        #expect(abs(sky.frame.soften - (1 - exp(-1 / 6.6))) < 1e-3)
        #expect(sky.frame.lightSoften > sky.frame.soften && sky.frame.lightSoften < 0.4)
        let lags = sky.night.curtains.map(\.lag)
        #expect(lags.first == 0 && zip(lags, lags.dropFirst()).allSatisfy { $0 < $1 } && lags.last! < 0.05)

        var (none, one) = (sky.frame, sky.frame)
        none.fronts = AuroraNight.Frame().fronts
        one.fronts = none.fronts
        one.fronts.0 = AuroraNight.Front(age: 0.04, light: 1, way: 0, from: 0)
        var late = sky.night.curtains[0]
        late.lag = 0.05
        let dark = try light(of: sky, none).reduce(.zero, +).y
        #expect(try light(of: sky, one).reduce(.zero, +).y > 1.1 * dark)
        #expect(try light(of: sky, one, on: late).reduce(.zero, +).y == dark)
    }

    /// The Hits all come at full strength. What is sent along the curtains goes by how loud the part is instead, and in a
    /// roll it is less.
    @Test func byTheHitsAQuietPartHasWeakBeats() {
        let lights = [(0.0, 0.5), (1, 0.5), (1, 0.34375)].map { energy, distance in
            var sky = Sky()
            for step in 0..<(4 * 32) {
                sky.roll(
                    sinceHit: (Double(step) / 32).truncatingRemainder(dividingBy: distance), energy: energy,
                    1.0 / 32)
            }
            return sky.fronts.map(\.light).max()!
        }
        #expect(
            lights[1] > 0.7 && lights[0] > 0.2 && lights[0] < 0.5 * lights[1] && lights[2] < 0.75 * lights[1],
            "\(lights)")
    }

    /// What `auroraGather` makes of a sky that is as bright at each place of the soft map as `green` says: from all sides,
    /// and how much more from the right, from above and from the front. `before` is what is in its buffer.
    private func snow(
        soften: Float = 1, before: Float = .nan, _ green: (SIMD2<Float>) -> Float
    ) throws -> [SIMD4<Float>] {
        let context = try #require(MetalRenderContext.shared), (width, height) = (96, 64)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.shaderRead, .shared)
        let soft = try #require(context.device.makeTexture(descriptor: size))
        let light = (0..<width * height).map { index in
            let place = SIMD2(Float(index % width), Float(index / width)) + 0.5
            return SIMD4<Float>(0, 0, green(place / SIMD2(Float(width), Float(height))), 0)
        }
        soft.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: light,
            bytesPerRow: width * 16)
        var frame = AuroraNight.Frame()
        (frame.middle, frame.lightSoften) = (SIMD4(0, 1, 0, 0), soften)
        var blank = [SIMD4<Float>](repeating: SIMD4(repeating: before), count: 4)
        let out = try #require(context.device.makeBuffer(bytes: &blank, length: 64))
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(
            try makeComputePipeline(
                device: context.device, library: context.library, function: "auroraGather"))
        encoder.setBytes(of: frame, index: 3)
        encoder.setBuffer(out, offset: 0, index: 4)
        encoder.setTexture(soft, index: 0)
        encoder.setThreadgroupMemoryLength(128 * 4 * 16, index: 0)
        encoder.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let all = out.contents().bindMemory(to: SIMD4<Float>.self, capacity: 4)
        return (0..<4).map { all[$0] }
    }

    /// The snow is lit from where the light is, and under a sky that is twice as bright it is only a little brighter. What
    /// was in the buffer before the first frame doesn't count: a NaN there stayed for good.
    @Test func theSnowIsLitFromWhereTheLightIs() throws {
        let night = try snow { _ in 0 }
        let right = try snow { (0.55..<0.95).contains($0.x) ? 0.5 : 0 }
        let left = try snow { (0.05..<0.45).contains($0.x) ? 0.5 : 0 }
        let front = try snow { (0.40..<0.60).contains($0.x) ? 0.5 : 0 }
        #expect((night + right + left + front).allSatisfy { ($0 - $0).max() == 0 }, "\(night)")
        #expect(right[1].y > 0.3 * right[0].y && abs(right[1].y + left[1].y) < 0.02 * right[1].y, "\(right)")
        #expect(front[3].y > 0.3 * front[0].y && abs(front[1].y) < 0.05 * front[0].y, "\(front)")
        #expect(right[2].y > night[2].y)
        let (dim, bright) = (try snow { _ in 0.2 }, try snow { _ in 0.4 })
        let gain = (bright[0].y - night[0].y) / (dim[0].y - night[0].y)
        #expect(gain > 1.02 && gain < 1.4, "\(gain)")
        let late = try snow(soften: 0.25, before: 0) { _ in 0.4 }
        #expect(abs(late[0].y - 0.25 * bright[0].y) < 1e-4)
    }

    /// A spot over the seam of the map comes in again on the other side of it. In a storm one looks at the seam.
    @Test func theMapHasNoSeam() throws {
        let context = try #require(MetalRenderContext.shared), (width, height) = (768, 128)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let pipeline = try makeRenderPipeline(
            device: context.device, library: context.library, vertex: "auroraSpotVertex",
            fragment: "auroraSpotFragment", pixelFormat: .rgba32Float)
        let count = AuroraVisualizer.points * AuroraVisualizer.most
        /// The light in every column, with one spot 200 texels wide around that one.
        func columns(_ at: Float) throws -> [Float] {
            let map = try #require(context.device.makeTexture(descriptor: size))
            let spots = try #require(context.device.makeBuffer(length: count * AuroraVisualizer.bytes.spot))
            let spot = spots.contents().bindMemory(to: SIMD4<Float>.self, capacity: 3)
            // As `AuroraSpot` has it: where it is, its two arms, some room, and the light.
            (spot[0], spot[1], spot[2]) = (
                SIMD4(at, 512, 100, 0), SIMD4(0, 100, 0, 0), SIMD4(repeating: 1)
            )
            let commands = try #require(context.queue.makeCommandBuffer())
            let encoder = try #require(
                commands.makeRenderCommandEncoder(
                    descriptor: .offscreen([map], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0))))
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(spots, offset: 0, index: 6)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 2 * count)
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            var all = [SIMD4<Float>](repeating: .zero, count: width * height)
            map.getBytes(
                &all, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return (0..<width).map { x in (0..<height).reduce(0) { $0 + all[$1 * width + x].x } }
        }
        let (middle, seam) = (try columns(3072), try columns(0))
        #expect(middle.reduce(0, +) > 50 && seam[0] > 1 && seam[width - 1] > 1)
        for x in 0..<width { #expect(abs(middle[x] - seam[(x + width / 2) % width]) < 1e-3, "\(x)") }
    }

    /// One that a Drop flings over the others would flash if it were bright and sharp on its way.
    @Test func inAStormTheyComeInDimAndBlurred() {
        var sky = Sky(energy: 0.4)
        sky.drop = 40
        sky.go(to: 39.9)
        let before = sky.night.curtains[4].light
        #expect(sky.night.curtains.allSatisfy { $0.blur == 0 })
        sky.go(to: 42)
        #expect(sky.night.curtains.allSatisfy { $0.blur > 0.3 })
        // How much of the way it has made, and how much of its light it has got.
        let half = sky.night.curtains[4]
        sky.go(to: 47)
        let there = sky.night.curtains[4], arc = AuroraNight.arc(4)
        let way = (half.away - arc.away) / (there.away - arc.away)
        #expect(way > 0.2 && (half.light - before) / (there.light - before) < 0.8 * way, "\(half), \(there)")
        sky.go(to: 49)
        #expect(sky.night.curtains.allSatisfy { $0.blur < 0.01 })
    }

    // MARK: - What a user can set

    @Test func theOptionsAreSeen() {
        func sky(_ option: String, _ value: Double) -> Sky {
            var sky = Sky(energy: 1)
            sky.tuning.options[option] = value
            sky.go(to: 4)
            return sky
        }
        // Every one more is seen in a loud part, and in a storm there are as many as the user has asked for.
        let lights = (2...8).map { sky("layers", Double($0)).light }
        #expect(zip(lights, lights.dropFirst()).allSatisfy { $1 > 1.02 * $0 }, "\(lights)")
        for count in 2...8 {
            var sky = Sky(energy: 1)
            (sky.tuning.options["layers"], sky.drop) = (Double(count), 4)
            sky.go(to: 10)
            #expect(sky.night.curtains.count { $0.light > 0.001 } == count)
        }
        let heights = [0.05, 0.28, 0.6].map { sky("height", $0).frame.reach }
        #expect(heights[1] > 2.5 * heights[0] && heights[2] > 1.5 * heights[1], "\(heights)")
        let stars = [0, 1, 2].map { sky("stars", Double($0)).frame.stars }
        #expect(stars[0] == 0 && abs(stars[2] - 2 * stars[1]) < 1e-5)
    }

    /// In a quiet part there are two dim ones, and in a loud one there are many.
    @Test func quietMusicHasFewCurtains() {
        let skies = [0.05, 0.9].map { energy in
            var sky = Sky(energy: energy)
            sky.go(to: 4)
            return sky
        }
        let counts = skies.map { $0.night.curtains.count { $0.light > 0.05 } }
        #expect(counts[0] <= 3 && counts[1] >= 5, "\(counts)")
        #expect(skies[1].light > 2.5 * skies[0].light && skies[0].light > 0.4)
        #expect(skies[1].folds[0].amount > 1.5 * skies[0].folds[0].amount)
    }

    /// The large folds sway with the bass, as far as the user's Sensitivity says.
    @Test func theBassSwaysTheFolds() {
        func sway(_ bass: Float, _ sensitivity: Double = 1, isCalm: Bool = false) -> Float {
            var sky = Sky()
            (sky.bass, sky.tuning.sensitivity, sky.isCalm) = (bass, sensitivity, isCalm)
            sky.go(to: 4)
            return sky.folds[0].amount
        }
        #expect(sway(0.8) > 1.5 * sway(0) && sway(0.8, 0.3) < 0.75 * sway(0.8))
        #expect(sway(0.3, 3) > 1.05 * sway(0.3) && sway(1, 3) == sway(1))
        #expect(sway(0.8, isCalm: true) == sway(0, isCalm: true))
    }

    /// The bass goes by Sensitivity here, and the middle and the treble do in the shader.
    @Test func bothHearAlike() throws {
        let sounds = [Float(0.2), 0.7, 1, 1.8, 3].flatMap { sensitivity in
            [Float(0), 0.1, 0.4, 0.9, 1].map { band in
                var u = VizUniforms()
                (u.sensitivity, u.p0) = (sensitivity, band)
                return u
            }
        }
        let answers = try SharedShader.answers(
            "float4(auroraHeard(u, u.p[0]))", sounds.map { ($0, 0) },
            in: SharedShader.File("Aurora.metal", "AuroraFrame", sounds.map { _ in AuroraNight.Frame() }))
        for (u, answer) in zip(sounds, answers) { #expect(abs(answer.x - AuroraNight.heard(u.p0, u)) < 1e-3) }
        #expect(AuroraNight.heard(0.4, sounds[22]) > 1.3 * 0.4)
    }

    /// The rays never meet in the picture, and nothing hurries.
    @Test func reduceMotionHoldsBackTheStorm() {
        var sky = Sky(energy: 0.8)
        (sky.isCalm, sky.drop) = (true, 40)
        sky.go(to: 39.9)
        var most: (magnet: Float, away: Float) = (0, 0)
        while sky.moment.beats < 56 {
            let before = sky
            sky.go()
            most.magnet = max(most.magnet, abs(before.frame.magnet.y - sky.frame.magnet.y))
            for (one, other) in zip(before.night.curtains, sky.night.curtains) {
                most.away = max(most.away, abs(one.away - other.away))
            }
            #expect(sky.frame.magnet.y > 1.1 && sky.night.curtains.allSatisfy { $0.blur == 0 })
        }
        #expect(most.magnet < 0.002 && most.away < 0.02, "\(most)")
    }

    // MARK: - Colors

    /// In every Palette, and also under a pale cover and a black one, the lower part of it is bright enough to see and
    /// nothing is less than nothing. A blue one stays darker, because more than so much of it would glare.
    @Test func everyPaletteIsLight() {
        func bright(_ color: SIMD4<Float>) -> Float { simd_dot(color, SIMD4(0.2126, 0.7152, 0.0722, 0)) }
        let covers: [Float?] = [nil, 0.98, 0]
        for palette in 0..<7 {
            for cover in covers where cover == nil || palette == Palettes.cover {
                var u = VizUniforms()
                (u.palette, u.dt, u.resolution) = (Float(palette), 1.0 / 60, SIMD2(1920, 1200))
                (u.p0, u.p1, u.p2) = (8, 0.28, 1)
                let gray = cover ?? 0.4
                (u.cover0, u.cover1, u.cover2) = (gray, gray, gray)
                (u.cover3, u.cover4, u.cover5) = (gray, gray, gray)
                (u.cover6, u.cover7, u.cover8) = (gray, gray, gray)
                (u.cover9, u.cover10, u.cover11) = (gray, gray, gray)
                var night = AuroraNight()
                let frame = night.advance(u, palette: u.paletteWave)
                for color in [frame.rim, frame.low, frame.middle, frame.high] {
                    #expect(
                        color.min() >= 0 && color.max() <= 1.501 && bright(color) > 0.05, "Palette \(palette)"
                    )
                }
                #expect(bright(frame.low) > 0.2, "Palette \(palette): \(bright(frame.low))")
            }
        }
    }

    // MARK: - The picture

    /// What the visualizer draws of a sky, 320 × 200.
    private final class Canvas {
        static let (width, height) = (320, 200)
        private let context: MetalRenderContext
        private let visualizer: any Visualizer
        private let canvas: any MTLTexture
        private let music: MusicTextures

        init() async throws {
            context = try #require(MetalRenderContext.shared)
            let workshop = VisualizerWorkshop(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer = try #require(
                await workshop.build(AuroraVisualizer.descriptor.make, width: Self.width, height: Self.height)
            )
            let size = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: Self.width, height: Self.height, mipmapped: false)
            (size.usage, size.storageMode) = (.renderTarget, .shared)
            canvas = try #require(context.device.makeTexture(descriptor: size))
            music = try MusicTextures(device: context.device)
        }

        func draw(_ sky: Sky) throws {
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: sky.u,
                    snapshot: AudioSnapshot(), music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }

        /// How green every pixel is, row by row.
        var green: [UInt8] {
            var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: Self.width * 4, from: MTLRegionMake2D(0, 0, Self.width, Self.height),
                mipmapLevel: 0)
            return stride(from: 1, to: bytes.count, by: 4).map { bytes[$0] }
        }

        /// How bright each row is in green, from the top down.
        var rows: [Double] {
            let green = green
            return (0..<Self.height).map { row in
                green[row * Self.width..<(row + 1) * Self.width].reduce(0.0) { $0 + Double($1) }
                    / Double(Self.width)
            }
        }
    }

    /// A sky in a window as large as that.
    private static func small(curtains: Double = 8, energy: Double = 0.8) -> Sky {
        var sky = Sky(energy: energy)
        (sky.resolution, sky.tuning.options["layers"]) = (SIMD2(320, 200), curtains)
        return sky
    }

    /// The land has no light of its own: it is as bright as what hangs in the sky, and so is the water. In the very first
    /// frame it is there already.
    @Test func theSkyLightsTheLand() async throws {
        func parts(_ energy: Double, frames: Int) async throws -> (sky: Double, land: Double, water: Double) {
            let canvas = try await Canvas()
            var sky = Self.small(energy: energy)
            for _ in 0..<frames {
                sky.go(1.0 / 60)
                try canvas.draw(sky)
            }
            let rows = canvas.rows
            func mean(_ range: Range<Int>) -> Double { rows[range].reduce(0, +) / Double(range.count) }
            return (mean(20..<100), mean(140..<150), mean(160..<185))
        }
        let (few, many) = (try await parts(0.1, frames: 60), try await parts(0.8, frames: 60))
        #expect(many.sky > 1.25 * few.sky, "\(few), \(many)")
        #expect(many.land > 1.25 * few.land && few.land > 3, "\(few), \(many)")
        #expect(many.water > 1.25 * few.water && many.water < many.sky, "\(few), \(many)")
        let first = try await parts(0.8, frames: 1)
        #expect(first.land > 0.5 * many.land, "\(first), \(many)")
    }

    /// At its ends every Option makes another picture, and not only another number.
    @Test func theOptionsAreInThePicture() async throws {
        func sky(_ option: String, _ value: Double, curtains: Double = 8) async throws -> [Double] {
            let canvas = try await Canvas()
            var sky = Self.small(curtains: curtains)
            sky.tuning.options[option] = value
            for _ in 0..<40 {
                sky.go(1.0 / 60)
                try canvas.draw(sky)
            }
            return canvas.rows
        }
        func mean(_ rows: ArraySlice<Double>) -> Double { rows.reduce(0, +) / Double(rows.count) }
        // The rays go up, and what is below their edges stays as it is.
        let (low, high) = (try await sky("height", 0.05), try await sky("height", 0.6))
        #expect(mean(high[0..<60]) > 1.3 * mean(low[0..<60]), "\(mean(low[0..<60])), \(mean(high[0..<60]))")
        let (none, many) = (
            try await sky("stars", 0, curtains: 2), try await sky("stars", 2, curtains: 2)
        )
        #expect(
            mean(many[0..<60]) > 1.03 * mean(none[0..<60]), "\(mean(none[0..<60])), \(mean(many[0..<60]))")
        #expect(abs(mean(many[160..<185]) - mean(none[160..<185])) < 1)
    }

    /// Where a curtain turns back on itself its light adds up, whichever piece of it is drawn first. In a storm there was
    /// another one on top in every frame, and it flickered.
    @Test func aStormDoesNotFlicker() async throws {
        let canvas = try await Canvas()
        var sky = Self.small()
        sky.drop = 8
        while sky.moment.beats < 12.3 {
            sky.go(1.0 / 60)
            try canvas.draw(sky)
        }
        var before = canvas.green
        for _ in 0..<12 {
            // Hardly any time at all
            sky.go(1.0 / 8000)
            try canvas.draw(sky)
            let now = canvas.green
            let most = zip(before, now).map { abs(Int($0) - Int($1)) }.max()!
            #expect(most <= 8, "\(most) of 255")
            before = now
        }
    }

    /// While mist hides how one land gives way to the other, the horizon moves between the pixels. The edge of what is drawn there,
    /// high above the mountains, was a dark line across the sky.
    @Test func noLineRunsAcrossTheSky() async throws {
        let canvas = try await Canvas()
        var sky = Self.small()
        sky.go(1.0 / 60)
        try canvas.draw(sky)
        sky.moment.section = 1
        for _ in 0..<24 {
            sky.go(0.1)
            try canvas.draw(sky)
            let rows = canvas.rows
            for row in 60..<115 {
                let around = 0.5 * (rows[row - 1] + rows[row + 1])
                #expect(rows[row] > 0.9 * around, "row \(row), \(sky.frame.turning) of the way")
            }
        }
        #expect(sky.frame.turning > 0.7)
    }
}
