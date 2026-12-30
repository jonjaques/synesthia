import Accelerate
import Foundation
import simd

/// Which notes the two channels are playing, a pair of them in each third of the spectrum: what Lissajous
/// makes its figures of.
///
/// A figure of Jules Lissajous's is what two notes draw when one moves the light from side to side and the
/// other up and down. It closes when their frequencies are in the ratio of two small numbers, which is what
/// makes an interval sound clean, and every interval has a figure of its own: an octave a bow, a fifth a
/// pretzel, a third a net.
nonisolated struct Intervals {
    struct Note: Equatable {
        /// In hertz.
        var frequency: Float = 0
        /// Its energy, in no unit but the same one as the other's.
        var strength: Float = 0
        /// Where it is between left, which is -1, and right, which is 1.
        var place: Float = 0
    }

    /// The two strongest notes of a third of the spectrum, the lower one first. With only one, the second has
    /// no strength.
    struct Pair: Equatable {
        var low = Note()
        var high = Note()
        /// How loud this third is on either side, as the amplitude of a sine.
        var loudness: Float = 0
    }

    /// Two small numbers that a pair of notes comes closest to.
    struct Ratio: Equatable {
        var low = 1
        var high = 1

        /// Those that draw something that one recognizes. With larger numbers it is a net, whose lines are so
        /// close that it only flickers when it turns.
        static let all = [
            (1, 1), (1, 2), (2, 3), (3, 4), (3, 5), (1, 3), (4, 5), (2, 5), (5, 6), (1, 4),
        ].map { Ratio(low: $0.0, high: $0.1) }
        /// Those with few lines, for a figure that is small or that nobody should have to look hard at.
        static let open = [(1, 1), (1, 2), (2, 3), (3, 4), (1, 3), (2, 5)].map {
            Ratio(low: $0.0, high: $0.1)
        }

        /// For two notes that are so many times as far apart. A simple one may be off by a little more,
        /// because nobody sees by how much and everybody sees how simple it is. `last` is what it was before,
        /// and what it won't be again.
        init(_ factor: Float, among ratios: [Ratio] = Ratio.all, after last: Ratio? = nil) {
            var octaves = log2(max(factor, 1))
            while octaves > 2.2 { octaves -= 1 }
            func fault(_ ratio: Ratio) -> Float {
                12 * abs(log2(Float(ratio.high) / Float(ratio.low)) - octaves)
                    + 0.03 * Float(ratio.low + ratio.high)
            }
            self = ratios.filter { $0 != last }.min { fault($0) < fault($1) }!
        }

        init(low: Int, high: Int) { (self.low, self.high) = (low, high) }
    }

    /// Where one third ends and the next begins, in hertz.
    static let edges: [Float] = [35, 240, 2_000, 10_000]

    private static let count = AudioSnapshot.stereoCount
    /// The window: how many samples it comes up over, and how many it goes down over again just before the newest one.
    /// Those that it counts most are 10 ms old. With one that is the same on both sides they are 43 ms old, and in
    /// the test songs the notes on a beat were nearly always those from before it. A shorter one can't tell
    /// apart what is close together.
    private static let (rise, fall) = (3000, 500)
    private let transform: vDSP.DiscreteFourierTransform<Float>
    private let window: [Float]
    /// The sum of its squares, and the sample in its middle.
    private let power: Float
    private let middle: Float
    private var (left, right) = ([Float](repeating: 0, count: count), [Float](repeating: 0, count: count))
    private var (real, imaginary) = ([Float](repeating: 0, count: count), [Float](repeating: 0, count: count))
    /// The energy of both sides together, and what the left has less than the right, bin by bin.
    private var energy = [Float](repeating: 0, count: count / 2)
    private var balance = [Float](repeating: 0, count: count / 2)
    private var rate = 0.0

    init() {
        // It only throws for a length that it can't do.
        transform = try! vDSP.DiscreteFourierTransform(
            count: Self.count, direction: .forward, transformType: .complexComplex, ofType: Float.self)
        let window = (0..<Self.count).map { sample -> Float in
            let (after, before) = (sample - (Self.count - Self.rise - Self.fall), Self.count - sample)
            let way = min(Float(after) / Float(Self.rise), Float(before) / Float(Self.fall))
            return 0.5 - 0.5 * cos(.pi * simd_clamp(way, 0, 1))
        }
        self.window = window
        power = vDSP.sumOfSquares(window)
        middle = window.indices.reduce(Float(0)) { $0 + Float($1) * window[$1] } / vDSP.sum(window)
    }

    /// The pairs of the bass, the middle and the treble in these samples.
    mutating func listen(to stereo: [SIMD2<Float>], rate: Double) -> [Pair] {
        self.rate = rate
        guard stereo.count == Self.count, rate > 0 else { return Array(repeating: Pair(), count: 3) }
        stereo.withUnsafeBytes { bytes in
            let floats = bytes.bindMemory(to: Float.self).baseAddress!
            vDSP_vmul(floats, 2, window, 1, &left, 1, vDSP_Length(Self.count))
            vDSP_vmul(floats + 1, 2, window, 1, &right, 1, vDSP_Length(Self.count))
        }
        // One transform for both: the left goes in as the real part and the right as the imaginary one.
        transform.transform(
            inputReal: left, inputImaginary: right, outputReal: &real, outputImaginary: &imaginary)
        for bin in 1..<Self.count / 2 {
            let (a, b) = (real[bin], imaginary[bin])
            let (c, d) = (real[Self.count - bin], imaginary[Self.count - bin])
            // Four times the energy of each.
            let l = (a + c) * (a + c) + (b - d) * (b - d)
            let r = (b + d) * (b + d) + (a - c) * (a - c)
            (energy[bin], balance[bin]) = (l + r, r - l)
        }
        let hertz = Float(rate) / Float(Self.count)
        return (0..<3).map { third in
            let first = max(Int((Self.edges[third] / hertz).rounded(.up)), 2)
            let last = min(Int(Self.edges[third + 1] / hertz), Self.count / 2 - 2)
            guard last > first else { return Pair() }
            return pair(in: first...last, hertz: hertz)
        }
    }

    /// How many samples before the newest one a note was at its highest, in what `listen` was given last. Of all
    /// its waves it is the one in the middle of the window, where the phase is most certain.
    func crest(of frequency: Float) -> Float {
        guard rate > 0, frequency > 0 else { return 0 }
        let wave = Float(rate) / frequency
        let bin = min(max(Int((Float(Self.count) / wave).rounded()), 1), Self.count / 2 - 1)
        // Left and right together. The left is the real part of what went in and the right the imaginary one.
        let (a, b) = (real[bin], imaginary[bin])
        let (c, d) = (real[Self.count - bin], imaginary[Self.count - bin])
        let phase = atan2(b - d - a + c, a + c + b + d) / (2 * .pi) + Float(bin) * middle / Float(Self.count)
        return Float(Self.count - 1) - middle + (phase - phase.rounded()) * wave
    }

    private func pair(in bins: ClosedRange<Int>, hertz: Float) -> Pair {
        let whole = energy[bins].reduce(0, +)
        // Silence, or what is left of it in floats.
        guard whole > 1e-3 else { return Pair() }
        func strongest(apartFrom other: Int?) -> Int? {
            var best: Int?
            for bin in bins where energy[bin] > energy[best ?? 0] || best == nil {
                guard energy[bin] >= energy[bin - 1], energy[bin] >= energy[bin + 1] else { continue }
                // Three bins to either side are the same note, as wide as the window makes it. And closer
                // than a tone they don't draw a figure of their own.
                if let other, abs(bin - other) < 4 || abs(log2(Float(bin) / Float(other))) < 0.15 { continue }
                best = bin
            }
            return best
        }
        func note(_ bin: Int?) -> Note {
            guard let bin else { return Note() }
            let around = (bin - 1)...(bin + 1)
            let sum = energy[around].reduce(0, +)
            guard sum > 0 else { return Note() }
            let middle = around.reduce(Float(0)) { $0 + Float($1) * energy[$1] } / sum
            return Note(frequency: middle * hertz, strength: sum, place: balance[around].reduce(0, +) / sum)
        }
        let one = strongest(apartFrom: nil)
        let (first, second) = (note(one), note(strongest(apartFrom: one)))
        let isLower = second.strength == 0 || first.frequency < second.frequency
        // For a sine on both sides that is its amplitude, whatever the window does with it.
        let loudness = (whole / (2 * Float(Self.count) * power)).squareRoot()
        return Pair(low: isLower ? first : second, high: isLower ? second : first, loudness: loudness)
    }
}
