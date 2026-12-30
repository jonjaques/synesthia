import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the hand that paints Ink, for what the shaders make of it, and for a page that changes its size.
@MainActor
@Suite(.takesTurns)
struct InkHandTests {

    /// Somebody painting as in the app: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Painter {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var bands = [Float](repeating: 0.5, count: 64)
        var level: Float = 0.5
        var tuning = VisualizerTuning.defaults(for: InkVisualizer.descriptor)
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var u = VizUniforms()
        /// Everything since the last call of `forget`.
        private(set) var turns: [InkHand.Turn] = []
        private(set) var hand: InkHand
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(_ hand: InkHand = InkHand()) {
            self.hand = hand
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
        }

        mutating func forget() { turns = [] }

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
        mutating func roll(sinceHit: Double, energy: Double? = nil) {
            time += 1.0 / 60
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            if let energy { moment.energy = energy }
            draw(1.0 / 60)
        }

        /// A hi-hat.
        mutating func hit() {
            var now = u
            (now.trebleHit, now.beatHit) = (1, 0)
            turns += hand.advance(now, bands)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            snapshot.level = level
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            u = composer.uniforms(
                tuning: tuning, descriptor: InkVisualizer.descriptor, resolution: resolution, sinceBuild: 1)
            turns += hand.advance(u, bands)
        }

        func strokes(_ brush: Int) -> [InkHand.Mark] {
            turns.flatMap { zip($0.marks, $0.pots).filter { $0.kind == 0 && $1.role == brush }.map(\.0) }
        }

