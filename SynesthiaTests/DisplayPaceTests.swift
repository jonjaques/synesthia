import Testing

@testable import Synesthia

/// Tests for finding out how many frames the display takes, against a model of
/// Core Animation's frame queue: three drawables, each free again once the next
/// frame has replaced it on the panel, and a draw that waits until one is.
@MainActor
struct DisplayPaceTests {

    /// A canvas in front of a display that takes `takes` frames a second, with a
    /// timer that ticks `timer` times a second.
    private struct Model {
        let timer: Double
        var takes: Double
        /// Seconds a tick can come late, in a pattern that repeats after five.
        var lateness = 0.0
        /// The screen's word for it, which is a whole number.
        var nominalTick: Double { 1 / timer.rounded() }
        /// For a panel that follows the canvas: how many seconds every frame has to
        /// wait before it takes as many as the timer ticks.
        var speedsUpAfter: Double?
        var pace = DisplayPace()
        private var backlog = FrameBacklog()

        private var now = 0.0
        private var tick = 0
        private var lastFrameWithoutWait = 0.0
        /// When the panel took the last three frames, or will.
        private var shown: [Double] = []

        struct Outcome {
            var frames = 0
            var waited = 0.0
            var lag = 0.0
            var missedTurns = 0
        }

        init(timer: Double, takes: Double, lateness: Double = 0) {
            (self.timer, self.takes, self.lateness) = (timer, takes, lateness)
        }

        mutating func run(seconds: Double) -> Outcome {
            var outcome = Outcome()
            let end = now + seconds
            while now < end {
                // One tick can be pending while a draw waits, never more.
                tick = max(tick + 1, Int((now * timer).rounded(.down)))
                now = max(now, Double(tick) / timer + lateness * [0.3, 1, 0, 0.6, 0.1][tick % 5])
                guard pace.takes(tickAt: now, every: nominalTick) else { continue }
                if backlog.takeSkip() { continue }

                let free = shown.count < 3 ? now : shown[1]
                let ready = max(now, free) + 0.0005
                // The panel's next turn, a millisecond of drawing later. Rounded up
                // from a hair less, so that a turn already due isn't lost to it.
                var turn = (((ready + 0.001) * takes) - 1e-6).rounded(.up) / takes
                if let last = shown.last {
                    outcome.missedTurns += Int(((turn - last) * takes).rounded()) > 1 ? 1 : 0
                    turn = max(turn, last + 1 / takes)
                }
                shown = shown.suffix(2) + [turn]

                if ready - now < 0.5 / takes { lastFrameWithoutWait = now }
                if let speedsUpAfter, now - lastFrameWithoutWait > speedsUpAfter { takes = timer }
                backlog.record(waited: ready - now, late: false, period: nominalTick * Double(pace.ticks))
                pace.record(at: ready, waited: ready - now, late: false, tick: nominalTick)
                outcome.frames += 1
                outcome.waited += ready - now
                outcome.lag += turn - now
                now = ready
            }
            outcome.waited /= seconds
            outcome.lag /= Double(max(outcome.frames, 1))
            return outcome
        }
    }

    @Test(arguments: [59.94, 60, 120, 144, 240], [0, 0.002])
    func aDisplayThatTakesEveryFrameGetsEveryTick(rate: Double, lateness: Double) {
        var model = Model(timer: rate, takes: rate, lateness: lateness)
        let outcome = model.run(seconds: 60)
        #expect(abs(Double(outcome.frames) - 60 * rate) <= 2)
        #expect(model.pace.ticks == 1)
    }

    /// Ten minutes of each, with the tries at full speed that fall into them.
    @Test(
        arguments: [(120.0, 60.0), (119.88, 59.94), (60, 30), (240, 120), (120, 40), (120, 30), (240, 60)],
        [0, 0.002])
    func aDisplayThatTakesFewerIsNotKeptWaitingFor(rates: (timer: Double, takes: Double), lateness: Double) {
        var model = Model(timer: rates.timer, takes: rates.takes, lateness: lateness)
        _ = model.run(seconds: 5)
        let outcome = model.run(seconds: 600)
        #expect(outcome.waited < 0.1)
        #expect(outcome.lag < 1.6 / rates.takes)
        // It still gets a frame for every turn it has, or all but a few.
        #expect(Double(outcome.frames) > 0.995 * 600 * rates.takes)
        #expect(Double(outcome.missedTurns) < 0.005 * 600 * rates.takes)
    }

    @Test(arguments: [(120.0, 60.0), (60, 30), (120, 30)])
    func aDisplayThatGetsFasterIsNoticed(rates: (timer: Double, takes: Double)) {
        var model = Model(timer: rates.timer, takes: rates.takes)
        _ = model.run(seconds: 600)
        #expect(model.pace.ticks == Int(rates.timer / rates.takes))
        model.takes = rates.timer
        _ = model.run(seconds: DisplayPace.patience.upperBound + 1)
        let outcome = model.run(seconds: 60)
        #expect(abs(Double(outcome.frames) - 60 * rates.timer) <= 2)
    }

    /// A try has to last long enough for a panel that only speeds up when asked to.
    @Test func aPanelThatFollowsTheCanvasIsGivenTimeTo() {
        var model = Model(timer: 120, takes: 60)
        _ = model.run(seconds: 600)
        #expect(model.pace.ticks == 2)
        model.speedsUpAfter = 0.8
        _ = model.run(seconds: DisplayPace.patience.upperBound + 2)
        #expect(abs(Double(model.run(seconds: 60).frames) - 60 * 120) <= 2)
    }

