import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for where the flock of Murmuration is drawn to, and for the falcon. Whether the birds follow is for
/// `StarlingsTests` to say.
@MainActor @Suite(.takesTurns)
struct StarlingFlightTests {

    // MARK: - Where the flock goes

    /// Over a minute of music that changes all the time, with two Drops, in windows of any shape. The flock never has
    /// a reason to leave the picture. Whether the birds do is for `noBirdLeavesThePicture` to say.
    ///
    /// And its middle comes no farther in a step than a bird flies. To the coil before a Drop it may be a whole
    /// picture, and back to its way after it as well, and whoever is left behind there is dust.
    @Test(arguments: [Float(0.5), 1, 1.6, 2.4, 3.56])
    func itsPlacesAreInThePictureAndInReach(_ aspect: Float) {
        var evening = StarlingEvening()
        evening.resolution = SIMD2(1200 * aspect, 1200)
        evening.speed = 2
        let walls = StarlingFlight.walls(aspect: aspect)
        #expect(walls.x < aspect / 2 && walls.y > 0 && walls.z < 0.78)
        var most = SIMD3<Float>(repeating: -.infinity)
        var (last, fastest) = (SIMD3<Float>?.none, Float(0))
        for frame in 0..<(70 * 64) {
            evening.change(at: Float(frame) / 64)
            evening.go()
            for anchor in evening.flight.rope {
                for side in [Float(-1), 0, 1] {
                    let seen = StarlingFlight.seen(anchor.at.xyz + side * anchor.across.xyz)
                    most = simd_max(most, SIMD3(abs(seen.x) - walls.x, seen.y - walls.z, walls.y - seen.y))
                }
            }
            for (step, rope) in zip(evening.flight.steps, evening.flight.ropes) {
                let middle = StarlingEvening.middle(rope[...])
                if let last {
                    fastest = max(fastest, simd_distance(middle, last) / (step.fastest * step.time))
                }
                last = middle
            }
        }
        #expect(evening.partings.count == 2)
        #expect(most.max() < 0, "\(most)")
        #expect(fastest < 1.01 && fastest > 0.9, "\(fastest)")
    }

    /// A wide window has more sky, and the birds aren't any faster. A flock that is led through all of it in the same
    /// time falls behind, and then there is dust where it should be, and the falcon hunts where nobody is.
    @Test func itIsNoFasterInAWideWindow() {
        func way(_ aspect: Float) -> Float {
            var evening = StarlingEvening()
            evening.resolution = SIMD2(1200 * aspect, 1200)
            var (sum, last) = (Float(0), SIMD3<Float>?.none)
            for _ in 0..<(60 * 64) {
                evening.go()
                if let last { sum += simd_distance(last, evening.middle) }
                last = evening.middle
            }
            return sum
        }
        let (usual, wide) = (way(1.6), way(3.56))
        #expect(wide < 1.3 * usual && wide > 0.6 * usual, "\(wide) and \(usual)")
    }

    /// It is one body, and never a small one while nothing announces a Drop.
    @Test func itIsAlwaysDrawnOut() {
        var evening = StarlingEvening()
        var reaches: [Float] = []
        for _ in 0..<(90 * 64) {
            evening.go()
            reaches.append(evening.reach)
        }
        #expect(reaches.min()! > 0.12 && reaches.max()! < 0.9, "\(reaches.min()!) to \(reaches.max()!)")
    }

    /// The middle of the music draws it out.
    @Test func theMiddleStretchesIt() {
        func reach(_ middle: Float) -> Float {
            var evening = StarlingEvening()
            evening.snapshot.mid = middle
            var sum: Float = 0
            for step in 0..<(60 * 64) {
                evening.go()
                if step > 5 * 64 { sum += evening.reach }
            }
            return sum / (55 * 64)
        }
        #expect(reach(0.9) > 1.3 * reach(0))
    }

