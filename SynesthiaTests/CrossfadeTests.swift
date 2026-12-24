import Testing
import simd

@testable import Synesthia

/// Tests for the timing of a crossfade. What it looks like is up to
/// `crossfadeFragment`, and to somebody watching it.
@MainActor
struct CrossfadeTests {

    /// Seconds until it is over, at a given frame rate.
    private func length(_ fade: Crossfade, fps: Double) -> Double {
        var fade = fade
        var frames = 0.0
        while !fade.isOver, frames < 10_000 {
            fade.advance(by: 1 / fps)
            frames += 1
        }
        return frames / fps
    }

    @Test func itLastsAsLongAtAnyFrameRate() {
        for fps in [30.0, 60, 120] {
            #expect(abs(length(Crossfade(isCalm: false), fps: fps) - Crossfade.duration) < 1.5 / fps)
            #expect(abs(length(Crossfade(isCalm: true), fps: fps) - Crossfade.calmDuration) < 1.5 / fps)
        }
    }

    /// The first frame is the old picture and the last is the new one.
    @Test func itStartsAtZeroAndEndsAtOne() {
        var fade = Crossfade(isCalm: false)
        #expect(fade.progress == 0)
        fade.advance(by: 100)
        #expect(fade.progress == 1)
        #expect(fade.isOver)
    }

    /// Somebody flipping through the visualizers waits for the fade under way, so
    /// that wait has to be too short to notice. It still only goes forward.
    @Test func aThirdPickHurriesItWithoutAJump() {
        var fade = Crossfade(isCalm: false)
        fade.advance(by: Crossfade.duration / 4)
        let before = fade.progress
        fade.finishSoon()
        #expect(fade.progress == before)
        #expect(length(fade, fps: 60) < 0.3)
    }

    /// The wave runs from the middle to the corners, which are at distance 1 on a
    /// canvas of any shape. Closer, and it would be over before it got there.
    @Test func theCornersAreAtDistanceOne() {
        for (width, height) in [(1920, 1080), (400, 1600), (1, 1), (0, 0)] {
            let frame = CrossfadeRenderer.Frame(Crossfade(isCalm: true), width: width, height: height)
            #expect(abs(simd_length(frame.reach) - 1) < 1e-5)
            #expect(frame.isCalm == 1)
        }
    }

    /// `CrossfadeFrame` in Shaders.metal.
    @Test func theFrameMatchesTheShader() {
        #expect(MemoryLayout<CrossfadeRenderer.Frame>.stride == 16)
        #expect(MemoryLayout<CrossfadeRenderer.Frame>.offset(of: \.progress) == 8)
        #expect(MemoryLayout<CrossfadeRenderer.Frame>.offset(of: \.isCalm) == 12)
    }
}
