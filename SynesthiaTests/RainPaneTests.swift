import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the water on the window in Rain.
nonisolated struct RainPaneTests {
    private static let wishes = RainPane.Wishes(rain: 1, wind: 0.2, half: 0.8)

    /// A window that it has rained on, and a beat every `period` seconds from then on.
    private static func rained(
        seconds: Float, period: Float = 0.5, dt: Float = 1 / 60, _ wishes: RainPane.Wishes = wishes,
        energy: Float = 0.6, build: Float = 0
    ) -> RainPane {
        var pane = RainPane()
        pane.settle(wishes)
        play(&pane, seconds: seconds, period: period, dt: dt, wishes, energy: energy, build: build)
        return pane
    }

    private static func play(
        _ pane: inout RainPane, seconds: Float, period: Float = 0.5, dt: Float = 1 / 60,
        _ wishes: RainPane.Wishes = wishes, energy: Float = 0.6, build: Float = 0
    ) {
        for step in 0..<Int((seconds / dt).rounded()) {
            let (before, now) = (Int(Float(step) * dt / period), Int(Float(step + 1) * dt / period))
            pane.advance(dt, wishes, energy: energy, build: build)
            if now > before {
                pane.beat(1, isFirst: now.isMultiple(of: 4), wishes, energy: energy, build: build)
            }
        }
    }

    /// How far down what slides has come, all of them together, by their seeds.
    private static func slid(_ pane: RainPane, since before: RainPane) -> Float {
        pane.runners.reduce(0) { sum, runner in
            guard let old = before.runners.first(where: { $0.track == runner.track }) else { return sum }
            return sum + old.at.y - runner.at.y
        }
    }

    @Test func itHasRainedBeforeTheFirstFrame() {
        let pane = Self.rained(seconds: 0)
        #expect(pane.drops.count > 60 && pane.runners.count > 2)
        #expect(pane.strips().count > 5)
        // Another window has its drops somewhere else.
        var other = RainPane(seed: 12)
        other.settle(Self.wishes)
        #expect(!pane.drops.contains { one in other.drops.contains { $0.at == one.at } })
    }

    /// Drops land on the beat, and what slides goes a stretch.
    @Test func aBeatIsSeenOnTheGlass() {
        var pane = Self.rained(seconds: 3)
        for _ in 0..<20 { pane.advance(1 / 60, Self.wishes, energy: 0.6, build: 0) }
        let quiet = pane
        for _ in 0..<9 { pane.advance(1 / 60, Self.wishes, energy: 0.6, build: 0) }
        let before = Self.slid(pane, since: quiet)
        pane.beat(1, isFirst: true, Self.wishes, energy: 0.6, build: 0)
        #expect(pane.drops.filter { $0.age == 0 }.count >= 3)
        let struck = pane
        for _ in 0..<9 { pane.advance(1 / 60, Self.wishes, energy: 0.6, build: 0) }
        #expect(Self.slid(pane, since: struck) > 3 * before && before > 0)
    }

    /// The first beat of a bar brings a larger drop than the others.
    @Test func theFirstBeatOfABarIsTheLargest() {
        var pane = Self.rained(seconds: 1)
        var largest: [Bool: [Float]] = [:]
        for beat in 0..<40 {
            for _ in 0..<15 { pane.advance(1 / 30, Self.wishes, energy: 0.6, build: 0) }
            // What is there already would run into it.
            let old = Set(pane.drops.map(\.seed))
            pane.beat(1, isFirst: beat.isMultiple(of: 4), Self.wishes, energy: 0.6, build: 0)
            let new = pane.drops.filter { $0.age == 0 && !old.contains($0.seed) }.map(\.size).max() ?? 0
            largest[beat.isMultiple(of: 4), default: []].append(new)
        }
        let means = [true, false].map { largest[$0]!.reduce(0, +) / Float(largest[$0]!.count) }
        #expect(means[0] > 1.25 * means[1], "\(means)")
    }

    /// Drops land on every beat, however wide the window is and however hard it rains.
    @Test(arguments: zip([0.8, 0.89, 1.78, 0.8] as [Float], [1, 1, 1, 2] as [Float]))
    func dropsLandOnEveryBeat(half: Float, rain: Float) {
        let wishes = RainPane.Wishes(rain: rain, wind: 0.2, half: half, scale: 0.9)
        var pane = Self.rained(seconds: 0, wishes, energy: 0.9)
        for beat in 0..<40 {
            for _ in 0..<14 { pane.advance(1 / 30, wishes, energy: 0.9, build: 0) }
            pane.beat(1, isFirst: beat.isMultiple(of: 4), wishes, energy: 0.9, build: 0)
            let large = pane.drops.filter { $0.age == 0 && $0.size > 0.010 * wishes.scale }
            #expect(!large.isEmpty, "\(beat): \(pane.drops.count)")
            #expect(pane.drops.count < RainPane.mostDrops)
        }
    }

    /// If there is no room, the smallest drop makes some.
    @Test func aBeatFindsRoomOnAFullWindow() {
        var pane = RainPane(most: 60)
        for step in 0..<100 {
            pane.advance(0.1, Self.wishes, energy: 1, build: 0)
            guard step > 60, step.isMultiple(of: 4) else { continue }
            pane.beat(1, isFirst: false, Self.wishes, energy: 1, build: 0)
            #expect((50...60).contains(pane.drops.count), "\(pane.drops.count)")
            #expect(pane.drops.contains { $0.age == 0 && $0.size > 0.010 })
        }
    }

    /// Where only the Hits lead there can be half a minute between two of them, in the loudest part of a song as well.
    /// It rains on through that, and what slides lets go by itself, every second or two.
    @Test(arguments: [false, true]) func itRainsOnBetweenTheHits(isCleared: Bool) {
        var pane = Self.rained(seconds: 4, energy: 0.9)
        // What the last beat gave them is used up after this.
        Self.play(&pane, seconds: 1, period: 100, energy: 0.9)
        // A gust can have been the last thing that happened.
        if isCleared { pane.blow(simd_normalize(RainNight.ways[0])) }
        var (ran, landed) = (0, 0)
        var tracks = Set(pane.runners.map(\.track))
        for _ in 0..<8 {
            let before = pane
            Self.play(&pane, seconds: 2.5, period: 100, energy: 0.9)
            for runner in pane.runners {
                guard let old = before.runners.first(where: { $0.track == runner.track }) else { continue }
                let far = old.at.y - runner.at.y
                #expect(far > 2.5 * runner.creep + 0.015, "\(far)")
                ran += 1
            }
            landed += pane.drops.count { $0.growth == 0 && $0.size > 0.0125 && $0.age < 2.5 }
            tracks.formUnion(pane.runners.map(\.track))
        }
        #expect(ran > 8 && landed > 20 && tracks.count > 10, "\(ran), \(landed), \(tracks.count)")
        #expect(
            pane.drops.count > 100 && pane.runners.count > 2, "\(pane.drops.count), \(pane.runners.count)")
    }

    /// With a beat, a drop that isn't on it would be one that nobody can tap to.
    @Test func aLargeDropLandsOnTheBeat() {
        var pane = Self.rained(seconds: 0)
        for _ in 0..<30 {
            for _ in 0..<60 {
                pane.advance(1 / 60, Self.wishes, energy: 1, build: 0)
                #expect(!pane.drops.contains { $0.age == 0 && $0.growth == 0 && $0.size > 0.0125 })
            }
            pane.beat(1, isFirst: false, Self.wishes, energy: 1, build: 0)
        }
    }

    /// The same music gives about as much water at any frame rate.
    @Test func itRunsAsFarAtAnyFrameRate() {
        /// How much is on the glass, and how much of it has been wiped, over a few seconds.
        func look(_ dt: Float) -> (water: Float, wiped: Float) {
            var pane = Self.rained(seconds: 2, dt: dt)
            var (water, wiped) = (Float(0), Float(0))
            for _ in 0..<24 {
                Self.play(&pane, seconds: 0.5, dt: dt)
                water += pane.shapes(shake: 0).reduce(0) { $0 + $1.radius * $1.radius }
                wiped += pane.strips().reduce(0) { sum, strip in
                    sum + zip(strip, strip.dropFirst()).reduce(0) { $0 + abs($1.0.y - $1.1.y) * $1.0.z }
                }
            }
            return (water, wiped)
        }
        let usual = look(1 / 60)
        for dt: Float in [1 / 30, 1 / 120] {
            let other = look(dt)
            #expect(abs(other.water / usual.water - 1) < 0.25, "\(dt): \(other.water) and \(usual.water)")
            #expect(abs(other.wiped / usual.wiped - 1) < 0.25, "\(dt): \(other.wiped) and \(usual.wiped)")
        }
    }

    /// A gust leaves next to nothing, whichever way it blows, and it rains again after it.
    @Test(arguments: RainNight.ways)
    func aGustClearsTheGlass(way: SIMD2<Float>) {
        var pane = Self.rained(seconds: 6)
        let before = pane.drops.count
        pane.blow(simd_normalize(way))
        pane.advance(1 / 60, Self.wishes, energy: 0.8, build: 0)
        #expect(pane.gust != nil)
        // It comes from where it says: what lies there is the first to go.
        for _ in 0..<8 { pane.advance(1 / 60, Self.wishes, energy: 0.8, build: 0) }
        let mean =
            pane.drops.reduce(Float(0)) { $0 + simd_dot($1.at, simd_normalize(way)) }
            / Float(pane.drops.count)
        #expect(mean > 0.05, "\(mean)")
        #expect(!pane.blown.isEmpty)
        for _ in 0..<50 { pane.advance(1 / 60, Self.wishes, energy: 0.8, build: 0) }
        #expect(pane.gust == nil && pane.blown.isEmpty)
        #expect(pane.drops.count * 8 < before, "\(pane.drops.count) of \(before)")
        Self.play(&pane, seconds: 10)
        #expect(pane.drops.count * 3 > before, "\(pane.drops.count) of \(before)")
    }

    /// A Build holds the water back, and the drops swell.
    @Test func aBuildHoldsTheWaterBack() {
        let (free, held) = (Self.rained(seconds: 5), Self.rained(seconds: 5, build: 0.8))
        func run(_ pane: RainPane, _ build: Float) -> Float {
            var later = pane
            Self.play(&later, seconds: 1, build: build)
            return Self.slid(later, since: pane)
        }
        #expect(run(held, 0.8) < 0.4 * run(free, 0))
        #expect(held.drops.count > free.drops.count)
        let radius = { (pane: RainPane) in
            pane.shapes(shake: 0).map(\.radius).sorted().suffix(20).reduce(0, +)
        }
        #expect(radius(held) > 1.1 * radius(free))
        // And it rains harder.
        func drizzle(_ build: Float) -> Int {
            var pane = RainPane()
            Self.play(&pane, seconds: 3, build: build)
            return pane.drops.count { $0.growth > 0.5 }
        }
        #expect(drizzle(0.9) > 2 * drizzle(0), "\(drizzle(0.9)) and \(drizzle(0))")
    }

    @Test func theOptionRainIsHowMuchFalls() {
        let counts = ([0, 1, 2] as [Float]).map { rain in
            var wishes = Self.wishes
            wishes.rain = rain
            let pane = Self.rained(seconds: 12, wishes)
            return pane.drops.count + 10 * pane.runners.count
        }
        #expect(counts[0] > 0 && counts[1] > 2 * counts[0] && counts[2] > counts[1], "\(counts)")
    }

    /// In a small window all of it is larger, also what has run together.
    @Test func aSmallWindowHasLargerWater() {
        func largest(_ scale: Float) -> (drop: Float, runner: Float) {
            var wishes = Self.wishes
            wishes.scale = scale
            var pane = Self.rained(seconds: 0, wishes)
            var (drop, runner) = (Float(0), Float(0))
            for _ in 0..<30 {
                let before = pane.drops
                Self.play(&pane, seconds: 0.5, wishes)
                drop = max(drop, pane.drops.map(\.size).max() ?? 0)
                runner = max(runner, pane.runners.map(\.size).max() ?? 0)
                // None gets smaller because another one runs into it.
                for one in before {
                    if let now = pane.drops.first(where: { $0.at == one.at && $0.seed == one.seed }) {
                        #expect(now.size >= one.size)
                    }
                }
            }
            return (drop, runner)
        }
        let (usual, small) = (largest(1), largest(2))
        #expect(small.drop > 1.5 * usual.drop && small.runner > 1.5 * usual.runner, "\(usual) \(small)")
    }

    /// The wind leans on what slides.
    @Test func theOptionWindIsWhichWayItLeans() {
        func lean(_ wind: Float) -> Float {
            var wishes = Self.wishes
            wishes.wind = wind
            let strips = Self.rained(seconds: 12, wishes).strips()
            return strips.reduce(0) { $0 + $1.last!.x - $1.first!.x } / Float(strips.count)
        }
        #expect(lean(-1) < -0.03 && lean(1) > 0.03)
    }

    /// An evening of the heaviest rain on the widest window: everything has an end, and every strip fits into
    /// a call.
    @Test func thereIsNeverTooMuchOfIt() {
        let wishes = RainPane.Wishes(rain: 2, wind: 1, half: 1.8, scale: 1.2, speed: 3)
        var pane = Self.rained(seconds: 0, wishes)
        for _ in 0..<40 {
            Self.play(&pane, seconds: 1, period: 0.35, dt: 1 / 20, wishes, energy: 1)
            #expect(pane.drops.count <= RainPane.mostDrops && pane.tracks.count <= RainPane.mostTracks)
            #expect(pane.runners.count < 60)
        }
        for strip in pane.strips() {
            #expect(strip.count <= RainPane.mostPoints && strip.count * 16 <= 4096)
            #expect(strip.allSatisfy { $0.w >= 0 && $0.w <= 1 && $0.z > 0 })
        }
        #expect(pane.shapes(shake: 1).allSatisfy { $0.radius >= 0 && $0.radius < 0.12 })
        // A gust has everything leave a track at once.
        pane.blow(simd_normalize(RainNight.ways[0]))
        for _ in 0..<60 {
            pane.advance(1 / 60, wishes, energy: 1, build: 0)
            #expect(pane.tracks.count <= RainPane.mostTracks && pane.blown.count <= 260)
        }
    }

    /// The seconds of the tracks go in a circle, and nothing dries up or comes back when it closes.
    @Test func theTracksOutliveTheCircle() {
        var pane = RainPane()
        var dry = Self.wishes
        dry.rain = 0
        for _ in 0..<203 { pane.advance(10, dry, energy: 0, build: 0) }
        // It closes in the middle of this, 2,048 seconds after the start.
        for step in 0..<360 {
            // How long ago the first point of each track was, by the track.
            let before = pane.tracks
            pane.advance(0.1, Self.wishes, energy: 0.6, build: 0)
            if step.isMultiple(of: 5) { pane.beat(1, isFirst: false, Self.wishes, energy: 0.6, build: 0) }
            #expect(pane.strips().allSatisfy { $0.allSatisfy { (0...1).contains($0.w) } })
            guard step > 60 else { continue }
            #expect(pane.tracks.count > 2)
            // Nothing is gone that was still wet.
            let left = before.filter { pane.tracks[$0.key] != nil }.count
            #expect(left >= before.count - 3)
        }
        // Without the circle this would be at about 2,066.
        #expect(pane.tracks.values.allSatisfy { $0.points.last!.w < 1100 })
    }
}
