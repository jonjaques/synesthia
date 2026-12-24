import Foundation
import Testing

@testable import Synesthia

/// Tests for how far the canvas can shrink before anyone could see it: the
/// panel's own resolution. Display modes come from firmware, so the odd answers
/// matter as much as the ordinary ones.
@MainActor
struct PanelPixelsTests {

    private func scale(
        _ points: (CGFloat, CGFloat), at backingScale: CGFloat = 2, native: [(CGFloat, CGFloat)]
    )
        -> CGFloat
    {
        PanelPixels.scale(
            points: CGSize(width: points.0, height: points.1), backingScale: backingScale,
            native: native.map { CGSize(width: $0.0, height: $0.1) })
    }

    @Test func aPanelDrawnOneToOneIsLeftAlone() {
        // 14" MacBook Pro at its default setting.
        #expect(scale((1512, 982), native: [(3024, 1964)]) == 1)
    }

    @Test func aScaledModeStopsAtThePanel() {
        // 15" MacBook Air at its default setting.
        let air = scale((1710, 1107), native: [(2880, 1864), (2880, 1864)])
        #expect(abs(air - 2880.0 / 3420) < 0.001)
        // A 4K monitor that looks like 1440p.
        #expect(abs(scale((2560, 1440), native: [(3840, 2160)]) - 0.75) < 0.001)
    }

    /// A display can call several modes native. The largest is the panel, and the
    /// side that is scaled down the most decides.
    @Test func theLargestNativeModeCounts() {
        let scale = scale((1920, 1200), native: [(2880, 1620), (3024, 1964)])
        #expect(abs(scale - 3024.0 / 3840) < 0.001)
    }

    /// "Larger Text" draws fewer pixels than the panel has. There is nothing
    /// to save, and drawing more would be the opposite of the point.
    @Test func aModeSmallerThanThePanelStaysAsItIs() {
        #expect(scale((1280, 828), native: [(2880, 1864)]) == 1)
    }

    @Test func aDisplayOnItsSideIsMeasuredTheRightWayRound() {
        #expect(abs(scale((1440, 2560), native: [(3840, 2160)]) - 0.75) < 0.001)
    }

    @Test func aDisplayWithNoNativeModeKeepsItsBacking() {
        #expect(scale((1920, 1080), native: []) == 1)
    }

    /// Some monitors call a smaller mode native. On an unscaled display that
    /// claim can only be wrong.
    @Test func anUnscaledDisplayIsTakenAtItsWord() {
        #expect(scale((2560, 1440), at: 1, native: [(1920, 1080)]) == 1)
    }

    @Test func nonsenseFromTheFirmwareHasAFloor() {
        #expect(scale((2560, 1440), native: [(640, 480)]) == 0.5)
    }
}
