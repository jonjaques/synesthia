import Foundation
import Testing

@testable import Synesthia

/// Tests for the adaptive-resolution decision.
///
/// The part worth pinning is that it settles. A scale that ping-pongs between
/// two rungs every half second looks like the app breathing, and one that
/// drops for a passing load and never comes back is a blurry app on a Mac with
/// power to spare.
@MainActor
struct RenderScaleLadderTests {

    /// One refresh at 60 Hz.
    private let period = 1.0 / 60
    private let patience = RenderScaleLadder.patience.lowerBound

    /// One frame, this many refreshes after the last. The draw of that one took
    /// all the while, unless the main thread was `elsewhere`.
    private func frame(
        _ ladder: inout RenderScaleLadder, refreshes: Double = 1, elsewhere: Bool = false, late: Bool = false
    ) {
        let interval = refreshes * period
        ladder.record(
            interval: interval, lastDraw: elsewhere ? 0.003 : interval, late: late, period: period)
    }

    /// Half a second in which `lost` refreshes got no frame, and this share of
    /// the rest found the GPU busy with the last one.
    private func window(_ ladder: inout RenderScaleLadder, lost: Int = 0, late share: Double = 0) {
        let frames = 30 - lost
        for i in 0..<frames {
            frame(&ladder, refreshes: 30 / Double(frames), late: Double(i) < Double(frames) * share)
        }
        ladder.adjust()
    }

    private func overload(_ ladder: inout RenderScaleLadder) {
        window(&ladder, lost: 5, late: 0.7)
    }

    // MARK: - Going down

    @Test func itStartsAtFullResolution() {
        #expect(RenderScaleLadder().scale == 1.0)
        #expect(RenderScaleLadder.scales.last == 1.0)
    }

    @Test func lostRefreshesWithABusyGPUStepDown() {
        var ladder = RenderScaleLadder()
        overload(&ladder)
        #expect(ladder.scale == RenderScaleLadder.scales.dropLast().last)
    }

    /// macOS slows the clock until frames only just make it. Some don't, at
    /// 120 Hz especially, and nobody can tell.
    @Test func aDownClockedGPUIsNotAnOverload() {
        var ladder = RenderScaleLadder()
        for _ in 0..<50 { window(&ladder, late: 0.6) }
        #expect(ladder.scale == 1.0)
    }

    /// The mildest overload seen on a real screen, and what comes closest to it
    /// without being one.
    @Test(arguments: [
        (lost: 0.9, late: 0.28, overloaded: true),
        (lost: 0.3, late: 0.28, overloaded: false),
        (lost: 0.9, late: 0.2, overloaded: false),
    ])
    func whereTheLineIs(lost: Double, late: Double, overloaded: Bool) {
        var ladder = RenderScaleLadder()
        for i in 0..<29 { frame(&ladder, refreshes: 1 + lost / 29, late: Double(i) < 29 * late) }
        ladder.adjust()
        #expect((ladder.scale < 1) == overloaded)
    }

    /// Every third frame is heavy. The frame after it has nothing to wait for,
    /// so the lost refresh always arrives with a frame that isn't late.
    @Test func unevenLoadsAreStillOverloads() {
        var ladder = RenderScaleLadder()
        for _ in 0..<6 {
            frame(&ladder)
            frame(&ladder, late: true)
            frame(&ladder, refreshes: 2.6)
        }
        ladder.adjust()
        #expect(ladder.scale < 1)
    }

    /// The display's timer only ticks on refreshes, so a draw that the GPU holds
    /// up for one and a bit costs all of the second.
    @Test func aDrawThatEndsPartwayLosesTheWholeRefresh() {
        var ladder = RenderScaleLadder()
        for _ in 0..<15 {
            ladder.record(interval: 2 * period, lastDraw: 1.4 * period, late: true, period: period)
        }
        ladder.adjust()
        #expect(ladder.scale < 1)
    }

    /// Draws start a little after the refresh, some more than others. It evens
    /// out over a window, but not over its late frames alone.
    @Test func unevenDrawsAreNotLostRefreshes() {
        var ladder = RenderScaleLadder()
        for i in 0..<30 { frame(&ladder, refreshes: i % 2 == 0 ? 1.2 : 0.8, late: i % 2 == 0) }
        ladder.adjust()
        #expect(ladder.scale == 1.0)
    }

