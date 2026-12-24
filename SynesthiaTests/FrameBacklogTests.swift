import Testing

@testable import Synesthia

/// Tests for the decision to leave a frame out when they pile up.
///
/// The queue here is a model of the real one: the display takes a frame each
/// refresh, and a full queue makes the canvas wait for that.
@MainActor
struct FrameBacklogTests {

    private let period = 1.0 / 60

    /// Draws `count` refreshes against a queue already `queued` frames deep.
    /// Returns how many frames were left out and how deep the queue ended up.
    private func run(
        _ backlog: inout FrameBacklog, refreshes count: Int, queued: Int, late: Bool = false
    ) -> (skipped: Int, queued: Int) {
        var queued = queued
        var skipped = 0
        for _ in 0..<count {
            if backlog.takeSkip() {
                skipped += 1
                queued = max(queued - 1, 0)
            } else {
                backlog.record(waited: queued > 0 ? period * 0.95 : 0.0002, late: late, period: period)
            }
        }
        return (skipped, queued)
    }

    @Test func aFullQueueIsEmptiedWithinAFewFrames() {
        var backlog = FrameBacklog()
        let after = run(&backlog, refreshes: 15, queued: 2)
        #expect(after.queued == 0)
        #expect(after.skipped == 2)
    }

    @Test func aHealthyCanvasLosesNothing() {
        var backlog = FrameBacklog()
        #expect(run(&backlog, refreshes: 10_000, queued: 0).skipped == 0)
    }

    /// One slow frame is over by the time anything could be done about it.
    @Test func aSingleWaitIsIgnored() {
        var backlog = FrameBacklog()
        for _ in 0..<100 {
            backlog.record(waited: period, late: false, period: period)
            for _ in 0..<5 { backlog.record(waited: 0, late: false, period: period) }
        }
        let skip = backlog.takeSkip()
        #expect(!skip)
    }

    /// Too much work is the resolution ladder's business.
    @Test func waitingForABusyGPUIsNotABacklog() {
        var backlog = FrameBacklog()
        #expect(run(&backlog, refreshes: 1_000, queued: 2, late: true).skipped == 0)
    }

    /// A display that makes every frame wait, whatever is done about it. Ten
    /// minutes of that may cost a handful of frames.
    @Test func aWaitThatNeverEndsIsAccepted() {
        var backlog = FrameBacklog()
        #expect(run(&backlog, refreshes: 36_000, queued: .max).skipped < 25)
    }

    /// An evening of menus: each stall is cleared as fast as the first.
    @Test func laterStallsAreClearedJustAsFast() {
        var backlog = FrameBacklog()
        for _ in 0..<50 {
            #expect(run(&backlog, refreshes: 15, queued: 2).queued == 0)
            _ = run(&backlog, refreshes: 300, queued: 0)
        }
    }
}
