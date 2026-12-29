import Testing

@testable import Synesthia

/// Tests for the half of the aurora's stars that has a right answer: which
/// ones there are and where. How bright they burn is the shader's business.
@MainActor
@Suite(.takesTurns)
struct AuroraStarTests {
    private typealias Star = AuroraVisualizer.Star

    /// Hand-transcribed from `AuroraStar` in Aurora.metal. The shader asserts
    /// the size; two fields that trade places would still get past that.
    @Test func layoutMatchesTheShader() {
        #expect(MemoryLayout<Star>.stride == 32)
        #expect(MemoryLayout<Star>.offset(of: \.position) == 0)
        #expect(MemoryLayout<Star>.offset(of: \.cell) == 8)
        #expect(MemoryLayout<Star>.offset(of: \.brightness) == 12)
        #expect(MemoryLayout<Star>.offset(of: \.sparkle) == 16)
        #expect(MemoryLayout<Star>.offset(of: \.size) == 20)
        #expect(MemoryLayout<Star>.offset(of: \.phase) == 24)
        #expect(MemoryLayout<Star>.offset(of: \.gate) == 28)
    }

    /// A window that is dragged wider gets a longer list, and the stars it was
    /// showing have to stay where they are.
    @Test func widerSkyKeepsTheSameStars() {
        let narrow = Star.field(across: 2).filter { $0.position.x <= 2 }
        let wide = Star.field(across: 4).filter { $0.position.x <= 2 }
        #expect(!narrow.isEmpty)
        #expect(narrow.count == wide.count)
        #expect(zip(narrow, wide).allSatisfy { $0.position == $1.position && $0.gate == $1.gate })
    }

    /// Stars fade out toward the ground, and one with no light left would be a
    /// sprite drawn for nothing.
    @Test func everyStarHasSomeLight() {
        let stars = Star.field(across: 2)
        #expect(stars.allSatisfy { $0.brightness > 0 && $0.brightness <= 1 })
        #expect(stars.allSatisfy { $0.position.y > 0.16 })
    }
}