        var strokes: [InkHand.Mark] { (0..<InkHand.brushes).flatMap { strokes($0) } }
    }

    private static func length(_ strokes: [InkHand.Mark]) -> Float {
        strokes.reduce(0) { $0 + simd_length($1.to - $1.from) }
    }

    /// What a brush leaves on the page: its way, its width and what is on it.
    private static func pigment(_ strokes: [InkHand.Mark]) -> Float {
        strokes.reduce(0) { $0 + simd_length($1.to - $1.from) * $1.radius * $1.ink }
    }

    // MARK: - The shaders

    /// What Swift writes into a field is what the shader reads out of the one with the same name.
    private static func compare<Value: BitwiseCopyable>(_ value: Value, _ type: String, size: Int) throws {
        #expect(MemoryLayout<Value>.stride == size)
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            for (index, float) in bytes.bindMemory(to: Float.self).indices.enumerated() {
                bytes.bindMemory(to: Float.self)[float] = Float(index + 1)
            }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { index, field in
            let whole = field.1 is SIMD2<Float> ? "float4(f.\(field.0), 0.0, 0.0)" : "float4(f.\(field.0))"
            return "x == \(index) ? \(whole) : "
        }
        let answers = try SharedShader.answers(
            named.joined() + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Ink.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch value {
                case let four as SIMD4<Float>: four
                case let two as SIMD2<Float>: SIMD4(two.x, two.y, 0, 0)
                default: try SIMD4(repeating: #require(value as? Float))
                }
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        try Self.compare(InkHand.Step(), "InkStep", size: 48)
        try Self.compare(InkHand.Push(), "InkPush", size: 32)
        try Self.compare(InkHand.Mark(), "InkMark", size: 64)
    }

    /// What is nearly dry stays where it is, but not in fast water. That left a strip of it behind at every step.
    @Test func fastWaterTakesTheLastOfAStainAlong() throws {
        let moves = try SharedShader.answers(
            "float4(inkMoves(0.05, float2(x, 0.0)), inkMoves(0.5, float2(x, 0.0)), inkMoves(0.0, float2(x)), 0.0)",
            [(VizUniforms(), 0), (VizUniforms(), 0.002), (VizUniforms(), 0.012)],
            in: SharedShader.File("Ink.metal", "InkStep", [InkHand.Step()]))
        #expect(moves[0].x < 0.2 && moves[1] == moves[0] && moves[2].x == 1, "\(moves)")
        #expect(moves.allSatisfy { $0.y == 1 && $0.z == 0 })
    }

    // MARK: - Steps

    @Test(arguments: [24.0, 30, 50, 60, 120, 144])
    func thePageIsTheSameAtAnyFrameRate(rate: Double) {
        var (usual, other) = (Painter(), Painter())
        // At a tempo at which no beat is on a frame.
        (usual.moment.period, other.moment.period) = (0.485, 0.485)
        usual.go(8)
        other.go(8, rate: rate)
        #expect(
            abs(usual.turns.count - 480) <= 1 && abs(other.turns.count - 480) <= 2, "\(other.turns.count)")
        #expect((0..<1).contains(other.hand.ahead))
        for brush in 0..<InkHand.brushes {
            let (one, two) = (usual.strokes(brush), other.strokes(brush))
            #expect(abs(Self.length(two) / Self.length(one) - 1) < 0.03, "brush \(brush)")
            #expect(abs(Self.pigment(two) / Self.pigment(one) - 1) < 0.05, "brush \(brush)")
        }
    }

    /// After a second in which nothing was drawn it doesn't do all of that at once.
    @Test func aLateFrameHasAFewSteps() {
        var painter = Painter()
        painter.go(1)
        painter.forget()
        painter.go(1, rate: 1)
        #expect(painter.turns.count <= 6)
    }

    /// Where every other Hit is missing the Count has waited for the next one, and pictures that went by it stood
    /// still for as long. Here it is the Pulse that makes everything go faster, and nothing needs it to go at all.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func thePaintingGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var painter = Painter()
        painter.isCalm = isCalm
        var waits = 0
        for step in 0..<(20 * 60) {
            let (time, before) = (Double(step) / 60, painter.moment.beats)
            painter.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            if time < 4 { painter.forget() } else { waits += painter.moment.beats == before ? 1 : 0 }
        }
        #expect(distance == 0.5 || waits > 60)
        #expect(abs(painter.turns.count - 960) <= 1)
        for turn in painter.turns {
            #expect(turn.step.flow > 0.0025)
            #expect(turn.marks.count { $0.kind == 0 } == InkHand.brushes)
        }
    }

    @Test func theWaterSurgesOnTheBeat() {
        var painter = Painter()
        painter.go(8)
        let flows = painter.turns.suffix(240).map(\.step.flow)
        #expect(flows.max()! > 3 * flows.min()!)
    }

    /// The brushes go at the tempo. When the water went as fast as they do, a slow song hardly stirred it.
    @Test func aSlowSongStirsTheWaterAsMuch() {
        func pushes(_ period: Double) -> [Float] {
            var painter = Painter()
            painter.moment.period = period
            // The same beats, so the brushes go the same way. In 20 of them it still mattered where two happened to meet.
            painter.go(80 * period)
            return (0..<InkHand.brushes).map { brush in
                let fast = painter.turns.dropFirst().map { simd_length($0.pushes[brush].toward) }
                return fast.reduce(0, +) / Float(fast.count)
            }
        }
        let (slow, fast) = (pushes(0.8), pushes(0.4))
        #expect(zip(slow, fast).allSatisfy { abs($0 / $1 - 1) < 0.25 }, "\(slow) \(fast)")
    }

    /// A narrow whirl that turns several times a second flashes with whatever is in it.
    @Test(arguments: 0..<4, [1, 3] as [Double])
    func aTightLoopMakesNoWhirl(gesture: Int, speed: Double) {
        var painter = Painter()
        (painter.moment.section, painter.tuning.speed) = (gesture, speed)
        painter.go(12)
        var fastest: Float = 0, most: Float = 0
        for (before, turn) in zip(painter.turns, painter.turns.dropFirst()).dropFirst(180) {
            for brush in 0..<InkHand.brushes {
                let (one, two) = (before.pushes[brush], turn.pushes[brush])
                let bend = simd_length(simd_normalize(two.toward) - simd_normalize(one.toward))
                let runs = simd_length(two.toward) * turn.step.flow / InkHand.stepLength
                (fastest, most) = (max(fastest, runs), max(most, runs * bend / simd_distance(one.at, two.at)))
            }
        }
        // In turns per second.
        #expect(most / (2 * .pi) < 0.72)
        // Where the way is straight it goes across the page in half a second.
        #expect(fastest > 2, "\(fastest) \(most)")
    }

    @Test func brushesThatAreCloseTogetherShareAPush() {
        func speeds(apart: Float, other: Float) -> [Float] {
            InkHand.shared([
                InkHand.Push(at: [0.1, 0], toward: [2, 0]),
                InkHand.Push(at: [0.1, apart], toward: [0, other]),
            ]).map { simd_length($0.toward) }
        }
        #expect(speeds(apart: 0, other: 2) == [1, 1] && speeds(apart: 0, other: 0.5)[1] == 0.25)
        // Nobody holds back one that is far away, and a slow one hardly a fast one.
        #expect(
            speeds(apart: 0.8, other: 2).allSatisfy { $0 > 1.95 } && speeds(apart: 0, other: 0.1)[0] > 1.9)
        #expect(InkHand.shared([InkHand.Push()]) == [InkHand.Push()])
    }

    /// Two or three that go the same way side by side make a wide jet. On every beat it carried thin stripes over the
    /// same places, there and back, and the page flashed. The waltz did that on a third of a 10° field after its Drop.
    @Test(arguments: 0..<4, [0, 0.5])
    func brushesThatMeetMakeNoJet(gesture: Int, build: Double) {
        var painter = Painter()
        (painter.moment.section, painter.resolution) = (gesture, [480, 480])
        painter.go(4)
        painter.moment.build = build
        painter.go(4)
        painter.forget()
        painter.go(16)
        var most: Float = 0
        for turn in painter.turns {
            let brushes = turn.pushes.prefix(InkHand.brushes)
            for one in brushes where simd_length(one.toward) > 0 {
                let way = simd_normalize(one.toward)
                let jet = brushes.reduce(Float(0)) { sum, other in
                    let apart = simd_distance(one.at, other.at) / 0.2
                    return sum + exp(-apart * apart) * max(simd_dot(other.toward, way), 0)
                }
                most = max(most, jet)
            }
        }
        // One alone gets to 2.9. When each pushed as if it were alone they made up to 5 together.
        #expect(most < 2.9, "\(most)")
    }

    /// They move the page on a beat now that the brushes do less of it. Under a flower they would fray its petals.
    @Test func theWideEddiesAreCalmUnderAFlower() {
        func spin(_ change: (inout Painter) -> Void) -> Float {
            var painter = Painter()
            painter.go(8 - 1.0 / 60)
            change(&painter)
            painter.go(1.0 / 60)
            return abs(painter.turns.last!.pushes.last!.spin)
        }
        let usual = spin { _ in }
        let flower = spin { $0.moment.sinceDrop = 0 }
        let build = spin { painter in
            painter.moment.build = 0.62
            painter.go(4)
        }
        #expect(
            abs(flower / usual - 0.6) < 0.01 && abs(build / usual - 0.6) < 0.01, "\(flower) \(build) \(usual)"
        )
        // With more Flow the water goes further already.
        let far = spin { $0.tuning.options["flow"] = 1.3 }
        #expect(abs(far * 1.3 / usual - 1) < 0.01, "\(far)")
    }

    /// `FrameComposer` leaves a quarter of the Pulse then.
    @Test func withReduceMotionTheWaterGetsHalfOfEveryPush() throws {
        var painter = Painter()
        // Long waves.
        painter.moment.section = 1
        painter.go(4 - 1.0 / 60)
        var u = painter.u
        (u.beat, u.beatHit, u.beatPhase) = (0.8, 1, 0)
        func turn(_ change: (inout VizUniforms) -> Void) throws -> InkHand.Turn {
            var (hand, u) = (painter.hand, u)
            change(&u)
            return try #require(hand.advance(u, painter.bands).last)
        }
        let (usual, calm) = (try turn { _ in }, try turn { ($0.reduceMotion, $0.beat) = (1, 0.2) })
        // Between two beats the water isn't quite still.
        let still = try turn { ($0.beat, $0.beatHit) = (0, 0) }
        // Five brushes, a blot and three eddies.
        #expect(usual.pushes.count == 9 && calm.pushes.count == 9 && still.pushes.count == 8)
        func isHalf(_ usual: Float, _ calm: Float, _ still: Float) -> Bool {
            abs((calm - still) / (usual - still) - 0.5) < 0.01
        }
        let speeds = (0..<5).map { index in
            [usual, calm, still].map { simd_length($0.pushes[index].toward) }
        }
        #expect(speeds.allSatisfy { $0[0] > $0[1] && $0[1] > $0[2] }, "\(speeds)")
        // Where a brush turns the push is held back, and there is less to halve.
        #expect(speeds.count { isHalf($0[0], $0[1], $0[2]) } >= 2, "\(speeds)")
        #expect(isHalf(usual.pushes[5].gush, calm.pushes[5].gush, 0))
        #expect(isHalf(usual.pushes[5].spin, calm.pushes[5].spin, 0))
        for index in 6..<9 {
            #expect(
                isHalf(usual.pushes[index].spin, calm.pushes[index].spin, still.pushes[index - 1].spin))
        }
        #expect(isHalf(usual.step.flow, calm.step.flow, still.step.flow))
    }

    @Test func aBlotFallsOnEveryBeatAndALargeOneOnTheFirst() {
        var painter = Painter()
        painter.go(4 - 1.0 / 60)
        painter.forget()
        var sizes: [Float] = []
        for _ in 0..<8 {
            painter.go(0.5)
            let blots = painter.turns.flatMap(\.marks).filter { $0.kind == 1 && $0.dry == 0 }
            #expect(Set(blots.map(\.to)).count == 1)
            // It spreads, and after a third of a second it is there.
            #expect(blots.map(\.radius) == blots.map(\.radius).sorted())
            #expect(abs(blots.reduce(0) { $0 + $1.ink } / (1.5 * 1.5) - 1) < 0.03)
            sizes.append(blots.last!.radius)
            painter.forget()
        }
        let first = sizes.indices.max { sizes[$0] < sizes[$1] }! % 4
        for (index, size) in sizes.enumerated() {
            #expect((index % 4 == first) == (size > 1.3 * sizes.min()!), "\(sizes)")
        }
    }

    // MARK: - The spectrum

    @Test(arguments: 0..<InkHand.brushes)
    func everyBrushHasItsBand(brush: Int) {
        var painter = Painter()
        painter.bands = (0..<64).map { InkHand.hears[brush].contains($0) ? 0.7 : 0 }
        painter.go(2)
        painter.forget()
        painter.go(4)
        let ink = (0..<InkHand.brushes).map { painter.strokes($0).reduce(0) { $0 + $1.ink } }
        for other in ink.indices where other != brush {
            // Two of them share a band where the middle ends.
            #expect(ink[brush] > 1.4 * ink[other], "\(ink)")
        }
        #expect(ink[brush] > 4 * ink.sorted()[2], "\(ink)")
    }

    /// All five, also in the strokes of a Drop. The dry one gets wider and darker as well.
    @Test func aStrokeIsAsWideAsItsBandIsLoud() {
        func strokes(_ loud: Float, isDrop: Bool) -> [[InkHand.Mark]] {
            var painter = Painter()
            painter.bands = [Float](repeating: loud, count: 64)
            painter.drop = isDrop ? 8 : nil
            painter.go(4 - 1.0 / 60)
            painter.forget()
            painter.go(isDrop ? 0.7 : 4)
            return (0..<InkHand.brushes).map { painter.strokes($0) }
        }
        for isDrop in [false, true] {
            for (soft, loud) in zip(strokes(0.25, isDrop: isDrop), strokes(0.75, isDrop: isDrop)) {
                #expect(loud.map(\.radius).max()! > 1.3 * soft.map(\.radius).max()!)
                #expect(Self.pigment(loud) > 1.3 * Self.pigment(soft))
            }
        }
    }

    @Test func aHiHatFlicksFlecksOffTheDryBrush() {
        func flecks(_ loud: Float) -> Int {
            var painter = Painter()
            painter.bands = [Float](repeating: loud, count: 64)
            painter.go(1.75)
            painter.forget()
            painter.hit()
            painter.go(0.1)
            return painter.turns.reduce(0) { sum, turn in
                sum + zip(turn.marks, turn.pots).count { $0.kind == 1 && $0.dry == 1 && $1.role == 4 }
            }
        }
        #expect(flecks(0.2) >= 5 && flecks(0.9) > flecks(0.2))
    }

    /// The loudest part of a song may be one in which no Hit comes for a quarter of a minute. By the Pulse alone it
    /// was the palest one.
    @Test func withoutHitsTheBandsLead() {
        func painted(_ band: Float, _ energy: Double, hits: Bool) -> (pigment: Float, flow: Float) {
            var painter = Painter()
            painter.bands = [Float](repeating: band, count: 64)
            for step in 0..<(14 * 60) {
                let time = Double(step) / 60
                painter.roll(
                    sinceHit: hits || time < 2 ? time.truncatingRemainder(dividingBy: 0.5) : time - 1.5,
                    energy: energy)
                if time < 4 { painter.forget() }
            }
            return (Self.pigment(painter.strokes), painter.turns.reduce(0) { $0 + $1.step.flow })
        }
        let (loud, quiet) = (painted(0.7, 1, hits: false), painted(0.3, 0.4, hits: true))
        #expect(loud.pigment > 1.2 * quiet.pigment, "\(loud), \(quiet)")
        // But not as much as with a beat, and next to nothing where it is quiet and nothing hits.
        #expect(loud.pigment < painted(0.7, 1, hits: true).pigment)
        let least = painted(0.3, 0.4, hits: false)
        #expect(least.pigment < 0.5 * loud.pigment && least.flow < 0.6 * loud.flow, "\(least)")
    }

    /// Two brushes draw long lines, the large one lays a wash over them now and then, and what is on the page stays.
    @Test func inSilenceItGoesOnWithLongLines() {
        var silent = Painter()
        silent.go(8)
        let usual = silent.turns.last!.step
        (silent.bands, silent.level, silent.moment.pulseStrength) = ([Float](repeating: 0, count: 64), 0, 0)
        silent.go(8)
        silent.forget()
        // For a minute, and then another one.
        for _ in 0..<2 {
            silent.go(60)
            let ink = (0..<InkHand.brushes).map { Self.pigment(silent.strokes($0)) }
            #expect(
                ink[0] > 0 && ink[1] > 0 && ink[3] > 0 && ink[2] < 1e-3 * ink[1] && ink[4] < 1e-3 * ink[1])
            let washes = silent.strokes(0).map(\.ink)
            #expect(washes.contains { $0 > 0.2 } && washes.count { $0 < 0.01 } > washes.count / 3)
            #expect(silent.turns.allSatisfy { $0.step.fades < 0.2 * usual.fades && $0.step.flow > 0.003 })
            // The Count goes on here. A line still keeps its color for longer than two bars.
            let sets = Set(silent.turns.flatMap(\.pots).map(\.set))
            #expect((3...6).contains(sets.count), "\(sets)")
            silent.forget()
        }
    }

    // MARK: - The song and the sliders

    @Test func anotherSectionIsAnotherGesture() {
        func ends(_ section: Int) -> [SIMD2<Float>] {
            var painter = Painter()
            painter.go(2)
            painter.moment.section = section
            painter.go(6)
            painter.forget()
            painter.go(2)
            return painter.strokes.map(\.to)
        }
        let all = (0..<4).map(ends)
        for one in 0..<4 {
            for other in 0..<one {
                let apart = zip(all[one], all[other]).reduce(0) { $0 + simd_distance($1.0, $1.1) }
                #expect(apart / Float(all[one].count) > 0.15, "\(one) and \(other)")
            }
        }
        #expect(ends(4) == all[0])
    }

    @Test func thePigmentsChangeEveryTwoBars() {
        var painter = Painter()
        painter.go(4 - 1.0 / 60)
        var sets: [Int] = []
        for _ in 0..<4 {
            painter.forget()
            painter.go(4)
            let now = Set(painter.turns.flatMap(\.pots).filter { $0.role < InkHand.brushes }.map(\.set))
            #expect(now.count == 1)
            sets.append(now.first!)
        }
        #expect(sets == (0..<4).map { sets[0] + $0 })
    }

    /// Each Option at both ends changes what it is for, and nothing else. What the shaders make of it is below.
    @Test func everyOptionChangesItsOwn() throws {
        func painted(_ id: String, _ value: Double) -> InkHand.Turn {
            var painter = Painter()
            painter.tuning.options[id] = value
            painter.go(4.05)
            return painter.turns.last!
        }
        for option in InkVisualizer.descriptor.options {
            let (low, high) = (
                painted(option.id, option.range.lowerBound), painted(option.id, option.range.upperBound)
            )
            let ink = [low, high].map { $0.marks.map(\.ink).max()! }
            #expect((high.step.flow > 2 * low.step.flow) == (option.id == "flow"))
            #expect((high.step.swirl > low.step.swirl) == (option.id == "swirl"))
            // Where the water runs further a tight loop has to push it less.
            #expect((high.pushes == low.pushes) == (option.id != "flow"))
            #expect((ink[1] > 2 * ink[0]) == (option.id == "pigment"))
            // The rest is as it was. Paper is the shader's.
            var (one, other) = (low.step, high.step)
            (one.flow, other.flow, one.swirl, other.swirl) = (0, 0, 0, 0)
            #expect(one == other && low.marks.map(\.to) == high.marks.map(\.to))
        }
    }

    @Test func sensitivityAndSpeedDoSomething() {
        func painted(_ change: (inout VisualizerTuning) -> Void) -> Painter {
            var painter = Painter()
            painter.bands = [Float](repeating: 0.35, count: 64)
            change(&painter.tuning)
            painter.go(8)
            return painter
        }
        let usual = painted { _ in }
        #expect(Self.pigment(painted { $0.sensitivity = 2 }.strokes) > 1.2 * Self.pigment(usual.strokes))
        let fast = painted { $0.speed = 3 }
        #expect(Self.length(fast.strokes) > 1.4 * Self.length(usual.strokes))
        #expect(fast.turns.last!.step.flow > 1.25 * usual.turns.last!.step.flow)
        // Flow and Speed together have an end, or the page flashes and is a few huge slabs.
        let both = painted { ($0.speed, $0.options["flow"]) = (3, 1.3) }
        #expect(both.turns.last!.step.flow <= 1.301 * usual.turns.last!.step.flow)
    }

    // MARK: - A Build and its Drop

    /// How far the brushes are from the middle, on average.
    private static func reach(_ painter: Painter) -> Float {
        let ends = (0..<InkHand.brushes).flatMap { painter.strokes($0) }.map { simd_length($0.to) }
        return ends.reduce(0, +) / Float(ends.count)
    }

    @Test func theBrushesComeTogetherAndLetGo() throws {
        var painter = Painter()
        painter.go(4)
        painter.forget()
        painter.go(4)
        let (before, length) = (Self.reach(painter), Self.length(painter.strokes))
        let fades = try #require(painter.turns.last).step.fades
        // Beat 32 is eight seconds away, and the Build is as long.
        painter.drop = 32
        painter.go(1.5)
        painter.forget()
        painter.go(4)
        // They paint as much as before in half of the room, and all of it stays.
        #expect(Self.reach(painter) < 0.7 * before)
        #expect(Self.length(painter.strokes) > 0.9 * length)
        #expect(try #require(painter.turns.last).step.fades < 1.01 * fades)
        painter.go(2.3)
        // Then the page clears, and at the end everything holds its breath.
        #expect(try #require(painter.turns.last).step.fades > 4 * fades)
        painter.go(0.2 - 1.0 / 60)
        #expect(try #require(painter.turns.last).step.flow < 0.0003)
        painter.forget()

        painter.go(0.7)
        let flung = painter.turns.flatMap { Array(zip($0.marks, $0.pots)) }.filter { mark, _ in mark.kind == 0
        }
        #expect(flung.allSatisfy { _, pot in pot.isFlung })
        let ends = (0..<InkHand.brushes).map { painter.strokes($0).last!.to }
        #expect(ends.allSatisfy { max(abs($0.x) / 0.8, abs($0.y) / 0.5) > 0.7 }, "\(ends)")
        // Five ways, and none between two others.
        let angles = ends.map { atan2($0.y, $0.x) }.sorted()
        let gaps = angles.indices.map { index in
            index == 0 ? angles[0] + 2 * .pi - angles[4] : angles[index] - angles[index - 1]
        }
        #expect(gaps.allSatisfy { $0 > 0.5 && $0 < 2.2 }, "\(gaps)")

        // It happens once, and the brushes touch the page anew.
        painter.forget()
        painter.go(4)
        let after = painter.turns.flatMap(\.pots)
        #expect(after.count { $0.isFlung } < 5 * 20 && !after.suffix(200).contains { $0.isFlung })
        for brush in 0..<InkHand.brushes {
            #expect(painter.strokes(brush).allSatisfy { simd_length($0.to - $0.from) < 0.1 })
        }
    }

    /// On a first play a Build stays between 0.35 and 0.56 until its Drop comes.
    @Test(arguments: [0.35, 0.45, 0.56])
    func aBuildThatNobodyIsSureOfBringsThemTogetherToo(build: Double) {
        var painter = Painter()
        painter.go(6)
        painter.forget()
        painter.go(4)
        let (reach, length) = (Self.reach(painter), Self.length(painter.strokes))
        let fades = painter.turns.last!.step.fades
        painter.moment.build = build
        painter.go(2)
        painter.forget()
        painter.go(4)
        #expect(Self.reach(painter) < 0.85 * reach)
        #expect(Self.length(painter.strokes) > 0.9 * length)
        // Nobody knows when to clear the page, so the Drop washes it.
        #expect(painter.turns.last!.step.fades < 1.01 * fades)
        (painter.moment.build, painter.moment.sinceDrop) = (0, 0)
        painter.go(1.0 / 60)
        #expect(painter.turns.last!.step.fades > 10 * fades)
        painter.moment.sinceDrop = 2
        painter.go(1)
        #expect(painter.turns.last!.step.fades < 1.01 * fades)
    }

    /// A map finds out better where in the song the music is.
    @Test(arguments: [(Double(1), true), (0.2, false)])
    func aCorrectionIsNoDrop(by correction: Double, isDrop: Bool) {
        var painter = Painter()
        painter.moment.sinceDrop = 1.2
        painter.go(2)
        painter.forget()
        painter.go(0.5)
        let strokes = Set(painter.strokes.map(\.seed)).count
        painter.moment.sinceDrop -= correction
        painter.forget()
        painter.go(0.5)
        #expect((Set(painter.strokes.map(\.seed)).count >= strokes + 10) == isDrop)
    }

    /// By the second Drop of a song it would be a stamp.
    @Test func noFlowerIsLikeTheOneBefore() {
        var painter = Painter()
        /// Which way each of the long strokes ends, and how far it has bent on its way there.
        func flower(_ drop: Double) -> [(end: SIMD2<Float>, bend: Float)] {
            painter.drop = drop
            painter.go((drop - painter.moment.beats) * painter.moment.period - 1.0 / 60)
            painter.forget()
            painter.go(0.75)
            return (0..<InkHand.brushes).map { brush in
                let strokes = Dictionary(grouping: painter.strokes(brush), by: \.seed).values
                let long = strokes.max { simd_length($0.last!.to) < simd_length($1.last!.to) }!
                let (way, end) = (long[long.count / 3].to - long[0].from, long.last!.to - long[0].from)
                return (simd_normalize(long.last!.to), way.x * end.y - way.y * end.x)
            }
        }
        let flowers = [8.0, 24, 40].map(flower)
        for (one, other) in zip(flowers, flowers.dropFirst()) {
            #expect(one.allSatisfy { $0.bend * one[0].bend > 0 } && one[0].bend * other[0].bend < 0)
            // As they lie next to each other, the arms of one don't all lie on those of the other.
            let apart = one.map { arm in other.map { simd_distance($0.end, arm.end) }.min()! }
            #expect(apart.max()! > 0.2, "\(apart)")
        }
    }

    /// The five arms are about a fifth of a turn apart, so it is within a fifth that a flower can lie this way or
    /// that. To bend by more or less doesn't get it very far.
    @Test func flowersLieInEveryDirection() {
        var painter = Painter()
        painter.resolution = SIMD2(1000, 1000)
        var sum = SIMD2<Float>(repeating: 0)
        for index in 0..<8 {
            let drop = Double(8 + 4 * index)
            painter.drop = drop
            painter.go((drop - painter.moment.beats) * painter.moment.period - 1.0 / 60)
            painter.forget()
            painter.go(0.75)
            // Those that bend to the same side.
            guard index.isMultiple(of: 2) else { continue }
            for brush in 0..<InkHand.brushes {
                let end = painter.strokes(brush).max { simd_length($0.to) < simd_length($1.to) }!.to
                let angle = 5 * atan2(end.y, end.x)
                sum += SIMD2(cos(angle), sin(angle)) / 20
            }
        }
        #expect(simd_length(sum) < 0.5, "\(sum)")
    }

    /// From the end of one stroke to the next it washed all of them off to the side.
    @Test func onADropTheWaterGoesAlongTheStrokes() {
        var painter = Painter()
        painter.drop = 8
        painter.go(4 - 1.0 / 60)
        painter.forget()
        painter.go(0.4)
        for turn in painter.turns {
            for brush in 0..<InkHand.brushes {
                let long = Array(zip(turn.marks, turn.pots)).last { $0.kind == 0 && $1.role == brush }!.0
                let (way, water) = (simd_normalize(long.to - long.from), turn.pushes[brush].toward)
                #expect(simd_dot(simd_normalize(water), way) > 0.99 && simd_length(water) < 0.6)
            }
        }
    }

    /// Three strokes for each brush, which swell and thin out, on a page of any shape.
    @Test(arguments: [SIMD2<Float>(1920, 1200), [480, 480], [5120, 1440], [900, 1600]])
    func onADropEveryBrushThrowsThreeStrokes(resolution: SIMD2<Float>) throws {
        var painter = Painter()
        painter.resolution = resolution
        painter.drop = 8
        painter.go(4 - 1.0 / 60)
        painter.forget()
        painter.go(0.75)
        let half = resolution / resolution.min() / 2
        var farthest = SIMD2<Float>(repeating: 0)
        for brush in 0..<InkHand.brushes {
            let strokes = Dictionary(grouping: painter.strokes(brush), by: \.seed)
            #expect(strokes.count == 3)
            for marks in strokes.values {
                let widest = try #require(marks.map(\.radius).max())
                #expect(marks.prefix(marks.count / 2).contains { $0.radius == widest })
                #expect(widest > 0.02 && marks.last!.radius < 0.2 * widest)
                // Its tip is pale and wet. A dark one that was dry stood there like a pin when the rest had gone.
                #expect(marks.last!.ink < 0.5 * marks[0].ink && marks.allSatisfy { $0.dry < 0.2 })
                // One goes on where the one before ended.
                #expect(zip(marks, marks.dropFirst()).allSatisfy { simd_distance($0.to, $1.from) < 1e-4 })
                #expect(marks.allSatisfy { (simd_abs($0.to) / half).max() < 1 })
                farthest = marks.reduce(farthest) { simd_max($0, simd_abs($1.to) / half) }
            }
        }
        #expect(farthest.min() > 0.7, "\(farthest)")
    }

    @Test func aDropIsTheSameAtAnyFrameRate() {
        func arms(_ rate: Double) -> [Float] {
            var painter = Painter()
            painter.drop = 8
            painter.go(4 - 1 / rate, rate: rate)
            painter.forget()
            painter.go(1, rate: rate)
            return (0..<InkHand.brushes).map { Self.pigment(painter.strokes($0)) }
        }
        let usual = arms(60)
        for rate in [30.0, 120] {
            let all = arms(rate)
            #expect(abs(all.reduce(0, +) / usual.reduce(0, +) - 1) < 0.02)
            // A brush is somewhere else in its loop when it lets go, a little.
            for (one, other) in zip(usual, all) { #expect(abs(other / one - 1) < 0.2) }
        }
    }

    // MARK: - Limits

    /// Metal takes 4 KB at once, and more of them would end the app in a debug build and be garbage in another.
    @Test func thereAreNeverMoreMarksThanFit() {
        var hand = InkHand()
        var u = VizUniforms()
        u.resolution = SIMD2(480, 480)
        (u.dt, u.speed, u.level, u.energy, u.beat, u.trebleHit) = (0.1, 3, 1, 1, 1, 1)
        (u.p0, u.p1, u.p3) = (1, 1, 1)
        var (marks, most) = (0, 0)
        for frame in 0..<200 {
            u.beatHit = frame % 4 == 0 ? 1 : 0
            u.sinceDrop = frame % 50 < 10 ? Float(frame % 50) * 0.2 : 1000
            for turn in hand.advance(u, [Float](repeating: 1, count: 64)) {
                #expect(turn.marks.count == turn.pots.count && turn.pushes.count <= 20)
                #expect(turn.step.pushes == Float(turn.pushes.count))
                (marks, most) = (marks + turn.marks.count, max(most, turn.marks.count))
            }
        }
        #expect(most <= InkHand.mostMarks && most > 30)
        // Nothing waits for its turn for longer and longer.
        #expect(marks < 200 * 6 * 40)
        for turn in hand.rehearse(u) {
            #expect(turn.marks.count <= InkHand.mostMarks && turn.step.spread <= 0.25)
        }
    }

    @Test(arguments: [SIMD2<Double>(0.5, 0.5), SIMD2(0.8, 0.5), SIMD2(1.78, 0.5), SIMD2(0.5, 0.8)])
    func theBrushesStayOnThePage(half: SIMD2<Double>) {
        for gesture in 0..<4 {
            for brush in 0..<InkHand.brushes {
                var (low, high) = (SIMD2<Double>(repeating: 9), SIMD2<Double>(repeating: -9))
                for step in 0..<4000 {
                    let place = InkHand.place(brush, Double(step) * 0.05, gesture, half)
                    (low, high) = (simd_min(low, place), simd_max(high, place))
                }
                // A large ring may touch the edge, and none is somewhere in a corner all the time.
                #expect(
                    simd_abs(low / half).max() < 1.35 && simd_abs(high / half).max() < 1.35,
                    "\(gesture), \(brush)")
                #expect(((high - low) / half).min() > 0.6, "\(gesture), \(brush)")
            }
        }
    }

    /// The way of a brush grows for as long as the app runs, and a Float would stand still in many steps by then. They
    /// are the smallest with Reduce Motion.
    @Test(arguments: [false, true])
    func itPaintsAsWellAfterADay(isCalm: Bool) {
        func ways(_ hand: InkHand) -> [[Float]] {
            var painter = Painter(hand)
            painter.isCalm = isCalm
            painter.go(8)
            return (0..<InkHand.brushes).map { brush in
                painter.strokes(brush).dropFirst(60).map { simd_length($0.to - $0.from) }
            }
        }
        for (fresh, old) in zip(ways(InkHand()), ways(InkHand(way: 200_000))) {
            #expect(fresh.count == old.count)
            #expect(old.min()! > 0.3 * fresh.min()! && old.max()! < 3 * fresh.max()!)
        }
    }

    /// Full screen, or an edge that somebody drags: the brushes are put down elsewhere, and draw no bar on their way.
    @Test func anotherPageDrawsNoBars() {
        var painter = Painter()
        painter.resolution = [900, 900]
        painter.go(6)
        let longest = painter.strokes.map { simd_length($0.to - $0.from) }.max()!
        let fastest = painter.turns.flatMap(\.pushes).map { simd_length($0.toward) }.max()!
        for size in [SIMD2<Float>(2048, 1152), [1600, 1000], [600, 1400]] {
            painter.forget()
            painter.resolution = size
            painter.go(0.1)
            #expect(painter.strokes.allSatisfy { simd_length($0.to - $0.from) < 1.5 * longest }, "\(size)")
            #expect(painter.turns.flatMap(\.pushes).allSatisfy { simd_length($0.toward) < 1.5 * fastest })
        }
    }

    /// A page that is painted again takes a few frames, and none of them longer because the one before was late.
    @Test func itCatchesUpInParts() {
        #expect(InkVisualizer.steps(of: 300, in: 1 / 60) == 8)
        #expect(InkVisualizer.steps(of: 300, in: 1 / 30) == 16 && InkVisualizer.steps(of: 300, in: 0.1) == 24)
        #expect(InkVisualizer.steps(of: 5, in: 1 / 60) == 5 && InkVisualizer.steps(of: 300, in: 0) == 1)
    }

    // MARK: - Pigments

    /// On paper, a pigment is the color that it was made for: the more there is of a primary in a color, the less of
    /// it the pigment takes away.
    @Test(arguments: 0..<Palettes.names.count)
    func everyPaletteIsAsManyPigments(palette: Int) {
        let pale = CoverColors(
            [0.98, 0.95, 0.90], [0.99, 0.99, 0.99], [0.92, 0.95, 0.99], [0.96, 0.90, 0.90])
        let paints = InkHand.Paints(
            isOwn: palette == Palettes.own, palette: Palettes.wave(palette, through: pale))
        var all: [SIMD3<Float>] = []
        for set in [-3, -1, 0, 1, 2, 5, 500_000] {
            for role in 0...InkHand.brushes {
                for isFlung in [false, true] where !isFlung || role < InkHand.brushes {
                    all.append(paints.pigment(in: InkHand.Pot(set: set, role: role, isFlung: isFlung)))
                }
            }
        }
        #expect(all.allSatisfy { $0.min() > 0 && $0.max() > 0.6 && $0.max() < 4 }, "\(all)")
        // Gray in Mono, and nearly on that cover. Ember comes past one gray on its way from brown to blue.
        guard palette != 4, palette != Palettes.cover else { return }
        #expect(all.count { $0.max() < 1.3 * $0.min() } < all.count / 10, "\(all)")
    }

    @Test func aPigmentIsTheColorItIsFor() {
        for color in [SIMD3<Float>(0.9, 0.2, 0.1), [0.1, 0.5, 0.9], [0.3, 0.8, 0.2], [0.5, 0.4, 0.3]] {
            let k = InkHand.Paints.pigment(of: color)
            for (a, b) in [(0, 1), (1, 2), (0, 2)] { #expect((color[a] > color[b]) == (k[a] < k[b])) }
        }
        // Black, white and a gray are as many grays, and black is the darkest.
        let grays = [Float(0), 0.5, 1].map { InkHand.Paints.pigment(of: SIMD3(repeating: $0)) }
        for gray in grays { #expect(gray.max() - gray.min() < 1e-5) }
        #expect(grays[0].x > grays[1].x && grays[1].x > grays[2].x && grays[2].x > 0.5)
    }

    // MARK: - The canvas

    @Test func thePictureIsAsLargeAsItHasToBe() {
        for (width, height) in [
            (480, 480), (1920, 1200), (2880, 1800), (5120, 2880), (5120, 1440), (1200, 1920),
        ] {
            let sizes = InkVisualizer.Sizes(width, height)
            #expect(min(sizes.grid.x, sizes.grid.y) == 216)
            #expect((min(480, height)...1200).contains(min(sizes.layer.x, sizes.layer.y)))
            for size in [sizes.grid, sizes.layer] {
                #expect(abs(Double(size.x) / Double(size.y) / (Double(width) / Double(height)) - 1) < 0.01)
            }
        }
        #expect(InkVisualizer.Sizes(0, 0).grid == SIMD2(216, 216))
    }

    /// A canvas and what draws on it.
    private final class Canvas {
        let context: MetalRenderContext
        let visualizer: any Visualizer
        let music: MusicTextures
        var composer = FrameComposer()
        var tuning = VisualizerTuning.defaults(for: InkVisualizer.descriptor)
        var moment = SongMoment()
        var snapshot = AudioSnapshot()

        init() throws {
            context = try #require(MetalRenderContext.shared)
            visualizer = try InkVisualizer.descriptor.make(context.device, context.library, .bgra8Unorm)
                .prepare(device: context.device, width: 320, height: 200)
            music = try MusicTextures(device: context.device)
        }

        /// Another frame, four bytes for each pixel.
        func paint(_ width: Int, _ height: Int, dt: Float) throws -> [UInt8] {
            let size = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            size.usage = .renderTarget
            size.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: size))
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: dt, reduceMotion: false, music: music)
            let uniforms = composer.uniforms(
                tuning: tuning, descriptor: InkVisualizer.descriptor,
                resolution: SIMD2(Float(width), Float(height)), sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: snapshot, music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return bytes
        }
    }

    /// The hand paints the same at both ends of Flow, Swirl and Paper, so whatever differs comes from the water and
    /// from the sheet. If the water stood still nothing else here would notice, and the beat share is good even then.
    @Test(arguments: ["flow", "swirl", "paper"])
    func theShadersMakeSomethingOfEveryOption(id: String) throws {
        let option = try #require(InkVisualizer.descriptor.options.first { $0.id == id })
        let pictures = try [option.range.lowerBound, option.range.upperBound].map { value in
            let canvas = try Canvas()
            canvas.tuning.options[id] = value
            canvas.snapshot.bands = [Float](repeating: 0.6, count: 64)
            canvas.snapshot.level = 0.5
            (canvas.moment.hasGrid, canvas.moment.confidence) = (true, 1)
            (canvas.moment.strength, canvas.moment.pulseStrength) = (1, 1)
            var picture: [UInt8] = []
            // Three seconds, with a beat in every half of one.
            for frame in 0..<60 {
                (canvas.moment.pulses, canvas.moment.sincePulse) = (frame / 10, Double(frame % 10) * 0.05)
                picture = try canvas.paint(320, 200, dt: 0.05)
            }
            return picture
        }
        let apart = zip(pictures[0], pictures[1]).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        #expect(Double(apart) / Double(pictures[0].count) / 255 > 0.01)
    }

    /// The window can change its size on every frame while somebody drags its edge, and Render Scale the number of
    /// pixels. The page stays what it was.
    @Test func theCanvasChangesAndThePageDoesNot() throws {
        let canvas = try Canvas()

        /// The middle 200 × 200 of the page after another frame, in 20 × 20 parts, and what of it isn't paper.
        func draw(_ width: Int, _ height: Int, dt: Float = 1 / 60) throws -> [Float] {
            let bytes = try canvas.paint(width, height, dt: dt)
            var cells = [Float](repeating: 0, count: 400)
            let side = min(width, height)
            for y in 0..<side {
                for x in 0..<side {
                    let place = ((y + (height - side) / 2) * width + x + (width - side) / 2) * 4
                    let green = Float(bytes[place + 1]) / 255
                    cells[(y * 20 / side) * 20 + x * 20 / side] += green * 400 / Float(side * side)
                }
            }
            return cells
        }
        /// Of what is well inside of all these pages. What lies at the edge of one that grows ends like a stain.
        let inside = (0..<400).filter { (6..<14).contains($0 / 20) && (6..<14).contains($0 % 20) }
        func apart(_ one: [Float], _ other: [Float]) -> Float {
            inside.reduce(0) { $0 + abs(one[$1] - other[$1]) } / Float(inside.count)
        }

        for _ in 0..<30 { _ = try draw(320, 200, dt: 0.05) }
        let before = try draw(320, 200)
        #expect(try #require(inside.map { before[$0] }.min()) < 0.7, "there is something on it")
        for (width, height) in [(480, 200), (160, 100), (640, 400), (200, 320), (320, 200)] {
            let after = try draw(width, height)
            #expect(apart(before, after) < 0.02, "\(width) × \(height): \(apart(before, after))")
        }

        // Somebody drags an edge there and back, and no time passes. What is in the middle is as sharp as before, and
        // every texel where it was. The grain begins in a corner, so it is left out.
        canvas.tuning.options["paper"] = 0
        let still = try canvas.paint(320, 200, dt: 0)
        for width in Array(321...350) + (320...349).reversed() { _ = try canvas.paint(width, 200, dt: 0) }
        let back = try canvas.paint(320, 200, dt: 0)
        var most = 0
        for y in 20..<180 {
            for x in (4 * 110)..<(4 * 210) {
                most = max(most, abs(Int(still[y * 1280 + x]) - Int(back[y * 1280 + x])))
            }
        }
        #expect(most <= 1, "\(most)")
    }
}
