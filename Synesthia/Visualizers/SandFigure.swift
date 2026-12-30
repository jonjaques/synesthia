import Foundation
import simd

/// One way for the plate to ring: a wave that stands on it, with as many folds as a flower has petals. The
/// sand goes to where the wave is 0.
///
/// The wave is a sum of Bessel's functions, `orders[n] · J(n · folds, fineness · r) · cos(n · folds ·
/// angle)`. Plane waves from evenly spread directions are easier to come by, but from seven folds on they
/// look like rings.
nonisolated struct SandFigure: Equatable {
    var folds: Int
    /// The wave number at the usual fineness: how many radians of the wave fit into half the height of the
    /// picture.
    var fineness: Float
    /// How much there is of the functions of 0, 1, 2 … times as many folds. One of order n is still 0 closer
    /// to the middle than n / fineness. So the first few make the figure, and `waves` adds the ones that
    /// begin beside it.
    var orders: [Float]

    /// Enough for a window of 32:9. With fewer, the sides of one show the waves themselves.
    static let waveCount = 80
    /// How far its corners are from the middle.
    private static let corner: Float = 3.9

    /// The same as plane waves, which is what a shader can add up: which way each goes, times the wave
    /// number, and how much of it is a cosine and a sine. Every figure is about as strong.
    ///
    /// - Parameter finer: 1, or how many times as fine the figure is than usual.
    func waves(finer: Float) -> [SIMD4<Float>] {
        // Without the outer ones the sides of a wide window have nothing but arcs, one next to the other. How
        // many there are doesn't go by `finer`, or it would change how strong the middle is.
        let last = max(Int(fineness * Self.corner) / folds, orders.count - 1)
        let all = orders + (orders.count..<(last + 1)).map { ($0 * 5 / 3) % 2 == 0 ? -1.7 : 1.7 }
        var waves = (0..<Self.waveCount).map { index in
            let angle = Float.pi * (Float(index) + 0.5) / Float(Self.waveCount)
            var (cosine, sine) = (all[0], Float(0))
            for (order, share) in all.enumerated().dropFirst() {
                let turns = order * folds
                let part = 2 * share * cos(Float(turns) * angle)
                switch turns % 4 {
                case 0: cosine += part
                case 1: sine += part
                case 2: cosine -= part
                default: sine -= part
                }
            }
            return SIMD4(sin(angle) * fineness * finer, cos(angle) * fineness * finer, cosine, sine)
        }
        let power = waves.reduce(Float(0)) { $0 + $1.z * $1.z + $1.w * $1.w } / 2
        let even = 1 / power.squareRoot()
        for index in waves.indices { waves[index] *= SIMD4(1, 1, even, even) }
        return waves
    }

    // Picked by eye out of a few hundred. A good one has something large: a field around the middle where the
    // plate hardly moves, which takes small first shares. Around it are thin lines and open cells, and no two
    // lines are close together. A first share of 0 puts a heap of sand right into the middle.

    /// From the fewest folds to the most.
    static let all: [[SandFigure]] = [
        [
            SandFigure(folds: 3, fineness: 9.5, orders: [0.5, 0.2, -1.7, 1.8, 1.8, -0.3]),
            SandFigure(folds: 3, fineness: 9.5, orders: [-0.6, 0.6, 1.9, -1.7, -0.4, 1.5]),
            SandFigure(folds: 3, fineness: 9.5, orders: [-0.7, 0.1, 0.2, -1.2, 0, -1.5]),
        ],
        [
            SandFigure(folds: 4, fineness: 10, orders: [-0.5, 0.5, 1.6, -1.9, -1.5]),
            SandFigure(folds: 4, fineness: 10, orders: [-0.4, 0.1, -1.9, -0.2, -1.5]),
            SandFigure(folds: 4, fineness: 10, orders: [-0.9, -0.1, -1.5, 1.6, 1.9]),
        ],
        [
            SandFigure(folds: 5, fineness: 11, orders: [-0.3, 0.4, 1.5, 1.9, 1.8]),
            SandFigure(folds: 5, fineness: 11, orders: [0.5, -0.1, 1.7, -1.1, 0.4]),
            SandFigure(folds: 5, fineness: 11, orders: [-0.4, 0.2, -1.4, 0.9, -0.2]),
        ],
        [
            SandFigure(folds: 6, fineness: 12, orders: [0.5, -0.2, 1.9, -1.3]),
            SandFigure(folds: 6, fineness: 12, orders: [0.3, 0.4, 1.9, -0.1]),
            SandFigure(folds: 6, fineness: 12, orders: [0.3, -0.5, 1.7, 1.5]),
        ],
        [
            SandFigure(folds: 7, fineness: 13, orders: [-0.5, -0.3, -1.7, -1.5]),
            SandFigure(folds: 7, fineness: 13, orders: [0.4, 1.6, -1.8, 1.5, 1]),
            SandFigure(folds: 7, fineness: 13, orders: [-0.4, 0.5, -1.7, -0.3]),
        ],
        [
            SandFigure(folds: 8, fineness: 14.5, orders: [0.3, 0.9, -1.5, 1]),
            SandFigure(folds: 8, fineness: 14.5, orders: [0.4, -0.7, 1.9, -0.7]),
            SandFigure(folds: 8, fineness: 14.5, orders: [0.5, 0.6, -1.9, 1.9]),
        ],
        [
            SandFigure(folds: 9, fineness: 16, orders: [0.3, -0.9, 1.6, -1.6]),
            SandFigure(folds: 9, fineness: 16, orders: [-0.4, 0.6, 1.8, -0.9]),
            SandFigure(folds: 9, fineness: 16, orders: [0.4, -0.5, -1.7, 1.2]),
        ],
        [
            SandFigure(folds: 10, fineness: 17, orders: [0.3, -1.1, 1.7, 0.2]),
            SandFigure(folds: 10, fineness: 17, orders: [-0.4, 0.7, 2, 0.2]),
            SandFigure(folds: 10, fineness: 17, orders: [0.4, 0.5, 1.8, -1.9]),
        ],
    ]

    /// Twelve folds, and only a Drop has them. They take turns, or every Drop would look like the last one.
    static let ofADrop: [SandFigure] = [
        SandFigure(folds: 12, fineness: 19, orders: [0.3, -1, 1.8, 0.7]),
        SandFigure(folds: 12, fineness: 19, orders: [0.3, -0.8, -1.8, -1.5]),
        SandFigure(folds: 12, fineness: 19, orders: [0.4, -0.9, 1.4, -1.1]),
    ]
}