    /// A menu opens, or the window is covered for five minutes, while a third
    /// of the frames are late anyway. Fewer pixels wouldn't help.
    @Test(arguments: [1.6, 2, 4, 14.4, 40, 18000])
    func timeSpentOutsideTheDrawIsNotLost(stall: Double) {
        var ladder = RenderScaleLadder()
        for i in 0..<27 { frame(&ladder, late: i % 3 == 0) }
        frame(&ladder, refreshes: stall, elsewhere: true)
        // The display's timer doesn't shift, so the next one comes early.
        frame(&ladder, refreshes: 1 - stall.truncatingRemainder(dividingBy: 1))
        ladder.adjust()
        #expect(ladder.scale == 1.0)
    }

    /// The frames already queued at the old size finish late at the new one.
    /// Blaming the new size for them would overshoot it.
    @Test func theOldSizesBacklogIsNotHeldAgainstTheNewOne() {
        var ladder = RenderScaleLadder()
        overload(&ladder)
        let stepped = ladder.scale
        for _ in 0..<5 { frame(&ladder, refreshes: 3, late: true) }
        for _ in 0..<14 { frame(&ladder) }
        ladder.adjust()
        #expect(ladder.scale == stepped)
    }

    @Test func itStopsAtTheBottomRung() {
        var ladder = RenderScaleLadder()
        for _ in 0..<20 { overload(&ladder) }
        #expect(ladder.scale == RenderScaleLadder.scales[0])
    }

    /// At 4 fps a window holds two frames. Acting on so few would be acting on
    /// noise, but dropping them would leave the slowest Macs, the ones that
    /// need this most, at full resolution forever.
    @Test func aCrawlingMacStillStepsDown() {
        var ladder = RenderScaleLadder()
        for i in 1...10 {
            #expect(ladder.scale == 1.0, "\(i - 1) frames are not evidence")
            frame(&ladder, refreshes: 15, late: true)
            if i.isMultiple(of: 2) { ladder.adjust() }
        }
        #expect(ladder.scale < 1.0, "ten are, however long they took")
    }

    // MARK: - Coming back up

    @Test func itRecoversFromAPassingLoad() {
        var ladder = RenderScaleLadder()
        for _ in 0..<4 { overload(&ladder) }
        #expect(ladder.scale == 0.5)
        for _ in 0..<(4 * patience) { window(&ladder) }
        #expect(ladder.scale == 1.0)
    }

    /// Calm from before an overload doesn't count toward the way back.
    @Test func anOverloadEndsACalmSpell() {
        var ladder = RenderScaleLadder()
        overload(&ladder)
        for _ in 1..<patience { window(&ladder) }
        overload(&ladder)
        let held = ladder.scale
        for _ in 1..<patience { window(&ladder) }
        #expect(ladder.scale == held)
        window(&ladder)
        #expect(ladder.scale > held)
    }

    /// A Mac that can hold every rung but the top one. It has to keep trying,
    /// since nothing says the load won't lift, but every try is visible, so
    /// they must thin out.
    @Test func lostBetsThinOut() {
        var ladder = RenderScaleLadder()
        var climbs: [Int] = []
        for w in 0..<1200 {
            let before = ladder.scale
            if before == 1 { overload(&ladder) } else { window(&ladder) }
            if ladder.scale > before { climbs.append(w) }
        }
        let gaps = zip(climbs.dropFirst(), climbs).map { $0 - $1 }
        #expect(climbs.count <= 15, "in ten minutes")
        #expect(gaps == gaps.sorted(), "no wait is shorter than the one before")
        #expect(gaps.last! >= RenderScaleLadder.patience.upperBound)
    }

    /// A Mac that holds 0.625, and 0.75 only until something disturbs it. Each
    /// lost bet on 0.875 takes 0.75 with it.
    @Test func lostBetsThatCostTwoRungsThinOutToo() {
        var ladder = RenderScaleLadder()
        var changes = 0
        var cameDown = false
        for _ in 0..<1200 {
            let before = ladder.scale
            if before >= 0.875 || (before == 0.75 && cameDown) { overload(&ladder) } else { window(&ladder) }
            cameDown = ladder.scale < before
            if ladder.scale != before { changes += 1 }
        }
        #expect(changes <= 60, "in ten minutes")
    }

    /// A size that fails a few seconds after the climb was still a bad bet.
    @Test func aClimbThatFailsSoonIsHeldAgainstTheNextOne() {
        var ladder = RenderScaleLadder()
        overload(&ladder)
        for _ in 0..<patience { window(&ladder) }
        #expect(ladder.scale == 1)
        for _ in 0..<10 { window(&ladder) }
        overload(&ladder)
        for _ in 1..<(2 * patience) { window(&ladder) }
        #expect(ladder.scale < 1)
        window(&ladder)
        #expect(ladder.scale == 1)
    }