    /// The bass makes it wide and loose. Without any it is a narrow band of birds that fly close together.
    @Test func theBassOpensIt() {
        func look(_ bass: Float) -> (wide: Float, crowd: Float) {
            var evening = StarlingEvening()
            evening.snapshot.bass = bass
            var (wide, crowd): (Float, Float) = (0, 0)
            for _ in 0..<(30 * 64) {
                evening.go()
                wide += evening.flight.rope.map { simd_length($0.across.xyz) }.max() ?? 0
                crowd = evening.flight.steps.last?.crowd ?? crowd
            }
            return (wide / (30 * 64), crowd)
        }
        let (with, without) = (look(0.6), look(0))
        #expect(with.wide > 1.5 * without.wide)
        #expect(with.crowd < 0.85 * without.crowd)
    }

    /// What the birds do with the bass and the treble, and that it isn't there without them.
    @Test func theirThirdsReachTheBirds() {
        func flight(bass: Float = 0.5, treble: Float = 0.3) -> StarlingFlight {
            var evening = StarlingEvening()
            (evening.snapshot.bass, evening.snapshot.treble) = (bass, treble)
            for _ in 0..<128 { evening.go() }
            return evening.flight
        }
        let (both, noBass, noTreble) = (flight(), flight(bass: 0), flight(treble: 0))
        for (some, none) in zip(both.steps, noBass.steps) { #expect(some.heart > 0.4 && none.heart < 0.01) }
        for (some, none) in zip(both.steps, noTreble.steps) {
            #expect(some.ruffle > 0.4 && none.ruffle < 0.01)
        }
        // And they are drawn larger and beat their wings harder.
        #expect(both.frame.heart > 0.4 && noBass.frame.heart < 0.01)
        #expect(both.frame.ruffle > 0.4 && noTreble.frame.ruffle < 0.01)
        #expect(!both.steps.isEmpty)
    }

    /// All of the slider does something, up to its end.
    @Test func speedIsNeverUsedUp() {
        func flown(_ speed: Double) -> Float {
            var evening = StarlingEvening()
            evening.speed = speed
            var sum: Float = 0
            for _ in 0..<(8 * 64) {
                evening.go()
                sum += evening.flight.steps.reduce(0) { $0 + $1.time }
            }
            return sum
        }
        let flown = [0.2, 0.5, 1, 2, 3].map(flown)
        for (slow, fast) in zip(flown, flown.dropFirst()) { #expect(fast > 1.25 * slow, "\(flown)") }
    }

    /// Treble is at 0.1 in many songs, and what it does to the birds and to the pond has to be seen there as well.
    @Test func quietTrebleIsSeen() {
        func ruffle(_ treble: Float) -> Float {
            var evening = StarlingEvening()
            evening.snapshot.treble = treble
            for _ in 0..<64 { evening.go() }
            return evening.flight.frame.ruffle
        }
        #expect(ruffle(0) < 0.01 && ruffle(0.1) > 0.4 && ruffle(1) < 1)
    }

    /// A beat is a surge: right after it the flock flies several times as fast as before it. With Reduce Motion little
    /// is left of that.
    @Test func itSurgesOnTheBeat() {
        func surge(_ isCalm: Bool) -> Float {
            var evening = StarlingEvening()
            evening.isCalm = isCalm
            var times = [Float](repeating: 0, count: 8)
            for _ in 0..<(16 * 32) {
                evening.go()
                for step in evening.flight.steps { times[Int(evening.moment.beatPhase * 8)] += step.time }
            }
            return times[0] / times[7]
        }
        let (usual, calm) = (surge(false), surge(true))
        #expect(usual > 2.5 && calm < 0.6 * usual, "\(usual) and \(calm)")
    }

    /// The same flight on every display.
    @Test func itFliesTheSameAtAnyFrameRate() {
        func places(_ rate: Double) -> [SIMD3<Float>] {
            var evening = StarlingEvening()
            evening.drop = 23.3
            // The first frame says where it sets out.
            evening.go(1.0 / 60)
            return (0..<20).map { _ in
                for _ in 0..<Int(rate) { evening.go(1 / rate) }
                return evening.middle
            }
        }
        let usual = places(60)
        for rate in [30.0, 120, 144] {
            for (second, pair) in zip(places(rate), usual).enumerated() {
                #expect(simd_distance(pair.0, pair.1) < 0.12, "second \(second) at \(rate)")
            }
        }
    }

    /// Not every frame has a step, and what is drawn is as far between the last two as the time is. Birds that fly on
    /// and a falcon that stands still in every second frame would be easy to see.
    @Test(arguments: [120.0, 75, 60]) func nothingStandsStillBetweenSteps(_ rate: Double) {
        var evening = StarlingEvening()
        var (moves, owed, last): ([Float], [Float], SIMD3<Float>) = ([], [], .zero)
        for frame in 0..<Int(12 * rate) {
            // A display is on time, and what it says about that isn't quite.
            evening.go(1 / rate + 0.0005 * sin(Double(frame) * 2.4))
            if frame > Int(rate) { moves.append(simd_distance(evening.falcon, last)) }
            last = evening.falcon
            owed.append(evening.flight.frame.strengths.w / (evening.flight.steps.last?.time ?? 1))
        }
        for index in moves.indices.dropFirst().dropLast() {
            let around = min(moves[index - 1], moves[index + 1])
            #expect(moves[index] > 0.15 * around, "\(moves[(index - 1)...(index + 1)]), frame \(index)")
        }
        // At 120 frames a second about every second one lies between two steps, and shows them as such.
        if rate > 100 { #expect(owed.contains { 0.3...0.7 ~= $0 } && owed.max()! <= 1) }
    }

    /// The seconds that somebody turns to it differ, and so do the places from which it sets out. The same second is
    /// the same flight, or `make visualizers` couldn't compare two runs.
    @Test func noTwoVisitsBeginAlike() {
        func places(_ start: Double) -> [SIMD3<Float>] {
            var evening = StarlingEvening(at: start)
            return (0..<4).map { _ in
                for _ in 0..<128 { evening.go() }
                return evening.middle
            }
        }
        let visits = [0, 12.25, 40, 40.5, 97.3, 200].map(places)
        #expect(places(40.5) == visits[3])
        for one in visits.indices {
            for other in visits.indices where other > one {
                let far = zip(visits[one], visits[other]).map { simd_distance($0, $1) }.max()!
                #expect(far > 0.15, "\(one) and \(other): \(far)")
            }
        }
    }

    /// How loud the music is for an ear makes them bolder.
    @Test func theyFlyFasterWithMoreEnergy() throws {
        func step(_ energy: Double) throws -> StarlingFlight.Step {
            var evening = StarlingEvening()
            evening.moment.energy = energy
            evening.go(to: 16)
            while evening.flight.steps.isEmpty { evening.go() }
            return try #require(evening.flight.steps.last)
        }
        let (calm, wild) = (try step(0.1), try step(1))
        #expect(wild.fastest > 1.2 * calm.fastest && wild.air > 1.4 * calm.air)
    }

    /// By the Hits there can be long gaps in the Count. It flies on in them, and faster on the Hits.
    @Test(arguments: [1.0, 1.5]) func itFliesOnBetweenKicks(_ gap: Double) {
        var evening = StarlingEvening()
        var sinceHit = 0.0
        for _ in 0..<20 {
            let before = evening.middle
            for _ in 0..<64 {
                sinceHit = sinceHit + 1.0 / 64 >= gap ? 0 : sinceHit + 1.0 / 64
                evening.roll(sinceHit: sinceHit)
            }
            if evening.flight.rope.isEmpty { continue }
            #expect(simd_distance(before, evening.middle) > 0.01 || before.x.isNaN)
        }
    }

    /// Half a minute where nobody listens, as numbers. Without any Hits what is left of the music are its bands.
    private struct Heard {
        /// How far the flock flew in each second, and the seconds in which a wave set out.
        var flown: Float = 0
        var waves: [Float] = []

        init(energy: Float, bass: (Float) -> Float, hits: Bool, clock: Float = 0, isCalm: Bool = false) {
            var (flight, last, sinceHit) = (StarlingFlight(), SIMD3<Float>?.none, Float(100))
            for frame in 0..<(30 * 60) {
                let time = Float(frame) / 60
                var u = VizUniforms()
                (u.resolution, u.dt, u.time) = (SIMD2(1920, 1200), 1.0 / 60, time)
                (u.speed, u.sensitivity, u.reduceMotion) = (1, 1, isCalm ? 1 : 0)
                (u.bpm, u.beatsPerBar, u.clockConfidence) = (120, 4, clock)
                (u.toDrop, u.sinceDrop) = (VizUniforms.farAway, VizUniforms.farAway)
                (u.energy, u.bass, u.mid) = (energy, bass(time), 0.4)
                sinceHit += 1.0 / 60
                if hits, frame % 30 == 0 { (sinceHit, u.beatHit) = (0, 1) }
                u.beat = exp(-StarlingFlight.fade * sinceHit)
                let before = flight.frame.waves[0].w
                flight.advance(u)
                let middle = StarlingEvening.middle(flight.rope[...])
                if let last { flown += simd_distance(last, middle) / 30 }
                last = middle
                if flight.frame.strengths.x > 0, flight.frame.waves[0].w < before || waves.isEmpty {
                    waves.append(time)
                }
            }
        }
    }

    /// In a dense mix no Hit comes for half a minute, and that is the loudest part of it. The flock is no slower there
    /// than in a quiet part with a kick in it, and the bass has it surge and sends the waves, no more often than
    /// Pulses come.
    @Test func itLivesOnTheBandsWhereThereAreNoHits() {
        let swelling: (Float) -> Float = { 0.5 + 0.35 * sin($0 * 11) }
        let loud = Heard(energy: 0.95, bass: swelling, hits: false)
        let quiet = Heard(energy: 0.3, bass: { _ in 0.2 }, hits: true)
        #expect(loud.flown >= quiet.flown, "\(loud.flown) and \(quiet.flown)")
        #expect(loud.waves.count > 25)
        // Also where the bass doesn't move.
        let (steady, calm) = (
            Heard(energy: 0.95, bass: { _ in 0.6 }, hits: false),
            Heard(energy: 0.1, bass: { _ in 0.2 }, hits: false)
        )
        #expect(steady.flown > 1.4 * calm.flown && steady.waves.count <= 1)
        for (one, next) in zip(loud.waves, loud.waves.dropFirst()) { #expect(next - one > 0.4) }
        // It doesn't make up a beat where there is nothing to hear, nor where somebody knows the beat.
        #expect(Heard(energy: 0.1, bass: swelling, hits: false).waves.isEmpty)
        #expect(Heard(energy: 0.95, bass: swelling, hits: false, clock: 1).waves.isEmpty)
        #expect(Heard(energy: 0.95, bass: swelling, hits: false, isCalm: true).waves.isEmpty)
    }

    // MARK: - The falcon

    /// It goes through the flock on the first beat of every second bar, in any meter, and is far from it a bar later.
    @Test(arguments: [3, 4]) func theFalconComesOnEverySecondBar(_ perBar: Int) {
        var evening = StarlingEvening(perBar: perBar)
        var near: [Int: Float] = [:]
        for _ in 0..<(32 * perBar * 32) {
            evening.go()
            guard evening.moment.bar >= 8, evening.moment.beatInBar == 0, evening.moment.beatPhase < 0.05
            else {
                continue
            }
            near[evening.moment.bar] = simd_distance(evening.falcon, evening.middle)
        }
        let bars = near.keys.sorted()
        #expect(bars.count > 20)
        let first = bars.first { near[$0]! < 0.15 } ?? 0
        for bar in bars {
            let distance = near[bar]!
            #expect((bar - first) % 2 == 0 ? distance < 0.15 : distance > 0.18, "bar \(bar): \(distance)")
        }
    }

    /// Without a clock it hunts as well, about every four seconds.
    @Test func theFalconHuntsWithoutAClock() {
        var evening = StarlingEvening()
        var (sinceHit, isNear, passes) = (0.0, false, 0)
        for _ in 0..<(40 * 64) {
            sinceHit = sinceHit > 0.5 ? 0 : sinceHit + 1.0 / 64
            evening.roll(sinceHit: sinceHit)
            let far = simd_distance(evening.falcon, evening.middle)
            if far < 0.12, !isNear { (isNear, passes) = (true, passes + 1) }
            if far > 0.25 { isNear = false }
        }
        #expect((7...13).contains(passes), "\(passes)")
    }

    /// It doesn't jump, whatever the music does. After a Drop it is gone for some bars, and nobody sees it go or come.
    @Test func theFalconFlies() {
        var evening = StarlingEvening()
        evening.go()
        var comings = 0
        for step in 0..<(60 * 64) {
            let (before, was) = (evening.falcon, evening.hasFalcon)
            if step == 700 { evening.moment.beats += 2.5 }
            if step == 1500 { evening.drop = evening.moment.beats + 0.5 }
            evening.go()
            if was, evening.hasFalcon { #expect(simd_distance(before, evening.falcon) < 0.12, "\(step)") }
            guard was != evening.hasFalcon else { continue }
            comings += 1
            let seen = StarlingFlight.seen(was ? before : evening.falcon)
            // The pond is 0.22 high.
            #expect(abs(seen.x) > evening.side + 0.03 || seen.y < -0.15, "\(seen) in \(step)")
        }
        #expect(comings == 2)
    }

    /// On a Drop it dives between the halves with its wings drawn in, and is gone until they are one again.
    @Test(arguments: [Float(1), 1.6, 3.56]) func itDivesThroughTheGap(_ aspect: Float) {
        for section in 0..<4 {
            var evening = StarlingEvening()
            evening.resolution = SIMD2(1200 * aspect, 1200)
            (evening.moment.section, evening.drop) = (section, 17)
            while evening.moment.beats < 17 { evening.go() }
            let coil = evening.middle
            var nearest = Float.infinity
            while evening.hasFalcon, evening.moment.beats < 20 {
                #expect(evening.flight.frame.falconWay.w == 1)
                nearest = min(nearest, simd_distance(evening.falcon, coil))
                evening.go()
            }
            #expect(nearest < 0.08 && evening.moment.beats < 18.5, "\(nearest), \(evening.moment.beats)")
            while evening.moment.beats < 17 + Double(StarlingFlight.away.to) - 0.1 {
                evening.go()
                #expect(!evening.hasFalcon && evening.flight.steps.allSatisfy { $0.falcon.w == 0 })
            }
            while evening.moment.beats < 32 { evening.go() }
            #expect(evening.hasFalcon && evening.flight.frame.falconWay.w == 0)
        }
    }

    /// The Option is how much they fear it. At its left end there is none.
    @Test func theOptionIsTheFalcon() {
        func falcon(_ option: Double) -> (fear: Float, span: Float) {
            var evening = StarlingEvening()
            evening.falconry = option
            for _ in 0..<64 { evening.go() }
            return (evening.flight.steps.last?.falcon.w ?? -1, evening.flight.frame.falcon.w)
        }
        #expect(falcon(0) == (0, 0))
        #expect(falcon(1).fear > 0.9 && falcon(1).span > 0.01)
        #expect(falcon(2).fear > 1.9 * falcon(1).fear && falcon(2).span == falcon(1).span)
    }

    // MARK: - Builds and Drops

    @Test func aBuildWindsItUpAndTheDropPartsIt() {
        var evening = StarlingEvening()
        evening.drop = 48
        evening.go(to: 47.9)
        #expect(evening.reach < 0.12 && evening.flight.mood.tight > 0.95 && evening.flight.mood.wound > 0.9)
        #expect(evening.partings.isEmpty)
        evening.go(to: 52)
        #expect(evening.partings.count == 1)
        #expect(evening.gap > 0.5 && evening.flight.mood.tight < 0.01, "\(evening.gap)")
        evening.go(to: 64)
        // It is one again: the halves are as far from each other as the front of it is from the back.
        #expect(evening.gap < 0.6, "\(evening.gap)")
    }

    /// A Build with a map goes on for half a minute, and something has to happen in all of it. The coil is there in
    /// the middle of it. From then on it gets narrower and faster, and comes to hang over the last light with the
    /// falcon close to it.
    @Test func aBuildGoesOnUpToTheDrop() {
        func look(
            _ beat: Double
        ) -> (reach: Float, turns: Float, crowd: Float, falcon: Float, place: SIMD2<Float>) {
            var evening = StarlingEvening()
            evening.drop = 48
            evening.go(to: beat)
            // On average over a bar, because the coil gives on every beat and the falcon goes round it.
            var (looks, sum) = (Float(0), (Float(0), Float(0), Float(0), Float(0)))
            while evening.moment.beats < beat + 1.4 {
                evening.go()
                guard let step = evening.flight.steps.last else { continue }
                sum.0 += evening.reach
                sum.1 += step.spin.w
                sum.2 += step.crowd
                sum.3 += simd_distance(evening.falcon, step.eye.xyz)
                looks += 1
            }
            let place = StarlingFlight.seen(evening.flight.steps.last?.eye.xyz ?? .zero)
            return (sum.0 / looks, sum.1 / looks, sum.2 / looks, sum.3 / looks, place)
        }
        // A Build of 0.5 and one of 0.9.
        let (half, end) = (look(40), look(46.4))
        #expect(end.reach < 0.8 * half.reach, "\(half.reach) and \(end.reach)")
        #expect(end.turns > 1.3 * half.turns, "\(half.turns) and \(end.turns)")
        #expect(end.crowd > 1.3 * half.crowd, "\(half.crowd) and \(end.crowd)")
        #expect(end.falcon < 0.9 * half.falcon, "\(half.falcon) and \(end.falcon)")
        // The sun is at 0.3.
        #expect(simd_distance(end.place, SIMD2(0.3, 0.31)) < 0.08, "\(end.place)")
    }

    /// Somebody who knows when the Drop comes holds his breath before it. That isn't for a Build whose end nobody
    /// knows.
    @Test func itHoldsStillRightBeforeTheDrop() {
        func flown(_ beats: Range<Double>, isKnown: Bool = true) -> Float {
            var evening = StarlingEvening()
            evening.drop = 48
            var sum: Float = 0
            while evening.moment.beats < beats.upperBound {
                evening.go()
                if evening.moment.beats > beats.lowerBound {
                    sum += evening.flight.steps.reduce(0) { $0 + $1.time }
                }
            }
            return sum
        }
        #expect(flown(47.5..<47.95) < 0.35 * flown(46.5..<46.95))
    }

    /// Each half does what the other one does, seen in a mirror that stands between them.
    @Test func theHalvesAreMirrored() throws {
        var evening = StarlingEvening()
        evening.drop = 24
        while evening.moment.beats < 26.5 { evening.go() }
        let way = try #require(evening.partings.last)
        let (first, second) = evening.halves
        let between = (first + second) / 2
        for index in 0..<StarlingFlight.anchors {
            let (one, other) = (
                evening.flight.rope[index].at.xyz - between,
                evening.flight.rope[index + StarlingFlight.anchors].at.xyz - between
            )
            // Not to the last digit: the whole of it is moved into the picture as it is seen.
            #expect(simd_distance(one - 2 * simd_dot(one, way) * way, other) < 0.04, "\(index)")
        }
    }

    /// The coil turns, and on every beat it gives a little and is pressed together again.
    @Test func theCoilTurnsAndGives() {
        var evening = StarlingEvening()
        while evening.moment.beats < 16 { evening.go() }
        #expect(evening.flight.steps.last?.spin.w ?? 1 < 0.01 && evening.flight.steps.last?.eye.w ?? 1 < 0.01)
        evening.drop = 48
        while evening.moment.beats < 41 { evening.go() }
        var crowds = [Float](repeating: 0, count: 8)
        while evening.moment.beats < 45 {
            evening.go()
            for step in evening.flight.steps {
                #expect(step.spin.w > 1.5)
                crowds[Int(evening.moment.beatPhase * 8)] += step.crowd
            }
        }
        #expect(crowds[7] > 1.1 * crowds[0], "\(crowds)")
    }

    /// Where only the Hits lead nobody knows of a Drop, and it hears the bass come back after a quieter stretch. That
    /// isn't for songs with a clock, which knows better.
    @Test func itPartsWhenTheBassComesBack() {
        var parted: Float = 0
        func partings(clock: Float) -> [Float] {
            var (flight, times, ear) = (StarlingFlight(), [Float](), Rise())
            for step in 0..<(26 * 60) {
                let time = Float(step) / 60, isQuiet = 12..<18 ~= time
                var u = VizUniforms()
                (u.resolution, u.dt, u.time) = (SIMD2(1920, 1200), 1.0 / 60, time)
                (u.speed, u.sensitivity, u.p2) = (1, 1, 1)
                (u.bpm, u.beatsPerBar, u.clockConfidence) = (120, 4, clock)
                (u.toDrop, u.sinceDrop) = (VizUniforms.farAway, VizUniforms.farAway)
                (u.energy, u.bass) = isQuiet ? (0.3, 0.05) : (0.8, 0.6)
                u.riseHit = ear.comes(u.bass, energy: u.energy, 1 / 60) && clock == 0 ? 1 : 0
                flight.advance(u)
                if flight.steps.contains(where: { $0.parting.w > 0 }) { times.append(time) }
                parted = max(parted, flight.mood.parted)
            }
            return times
        }
        let times = partings(clock: 0)
        #expect(times.count == 1 && (18.05...18.3).contains(times.first ?? 0), "\(times)")
        // Less than a Drop, because it may be none. The light goes by this as well.
        #expect(parted > 0.4 && parted < 0.8)
        parted = 0
        #expect(partings(clock: 1).isEmpty && parted == 0)
    }

    /// Not every frame has a step at 120 frames a second and more, and they part all the same.
    @Test(arguments: [30.0, 60, 120, 144]) func theyPartOnceAtAnyFrameRate(_ rate: Double) {
        for shift in 0..<4 {
            var evening = StarlingEvening()
            evening.drop = 8 + Double(shift) / 4 / rate
            var partings: [Double] = []
            while evening.moment.beats < 12 {
                evening.go(1 / rate)
                for step in evening.flight.steps where step.parting.w > 0 {
                    partings.append(evening.moment.beats)
                }
            }
            #expect(partings.count == 1 && abs(partings[0] - 8) < 0.1, "\(partings)")
        }
    }

    /// The ways in which the halves lie on the screen, as angles. A Drop never looks like the one before it, whatever
    /// Section it begins, and in every window there are four that differ.
    @Test(arguments: [Float(1), 1.6, 3.56]) func noDropIsLikeTheLastOne(_ aspect: Float) {
        /// Between two lines, so 0 to 90 degrees.
        func between(_ one: SIMD3<Float>, _ other: SIMD3<Float>) -> Float {
            let (one, other) = (SIMD2(one.x, one.y), SIMD2(other.x, other.y))
            return acos(min(abs(simd_dot(simd_normalize(one), simd_normalize(other))), 1)) * 180 / .pi
        }
        let walls = StarlingFlight.walls(aspect: aspect)
        let all = StarlingFlight.partings.indices.map { StarlingFlight.parting($0, walls: walls) }
        for one in all.indices {
            for other in all.indices where other > one {
                #expect(between(all[one], all[other]) > 8, "\(one) and \(other)")
            }
        }
        for sections in aspect == 1.6 ? [[0, 0, 0, 0, 0], [1, 3, 5, 7, 9], [2, 3, 1, 0, 6]] : [] {
            var evening = StarlingEvening()
            evening.resolution = SIMD2(1200 * aspect, 1200)
            for (index, section) in sections.enumerated() {
                (evening.moment.section, evening.drop) = (section, Double(24 * index + 20))
                while evening.moment.beats < Double(24 * (index + 1)) { evening.go() }
            }
            #expect(evening.partings.count == sections.count)
            for (last, next) in zip(evening.partings, evening.partings.dropFirst()) {
                #expect(between(last, next) > 8)
            }
        }
    }

    /// Music that stops in a Build doesn't leave a coil hanging there.
    @Test func aBuildWithoutADropLetsGo() {
        var evening = StarlingEvening()
        evening.drop = 48
        while evening.moment.beats < 44 { evening.go() }
        #expect(evening.reach < 0.17, "\(evening.reach)")
        evening.drop = nil
        (evening.moment.build, evening.moment.toDrop) = (0, SongMoment.farAway)
        for _ in 0..<128 { evening.go() }
        #expect(evening.reach > 0.12 && evening.flight.mood.tight < 0.01)
    }

    // MARK: - The waves

    @Test func aWaveRunsThroughItOnEveryPulse() {
        var evening = StarlingEvening()
        while evening.moment.beats < 16 { evening.go() }
        while evening.moment.beatPhase > 0.1 { evening.go() }
        let start = evening.flight.frame
        #expect(start.strengths.x > 0.8 && start.waves[0].w < 0.2)
        for _ in 0..<10 { evening.go() }
        let later = evening.flight.frame
        #expect(later.waves[0].w > start.waves[0].w + 0.2 && later.strengths.x < start.strengths.x)
        #expect(later.waves[1].w > later.waves[0].w + 0.5)
    }

    /// It sets out where the falcon is, at one end of the flock or the other, and all of them bank a little at once.
    @Test func theWavesComeFromTheFalcon() {
        var evening = StarlingEvening()
        var ends: Set<Bool> = []
        while evening.moment.beats < 64 {
            let pulses = evening.moment.pulses
            let (first, last) = (evening.flight.rope.first?.at, evening.flight.rope.last?.at)
            let falcon = evening.falcon
            evening.go()
            guard evening.moment.pulses > pulses, let first, let last, evening.moment.beats > 4 else {
                continue
            }
            let isFirst = simd_distance(first.xyz, falcon) < simd_distance(last.xyz, falcon)
            ends.insert(isFirst)
            let from = evening.flight.frame.waves[0].xyz
            // As it is seen, because a wave is a ring in the picture.
            let end = isFirst ? evening.flight.rope.first : evening.flight.rope.last
            #expect(simd_distance(SIMD2(from.x, from.y), StarlingFlight.seen(end?.at.xyz ?? .zero)) < 0.01)
            #expect(evening.flight.frame.bank > 0.8)
        }
        #expect(ends.count == 2)
    }

    @Test func thereAreNoneWithReduceMotion() {
        var evening = StarlingEvening()
        evening.isCalm = true
        for _ in 0..<(8 * 64) {
            evening.go()
            let frame = evening.flight.frame
            #expect(
                frame.strengths.x == 0 && frame.strengths.y == 0 && frame.strengths.z == 0 && frame.bank == 0)
        }
    }
}
