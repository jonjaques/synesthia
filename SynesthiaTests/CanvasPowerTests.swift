import Testing

@testable import Synesthia

/// Tests for what the canvas may spend when nobody is likely to be looking.
@MainActor
struct CanvasPowerTests {

    private func rate(
        _ displayMax: Int = 120, isActive: Bool = true, isLive: Bool = true, silence: Double = 0,
        isFading: Bool = false
    ) -> Int {
        CanvasPower.frameRate(
            displayMax: displayMax, isActive: isActive, isLive: isLive, silence: silence, isFading: isFading)
    }

    @Test func musicInFrontGetsWhateverTheDisplayHas() {
        #expect(rate(120) == 120)
        #expect(rate(60) == 60)
        #expect(rate(120, silence: 5) == 120, "a gap between two songs")
    }

    /// Deliberate, and not to be lifted because drawing has become cheap: behind
    /// another app the canvas saves power, playing, fading or fullscreen.
    @Test func behindAnotherAppItNeverGoesPast30() {
        for isLive in [true, false] {
            for silence in [0.0, 60] {
                for isFading in [true, false] {
                    #expect(
                        rate(isActive: false, isLive: isLive, silence: silence, isFading: isFading) <= 30)
                }
            }
        }
    }

    @Test func withNothingToShowItBacksOff() {
        #expect(rate(isLive: false) == 30)
        // Live, but only listening to a Mac that has gone quiet.
        #expect(rate(silence: 60) == 30)
        #expect(rate(isActive: false, isLive: false) == 15)
    }

    /// Picked by hand with the music paused, a visualizer still arrives smoothly.
    @Test func aCrossfadeInFrontIsNeverChoppy() {
        #expect(rate(isLive: false, isFading: true) == 120)
    }

    @Test func aSlowDisplayIsNeverAskedForMoreThanItHas() {
        for isActive in [true, false] {
            for isFading in [true, false] {
                #expect(rate(12, isActive: isActive, isLive: false, isFading: isFading) == 12)
            }
        }
    }

    @Test func theDisplayStaysOnOnlyForACanvasWithSomethingOnIt() {
        #expect(CanvasPower.keepsDisplayAwake(isVisible: true, silence: 0))
        #expect(CanvasPower.keepsDisplayAwake(isVisible: true, silence: 60), "a break isn't the end")
        #expect(!CanvasPower.keepsDisplayAwake(isVisible: true, silence: 600))
        #expect(!CanvasPower.keepsDisplayAwake(isVisible: false, silence: 0))
    }
}