    /// Waiting through the slow seconds is better than losing half the frames after them.
    @Test(arguments: [(120.0, 1, 1), (120, 1, 2), (120, 3, 2), (60, 2, 5)])
    func aDisplayThatIsSlowInSpellsKeepsItsFrames(timer: Double, slow: Int, fast: Int) {
        var model = Model(timer: timer, takes: timer)
        var (frames, turns) = (0, 0.0)
        for second in 0..<300 {
            model.takes = second % (slow + fast) < slow ? timer / 2 : timer
            frames += model.run(seconds: 1).frames
            turns += model.takes
        }
        #expect(Double(frames) > 0.99 * turns)
    }

    /// Half the frames would be worse than a wait.
    @Test(arguments: [(120.0, 72.0), (120, 80), (120, 100), (60, 48)])
    func aDisplayThatTakesMostFramesGetsThemAll(rates: (timer: Double, takes: Double)) {
        var model = Model(timer: rates.timer, takes: rates.takes)
        _ = model.run(seconds: 60)
        #expect(model.pace.ticks == 1)
        #expect(Double(model.run(seconds: 60).frames) > 0.995 * 60 * rates.takes)
    }

    /// Fewer than that would no longer look like motion.
    @Test func noDisplayGetsFewerThanOneFrameInFour() {
        var model = Model(timer: 120, takes: 12)
        var most = 0
        for _ in 0..<60 {
            _ = model.run(seconds: 1)
            most = max(most, model.pace.ticks)
        }
        #expect(most == 4)
        model.takes = 120
        _ = model.run(seconds: DisplayPace.patience.upperBound + 1)
        #expect(model.pace.ticks == 1)
    }

    /// The most ticks a frame is given in a minute of frames that are all the same,
    /// without a model behind them.
    private func mostTicks(
        forFramesEvery interval: Double, waiting waited: Double, late: Bool = false,
        startingAt start: Double = 0
    ) -> Int {
        var pace = DisplayPace()
        var most = 0
        for frame in 0..<Int(60 / interval) {
            pace.record(at: start + Double(frame) * interval, waited: waited, late: late, tick: 1.0 / 60)
            most = max(most, pace.ticks)
        }
        return most
    }

    @Test func aSteadyWaitThatLosesNoFramesIsAccepted() {
        #expect(mostTicks(forFramesEvery: 1.0 / 60, waiting: 0.95 / 60) == 1)
    }

    /// Too much work is the resolution ladder's business.
    @Test func aBusyGPUIsNotASlowDisplay() {
        #expect(mostTicks(forFramesEvery: 2.0 / 60, waiting: 1.9 / 60, late: true) == 1)
    }

    @Test(arguments: [0.001, 0.005])
    func aBusyMainThreadIsNotASlowDisplay(waited: Double) {
        #expect(mostTicks(forFramesEvery: 3.0 / 60, waiting: waited) == 1)
    }

    @Test func aHiccupNowAndThenIsNotASlowDisplay() {
        var pace = DisplayPace()
        var now = 0.0
        for frame in 0..<10_000 {
            let isHiccup = frame % 6 == 0
            now += (isHiccup ? 2.0 : 1) / 60
            pace.record(at: now, waited: isHiccup ? 2.0 / 60 : 0.001, late: false, tick: 1.0 / 60)
        }
        #expect(pace.ticks == 1)
    }

    /// The first frame after an hour in the Dock seems to have taken that long.
    @Test func aPauseIsNotASlowDisplay() {
        #expect(mostTicks(forFramesEvery: 1.0 / 60, waiting: 0.95 / 60, startingAt: 3600) == 1)
    }

    /// A second slow spell is over as soon as the first was.
    @Test func aFastSpellForgetsHowLongTheLastSlowOneWas() {
        var model = Model(timer: 120, takes: 60)
        _ = model.run(seconds: 600)
        model.takes = 120
        _ = model.run(seconds: 65)
        model.takes = 60
        _ = model.run(seconds: DisplayPace.evidence + 0.5)
        #expect(model.pace.ticks == 2)
        model.takes = 120
        _ = model.run(seconds: 3)
        #expect(model.pace.ticks == 1)
    }

    /// An hour in the Dock is not made up for with a burst of frames.
    @Test func aPauseStartsOver() {
        var model = Model(timer: 120, takes: 60)
        _ = model.run(seconds: 5)
        let tick = 1.0 / 120
        let taken = (0..<6).map { model.pace.takes(tickAt: 3600 + Double($0) * tick, every: tick) }
        #expect(taken == [true, false, true, false, true, false])
    }

    /// Nobody knows whether the timer slows down together with the display.
    @Test func aTimerThatSlowsDownTooLosesNoTick() {
        var pace = DisplayPace()
        var frame = 0
        while pace.ticks == 1, frame < 1000 {
            frame += 1
            pace.record(at: Double(frame) / 60, waited: 1.0 / 60, late: false, tick: 1.0 / 120)
        }
        #expect(pace.ticks == 2)
        // The next one is left out, because the queue is full.
        let taken = (2...600).map { pace.takes(tickAt: Double(frame + $0) / 60, every: 1.0 / 120) }
        #expect(!taken.contains(false))
    }
}
