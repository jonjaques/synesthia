import Testing

@testable import Synesthia

/// Tests for what makes the baked room stale. Where everything lands on the
/// canvas is in `HearthLayoutTests`, and the fire in `HearthFireTests`.
@MainActor
@Suite(.takesTurns)
struct HolidaysVisualizerTests {

    private typealias Bake = HolidaysVisualizer.Bake

    private let decorations = 5  // `kHolidaysDecor` in Holidays.metal

    private func window() -> VizUniforms {
        var u = VizUniforms()
        u.resolution = SIMD2(2880, 1800)
        return u
    }

    /// A change the bake doesn't notice is a picture that stays wrong.
    @Test func aNewSizeOrTheDecorationsRepaintTheRoom() {
        let baked = Bake(window())
        for change: (inout VizUniforms) -> Void in [
            { $0.resolution.x -= 1 }, { $0.resolution.y -= 1 }, { $0[parameter: decorations] = 1 },
        ] {
            var changed = window()
            change(&changed)
            #expect(Bake(changed) != baked)
        }
    }

    /// Painting the room costs ten ordinary frames, so a slider that only
    /// changes the light must not do it on every frame of a drag.
    @Test func everythingElseLeavesTheRoomAlone() {
        let baked = Bake(window())
        var u = window()
        u.time = 100
        u.dt = 1.0 / 60
        u.bass = 1
        u.level = 1
        u.beat = 1
        u.centroid = 0.8
        u.sensitivity = 3
        u.speed = 2
        u.palette = 3
        for option in HolidaysVisualizer.descriptor.options where option.slot != decorations {
            u[parameter: option.slot] += 0.5
        }
        #expect(Bake(u) == baked)
    }
}
