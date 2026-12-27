import Foundation
import Testing

@testable import Synesthia

/// Which moment a frame is about, when the ways to the eye and to the ear change.
nonisolated struct FrameTimerTests {
    /// 120 frames a second, from the host time 1,000 on.
    private struct Run {
        var timer = FrameTimer()
        var frames = 0
        var now: Double { 1_000 + Double(frames) / 120 }

        mutating func draw(glass: Double = 0, ear: Double) -> FrameMoment {
            frames += 1
            return timer.advance(to: now, glass: glass, ear: ear)
        }
    }

    @Test func aFrameIsAboutWhatIsHeardWhenItIsSeen() {
        var run = Run()
        for _ in 0..<100 {
            let moment = run.draw(glass: 0.03, ear: 0.2)
            #expect(abs(moment.time - (run.now - 0.17)) < 1e-9 && moment.now == run.now)
            #expect(moment.standing == 0 && moment.known == moment.time)
        }
        // Without a way to the ear it is about something that nobody can have heard yet.
        run = Run()
        let moment = run.draw(glass: 0.03, ear: 0)
        #expect(abs(moment.time - run.now - 0.03) < 1e-9 && moment.known == run.now)
    }

    /// From AirPlay to headphones: what lies in between has been heard, and nobody needs to see it.
    @Test func aShorterWayIsTakenAtOnce() {
        var run = Run()
        for _ in 0..<10 { _ = run.draw(ear: 2) }
        #expect(abs(run.draw(ear: 0.02).time - (run.now - 0.02)) < 1e-9)
    }

    /// And back: nobody hears anything for two seconds. The moment stands still, says for how long, and goes on evenly.
    @Test func aLongerWayIsWaitedFor() {
        var run = Run()
        let before = (0..<10).map { _ in run.draw(ear: 0.02) }.last!
        let change = run.now
        while true {
            let moment = run.draw(ear: 2)
            guard moment.time == before.time else { break }
            #expect(abs(moment.standing - (run.now - change)) < 1e-9)
        }
        #expect(abs(run.now - change - 1.98) < 0.06)
        for _ in 0..<60 { _ = run.draw(ear: 2) }
        let after = run.draw(ear: 2)
        #expect(abs(after.time - (run.now - 2)) < 1e-9 && after.standing == 0)
    }

    /// Somebody moves the slider. The picture doesn't stop for that, and doesn't leap.
    @Test(arguments: [0.03, -0.03])
    func aLittleIsMadeUpForOnTheWay(change: Double) {
        var run = Run()
        var last = (0..<10).map { _ in run.draw(ear: 0.1) }.last!
        for _ in 0..<60 {
            let moment = run.draw(ear: 0.1 + change)
            let step = (moment.time - last.time) * 120
            #expect(step > 0.7499 && step < 1.2501 && moment.standing == 0)
            last = moment
        }
        #expect(abs(last.time - (run.now - 0.1 - change)) < 1e-9)
    }

    /// Whatever changes and whenever it does, it never goes back.
    @Test func itNeverGoesBack() {
        var (run, random) = (Run(), Dice())
        var (glass, ear) = (0.02, 0.0)
        var last = run.draw(glass: glass, ear: ear)
        for frame in 0..<20_000 {
            if frame % 50 == 0 { (glass, ear) = (random.next() / 20, random.next() * random.next() * 3) }
            // Two canvases can draw the same refresh, and a clock can be handed in that is a moment behind.
            if frame % 7 == 0 { run.frames -= 1 }
            let moment = run.draw(glass: glass, ear: ear)
            #expect(moment.time >= last.time && moment.now >= last.now)
            last = moment
        }
    }

    private struct Dice {
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        /// From 0 to 1.
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 33) / Double(1 << 31)
        }
    }
}

/// How long a frame takes to the glass. A display says so only when it is awake, so here somebody else does.
nonisolated struct WayToTheGlassTests {
    private func show(
        _ ways: [Double], on glass: WayToTheGlass, round: Int? = nil
    ) {
        for (index, way) in ways.enumerated() {
            let now = 1_000 + Double(index) / 60
            glass.note(drawnAt: now, shownAt: way == 0 ? 0 : now + way, round: round ?? glass.round)
        }
    }

    @Test func itIsTheMedianOfTheLastSixtyFrames() {
        let glass = WayToTheGlass()
        #expect(!glass.isKnown && abs(glass.seconds - 2 / 60.0) < 1e-9)
        show([0.02, 0.02, 0.02, 0.02], on: glass)
        #expect(!glass.isKnown)
        show([0.02], on: glass)
        #expect(glass.isKnown && abs(glass.seconds - 0.02) < 1e-9)
        // Frames that were late now and then don't count.
        show((0..<60).map { $0 % 3 == 0 ? 0.09 : 0.025 }, on: glass)
        #expect(abs(glass.seconds - 0.025) < 1e-9)
        // 31 of the last 60, whatever there was before.
        show(Array(repeating: 0.04, count: 31), on: glass)
        #expect(abs(glass.seconds - 0.04) < 1e-9)
    }

    /// With the display asleep every frame is dropped, and a dropped one was shown at 0. A frame from before the Mac went
    /// to sleep can have been on its way for hours.
    @Test func whatWasNeverSeenDoesNotCount() {
        let glass = WayToTheGlass()
        show(Array(repeating: 0, count: 100) + [-0.01, 3_600, 0.3], on: glass)
        #expect(!glass.isKnown)
        show(Array(repeating: 0.03, count: 5) + Array(repeating: 0, count: 100), on: glass)
        #expect(abs(glass.seconds - 0.03) < 1e-9)
    }

    /// Another display: what was known no longer counts, and neither do frames that were still on their way.
    @Test func anotherDisplayHasAnotherWay() {
        let glass = WayToTheGlass()
        show(Array(repeating: 0.03, count: 60), on: glass)
        glass.follow(refresh: 1 / 59.94)
        #expect(glass.isKnown)
        let before = glass.round
        glass.follow(refresh: 1 / 120)
        #expect(!glass.isKnown && abs(glass.seconds - 2 / 120.0) < 1e-9)
        show(Array(repeating: 0.03, count: 60), on: glass, round: before)
        #expect(!glass.isKnown)
        show(Array(repeating: 0.012, count: 5), on: glass)
        #expect(abs(glass.seconds - 0.012) < 1e-9)
        glass.forget()
        #expect(!glass.isKnown && abs(glass.seconds - 2 / 120.0) < 1e-9)
    }

    /// Somebody goes to another app and back, and the canvas draws at another rate meanwhile. That is measured anew, and
    /// until then the picture doesn't leap to a guess.
    @Test func anotherFrameRateKeepsTheLastWay() {
        let glass = WayToTheGlass()
        glass.follow(refresh: 1 / 120)
        show(Array(repeating: 0.012, count: 60), on: glass)
        let before = glass.round
        // Twice, as when a window is being resized.
        for _ in 0..<2 { glass.startOver() }
        #expect(!glass.isKnown && abs(glass.seconds - 0.012) < 1e-9)
        show(Array(repeating: 0.03, count: 60), on: glass, round: before)
        #expect(!glass.isKnown)
        show(Array(repeating: 0.02, count: 5), on: glass)
        #expect(glass.isKnown && abs(glass.seconds - 0.02) < 1e-9)
    }
}
