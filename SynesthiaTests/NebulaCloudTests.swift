import Testing

@testable import Synesthia

/// Nebula draws each distinct particle once and multiplies its light by how
/// many particles are like it. If this table is wrong the picture still looks
/// plausible, only not like the cloud `nebulaSeed` describes, so the bookkeeping
/// is pinned here.
@MainActor
struct NebulaCloudTests {
    private let cloud = NebulaCloud()

    /// What the seed hash can tell a particle by. The factor is hand-transcribed
    /// from `nebulaHash` in Shaders.metal.
    private func kind(_ index: Int) -> SIMD2<Float> {
        let product = Float(index) * 443.897
        return SIMD2(Float(index % 64), product - product.rounded(.down))
    }

    @Test func noTwoMotesAreAlike() {
        #expect(cloud.seeds.count == 1_794)
        #expect(Set(cloud.seeds.map { kind(Int($0)) }).count == cloud.seeds.count)
        // Both tables travel through `setBytes`.
        #expect(cloud.seeds.count * MemoryLayout<UInt16>.stride <= 4_096)
    }

    /// `kNebulaHeavyMotes` in Shaders.metal: the kernel looks for crowds among
    /// the first 64 motes only.
    @Test func theFirst64MotesAreTheHeavyOnes() {
        for band in 0..<64 {
            #expect(kind(Int(cloud.seeds[band])) == SIMD2(Float(band), 0))
        }
        let weights = cloud.weights(count: 91_750)
        #expect(weights[..<64].min()! > 10 * weights[64...].max()!)
    }

    @Test(arguments: [0, 1, 3_000, 13_107, 18_897, 18_898, 18_899, 91_750, 131_072])
    func weightsAddUpToTheCount(count: Int) {
        let weights = cloud.weights(count: count)
        #expect(weights.count == cloud.seeds.count)
        #expect(weights.reduce(0) { $0 + Int($1) } == count)
    }

    /// Adds one particle to the cloud and checks that the mote it went to is
    /// seeded like it.
    @Test(arguments: [0, 63, 64, 2_362, 2_363, 2_585, 7_000, 18_897, 18_898, 91_749, 131_071])
    func aParticleCountsTowardItsOwnKind(index: Int) throws {
        let without = cloud.weights(count: index)
        let with = cloud.weights(count: index + 1)
        let mote = try #require(cloud.seeds.indices.first { with[$0] != without[$0] })
        #expect(with[mote] == without[mote] + 1)
        #expect(kind(Int(cloud.seeds[mote])) == kind(index))
    }
}