    /// Trouble long after a climb isn't that climb's fault, and shouldn't make
    /// the way back slower.
    @Test func aClimbThatLastedIsNotHeldAgainstTheNextOne() {
        var ladder = RenderScaleLadder()
        for _ in 0..<4 {
            overload(&ladder)
            #expect(ladder.scale < 1)
            for _ in 0..<patience { window(&ladder) }
            #expect(ladder.scale == 1)
            for _ in 0...RenderScaleLadder.trialLength { window(&ladder) }
        }
    }

    /// Two minutes at a size the Mac just about held, and then the load is gone.
    @Test(arguments: [0.5, 0.625, 0.75, 0.875])
    func aLongLoadIsForgottenSoonAfterItEnds(fits: CGFloat) {
        var ladder = RenderScaleLadder()
        for _ in 0..<240 { if ladder.scale > fits { overload(&ladder) } else { window(&ladder) } }
        var windows = 0
        while ladder.scale < 1, windows < 2000 {
            window(&ladder)
            windows += 1
        }
        #expect(windows <= 140)
        // And once it is back for good, the next passing load costs seconds.
        for _ in 0...RenderScaleLadder.trialLength { window(&ladder) }
        for _ in 0..<4 { overload(&ladder) }
        for _ in 0..<(4 * patience) { window(&ladder) }
        #expect(ladder.scale == 1)
    }

    // MARK: - With a second visualizer

    /// Half a second at full speed.
    private func window(_ ladders: inout RenderScaleLadders, isOverloaded: Bool, rate: Int = 60) {
        let frames = isOverloaded ? 25 : 30
        for i in 0..<frames {
            let interval = 30 / Double(frames) * period
            ladders.record(
                at: rate, interval: interval, lastDraw: interval, late: isOverloaded && i % 4 != 0,
                period: period)
        }
        ladders.adjust(at: rate)
    }

    /// Two are too much for this Mac, and one isn't.
    @Test func whatTwoCostSaysNothingAboutOne() {
        var ladders = RenderScaleLadders()
        ladders.follow(turn: 1, isShared: false)
        window(&ladders, isOverloaded: true)
        for _ in 0..<2 { window(&ladders, isOverloaded: false) }
        let alone = ladders.scale(at: 60)
        #expect(alone < 1)

        for _ in 0..<3 {
            ladders.follow(turn: 1, isShared: true)
            #expect(ladders.scale(at: 60) == alone || ladders.scale(at: 60) < alone, "it isn't reset")
            window(&ladders, isOverloaded: true)
        }
        #expect(ladders.scale(at: 60) < alone, "it steps in for the two")

        ladders.follow(turn: 1, isShared: false)
        #expect(ladders.scale(at: 60) == alone)
        // What the GPU still has to finish of the two isn't held against the one.
        for _ in 0..<RenderScaleLadder.settlingFrames {
            ladders.record(
                at: 60, interval: 3 * period, lastDraw: 3 * period, late: true, period: period)
        }
        for _ in 0..<RenderScaleLadder.minimumFrames {
            ladders.record(at: 60, interval: period, lastDraw: period, late: false, period: period)
        }
        ladders.adjust(at: 60)
        #expect(ladders.scale(at: 60) == alone)
        // And it is as patient as it was: with this one, three calm windows are behind it.
        for _ in 0..<(patience - 3) { window(&ladders, isOverloaded: false) }
        #expect(ladders.scale(at: 60) > alone)
    }

    /// Another one has the canvas to itself now, and may cost far less.
    @Test func eachVisualizerStartsAtFullSize() {
        var ladders = RenderScaleLadders()
        ladders.follow(turn: 1, isShared: true)
        for _ in 0..<3 { window(&ladders, isOverloaded: true) }
        #expect(ladders.scale(at: 60) < 1)
        ladders.follow(turn: 2, isShared: false)
        #expect(ladders.scale(at: 60) == 1)
        // And what was before the second one doesn't come back either.
        window(&ladders, isOverloaded: true)
        ladders.follow(turn: 2, isShared: false)
        #expect(ladders.scale(at: 60) < 1)
    }

    @Test func aFrameRateHasALadderOfItsOwn() {
        var ladders = RenderScaleLadders()
        window(&ladders, isOverloaded: true, rate: 120)
        #expect(ladders.scale(at: 120) < 1)
        #expect(ladders.scale(at: 60) == 1)
    }
}
