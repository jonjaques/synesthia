import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the bath of Marbling: what falls into it, which combs go through, and what of it is in the
/// sheet.
nonisolated struct MarblingBathTests {
    private typealias Bath = MarblingBath

    /// Somebody marbling to a song, frame by frame.
    private struct Marbler {
        var bath = Bath()
        var u = Bath.Moment()
        /// Beats so far.
        private(set) var beats = 0.0
        /// The beat with a Drop on it, and whether anybody knew of it before.
        var drop: Double?
        var isKnown = true
        /// Hi-hats, twice a beat between the beats.
        var hasHats = false
        /// How long the GPU needs for a sheet.
        var sheetTakes = 0.7
        private var sheetEnds = 0.0
        /// Every deed since the last `forget`, as it was when it was first seen.
        private(set) var done: [Bath.Deed] = []
        private(set) var sheets = 0

        private var perSecond: Double { Double(u.bpm) / 60 }

        mutating func go(_ beats: Double, rate: Double = 60) {
            for _ in 0..<Int((beats * rate / perSecond).rounded()) { frame(1 / rate) }
        }

        mutating func frame(_ dt: Double) {
            let before = (beats + 1e-9).rounded(.down), hats = Int(beats * 4 + 1) / 2
            beats += dt * perSecond
            let beat = (beats + 1e-9).rounded(.down)
            u.dt = Float(dt)
            u.beats = beats
            u.beatPhase = Float(max(beats - beat, 0))
            u.isBeat = beat > before
            u.beat = u.isBeat ? 1 : 0
            u.beatInBar = Int(beat) % u.beatsPerBar
            u.bar = Int(beat) / u.beatsPerBar
            u.isHat = hasHats && Int(beats * 4 + 1) / 2 != hats
            if let drop {
                let left = drop - beats
                u.toDrop = isKnown && left > 1e-9 ? Float(left) : Float(SongMoment.farAway)
                u.sinceDrop = left > 1e-9 ? Float(SongMoment.farAway) : Float(-left)
                u.build = left > 1e-9 ? Float(max(1 - left / 16, 0)) * (isKnown ? 1 : 0.5) : 0
            }
            advance()
        }

        mutating func advance() {
            let ids = Set(bath.deeds.map(\.began))
            bath.advance(u)
            // A comb begins anew with every beat, and is a new one only at the edge of the page.
            done += bath.deeds.filter {
                !ids.contains($0.began) && (![.comb, .curls].contains($0.kind) || $0.from == -$0.op.d.w)
            }
            if bath.inNext != nil, bath.now >= sheetEnds { bath.endSheet() }
            guard bath.beginSheet() else { return }
            sheets += 1
            sheetEnds = bath.now + sheetTakes
        }

        /// Nobody hears a beat, or anything at all if there are no `bands`. The MusicTextures count on by
        /// themselves, a beat each second.
        mutating func wait(_ seconds: Int) {
            (u.isBeat, u.beat, u.hasClock, u.dt) = (false, 0, false, 1.0 / 30)
            for step in 0..<(seconds * 30) {
                beats += 1.0 / 30
                u.beats = beats
                u.isHat = hasHats && step % 8 == 0
                advance()
            }
            u.isHat = false
        }

        mutating func forget() { done = [] }

        /// How much of the page has been covered.
        var fallen: Float { done.reduce(0) { $0 + $1.area } }
        func many(_ kind: Bath.Kind) -> Int { done.count { $0.kind == kind } }

        /// What came of each beat: the drops, the larger ones first.
        var falls: [[Bath.Deed]] {
            Dictionary(grouping: done.filter { $0.kind == .drop }, by: \.began)
                .sorted { $0.key < $1.key }.map(\.value)
        }
    }

    private static func place(_ deed: Bath.Deed) -> SIMD2<Float> { SIMD2(deed.op.a.x, deed.op.a.y) }

    /// Which paint has this number, whichever set it belongs to.
    private static func paint(_ number: Int) -> Bath.Paint {
        number == 0 ? .paper : Bath.Paint(rawValue: (number - 1) % Bath.paints + 1)!
    }

    /// From its rim to its middle.
    private static func paints(_ drop: Bath.Deed) -> [Bath.Paint] {
        let op = drop.op, rings = (0..<4).count { op.b[$0] > 0 }
        return [op.c.x, op.c.y, op.c.z, op.c.w, op.d.x].prefix(rings + 1).map { paint(Int($0)) }
    }

    /// Places all over the page, and the paint at each of them.
    private static func page(_ half: SIMD2<Float>, _ ops: [Bath.Op], many: Int = 400) -> [Int] {
        (1...many).map { index in
            let step = SIMD2<Double>(0.7548777, 0.5698403) * Double(index)
            let at = SIMD2<Float>(step - step.rounded(.down))
            return Bath.paint((at * 2 - 1) * half, ops)
        }
    }

    private static func share(_ page: [Int], where is: (Int) -> Bool) -> Double {
        Double(page.count { `is`($0) }) / Double(page.count)
    }

    // MARK: - Beats and bars

    /// Paint on every beat, and a tool once enough of it has fallen. That one starts with a bar and is
    /// through at its end, in a waltz as well.
    @Test(arguments: [3, 4]) func paintFallsOnTheBeatAndACombTakesABar(perBar: Int) {
        var marbler = Marbler()
        marbler.u.beatsPerBar = perBar
        marbler.go(Double(perBar) - 0.1)
        marbler.forget()
        marbler.go(60)
        #expect(marbler.falls.count == 60 && marbler.falls.allSatisfy { $0.count == 3 })
        #expect(marbler.many(.flecks) == 0)
        #expect((7...16).contains(marbler.many(.comb)))
        let bar = Double(perBar) / 2
        for comb in marbler.done where comb.kind == .comb {
            #expect(abs(comb.began.remainder(dividingBy: bar)) < 0.01)
        }
        // Its last step is on the last beat of the bar, and `d.w` is the edge of the page.
        for deed in marbler.bath.deeds where deed.kind == .comb && deed.isLast {
            #expect(deed.seen(at: .infinity).a.z >= deed.op.d.w)
            #expect(abs((deed.began + 0.5).remainder(dividingBy: bar)) < 0.01)
        }
    }

    /// A comb with wide gaps parts the stones before it in the middle, which makes hearts of them. By chance
    /// one in ten would lie on the way of a tine.
    @Test func stonesFallWhereTheNextTineWillGo() {
        var marbler = Marbler(), on = 0, all = 0
        marbler.go(256)
        let stones = marbler.falls.map { $0[0] }
        for comb in marbler.done where comb.kind == .comb && comb.op.c.x == 0 && comb.op.b.x > 0.4 {
            // Every other tine of a rake comes from the other side.
            let apart = comb.op.d.x > 0.5 ? comb.op.b.x / 2 : comb.op.b.x
            for stone in stones where (0.01...1.6).contains(comb.began - stone.began) {
                let side = simd_dot(Self.place(stone), SIMD2(-comb.op.a.y, comb.op.a.x))
                all += 1
                on += abs(side.remainder(dividingBy: apart)) < 0.02 ? 1 : 0
            }
        }
        #expect(all > 20 && on > all * 4 / 5, "\(on) of \(all)")
    }

    /// A page that is combed again and again without any new paint is nothing but threads.
    @Test(arguments: [0.05, 1.0]) func combsWaitForNewPaint(loudness: Float) {
        var marbler = Marbler()
        marbler.u.bands = [Float](repeating: loudness, count: 64)
        marbler.go(32)
        marbler.forget()
        marbler.go(256)
        let combs = Float(marbler.many(.comb) + marbler.many(.curls))
        #expect(combs >= 4 && marbler.fallen / combs > 0.18, "\(combs) for \(marbler.fallen) pages")
    }

    /// A pixel must find the comb before the drops that have fallen since it began, or its tines would only
    /// pull at the old paint and leave round holes in the pattern.
    @Test func paintThatFallsDuringACombLiesBeneathIt() {
        var marbler = Marbler(), seen = 0
        for _ in 0..<64 {
            marbler.go(1)
            let deeds = marbler.bath.deeds, now = marbler.bath.now
            guard let comb = deeds.last, comb.kind == .comb, !comb.isLast else { continue }
            seen += deeds.dropLast().contains { $0.kind == .drop && now - $0.began < 0.6 } ? 1 : 0
        }
        #expect(seen > 12)
    }

    /// At these tempos hardly any beat is on a frame. What it sets off begins at its own time all the same,
    /// not at that of the next frame.
    @Test(arguments: [24.0, 30, 50, 120, 144], [128, 174])
    func theBathIsTheSameAtAnyFrameRate(rate: Double, tempo: Float) {
        var (usual, other) = (Marbler(), Marbler())
        for beats in [32.0, 40] {
            (usual.u.bpm, other.u.bpm) = (tempo, tempo)
            (usual.drop, other.drop) = (32, 32)
            usual.go(beats + 0.3 - usual.beats)
            other.go(beats + 0.3 - other.beats, rate: rate)
            let now = usual.bath.now
            let (one, two) = (usual.bath.deeds.suffix(40), other.bath.deeds.suffix(40))
            #expect(one.contains { now - $0.began < 0.2 })
            for (a, b) in zip(one, two) {
                // In a Build there is a little more paint with every frame.
                #expect(simd_distance(a.op.b, b.op.b) < 0.005 && a.op.c == b.op.c && a.op.d == b.op.d)
                #expect(abs(a.began - b.began) < 0.001)
                #expect(simd_distance(a.seen(at: now).a, b.seen(at: now).a) < 0.01, "\(a) \(b)")
            }
        }
    }

    /// After a second in which nothing was drawn there is one beat to make up for and no more.
    @Test func aLateFrameIsOneBeat() {
        var marbler = Marbler()
        marbler.go(8)
        marbler.forget()
        marbler.frame(1)
        #expect(marbler.falls.count == 1)
    }

    @Test func withReduceMotionPaintFallsOnEveryOtherBeatAndOpensSlowly() {
        var (usual, calm) = (Marbler(), Marbler())
        calm.u.isCalm = true
        (usual.hasHats, calm.hasHats) = (true, true)
        usual.go(64)
        calm.go(64)
        #expect(calm.falls.count == usual.falls.count / 2)
        #expect(usual.many(.flecks) > 40 && calm.many(.flecks) == 0)
        func open(_ marbler: Marbler) -> Float {
            let drop = marbler.done.first { $0.kind == .drop }!
            return drop.gone(drop.began + 0.3)
        }
        #expect(open(calm) < 0.7 * open(usual))
        // With half of the paint there are fewer combs, and there is as much to rest the eye on.
        #expect(calm.many(.comb) < usual.many(.comb))
        #expect(calm.falls[8][0].area > 0.8 * usual.falls[16][0].area)
    }

    /// With the clock on a slow song, the beats of the MusicTextures go on a little before each beat of the
    /// Count. Paint must not fall for both.
    @Test(arguments: [50.0, 60, 75, 120], [false, true])
    func slowBeatsAreCountedOnce(tempo: Double, isCalm: Bool) {
        var bath = Bath(), u = Bath.Moment(), falls = Set<Double>(), before = 0
        u.bpm = Float(tempo)
        u.isCalm = isCalm
        for frame in 1..<3600 {
            let beats = Double(frame) / 60 * tempo / 60, beat = Int(beats)
            (u.isBeat, u.beat, u.beatInBar) = (beat > before, beat > before ? 1 : 0, beat % 4)
            (u.beatPhase, u.beats, before) = (Float(beats) - Float(beat), beats + 0.1, beat)
            bath.advance(u)
            for deed in bath.deeds where deed.kind == .drop { falls.insert(deed.began) }
            if bath.beginSheet() { bath.endSheet() }
        }
        #expect(falls.count == (isCalm ? (before + 1) / 2 : before))
        #expect(bath.deeds.contains { $0.kind == .comb })
        // Every comb gets all of its steps.
        for deed in bath.deeds where deed.kind == .comb && deed.isLast {
            #expect(deed.to >= deed.op.d.w)
        }
    }

    /// Without a clock the Count stands still between two Hits, and there can be none for a while. Paint goes
    /// on falling, but less of it than on a beat, and it is as slow with the combs.
    @Test func itGoesOnWhereNobodyHearsABeat() {
        var marbler = Marbler()
        marbler.bath.rehearse(marbler.u.resolution)
        marbler.go(8)
        let loud = marbler.fallen / 8
        marbler.forget()
        marbler.u.bands = [Float](repeating: 0, count: 64)
        marbler.wait(120)
        // A beat each second, and every other one has a stone that is large enough to look at.
        let falls = marbler.falls
        #expect(falls.count > 25 && falls.allSatisfy { $0[0].area > 0.015 })
        #expect(marbler.fallen / 120 < 0.3 * loud)
        #expect((1...12).contains(marbler.many(.comb) + marbler.many(.curls)))
        let page = Self.page(marbler.bath.half, marbler.bath.ops)
        #expect(Self.share(page) { $0 == 0 } < 0.4)
    }

    /// With Reduce Motion every other beat has paint, and with nothing to hear every other stone is left out.
    /// Counted together, all that was left could fall to the beats without any.
    @Test(arguments: [0, 1, 2, 3]) func withReduceMotionItGoesOnInSilenceToo(heard: Int) {
        var marbler = Marbler()
        marbler.u.isCalm = true
        marbler.bath.rehearse(marbler.u.resolution)
        marbler.go(Double(heard) + 0.5)
        marbler.forget()
        marbler.u.bands = [Float](repeating: 0, count: 64)
        marbler.wait(60)
        #expect(marbler.falls.count > 10, "\(marbler.falls.count)")
    }

    /// Paint on water: most of it at once, and it goes on spreading until the next one falls. No pace goes
    /// back, and each gets where it should.
    @Test func paintGoesOnSpreading() {
        var marbler = Marbler()
        marbler.go(16)
        marbler.u.bands = [Float](repeating: 0, count: 64)
        marbler.wait(8)
        for deed in marbler.done where deed.kind == .drop {
            let gone = (0...50).map { deed.gone(deed.began + deed.takes * Double($0) / 50) }
            #expect(gone[0] == 0 && gone[50] == 1 && zip(gone, gone.dropFirst()).allSatisfy { $0 < $1 })
            // Those that fall while there is a beat.
            guard deed.began < 8 else { continue }
            #expect((0.80...0.95).contains(deed.gone(deed.began + 0.35)) && deed.takes > 0.9)
        }
    }

    // MARK: - The spectrum

    /// Each third has paint of its own: large stones, smaller drops between them, and flecks.
    @Test func eachThirdOfTheSpectrumHasItsPaint() {
        func areas(without range: Range<Int>?) -> SIMD3<Float> {
            var marbler = Marbler()
            marbler.hasHats = true
            if let range { for band in range { marbler.u.bands[band] = 0 } }
            marbler.go(2)
            marbler.forget()
            marbler.go(16)
            var areas = SIMD3<Float>(repeating: 0)
            for fall in marbler.falls {
                areas.x += fall[0].area
                areas.y += fall.dropFirst().reduce(0) { $0 + $1.area }
            }
            areas.z = marbler.done.reduce(0) { $0 + ($1.kind == .flecks ? $1.op.b.z : 0) }
            return areas
        }
        let all = areas(without: nil)
        #expect(areas(without: 2..<13).x < 0.75 * all.x)
        #expect(areas(without: 16..<37).y < 0.75 * all.y)
        #expect(areas(without: 42..<63).z < 0.75 * all.z)
        #expect(areas(without: 42..<63).x == all.x)
    }

    /// One can only see what belongs to the middle if its paint is on nothing else.
    @Test func theMiddleHasAPaintToItself() {
        var marbler = Marbler()
        marbler.drop = 96
        marbler.go(128)
        var kinds = Set<[Bath.Paint]>()
        for fall in marbler.falls {
            for drop in fall where Self.paints(drop).contains(.warm) {
                #expect(Self.paints(drop).count == 2 && Self.paints(drop)[1] == .warm)
                #expect(drop.area < 0.6 * fall.map(\.area).max()!)
            }
            // In the Build before the Drop there is none.
            if (42..<47.9).contains(fall[0].began) {
                #expect(!fall.contains { Self.paints($0).contains(.warm) })
            }
            kinds.insert(Self.paints(fall[0]))
        }
        #expect(kinds.count > 8 && !kinds.joined().contains(.warm), "\(kinds)")
    }

    @Test func loudnessReachesThePaint() {
        func fallen(_ change: (inout Marbler) -> Void) -> Float {
            var marbler = Marbler()
            change(&marbler)
            marbler.go(16)
            return marbler.fallen
        }
        let usual = fallen { _ in }
        #expect(fallen { $0.u.bands = [Float](repeating: 0.1, count: 64) } < 0.8 * usual)
        #expect(fallen { $0.u.energy = 0.1 } < 0.75 * usual)
        #expect(fallen { $0.u.drops = 0.6 } < 0.5 * usual)
    }

    /// Somebody marbling to music that couldn't be any louder.
    private static func loudest(_ drops: Float, comb: Float = 1, tempo: Double = 128) -> Marbler {
        var marbler = Marbler()
        (marbler.u.drops, marbler.u.comb, marbler.u.energy, marbler.u.bpm) = (drops, comb, 1, Float(tempo))
        marbler.u.bands = [Float](repeating: 1, count: 64)
        return marbler
    }

    /// Every drop pushes all of the page about. In a fast song three large ones a second would make it flash,
    /// and sooner with combs that pull far.
    @Test(arguments: [80.0, 120, 174, 200], [1, 1.6]) func thereIsOnlySoMuchPaintInASecond(
        tempo: Double, comb: Float
    ) {
        var marbler = Self.loudest(1.5, comb: comb, tempo: tempo)
        marbler.go(tempo / 3)
        let perSecond = marbler.fallen / 20
        #expect((comb == 1 ? 0.2..<0.3 : 0.17..<0.24).contains(perSecond), "\(perSecond)")
    }

    /// So a larger Drop Size has to take from the small drops what it gives to the stones.
    @Test func inALoudSongTheStonesStillFollowDropSize() {
        func largest(_ drops: Float) -> Float {
            var marbler = Self.loudest(drops)
            marbler.go(64)
            return marbler.falls.reduce(0) { $0 + $1.map(\.area).max()! }
        }
        #expect(largest(1.5) > 1.15 * largest(1))
    }

    /// A small drop falls into the heart of a stone, but not into one with three rings. Each ring is an edge
    /// that runs over the same place within a beat.
    @Test func aStoneWithThreeRingsHasNoHeart() {
        var marbler = Marbler()
        marbler.go(200)
        var hearts = 0, full = 0
        for fall in marbler.falls {
            for stone in fall {
                let isHit = fall.contains { $0.area < stone.area && Self.place($0) == Self.place(stone) }
                if stone.op.b.z > 0 { full += 1 }
                if isHit { hearts += 1 }
                #expect(!isHit || stone.op.b.z == 0)
            }
        }
        #expect(hearts > 50 && full > 10, "\(hearts), \(full)")
    }

    /// Sixty hi-hats a second are a machine, and flecks lie on top of everything: too many of them hide it.
    @Test func thereAreOnlySoManyFlecks() {
        var bath = Bath(), u = Bath.Moment(), all = Set<Double>()
        bath.rehearse(u.resolution)
        u.isHat = true
        let begin = bath.now
        for _ in 0..<600 {
            bath.advance(u)
            for deed in bath.deeds where deed.kind == .flecks && deed.began > begin { all.insert(deed.began) }
        }
        #expect((20...45).contains(all.count), "\(all.count)")
    }

    /// A fleck lies on one paint and not across an edge, where it looked like a piece bitten out of the
    /// outline of a stone. And its own paint isn't the one that it lies on.
    @Test func flecksKeepAwayFromEdges() {
        var marbler = Marbler(), all = 0, apart = 0, seen = Set<Double>()
        marbler.hasHats = true
        for _ in 0..<(60 * 30) {
            marbler.frame(1.0 / 30)
            for (index, deed) in marbler.bath.deeds.enumerated() where deed.kind == .flecks {
                guard seen.insert(deed.began).inserted else { continue }
                let ops = marbler.bath.deeds.prefix(index).map { $0.seen(at: .infinity) }
                for cell in Self.cells(deed.op) {
                    let fleck = Bath.fleck(cell, deed.op), under = Bath.paint(fleck.at, ops)
                    all += 1
                    let isAlone = (0..<16).allSatisfy {
                        let angle = Float($0) * .pi / 8
                        return Bath.paint(fleck.at + fleck.radius * SIMD2(cos(angle), sin(angle)), ops)
                            == under
                    }
                    apart += isAlone && under != Int(deed.op.d.x) ? 1 : 0
                }
            }
        }
        #expect(all > 1000 && Double(apart) > 0.99 * Double(all), "\(apart) of \(all)")
    }

    /// The cells of a whisk that have a fleck in them.
    static func cells(_ op: MarblingBath.Op) -> [Int] {
        let cells = [op.c.z, op.c.w, op.d.y, op.d.w].map { UInt32($0) }
        return (0..<81).filter { cells[$0 / 24] >> UInt32($0 % 24) & 1 == 1 }
    }

    // MARK: - Builds, Drops and Sections

    /// No comb comes in a Build. The paint piles up in a few places, more with every beat, and the last beat
    /// before a Drop that is known is silent.
    @Test func inABuildThePaintPilesUp() {
        var marbler = Marbler()
        marbler.drop = 32
        marbler.go(19.9)
        marbler.forget()
        marbler.go(12)
        #expect(marbler.many(.comb) == 0)
        let falls = marbler.falls
        #expect(falls.last![0].area > 1.5 * falls[0][0].area)
        #expect(falls.last![0].began < 15.2)
        // All of them around the same places.
        let first = falls[0].map(Self.place)
        #expect((1...3).contains(first.count))
        for drop in falls.joined() { #expect(first.contains { simd_distance($0, Self.place(drop)) < 0.6 }) }
    }

    /// New paints, a lot of them at once, and a stroke of two bars through all of it.
    @Test(arguments: [true, false])
    func theDropTurnsAllOfIt(isKnown: Bool) {
        var marbler = Marbler()
        (marbler.drop, marbler.isKnown) = (32, isKnown)
        marbler.go(31.9)
        let before = marbler.bath.bank
        marbler.forget()
        marbler.go(0.2)
        #expect(marbler.bath.bank != before)
        #expect(marbler.fallen > 0.25)
        #expect(marbler.done.filter { $0.kind == .drop }.allSatisfy { $0.bank == marbler.bath.bank })
        #expect(marbler.done.contains { $0.kind == .whirl || $0.kind == .comb })
        marbler.go(7)
        let whirls = marbler.many(.whirl)
        #expect(whirls == 0 ? marbler.many(.comb) == 1 : whirls % 8 == 0, "\(whirls)")
    }

    /// The new paints are there at once, and stones don't change their color where they lie. Nor does what
    /// the page is still full of.
    @Test func paintKeepsItsColor() {
        var marbler = Marbler(), table = MarblingTable()
        marbler.drop = 32
        marbler.go(31.9)
        func shown() -> [SIMD4<Float>] {
            table.follow(
                MarblingPaints(isOwn: true, palette: Palettes.wave(0), paper: 0), sets: marbler.bath.sets,
                1 / 60)
            return table.shown(1)
        }
        _ = shown()
        let bath = marbler.bath, before = shown(), was = Self.page(bath.half, bath.ops)
        marbler.go(0.2)
        let after = shown(), bank = marbler.bath.bank
        #expect(before != after)
        let recolored = Self.share(was) { before[$0] != after[$0] }
        #expect(recolored < 0.04, "\(recolored)")
        marbler.go(12)
        #expect(marbler.bath.bank == bank && shown() == after)
    }

    /// The next Section can begin soon after a Drop, and the paint of the one before is all over the page
    /// then. Changes have to wait for an empty place in the table, or go without.
    @Test(arguments: [6.0, 8, 16]) func twoChangesCloseTogetherRecolorNothing(apart: Double) {
        for start in [16.0, 28, 60] {
            var marbler = Marbler()
            marbler.drop = start
            marbler.go(start + apart - 0.1)
            for _ in 0..<3 {
                let bath = marbler.bath, was = Self.page(bath.half, bath.ops)
                marbler.u.section += 1
                marbler.go(0.2)
                let moved = Self.share(was) {
                    $0 > 0 && bath.sets[($0 - 1) / Bath.paints] != marbler.bath.sets[($0 - 1) / Bath.paints]
                }
                #expect(moved < 0.06, "\(moved) after \(marbler.beats) beats")
                marbler.go(apart - 0.2)
            }
            #expect(marbler.bath.sets.max() > 0)
        }
    }

    /// Nobody sees the same Build or the same Drop twice in a row, and not always the same one first. After
    /// four Drops each of them comes again, the other way.
    @Test func everyDropIsAnotherOne() {
        struct One {
            var places: String
            var grounds: [Bath.Paint]
            var stroke: String
            var isBack: Bool
        }
        func ones(first: Int, _ count: Int) -> [One] {
            var marbler = Marbler()
            marbler.go(Double(first) * 4)
            return (0..<count).map { _ in
                marbler.drop = marbler.beats + 32
                marbler.go(31.9)
                let pile = marbler.falls.last!, paints = pile.map(Self.paints)
                // One in the middle is a target and no marbled paper, and lines that are both lighter and
                // darker than the ground flash. Neighbors lie on a dark one and on paper, or a long Build
                // would turn the page nearly black or nearly white.
                #expect(pile.count > 1 && pile.allSatisfy { simd_length(Self.place($0)) > 0.35 })
                let lines = marbler.falls.suffix(2).joined().map(Self.paints)
                #expect(lines.allSatisfy { $0[0] != $0[1] && $0[0] != .paper })
                #expect(zip(paints, paints.dropFirst()).allSatisfy { ($0[1] == .paper) != ($1[1] == .paper) })
                // Three places, two alike, or a large and a small one.
                let areas = pile.map(\.area), isUneven = areas.max()! > 1.6 * areas.min()!
                marbler.forget()
                marbler.go(8.1)
                let tool = marbler.done.first { $0.kind != .drop }!
                let whirls = marbler.done.count { $0.kind == .whirl && $0.began == tool.began }
                return One(
                    places: "\(pile.count) \(pile.count == 2 && isUneven)",
                    grounds: paints.prefix(2).map { $0[1] },
                    stroke: "\(tool.kind) \(tool.op.c.x) \(tool.op.b.x) \(whirls)",
                    isBack: tool.kind == .whirl ? tool.to > 0 : tool.op.a.x > 0.5)
            }
        }
        let eight = ones(first: 0, 8)
        #expect(Set(eight.prefix(4).map(\.stroke)).count == 4, "\(eight)")
        for (one, other) in zip(eight, eight.dropFirst(4)) {
            #expect(one.stroke == other.stroke && one.isBack != other.isBack)
        }
        #expect(Set(eight.prefix(3).map(\.places)).count == 3, "\(eight)")
        #expect(Set(eight.prefix(3).map(\.grounds)).count == 3, "\(eight)")
        let firsts = (0..<12).map { ones(first: $0, 1)[0] }
        #expect(Set(firsts.map(\.stroke)).count > 2 && Set(firsts.map(\.places)).count == 3)
    }

    /// By the Hits a Build can go on for a minute, with another Section every thirty seconds.
    @Test func aSectionChangesTheGroundOfABuild() {
        var marbler = Marbler()
        marbler.drop = 40
        marbler.go(31.9)
        let before = Self.paints(marbler.falls.last![0])[1]
        marbler.u.section += 1
        marbler.go(2)
        #expect(Self.paints(marbler.falls.last![0])[1] != before)
    }

    /// Each kind of stroke goes as far as it should: a whirl a little less with every beat, less far with
    /// every beat of a fast song, and with Reduce Motion less than half as far. Without a comb there is none,
    /// and with more of it than usual it goes no further.
    @Test func howFarTheStrokeOfADropGoes() {
        func strokes(tempo: Float = 100, isCalm: Bool = false, comb: Float = 1) -> [Bath.Deed] {
            var marbler = Marbler(), all: [Bath.Deed] = []
            (marbler.u.bpm, marbler.u.isCalm, marbler.u.comb) = (tempo, isCalm, comb)
            for _ in 0..<4 {
                marbler.drop = marbler.beats + 32
                marbler.go(31.9)
                marbler.forget()
                marbler.go(7.9)
                all += marbler.done.filter { $0.kind != .drop }
            }
            return all
        }
        func far(_ deed: Bath.Deed) -> Float { deed.kind == .whirl ? deed.to : deed.op.b.y }
        let usual = strokes(), calm = strokes(isCalm: true), fast = strokes(tempo: 200)
        let whirls = usual.filter { $0.kind == .whirl }.map(\.to)
        #expect(whirls.count >= 24 && whirls.allSatisfy { (0.24...0.65).contains(abs($0)) })
        #expect(abs(whirls.last!) < 0.7 * whirls.map { abs($0) }.max()!)
        #expect(whirls.contains { $0 > 0 } && whirls.contains { $0 < 0 })
        for (index, deed) in calm.enumerated() {
            #expect(deed.kind == usual[index].kind)
            #expect(abs(far(deed) / far(usual[index]) - 0.4) < 0.01)
        }
        for (one, two) in zip(fast, usual) where one.kind == .whirl {
            #expect(abs(one.to / two.to - 0.5) < 0.01)
        }
        #expect(strokes(comb: 0).allSatisfy { far($0) == 0 })
        #expect(strokes(comb: 1.6).map(far) == usual.map(far))
    }

    /// Where the Hits lead, the bass coming back is a smaller Drop: less paint, and a stroke of one bar.
    @Test func theBassComingBackIsASmallerDrop() {
        func drop(isRise: Bool) -> (paint: Float, whirls: Int) {
            var marbler = Marbler()
            marbler.go(15.9)
            marbler.forget()
            // The bar in which it comes says which stroke is the first, and this one has a whirl.
            (marbler.u.isRise, marbler.u.hasClock) = (isRise, !isRise)
            if !isRise { marbler.drop = 16 }
            marbler.go(0.2, rate: 5)
            marbler.u.isRise = false
            let paint = marbler.fallen
            marbler.go(12)
            return (paint, marbler.many(.whirl))
        }
        let (rise, whole) = (drop(isRise: true), drop(isRise: false))
        #expect((0.1...0.35).contains(rise.paint) && rise.paint < 0.8 * whole.paint)
        #expect(whole.whirls >= 8 ? rise.whirls * 2 == whole.whirls : rise.whirls == 0)
    }

    /// The clock can find the beat a moment after that and hear the same Drop once more, which begins a Section as well.
    /// There is no second Drop then, and the page keeps the paints that it has just got.
    @Test(arguments: [true, false], [1, 3.4, 8])
    func theClockLeavesThePaintsOfARiseAlone(hadRise: Bool, sinceDrop: Double) {
        var marbler = Marbler()
        marbler.u.hasClock = false
        marbler.go(31.9)
        marbler.u.isRise = true
        marbler.frame(1.0 / 60)
        marbler.u.isRise = false
        marbler.go(sinceDrop)
        marbler.forget()
        let paints = marbler.bath.bank
        (marbler.u.hasClock, marbler.u.hadRise, marbler.drop) = (true, hadRise, 31.9)
        marbler.u.section += 1
        marbler.frame(1.0 / 60)
        #expect((marbler.bath.bank == paints) == hadRise)
    }

    /// `Rise` hears it some frames before the Hit that belongs to it. That isn't the next beat of the stroke,
    /// or a whirl would turn twice as far at once.
    @Test func theHitAfterADropBelongsToIt() {
        var marbler = Marbler()
        marbler.u.hasClock = false
        // The bar in which it comes says which stroke is the first.
        marbler.go(31.9)
        marbler.u.isRise = true
        marbler.frame(1.0 / 60)
        marbler.u.isRise = false
        marbler.forget()
        marbler.go(4)
        let whirls = Set(marbler.done.filter { $0.kind == .whirl }.map(\.began)).sorted()
        #expect(whirls.count == 3 && whirls[0] > 16.4 && whirls[0] < 16.6, "\(whirls)")
    }

    @Test func aSectionHasAPatternAndPaintsOfItsOwn() {
        var marbler = Marbler()
        marbler.go(32)
        func combs() -> [Float] {
            marbler.done.filter { $0.kind == .comb || $0.kind == .curls }.map(\.op.b.x)
        }
        let (one, bank) = (combs(), marbler.bath.bank)
        marbler.forget()
        marbler.u.section = 1
        marbler.go(32)
        #expect(marbler.bath.bank != bank)
        #expect(!one.isEmpty && Set(one).isDisjoint(with: combs().prefix(1)))
    }

    /// With the clock on, a Section can last for minutes. An evening can't be all peacocks.
    @Test func aPatternGivesWayByItself() {
        var marbler = Marbler()
        marbler.sheetTakes = 5
        var patterns = Set<[Float]>()
        for _ in 0..<8 {
            marbler.forget()
            marbler.go(100)
            patterns.insert(
                Set(marbler.done.filter { $0.kind == .comb || $0.kind == .curls }.map(\.op.b.x)).sorted())
        }
        #expect(patterns.count >= 6)
    }

    // MARK: - The sheet

    /// What is in the sheet never changes again, and whatever comes later lies on top of it. Three minutes,
    /// in windows of any shape, with a sheet that is late now and then. With nothing but hi-hats there are
    /// more things on the list than ever, because so little of it gets covered.
    @Test(
        arguments: [SIMD2<Float>(1920, 1200), SIMD2(480, 480), SIMD2(3840, 1080), SIMD2(600, 1600)],
        [false, true])
    func theSheetHoldsWhatHasComeToRest(resolution: SIMD2<Float>, hasOnlyHats: Bool) {
        var marbler = Marbler()
        marbler.u.resolution = resolution
        // Where there is most of everything on the list.
        marbler.u.drops = resolution.x > 3000 || hasOnlyHats ? 0.6 : 1
        marbler.hasHats = true
        if hasOnlyHats { marbler.u.bands = (0..<64).map { $0 > 40 ? 1 : 0 } }
        var most = 0
        for bars in 0..<90 {
            if bars % 20 == 12 { marbler.drop = marbler.beats + 16 }
            if bars % 40 == 0 { marbler.u.section += 1 }
            marbler.sheetTakes = bars % 7 == 0 ? 2 : 0.4
            for _ in 0..<60 {
                marbler.frame(1.0 / 30)
                let bath = marbler.bath
                most = max(most, bath.deeds.count)
                let settled = max(bath.inSheet, bath.inNext ?? 0)
                guard bath.inSheet >= 0, settled <= bath.deeds.count,
                    bath.deeds.prefix(settled).allSatisfy({ $0.isAtRest(bath.now) })
                else {
                    Issue.record("\(settled) of \(bath.deeds.count) at \(bath.now) s")
                    return
                }
            }
        }
        #expect(marbler.sheets > 150, "\(marbler.sheets)")
        // The buffer has room for 512.
        #expect(most < 500, "\(most)")
    }

    /// Paint that is gone from the list was covered: the page before and after every sheet is the same one.
    /// Going by how much has fallen since took pieces out that had only been left by chance.
    @Test(arguments: [SIMD2<Float>(1920, 1200), SIMD2(3840, 1080)], [false, true])
    func onlyWhatIsCoveredIsForgotten(resolution: SIMD2<Float>, isLoud: Bool) {
        var marbler = Marbler()
        (marbler.u.resolution, marbler.u.drops) = (resolution, 0.6)
        if !isLoud { marbler.u.bands = [Float](repeating: 0, count: 64) }
        marbler.bath.rehearse(resolution)
        marbler.sheetTakes = .infinity
        var gone = 0, changed: [Double] = []
        for _ in 0..<110 {
            marbler.go(4)
            let bath = marbler.bath
            marbler.bath.endSheet()
            let forgotten = bath.deeds.count - marbler.bath.deeds.count
            gone += forgotten
            guard forgotten > 0 else { continue }
            let (one, two) = (Self.page(bath.half, bath.ops), Self.page(bath.half, marbler.bath.ops))
            changed.append(Double(zip(one, two).count { $0 != $1 }) / Double(one.count))
        }
        #expect(gone > 40)
        #expect(changed.max()! < 0.03, "\(changed.max()!)")
        // These sheets are two seconds apart, three times as far as in the app.
        #expect(changed.reduce(0, +) / Double(changed.count) < 0.007)
        // And there is always something on it.
        let page = Self.page(marbler.bath.half, marbler.bath.ops)
        #expect(Self.share(page) { $0 == 0 } < 0.6)
    }

    /// A shaker and nothing else, for five minutes. With 400 of its flecks on the list there was no room for
    /// the stones beneath them, and two thirds of the page were bare.
    @Test func flecksLeaveRoomForTheStones() {
        var marbler = Marbler()
        marbler.u.drops = 0.6
        marbler.u.bands = (0..<64).map { $0 > 40 ? 1 : 0 }
        marbler.hasHats = true
        marbler.bath.rehearse(marbler.u.resolution)
        marbler.wait(300)
        #expect(marbler.many(.flecks) > 900 && marbler.bath.deeds.count < 500)
        #expect(Self.share(Self.page(marbler.bath.half, marbler.bath.ops)) { $0 == 0 } < 0.45)
    }

    /// The first frame has a page that is full, all of it at rest.
    @Test func itBeginsWithAPageThatIsFull() {
        var bath = Bath()
        bath.rehearse(SIMD2(1920, 1200))
        let resting = bath.deeds.prefix { $0.isAtRest(bath.now) }.count
        #expect(resting > bath.deeds.count - 12)
        #expect(Self.share(Self.page(bath.half, bath.ops)) { $0 == 0 } < 0.45)
        #expect(bath.deeds.count { $0.kind == .comb } >= 3)
        let isDue = bath.beginSheet()
        #expect(isDue)
    }

    /// In the app it can open with any of these. The tools get the first, which has to be the same each time.
    @Test func everyOpeningIsAnotherPage() {
        func open(_ opening: Int) -> Bath {
            var bath = Bath(opening: opening)
            bath.rehearse(SIMD2(1920, 1200))
            return bath
        }
        #expect(open(0).ops == open(0).ops && open(0).sets == .zero)
        let openings = MarblingVisualizer.openings.map(open)
        let pages = openings.map { bath in Self.page(bath.half, bath.ops).map(Self.paint) }
        for one in pages.indices {
            #expect(Self.share(Self.page(openings[one].half, openings[one].ops)) { $0 == 0 } < 0.45)
            for other in 0..<one {
                let same = zip(pages[one], pages[other]).count { $0 == $1 }
                #expect(same < 180, "\(one) and \(other): \(same) of 400")
            }
            // And the next one has other paints.
            if one > 0 { #expect(openings[one].sets != openings[one - 1].sets) }
        }
    }

    /// The window is made as wide as two displays, and there is paint in all of it at once.
    @Test func aWiderWindowIsFullAsWell() {
        var marbler = Marbler()
        marbler.u.resolution = SIMD2(1200, 1200)
        marbler.go(64)
        marbler.u.resolution = SIMD2(3840, 1080)
        marbler.go(0.2)
        #expect(Self.share(Self.page(marbler.bath.half, marbler.bath.ops)) { $0 == 0 } < 0.5)
        // Back and forth again nothing has to be added.
        let many = marbler.bath.deeds.count
        marbler.u.resolution = SIMD2(1200, 1200)
        marbler.go(0.2)
        marbler.u.resolution = SIMD2(3840, 1080)
        marbler.go(0.2)
        #expect(marbler.bath.deeds.count == many)
    }

    // MARK: - Paints

    private static func light(_ paint: SIMD4<Float>) -> Float {
        simd_dot(
            SIMD3(paint.x, paint.y, paint.z) * SIMD3(paint.x, paint.y, paint.z), SIMD3(0.2126, 0.7152, 0.0722)
        )
    }

    /// From ink to gold every paint of a set is lighter than the one before, so that they can be told apart
    /// in Mono too, and nothing is white. A cover that is all pale or all black is no reason either.
    @Test func everyPaletteIsASetOfPaints() {
        var waves = (0..<Palettes.own).map { Palettes.wave($0) }
        for four: CoverColors in [
            CoverColors([0.95, 0.94, 0.9], [0.9, 0.9, 0.92], [0.97, 0.95, 0.95], [0.88, 0.9, 0.9]),
            CoverColors([0.02, 0.02, 0.03], [0, 0, 0], [0.05, 0.03, 0.03], [0.02, 0.04, 0.02]),
            CoverColors([0.9, 0.1, 0.1], [0.1, 0.9, 0.2], [0.1, 0.2, 0.9], [0.9, 0.9, 0.1]),
        ] { waves.append(.through(four)) }
        for (index, wave) in ([waves[0]] + waves).enumerated() {
            for paper in 0..<4 {
                let table = MarblingPaints(isOwn: index == 0, palette: wave, paper: paper).table([0, 1, 2])
                #expect(table.count == 1 + Bath.banks * Bath.paints)
                #expect(table.allSatisfy { $0.min() >= 0 && $0.max() <= 1 && Self.light($0) < 0.9 })
                for bank in 0..<Bath.banks {
                    func lightness(_ paint: Bath.Paint) -> Float {
                        Self.light(table[Bath.number(paint, bank)]).squareRoot().squareRoot()
                    }
                    #expect(lightness(.ink) < 0.42 && lightness(.gold) > 0.66)
                    #expect(lightness(.paper) > lightness(.warm) + 0.02)
                    // Our own sets have hues to go by.
                    let least: Float = index == 0 ? 0 : 0.03
                    #expect(lightness(.deep) > lightness(.ink) + 0.03)
                    #expect(lightness(.cool) > lightness(.deep) + least, "\(index) \(bank)")
                    #expect(lightness(.gold) > lightness(.warm) + 0.03)
                }
            }
        }
    }

    /// Whatever lies on something else can be seen there.
    @Test func paintsStandOutFromTheirGround() {
        for paint: Bath.Paint in [.paper, .ink, .deep, .cool, .warm, .gold] {
            #expect(!paint.stands(on: paint))
            #expect(Bath.Paint.paper.stands(on: paint) == (paint != .paper))
        }
        #expect(!Bath.Paint.cool.stands(on: .deep) && !Bath.Paint.deep.stands(on: .ink))
        // The drops of a song, and what lies under the middle of each of them.
        var marbler = Marbler(), seen = Set<SIMD3<Double>>(), grounds: [Bath.Paint: Int] = [:]
        for _ in 0..<200 {
            marbler.go(1)
            for (index, drop) in marbler.bath.deeds.enumerated() where drop.kind == .drop {
                let at = Self.place(drop)
                guard seen.insert(SIMD3(drop.began, Double(at.x), Double(drop.op.c.x))).inserted else {
                    continue
                }
                let ops = marbler.bath.deeds.prefix(index).map { $0.seen(at: .infinity) }
                let ground = Self.paint(Bath.paint(at, ops)), paints = Self.paints(drop)
                grounds[ground, default: 0] += 1
                // The small ones have only one paint to choose from, and a line around it.
                let shows = paints[1] == .warm ? paints[0] : paints[1]
                #expect(shows.stands(on: ground), "\(paints) on \(ground)")
            }
        }
        #expect(grounds.count >= 5 && grounds.values.reduce(0, +) > 500, "\(grounds)")
    }

    /// In the first half second the paint comes out of the paper.
    @Test func atFirstThereIsOnlyPaper() {
        var table = MarblingTable()
        table.follow(
            MarblingPaints(isOwn: true, palette: Palettes.wave(0), paper: 0), sets: [0, 1, 2], 1 / 60)
        #expect(table.shown(0).count == 16 && table.shown(0).allSatisfy { $0 == table.shown(1)[0] })
        #expect(Set(table.shown(1)).count == 16)
    }

    /// `FrameComposer` takes 48 frames from one cover to the next. The four hues that are furthest apart are
    /// other ones in nearly each of them, so all of the page jumped from color to color.
    @Test func thePaintsTurnIntoThoseOfTheNextCoverSlowly() {
        let red = CoverColors([0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
        let blue = CoverColors([0.2, 0.4, 0.9], [0.3, 0.8, 0.9], [0.5, 0.4, 0.9], [0.8, 0.8, 0.9])
        let sets = SIMD3(0, 1, 2)
        func paints(_ t: Float) -> MarblingPaints {
            MarblingPaints(isOwn: false, palette: .through(red.mixed(with: blue, t)), paper: 0)
        }
        func far(_ one: [SIMD4<Float>], _ other: [SIMD4<Float>]) -> Float {
            zip(one, other).map { simd_distance($0, $1) }.max()!
        }
        var table = MarblingTable(), jump: Float = 0, step: Float = 0, way: Float = 0
        table.follow(paints(0), sets: sets, 1 / 60)
        #expect(far(table.shown(1), paints(0).table(sets)) < 1e-5)
        for frame in 1...76 {
            let before = table.shown(1), t = min(Float(frame) / 48, 1)
            table.follow(paints(t), sets: sets, 1 / 60)
            step = max(step, far(before, table.shown(1)))
            if frame == 48 { #expect(step == 0, "The cover is still turning") }
            way += simd_distance(before[4], table.shown(1)[4])
            jump = max(jump, far(paints(t).table(sets), paints(max(t - 1 / 48, 0)).table(sets)))
        }
        // How far it would jump, and how far it goes.
        #expect(jump > 0.2 && step < 0.06, "\(jump) \(step)")
        // Less than half a second after the cover nothing is left of the last one.
        #expect(far(table.shown(1), paints(1).table(sets)) < 1e-5)
        // And straight there, not by way of all the hues in between.
        #expect(way < 1.05 * simd_distance(paints(0).table(sets)[4], table.shown(1)[4]))
        // The paint that falls next has its color from the beginning, and nothing else changes.
        let before = table.shown(1)
        table.follow(paints(1), sets: [0, 3, 2], 1 / 60)
        let after = table.shown(1), new = paints(1).table([0, 3, 2])
        #expect(far(Array(after[6...10]), Array(new[6...10])) < 1e-5 && far(before, after) > 0.05)
        #expect(far(Array(before[0...5] + before[11...]), Array(after[0...5] + after[11...])) < 0.01)
        // Another one that comes before the page has turned finds it as it is.
        for frame in 0..<48 {
            let before = table.shown(1)
            table.follow(paints(frame < 12 ? 0 : 1), sets: [0, 3, 2], 1 / 60)
            #expect(far(before, table.shown(1)) < 0.06)
        }
        #expect(far(table.shown(1), new) < 1e-5)
    }

    @Test func everyPaperIsAnotherOne() {
        let papers = (0..<4).map {
            MarblingPaints(isOwn: true, palette: Palettes.wave(0), paper: $0).table([0, 0, 0])
        }
        for one in 0..<4 {
            for other in 0..<one { #expect(simd_distance(papers[one][0], papers[other][0]) > 0.04) }
        }
        // The paints have a little of it too.
        #expect(papers[0][3] != papers[2][3])
    }
}

/// What the shaders make of it, and the Hits of a shipped app.
@MainActor
@Suite(.takesTurns)
struct MarblingShaderTests {
    /// What Swift writes into a field is what the shader reads out of the one with the same name.
    private static func compare<Value: BitwiseCopyable>(_ value: Value, _ type: String, size: Int) throws {
        #expect(MemoryLayout<Value>.stride == size)
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { index, field in
            let whole = field.1 is SIMD2<Float> ? "float4(f.\(field.0), 0.0, 0.0)" : "float4(f.\(field.0))"
            return "x == \(index) ? \(whole) : "
        }
        let answers = try SharedShader.answers(
            named.joined() + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Marbling.metal", type, [value]))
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
        try Self.compare(MarblingBath.Op(), "MarblingOp", size: 64)
        try Self.compare(MarblingBath.Frame(), "MarblingFrame", size: 32)
    }

    /// Edges are as wide as a pixel only if every tool knows how much it stretches one. So what each says
    /// about that has to be what becomes of two places that lie close to each other.
    @Test func everyToolKnowsHowMuchItStretchesAPixel() throws {
        // One of each, all halfway through the picture.
        var bath = MarblingBath(), ops: [MarblingBath.Op] = [], u = MarblingBath.Moment()
        var seen = Set<String>()
        for step in 0..<(6 * 64 * 5) {
            u.dt = 0.1
            u.beats = Double(step) / 5
            u.isBeat = step % 5 == 0
            u.beatInBar = step / 5 % 4
            u.section = step / 5 / 64
            u.sinceDrop = step / 5 % 32 == 20 ? 0 : Float(SongMoment.farAway)
            bath.advance(u)
            for op in bath.ops where op.a.w >= MarblingBath.Kind.comb.rawValue && step % 20 == 12 {
                if seen.insert("\(op.a.w) \(op.b.x) \(op.d.x) \(op.c.x)").inserted { ops.append(op) }
            }
        }
        #expect(ops.count >= 12, "\(ops.count)")
        // None of them right at a tine, where the paint has a kink.
        let places: [Float] = [-0.8317, -0.4153, -0.0731, 0.2239, 0.5791, 0.9173]
        func trail(_ right: String, _ up: String) -> String {
            "marblingUndo(MarblingTrail{float2(x + \(right), 0.63 * x + 0.11 + \(up)), float2(0.001, 0.0), float2(0.0, 0.001)}, f, int(f.a.w))"
        }
        for op in ops {
            let file = SharedShader.File("Marbling.metal", "MarblingOp", [op])
            let questions = places.map { (VizUniforms(), $0) }
            let says = try SharedShader.answers(
                "float4(\(trail("0.0", "0.0")).dx, \(trail("0.0", "0.0")).dy)", questions, in: file)
            let does = try SharedShader.answers(
                "float4(\(trail("0.0005", "0.0")).p - \(trail("-0.0005", "0.0")).p, "
                    + "\(trail("0.0", "0.0005")).p - \(trail("0.0", "-0.0005")).p)", questions, in: file)
            for (one, two) in zip(says, does) {
                #expect(simd_distance(one, two) < 0.06 * simd_length(two) + 1e-5, "\(op): \(one) \(two)")
            }
        }
    }

    /// Paint isn't lost: a drop pushes as much aside as it brings along.
    @Test func aDropPushesAsideAsMuchAsItCovers() throws {
        var op = MarblingBath.Op()
        op.a = SIMD4(0.2, -0.1, 0.3, 0)
        let trail = "MarblingTrail{float2(0.2 + x, -0.1), float2(0.001, 0.0), float2(0.0, 0.001)}"
        let pulled = "marblingPull(\(trail), marblingSpot(\(trail).p, f.a.xy, f.a.z))"
        let answers = try SharedShader.answers(
            "float4(\(pulled).p - f.a.xy, determinant(float2x2(\(pulled).dx, \(pulled).dy)) * 1e6, 0.0)",
            [0.32, 0.5, 1, 2].map { (VizUniforms(), $0) },
            in: SharedShader.File("Marbling.metal", "MarblingOp", [op]))
        for (at, answer) in zip([0.32, 0.5, 1, 2] as [Float], answers) {
            #expect(abs(answer.x * answer.x - (at * at - 0.09)) < 1e-4 && abs(answer.y) < 1e-5)
            #expect(abs(answer.z - 1) < 0.01, "\(answer)")
        }
    }

    /// Only one pixel in sixteen goes down the list. For the others it has to come to the same place on the
    /// sheet as if they had gone themselves, or edges have steps wherever the paint moves.
    @Test(arguments: [0.5, 1.9, 3.7, 7.1]) func theNetSaysWhereEachPixelWouldEndUp(after time: Double) throws
    {
        var bath = MarblingBath(), u = MarblingBath.Moment()
        u.resolution = SIMD2(1920, 1200)
        bath.rehearse(u.resolution)
        while !bath.beginSheet() { bath.advance(MarblingBath.Moment(dt: 0.1)) }
        bath.endSheet()
        for step in 0..<Int(time * 60) {
            u.beats = Double(step) / 28
            u.isBeat = step % 28 == 0
            u.beat = u.isBeat ? 1 : 0
            u.beatInBar = step / 28 % 4
            u.isHat = step % 14 == 7
            bath.advance(u)
            // As long as a sheet takes.
            if step % 42 == 41 {
                bath.endSheet()
                _ = bath.beginSheet()
            }
        }
        var frame = MarblingBath.Frame()
        (frame.page, frame.covers) = (bath.half, bath.half + 0.26)
        let live = bath.ops.suffix(from: bath.inSheet)
        frame.count = Float(live.count)
        #expect(live.count > 3)
        // There is room for one kind of struct, so the frame is written into an op before the others.
        var list = [MarblingBath.Op()] + live
        list.withUnsafeMutableBytes { $0.storeBytes(of: frame, as: MarblingBath.Frame.self) }
        let at = "(float2(480.0, 300.0) * fract(float2(0.7548777, 0.5698403) * x))"
        func knot(_ at: String) -> String {
            "marblingKnot(\(at), float2(1920.0, 1200.0), *(constant MarblingFrame*)structs, structs + 1, "
                + "float2(2232.0, 1512.0))"
        }
        let four = ["float2(0.0, 0.0)", "float2(1.0, 0.0)", "float2(0.0, 1.0)", "float2(1.0, 1.0)"]
            .map { knot("floor(\(at)) + \($0)") }.joined(separator: ", ")
        // The place of a pixel by the four knots around it, and by itself as if it were one.
        let answers = try SharedShader.answers(
            "float4(marblingBetween(\(four), fract(\(at))).p, as_type<float2>(\(knot(at)).xy))",
            (1...4000).map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Marbling.metal", "MarblingOp", list))
        var alone = 0, off: [Float] = []
        for answer in answers {
            if answer.x <= -1000 { alone += 1 }
            if answer.x <= -1000 || answer.z <= -1000 { continue }
            off.append(simd_distance(SIMD2(answer.x, answer.y), SIMD2(answer.z, answer.w)))
        }
        off.sort()
        #expect(alone < 1600, "\(alone)")
        #expect(off[off.count * 99 / 100] < 0.25 && off.last! < 1, "\(off.suffix(10))")
    }

    /// Swift goes down the list as well, to find out what a stone falls on and what nobody can see any more.
    /// If it didn't come to the same places as the shaders, paint would disappear from the picture.
    @Test func swiftFindsTheSamePaintAsTheShaders() throws {
        var bath = MarblingBath(), u = MarblingBath.Moment(), agree = 0, all = 0, kinds = Set<Float>()
        for step in 0..<(5 * 280) {
            u.dt = 0.1
            u.beats = Double(step) / 5
            u.isBeat = step % 5 == 0
            u.beatInBar = step / 5 % 4
            u.section = step / 5 / 40
            u.sinceDrop = step / 5 % 32 == 20 ? 0 : Float(SongMoment.farAway)
            bath.advance(u)
            if bath.beginSheet() { bath.endSheet() }
            guard step % 141 == 140 else { continue }
            let ops = bath.ops.filter { $0.a.w != MarblingBath.Kind.flecks.rawValue }
            kinds.formUnion(ops.map(\.a.w))
            let places = (1...600).map { Float($0) }
            let at = "(fract(float2(0.7548777, 0.5698403) * x) * 2.0 - 1.0) * float2(1.6, 1.0)"
            let answers = try SharedShader.answers(
                "float4(\(at), float(marblingPaint(\(at), structs, \(ops.count - 1))), 0.0)",
                places.map { (VizUniforms(), $0) },
                in: SharedShader.File("Marbling.metal", "MarblingOp", ops))
            agree += answers.count { MarblingBath.paint(SIMD2($0.x, $0.y), ops) == Int($0.z) }
            all += answers.count
        }
        #expect(kinds.count == 4, "\(kinds)")
        // Right at an edge the last digit decides.
        #expect(Double(agree) / Double(all) > 0.995, "\(agree) of \(all)")
    }

    /// Swift says which cells of a whisk have a fleck, by where it would lie. So both have to look for it in
    /// the same place.
    @Test func swiftFindsTheFlecksWhereTheShadersDo() throws {
        var op = MarblingBath.Op()
        op.a = SIMD4(0.31, -0.22, 0.7, MarblingBath.Kind.flecks.rawValue)
        op.b = SIMD4(0.115, 0.52, 0.8, 0)
        op.c = SIMD4(cos(0.7), sin(0.7), Float(0b1011_0110_1111_0101_1010_0111), Float(0xA5F00F))
        op.d = SIMD4(0, Float(0xFFFFFF), 3217, Float(0b1_0110_1011))
        let flecks = (0..<81).map { MarblingBath.fleck($0, op) }, there = Set(MarblingBathTests.cells(op))
        // The places to ask for come along as ops.
        let places = flecks.map { MarblingBath.Op(a: SIMD4($0.at.x, $0.at.y, 0, 0)) }
        let spot = "marblingFleck(structs[1 + int(x)].a.xy, structs[0])"
        let answers = try SharedShader.answers(
            "float4(\(spot).away, \(spot).r, 0.0)", (0..<81).map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Marbling.metal", "MarblingOp", [op] + places))
        #expect((40...60).contains(there.count))
        for (cell, answer) in answers.enumerated() {
            #expect(simd_length(SIMD2(answer.x, answer.y)) < 1e-4)
            #expect(abs(answer.z - (there.contains(cell) ? 0.7 * flecks[cell].radius : 0)) < 1e-5, "\(cell)")
        }
    }

    /// What the shaders say about places on a sheet that they have drawn of these ops: which paint is there,
    /// by all of the list and by the sheet, and how many texels have a close-up. A pixel is `size` texels
    /// large.
    private static func sheet(
        of ops: [MarblingBath.Op], at places: [SIMD2<Float>], size: Float
    ) throws -> (list: [Float], sheet: [Float], closeUps: Int) {
        let context = try #require(MetalRenderContext.shared), device = context.device
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers")
        func file(_ name: String) throws -> String {
            try String(contentsOf: folder.appending(path: name), encoding: .utf8)
                .replacing("#pragma once", with: "")
        }
        // The number of a paint is its color here.
        let source =
            try file("Marbling.metal")
            .replacing("#include \"Shared.h\"", with: file("Shared.h"))
            .replacing("#include \"MildRed.h\"", with: file("MildRed.h"))
                + """

                kernel void ask(constant float2* places [[buffer(0)]], constant MarblingOp* ops [[buffer(1)]],
                                constant float4* paints [[buffer(2)]], device const uint2* closeUps [[buffer(3)]],
                                constant float2& pixel [[buffer(4)]], device float2* answers [[buffer(5)]],
                                texture2d<uint> sheet [[texture(0)]], uint i [[thread_position_in_grid]]) {
                    float2 size = float2(sheet.get_width(), sheet.get_height());
                    MarblingTrail t = {(places[i] + 1.0) * 0.5 * size, float2(pixel.x, 0.0), float2(0.0, pixel.x)};
                    answers[i] = float2(marblingPaint(places[i], ops, int(pixel.y)),
                                        marblingSheet(sheet, closeUps, paints, t).x);
                }
                """
        let library = try device.makeLibrary(source: source, options: nil)
        func pipeline(_ name: String) throws -> any MTLComputePipelineState {
            try device.makeComputePipelineState(function: #require(library.makeFunction(name: name)))
        }
        func buffer<Value>(_ values: [Value]) throws -> any MTLBuffer {
            try #require(
                values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        }
        let (width, height) = (1024, 1024)
        let kind = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Uint, width: width, height: height, mipmapped: false)
        kind.usage = [.shaderRead, .shaderWrite]
        let sheet = try #require(device.makeTexture(descriptor: kind))
        let list = try buffer(ops), closeUps = try #require(device.makeBuffer(length: 8 << 20))
        let taken = try buffer([UInt32(0)]), answers = try buffer(places)
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(try pipeline("marblingSheetKernel"))
        encoder.setTexture(sheet, index: 0)
        encoder.setBytes(of: MarblingBath.Frame(live: Float(ops.count)), index: 0)
        encoder.setBuffer(list, offset: 0, index: 1)
        encoder.setBytes(of: SIMD2<Float>(1, 1), index: 3)
        encoder.setBuffer(closeUps, offset: 0, index: 4)
        encoder.setBuffer(taken, offset: 0, index: 5)
        for (index, length) in [256 * 96, 256 * 8, 256 * 2].enumerated() {
            encoder.setThreadgroupMemoryLength(length, index: index)
        }
        // In strips that aren't as high as a threadgroup, as in the app.
        for row in stride(from: 0, to: height, by: 27) {
            encoder.setBytes(of: UInt32(row), index: 2)
            encoder.dispatchThreads(
                MTLSize(width: width, height: min(27, height - row), depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }
        encoder.setComputePipelineState(try pipeline("ask"))
        encoder.setBuffer(try buffer(places), offset: 0, index: 0)
        encoder.setBuffer(
            try buffer((0..<16).map { SIMD4<Float>(repeating: Float($0)) }), offset: 0, index: 2)
        encoder.setBuffer(closeUps, offset: 0, index: 3)
        encoder.setBytes(of: SIMD2(size, Float(ops.count - 1)), index: 4)
        encoder.setBuffer(answers, offset: 0, index: 5)
        encoder.dispatchThreads(
            MTLSize(width: places.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        let pairs = UnsafeBufferPointer(
            start: answers.contents().bindMemory(to: SIMD2<Float>.self, capacity: places.count),
            count: places.count)
        return (
            pairs.map(\.x), pairs.map(\.y), Int(taken.contents().load(as: UInt32.self))
        )
    }

    /// Texels only know where the edges near them are. A fifth of one to each side of an edge the paint has
    /// to be all of the one and all of the other, in whichever direction the edge runs.
    @Test func edgesAreWhereTheyShouldBe() throws {
        var op = MarblingBath.Op()
        op.a = SIMD4(0.1, -0.05, 0.6, 0)
        (op.b, op.c) = (SIMD4(0.9, 0, 0, 0), SIMD4(3, 9, 0, 0))
        let texel: Float = 2.0 / 1024
        let places = (0..<400).flatMap { step -> [SIMD2<Float>] in
            let angle = Float(step) * 0.0157
            return [0.6 - 0.2 * texel, 0.6 + 0.2 * texel, 0.54 - 0.2 * texel, 0.54 + 0.2 * texel].map {
                SIMD2(0.1, -0.05) + $0 * SIMD2(cos(angle), sin(angle))
            }
        }
        let answers = try Self.sheet(of: [op], at: places, size: 0.2)
        #expect(answers.closeUps == 0)
        for (index, paint) in answers.sheet.enumerated() {
            #expect(abs(paint - [3, 0, 9, 3][index % 4]) < 0.05, "\(paint) at \(places[index])")
        }
    }

    /// The same for a page after 40 seconds, with threads on it that are thinner than a texel. Those need
    /// close-ups, and only a few texels do.
    @Test func theSheetSaysWhatTheListSays() throws {
        var bath = MarblingBath(), u = MarblingBath.Moment()
        u.resolution = SIMD2(1000, 1000)
        for step in 0..<(5 * 80) {
            u.dt = 0.1
            u.beats = Double(step) / 5
            u.isBeat = step % 5 == 0
            u.isHat = step % 5 == 3
            u.beatInBar = step / 5 % 4
            bath.advance(u)
            if bath.beginSheet() { bath.endSheet() }
        }
        let places = (1...6000).map { index in
            let step = SIMD2<Double>(0.7548777, 0.5698403) * Double(index)
            return SIMD2<Float>(step - step.rounded(.down)) * 1.96 - 0.98
        }
        let ops = bath.ops
        #expect(ops.count > 100)
        let answers = try Self.sheet(of: ops, at: places, size: 0.05)
        let off = zip(answers.list, answers.sheet).count { abs($0 - $1) > 0.5 }
        #expect(off < places.count / 40, "\(off) of \(places.count)")
        #expect((2000...100_000).contains(answers.closeUps), "\(answers.closeUps)")
    }

    /// The uniforms of a frame with a beat on it.
    fileprivate static func uniforms(_ change: (inout VizUniforms) -> Void) -> VizUniforms {
        var u = VizUniforms()
        (u.resolution, u.dt, u.bpm, u.beatsPerBar) = (SIMD2(1920, 1200), 1 / 60, 120, 4)
        (u.energy, u.clockConfidence, u.speed, u.sensitivity) = (0.7, 1, 1, 1)
        (u.sinceDrop, u.toDrop, u.p0, u.p1) = (1000, 1000, 1, 1)
        change(&u)
        return u
    }

    /// Each number is another one here, so nobody can take one of them for the next.
    @Test func theBathGetsWhatTheMusicSays() {
        var u = Self.uniforms {
            ($0.resolution, $0.dt, $0.beat, $0.beatPhase) = (SIMD2(1234, 567), 0.011, 0.31, 0.32)
            ($0.beatInBar, $0.beatsPerBar, $0.bar, $0.section) = (2, 5, 17, 3)
            ($0.bpm, $0.energy, $0.build, $0.sinceDrop, $0.toDrop) = (133, 0.33, 0.34, 35, 36)
            ($0.speed, $0.p0, $0.p1, $0.sensitivity, $0.clockConfidence) = (1.37, 1.38, 1.39, 0.5, 0)
        }
        var expected = MarblingBath.Moment()
        (expected.resolution, expected.dt, expected.beat, expected.beatPhase) = (
            u.resolution, 0.011, 0.31, 0.32
        )
        (expected.beatInBar, expected.beatsPerBar, expected.bar, expected.section) = (2, 5, 17, 3)
        (expected.bpm, expected.energy, expected.build) = (133, 0.33, 0.34)
        (expected.sinceDrop, expected.toDrop, expected.beats) = (35, 36, 41.5)
        (expected.speed, expected.drops, expected.comb) = (1.37, 1.38, 1.39)
        (expected.bands, expected.hasClock) = ([0.125, 0.25], false)
        func moment() -> MarblingBath.Moment {
            MarblingVisualizer.moment(u, bands: [0.25, 0.5], beats: 41.5)
        }
        #expect(moment() == expected)
        let flags: [(WritableKeyPath<VizUniforms, Float>, WritableKeyPath<MarblingBath.Moment, Bool>)] = [
            (\.beatHit, \.isBeat), (\.trebleHit, \.isHat), (\.clockConfidence, \.hasClock),
            (\.reduceMotion, \.isCalm), (\.riseHit, \.isRise), (\.hadRise, \.hadRise),
        ]
        for (one, other) in flags {
            (u[keyPath: one], expected[keyPath: other]) = (1, true)
            #expect(moment() == expected)
            (u[keyPath: one], expected[keyPath: other]) = (0, false)
        }
    }

    /// An Option that nobody reads looks like one that does very little.
    @Test func everyOptionReachesTheBath() {
        func deeds(_ change: (inout VizUniforms) -> Void) -> [MarblingBath.Deed] {
            var bath = MarblingBath(), all: [MarblingBath.Deed] = []
            for frame in 1..<(30 * 32) {
                let u = Self.uniforms {
                    let beats = Double(frame) / 30
                    ($0.beatHit, $0.beat) = frame % 30 == 0 ? (1, 1) : (0, 0)
                    ($0.beatInBar, $0.trebleHit) = (Float(Int(beats) % 4), frame % 30 == 15 ? 1 : 0)
                    change(&$0)
                }
                bath.advance(
                    MarblingVisualizer.moment(
                        u, bands: [Float](repeating: 0.4, count: 64), beats: Double(frame) / 30
                    ))
                all += bath.deeds.filter { $0.began > bath.now - 0.016 }
            }
            return all
        }
        func area(_ change: @escaping (inout VizUniforms) -> Void) -> Float {
            deeds(change).reduce(0) { $0 + $1.area }
        }
        func pull(_ comb: Float) -> Float {
            deeds { $0.p1 = comb }.filter { $0.kind == .comb }.map { abs($0.op.b.y) }.max()!
        }
        // Hundredths of a second until a drop is nearly as large as it gets.
        func opens(_ speed: Float) -> Int {
            let drop = deeds { $0.speed = speed }.first { $0.kind == .drop }!
            return (0..<300).first { drop.gone(drop.began + 0.01 * Double($0)) > 0.8 }!
        }
        #expect(area { $0.p0 = 0.6 } < 0.5 * area { $0.p0 = 1 })
        #expect(area { $0.p0 = 1.5 } > 1.2 * area { $0.p0 = 1 })
        #expect(pull(0) == 0 && abs(pull(1.6) / pull(1) - 1.6) < 0.01)
        #expect(abs(opens(0.5) - 2 * opens(1)) < 8 && abs(2 * opens(2) - opens(1)) < 8)
        #expect(area { $0.sensitivity = 0.2 } < 0.8 * area { $0.sensitivity = 1 })
        #expect(area { $0.sensitivity = 3 } > 1.2 * area { $0.sensitivity = 1 })
    }

    /// The visualizer, and a canvas that can be looked at.
    private struct Easel {
        let visualizer: MarblingVisualizer
        private let context: MetalRenderContext
        private let music: MusicTextures
        private var frames = 0

        init(_ width: Int, _ height: Int) throws {
            context = try #require(MetalRenderContext.shared)
            music = try MusicTextures(device: context.device)
            let pipelines = try MarblingVisualizer.Pipelines(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer = try #require(
                try pipelines.prepare(device: context.device, width: width, height: height)
                    as? MarblingVisualizer)
        }

        /// The next frame, with a beat every half a second: red, green and blue from the upper left on.
        mutating func draw(
            _ width: Int, _ height: Int, _ change: (inout VizUniforms) -> Void = { _ in }
        ) throws -> [SIMD3<Float>] {
            let kind = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            (kind.usage, kind.storageMode) = (.renderTarget, .shared)
            let canvas = try #require(context.device.makeTexture(descriptor: kind))
            let commands = try #require(context.queue.makeCommandBuffer())
            frames += 1
            let u = MarblingShaderTests.uniforms {
                $0.resolution = SIMD2(Float(width), Float(height))
                ($0.intro, $0.palette) = (1, Float(Palettes.own))
                if frames % 30 == 0 { ($0.beatHit, $0.beat, $0.beatInBar) = (1, 1, Float(frames / 30 % 4)) }
                change(&$0)
            }
            var snapshot = AudioSnapshot()
            snapshot.bands = [Float](repeating: 0.5, count: 64)
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: u, snapshot: snapshot,
                    music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            var bytes = [SIMD4<UInt8>](repeating: .zero, count: width * height)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return bytes.map { SIMD3(Float($0.z), Float($0.y), Float($0.x)) / 255 }
        }

        /// How much of the last frame has the paint that the list of the bath says, in the middle and in the
        /// outermost twentieth of the page.
        func agrees(_ picture: [SIMD3<Float>], _ width: Int, _ height: Int) -> (middle: Double, edge: Double)
        {
            let bath = visualizer.bath, ops = bath.ops, table = visualizer.table.shown(1)
            let drift = Float(bath.drift)
            var agree = SIMD2<Double>.zero, all = SIMD2<Double>.zero
            for step in 1...1600 {
                let place = SIMD2(0.7548777, 0.5698403) * Double(step)
                let x = Int((place.x - place.x.rounded(.down)) * Double(width))
                let y = Int((place.y - place.y.rounded(.down)) * Double(height))
                let uv = SIMD2((Float(x) + 0.5) / Float(width), 1 - (Float(y) + 0.5) / Float(height))
                // `marblingBegins`
                var at = (uv * 2 - 1) * bath.half
                at +=
                    (0.012 + 0.012 * bath.sway)
                    * SIMD2(
                        sin(1.7 * at.y + drift) + sin(2.9 * at.x - 1.3 * drift + 1),
                        sin(1.9 * at.x + 1.1 * drift + 2) + sin(2.7 * at.y + 0.8 * drift + 4))
                // Pixels with an edge in them are neither the one nor the other.
                let pixel = 2 * bath.half.x / Float(width), number = MarblingBath.paint(at, ops)
                let around = [SIMD2(pixel, 0), SIMD2(-pixel, 0), SIMD2(0, pixel), SIMD2(0, -pixel)]
                guard around.allSatisfy({ MarblingBath.paint(at + $0, ops) == number }) else { continue }
                let paint = table[number]
                let away = simd_length_squared(uv - 0.5)
                let light = SIMD3(paint.x, paint.y, paint.z) * SIMD3(paint.x, paint.y, paint.z)
                let color = light * (1 - 0.2 * away)
                let encoded = SIMD3<Float>((0..<3).map { 1.055 * pow(color[$0], 1 / 2.4) - 0.055 })
                let part = simd_reduce_max(simd_abs(uv * 2 - 1)) > 0.95 ? 1 : 0
                all[part] += 1
                agree[part] += simd_distance(encoded, picture[y * width + x]) < 0.09 ? 1 : 0
            }
            return (agree.x / all.x, agree.y / all.y)
        }
    }

    /// The whole way from the list to the canvas, by the sheet, its close-ups, the net and the table. Also at
    /// the edge, where combs pull paint in from beyond the page, and in a window that has just been made
    /// twice as wide. That one gets another sheet within a fifth of a second, because until then every pixel
    /// beyond the old one goes down the whole list.
    @Test(arguments: [false, true]) func thePictureShowsWhatIsOnTheList(isDrawing: Bool) throws {
        var easel = try Easel(600, 400), picture: [SIMD3<Float>] = []
        func check(_ width: Int, _ height: Int, _ what: String) {
            let share = easel.agrees(picture, width, height)
            #expect(share.middle > 0.96 && share.edge > 0.96, "\(what): \(share)")
        }
        for _ in 0..<100 { picture = try easel.draw(600, 400) { $0.p2 = 0 } }
        check(600, 400, "as usual")
        #expect(!easel.visualizer.isOutgrown)
        // Whether another sheet is under way or not.
        for _ in 0..<400 where (easel.visualizer.bath.inNext != nil) != isDrawing {
            picture = try easel.draw(600, 400) { ($0.beatHit, $0.beat, $0.sensitivity) = (0, 0, 0) }
        }
        #expect((easel.visualizer.bath.inNext != nil) == isDrawing)
        picture = try easel.draw(1000, 300) { $0.p2 = 0 }
        check(1000, 300, "right after it")
        var frames = 1
        while easel.visualizer.isOutgrown, frames < 100 {
            picture = try easel.draw(1000, 300) { $0.p2 = 0 }
            frames += 1
        }
        #expect((3...12).contains(frames), "\(frames)")
        check(1000, 300, "with another sheet")
        for _ in 0..<60 { picture = try easel.draw(1000, 300) { $0.p2 = 0 } }
        check(1000, 300, "a second later")
    }

    /// Somebody drags the corner of the window. Each frame wants a larger sheet then, and gets one that is
    /// large enough for a while.
    @Test func theSheetKeepsUpWithAWindowThatGrows() throws {
        var easel = try Easel(400, 300), most: Float = 0
        for frame in 0..<60 {
            _ = try easel.draw(400 + 16 * frame, 300)
            most = max(most, easel.visualizer.bath.half.x - easel.visualizer.covered.x)
        }
        // Out of a page that has grown by 3.1.
        #expect(most > 0.1 && most < 1.2, "\(most)")
    }

    /// Grain is the only Option that the shader reads by itself.
    @Test func grainIsOnThePaper() throws {
        // How much each pixel differs from the next, where both are paper or the same paint: nine tenths of
        // them. Without any grain it is the dither.
        func roughness(_ grain: Float) throws -> Float {
            var easel = try Easel(600, 600)
            let picture = try easel.draw(600, 600) { $0.p2 = grain }
            let steps = zip(picture, picture.dropFirst()).map { abs($0.y - $1.y) }.sorted()
            return steps.prefix(600 * 540).reduce(0, +) / (600 * 540) * 255
        }
        let (none, usual, most) = try (roughness(0), roughness(1), roughness(2.5))
        #expect(usual > none + 0.3 && most > usual + 0.8, "\(none) \(usual) \(most)")
    }

    /// The Option is a number, and the table takes the paper with that number.
    @Test func thePaperIsTheOneThatWasChosen() throws {
        let colors = try (0..<4).map { paper in
            var easel = try Easel(300, 300)
            _ = try easel.draw(300, 300) { $0.p3 = Float(paper) }
            return easel.visualizer.table.shown(1)
        }
        for (paper, table) in colors.enumerated() {
            let paints = MarblingPaints(isOwn: true, palette: Palettes.wave(0), paper: paper)
            #expect(zip(table, paints.table([0, 0, 0])).allSatisfy { simd_distance($0, $1) < 1e-5 })
        }
        // And one sees it.
        var (cream, blue) = (try Easel(300, 300), try Easel(300, 300))
        func light(_ picture: [SIMD3<Float>]) -> SIMD3<Float> { picture.reduce(.zero, +) / 90_000 }
        let one = light(try cream.draw(300, 300)), other = light(try blue.draw(300, 300) { $0.p3 = 2 })
        #expect(one.x - other.x > 0.05 && one.z - other.z < one.x - other.x - 0.05, "\(one) \(other)")
    }

    /// A slow song with the clock on, by way of everything that is between the song and the bath. The
    /// MusicTextures have beats of their own, and those must not count as well.
    @Test(arguments: [50.0, 60]) func aSlowSongHasOneStrikePerBeat(tempo: Double) throws {
        var bath = MarblingBath(), composer = FrameComposer(), falls = Set<Double>()
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        for frame in 0..<(30 * 60) {
            let time = Double(frame) / 60, beats = time * tempo / 60, beat = beats.rounded(.down)
            var moment = SongMoment()
            (moment.beats, moment.beatInBar, moment.bar) = (beats, Int(beat) % 4, Int(beat) / 4)
            (moment.period, moment.confidence, moment.hasGrid) = (60 / tempo, 1, true)
            (moment.pulses, moment.sincePulse) = (Int(beat) + 1, (beats - beat) * 60 / tempo)
            (moment.strength, moment.pulseStrength, moment.energy) = (1, 1, 0.7)
            var snapshot = AudioSnapshot()
            snapshot.bands = [Float](repeating: 0.5, count: 64)
            composer.advance(
                snapshot: snapshot, moment: moment, time: Float(time), dt: 1 / 60, reduceMotion: false,
                music: music)
            let u = composer.uniforms(
                tuning: .defaults(for: MarblingVisualizer.descriptor),
                descriptor: MarblingVisualizer.descriptor, resolution: SIMD2(1920, 1200), sinceBuild: 1)
            bath.advance(
                MarblingVisualizer.moment(u, bands: snapshot.bands, beats: music.beats))
            for deed in bath.deeds where deed.kind == .drop { falls.insert(deed.began) }
        }
        #expect(abs(falls.count - Int(30 * tempo / 60)) <= 1, "\(falls.count)")
        let combs = bath.deeds.filter { $0.kind == .comb && $0.isLast }
        #expect(!combs.isEmpty && combs.allSatisfy { $0.to >= $0.op.d.w })
    }

    /// The Hits don't come as evenly as beats do, and the Count only gets to its next beat some frames after
    /// one. A comb is through before the next one comes, or it would stop in the middle of the page.
    @Test(arguments: [[0.5], [0.33, 0.83, 0.5], [0.31, 0.31, 1.4]])
    func byTheHitsEveryCombGetsThrough(gaps: [Double]) throws {
        var bath = MarblingBath(), composer = FrameComposer(), follower = SongFollower()
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var hit = 0.0, next = 0, combs = Set<Float>()
        for step in 0..<(60 * 60) {
            let time = Double(step) / 60
            if time >= hit + gaps[next % gaps.count] {
                (hit, next) = (hit + gaps[next % gaps.count], next + 1)
            }
            var snapshot = AudioSnapshot()
            snapshot.bands = [Float](repeating: 0.5, count: 64)
            snapshot.beat = Float(exp(-8 * (time - hit)))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            composer.advance(
                snapshot: snapshot, moment: follower.moment, time: Float(time), dt: 1 / 60,
                reduceMotion: false,
                music: music)
            let u = composer.uniforms(
                tuning: .defaults(for: MarblingVisualizer.descriptor),
                descriptor: MarblingVisualizer.descriptor, resolution: SIMD2(1920, 1200), sinceBuild: 1)
            #expect(u.clockConfidence == 0)
            bath.advance(
                MarblingVisualizer.moment(u, bands: snapshot.bands, beats: music.beats))
            for deed in bath.deeds where deed.kind == .comb && deed.isLast {
                combs.insert(deed.op.b.x)
                #expect(deed.to >= deed.op.d.w)
            }
        }
        #expect(combs.count >= 2)
    }

    /// Nobody listens for the beat, as in a shipped app with system audio, and there is a kick now and then,
    /// or nothing at all. The Count waits for each of them, and the bath doesn't: the picture must not stand
    /// still for a third of a second. But a kick every one and a half seconds is a beat as well, and all of
    /// the paint is for it.
    @Test(arguments: [0, 0.5, 1, 1.1, 1.2, 1.3, 1.4, 1.5, 1.8], [false, true])
    func itGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) throws {
        var bath = MarblingBath(), composer = FrameComposer(), follower = SongFollower()
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        bath.rehearse(SIMD2(1920, 1200))
        let begin = bath.now
        var waits = 0, count = 0.0, spread: [Float] = [], onKicks: Float = 0, other: Float = 0
        for step in 0..<(24 * 60) {
            let time = Double(step) / 60, before = bath.now
            var snapshot = AudioSnapshot()
            if distance > 0 {
                snapshot.beat = Float(exp(-8 * time.truncatingRemainder(dividingBy: distance)))
                snapshot.bands = [Float](repeating: 0.4, count: 64)
            }
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            composer.advance(
                snapshot: snapshot, moment: follower.moment, time: Float(time), dt: 1 / 60,
                reduceMotion: isCalm, music: music)
            let u = composer.uniforms(
                tuning: .defaults(for: MarblingVisualizer.descriptor),
                descriptor: MarblingVisualizer.descriptor, resolution: SIMD2(1920, 1200), sinceBuild: 1)
            bath.advance(
                MarblingVisualizer.moment(u, bands: snapshot.bands, beats: music.beats))
            if bath.beginSheet() { bath.endSheet() }
            if time > 4 {
                waits += follower.moment.beats == count ? 1 : 0
                let drops = bath.deeds.filter { $0.kind == .drop }
                // How much of the page they have covered since the last frame.
                spread.append(drops.reduce(0) { $0 + $1.area * ($1.gone(bath.now) - $1.gone(before)) })
                for drop in drops where drop.began > before {
                    let since = (drop.began - begin).truncatingRemainder(dividingBy: max(distance, 0.01))
                    if distance > 0, since < 0.1 { onKicks += drop.area } else { other += drop.area }
                }
            }
            count = follower.moment.beats
        }
        #expect(distance < 0.6 || waits > 60)
        let third = spread.indices.dropLast(20).map { spread[$0..<($0 + 20)].reduce(0, +) }
        #expect(third.min()! > (isCalm ? 0.0001 : 0.0005), "\(third.min()!) of the page")
        #expect(distance == 0 ? other > 0.1 : other < 0.05 * onKicks, "\(onKicks) \(other)")
    }
}
