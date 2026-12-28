import Testing

@testable import Synesthia

/// Tests for the parts of the console that have a right answer: how a frame's
/// quads are dealt out, and what makes the baked furniture stale. How any of it
/// *looks* is the shader's business.
@MainActor
@Suite(.takesTurns)
struct BarsVisualizerTests {

    private typealias Quads = BarsVisualizer.Quads
    private typealias Furniture = BarsVisualizer.Furniture

    // MARK: - The state

    /// Hand-transcribed from the `kBars…` offsets in Bars.metal. Every value
    /// after one that moved would drive the wrong piece of the console.
    @Test func stateLayoutMatchesTheShaderConstants() {
        #expect(BarsVisualizer.Slot.heights == 0)
        #expect(BarsVisualizer.Slot.peaks == 64)
        #expect(BarsVisualizer.Slot.faders == 128)
        #expect(BarsVisualizer.Slot.knobs == 144)
        #expect(BarsVisualizer.Slot.vu == 160)
        #expect(BarsVisualizer.Slot.lamp == 162)
        #expect(BarsVisualizer.Slot.spill == 163)
        #expect(BarsVisualizer.Slot.count == 355)
        // It travels through `setBytes`, which refuses more than 4 KB.
        #expect(BarsVisualizer.Slot.count * MemoryLayout<Float>.stride <= 4_096)
    }

    // MARK: - Quads

    /// Hand-transcribed from Bars.metal (`kBarsSweepStrips`, `kBarsTubeRows`,
    /// `kBarsCapRows`, and the vertex functions that take the instance index
    /// apart), for the same reason as `optionSlotsMatchTheShaderConstants`. Too
    /// few quads leave a hole, and shifted ones draw the wrong thing.
    @Test func quadsAreDealtOutTheWayTheShaderTakesThemApart() {
        let quads = Quads(columns: 40, segments: 22, channels: 8)
        #expect(quads.console == 0..<58)  // 16 strips of sweep, 40 wedges of desk, 2 of floor
        #expect(quads.faders == 0..<8)
        #expect(quads.knobs == 8..<16)
        #expect(quads.meters == 0..<4)
        #expect(quads.needles == 4..<6)
        #expect(quads.clusters == 6..<8)
        #expect(quads.scope == 8..<9)
        #expect(quads.bay == 9..<10)
        #expect(quads.leds == 0..<880)  // 22 rows of 40
        #expect(quads.lamps == 880..<1040)  // the over-lamps and 3 rows of peak caps
        #expect(quads.reflection == 1040..<1360)  // 8 rows
    }

    @Test(arguments: [0, 1])
    func aColumnWithoutSegmentsIsFortyRowsTall(segments: Int) {
        let quads = Quads(columns: 64, segments: segments, channels: 4)
        #expect(quads.leds == 0..<(64 * 40))
        #expect(quads.lamps.lowerBound == quads.leds.upperBound)
        #expect(quads.reflection.lowerBound == quads.lamps.upperBound)
    }

    // MARK: - The bake

    /// A change the bake doesn't notice is a picture that stays wrong.
    @Test func aNewWindowPaletteOrOptionMakesTheFurnitureStale() {
        var u = VizUniforms()
        u.resolution = SIMD2(2880, 1800)
        let baked = Furniture(u)

        var resized = u
        resized.resolution.y += 1
        #expect(Furniture(resized) != baked)

        var recolored = u
        recolored.palette += 1
        #expect(Furniture(recolored) != baked)

        // Another cover with the same palette, and every step on the way to it.
        let red = CoverColors([0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
        let blue = CoverColors([0.2, 0.4, 0.9], [0.3, 0.8, 0.9], [0.5, 0.4, 0.9], [0.8, 0.8, 0.9])
        var covered = u
        covered.palette = Float(Palettes.cover)
        covered.cover = red
        let reds = Furniture(covered)
        covered.cover = red.mixed(with: blue, 0.01)
        #expect(Furniture(covered) != reds)
        covered.cover = blue
        #expect(Furniture(covered) != reds)

        for option in BarsVisualizer.descriptor.options {
            var changed = u
            changed[parameter: option.slot] += 0.01
            #expect(Furniture(changed) != baked, "\(option.id) doesn't redraw the furniture")
        }
    }

    /// And the other way around: anything that moves with the music would have
    /// the whole console drawn again on every frame.
    @Test func timeAndMusicLeaveTheFurnitureAlone() {
        var u = VizUniforms()
        u.resolution = SIMD2(2880, 1800)
        let baked = Furniture(u)

        u.time = 100
        u.dt = 1.0 / 60
        u.bass = 1
        u.level = 1
        u.beat = 1
        u.beats = 100.5
        u.centroid = 0.8
        u.sensitivity = 3
        u.speed = 2
        // A new song brings a new cover, but this isn't drawn in its colors.
        u.cover = CoverColors([0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
        #expect(Furniture(u) == baked)
    }
}
