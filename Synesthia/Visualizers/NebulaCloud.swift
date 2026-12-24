/// Nebula's particles, reduced to the ones that differ.
///
/// Density deals out up to 131,072 particles, and all that sets one apart when
/// it is seeded is its band (`index % 64`) and `fract(index × 443.897)`, the
/// only part of the seed hash the index goes into. In single precision that
/// product runs out of fraction bits as the index grows: past 2,362 the
/// fraction is a multiple of ⅛, and from 18,898 on it is always zero. So seeds
/// repeat, and the whole cloud comes to 1,794 different particles, its *motes*.
/// Each is simulated and drawn once, and its light is multiplied by the number
/// of particles it stands for.
///
/// Every mote is stepped in every frame, even one that stands for no particle at
/// the current Density. So particles that are alike never part: one that the
/// slider brings back is where its mote has been all along.
///
/// **The pile-ups are the look, not an accident to fix.** At the default
/// density 64 motes, one per band, hold six in seven of the particles, and they
/// are the big glowing knots the picture is built around. A hash that told every
/// particle apart would draw an even haze of dust instead.
nonisolated struct NebulaCloud {
    /// The most particles Density can ask for.
    static let particleLimit = 1 << 17
    private static let bandCount = 64
    /// The first index at which `index × 443.897` reaches 2²³, where a Float
    /// has no fraction bits left. From here on a particle's band says
    /// everything about it.
    private static let firstWholeProduct = 18_898

    /// A particle of each kind: the index `nebulaSeed` seeds the mote from.
    /// `kNebulaHeavyMotes` counts on the first 64 being the heavy ones, in band
    /// order. The table goes to the GPU through `setBytes`, which takes up to
    /// 4 KB.
    let seeds: [UInt16]
    /// Which mote each particle below `firstWholeProduct` is.
    private let mote: [UInt16]

    init() {
        var seeds: [UInt16] = []
        // Keyed by band and fraction.
        var known: [SIMD2<Float>: UInt16] = [:]
        func mote(for index: Int) -> UInt16 {
            let product = Float(index) * 443.897
            let kind = SIMD2(Float(index % Self.bandCount), product - product.rounded(.down))
            if let mote = known[kind] { return mote }
            let mote = UInt16(seeds.count)
            known[kind] = mote
            seeds.append(UInt16(index))
            return mote
        }
        let firstHeavy = (Self.firstWholeProduct / Self.bandCount + 1) * Self.bandCount
        for band in 0..<Self.bandCount { _ = mote(for: firstHeavy + band) }
        self.mote = (0..<Self.firstWholeProduct).map(mote)
        self.seeds = seeds
    }

    /// How many of the first `count` particles each mote stands for.
    func weights(count: Int) -> [UInt16] {
        var weights = [UInt16](repeating: 0, count: seeds.count)
        for index in 0..<min(count, mote.count) {
            weights[Int(mote[index])] += 1
        }
        for index in mote.count..<max(count, mote.count) {
            weights[index % Self.bandCount] += 1
        }
        return weights
    }
}
