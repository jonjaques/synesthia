import Accelerate
import Foundation
import Synchronization

/// How loud a piece of sound was between any two moments, all of it and its bass alone.
///
/// The bass is measured here, from 30 to 150 Hz, because the Analyzer's bands have been through the automatic gain.
/// That one lifts a quiet break until the bass that comes back is hardly louder. It keeps numbers and no sound: how
/// much there has been up to each millisecond. `Sound` in `scripts/songs/first_play.py` is the reference.
nonisolated struct Levels: Sendable {
    /// What stands for no sound at all, in dB.
    static let nothing = -90.0

    private struct Sum {
        var all: Double
        var bass: Double
    }

    /// About a thousand in a second. `sums[k]` is what came before the end of step `k`.
    private var sums: [Sum] = [Sum(all: 0, bass: 0)]
    /// Steps in a second.
    private var rate = 1_000.0
    /// How many of them are kept. Nil keeps a whole song.
    private let capacity: Int?
    /// When the last step ended, in whatever time the sound has.
    private(set) var end = -Double.infinity
    /// When the first one began.
    var start: Double { end - Double(sums.count - 1) / rate }

    /// Keeps so many seconds of it, or all.
    init(seconds: Double? = nil) {
        capacity = seconds.map { Int($0 * 1_000) }
    }

    mutating func clear() {
        sums = [Sum(all: 0, bass: 0)]
        end = -.infinity
    }

    mutating func append(_ steps: [LevelMeter.Step], rate: Double, until end: Double) {
        if rate != self.rate { clear() }
        self.rate = rate
        for step in steps {
            let last = sums[sums.count - 1]
            sums.append(Sum(all: last.all + step.all, bass: last.bass + step.bass))
        }
        self.end = end
        // Now and then, or it would move all of them for every block.
        if let capacity, sums.count > capacity + capacity / 4 { sums.removeFirst(sums.count - capacity) }
    }

    /// In dB. What nobody has heard, or no longer knows, doesn't count.
    func loudness(from start: Double, to end: Double) -> Double { level(\.all, from: start, to: end) }
    func bass(from start: Double, to end: Double) -> Double { level(\.bass, from: start, to: end) }

    private func level(_ part: KeyPath<Sum, Double>, from start: Double, to end: Double) -> Double {
        guard self.end > -.infinity else { return Self.nothing }
        let count = Double(sums.count - 1)
        func index(_ time: Double) -> Int { Int(min(max(count + (time - self.end) * rate, 0), count)) }
        let (first, last) = (index(start), index(end))
        guard last > first else { return Self.nothing }
        let power = (sums[last][keyPath: part] - sums[first][keyPath: part]) / Double(last - first)
        return 10 * log10(max(power, 1e-9))
    }
}

/// Measures sound as it comes in, block by block, for `Levels`.
nonisolated struct LevelMeter: Sendable {
    /// The mean square of everything and of the bass in about a millisecond.
    struct Step: Sendable {
        var all: Double
        var bass: Double
    }

    /// The rate of the sound, and that of the steps.
    let soundRate: Double
    let stepRate: Double
    /// Samples in a step.
    private let factor: Int
    /// Takes the sound down to a thousand samples a second, which costs 4 ms. It is a gentle one, and takes 1.5 dB at
    /// 65 Hz and 4 at 100. The numbers in `DropEar` were found with it.
    private let taps: [Float]
    /// What the taps still need of the sound before, and what wasn't enough for a step.
    private var rest: [Float]
    /// Fourth order at 30 and at 150 Hz.
    private var filters: [Biquad]

    init(rate: Double) {
        soundRate = rate
        factor = max(1, Int((rate / 1_000).rounded()))
        stepRate = rate / Double(factor)
        let count = 8 * factor + 1
        let window = (0..<count).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(count - 1)) }
        let sum = window.reduce(0, +)
        taps = window.map { Float($0 / sum) }
        rest = [Float](repeating: 0, count: count - factor)
        filters = [(true, 30.0), (false, 150)].flatMap { [stepRate] isHigh, frequency in
            [0.541, 1.307].map { Biquad(isHigh: isHigh, frequency: frequency, q: $0, rate: stepRate) }
        }
    }

    /// Nil is silence. What doesn't fill a step waits for the next block, see `waiting`.
    mutating func measure(_ samples: UnsafePointer<Float>?, count: Int) -> [Step] {
        rest.append(
            contentsOf: samples.map { Array(UnsafeBufferPointer(start: $0, count: count)) }
                ?? [Float](repeating: 0, count: count))
        let before = taps.count - factor
        let steps = (rest.count - before) / factor
        guard steps > 0 else { return [] }
        var low = [Float](repeating: 0, count: steps)
        vDSP_desamp(rest, vDSP_Stride(factor), taps, &low, vDSP_Length(steps), vDSP_Length(taps.count))
        var bass = vDSP.floatToDouble(low)
        for index in filters.indices { filters[index].apply(to: &bass) }
        let result = rest.withUnsafeBufferPointer { sound in
            bass.enumerated().map { step, bass in
                var all: Float = 0
                vDSP_measqv(sound.baseAddress! + before + step * factor, 1, &all, vDSP_Length(factor))
                return Step(all: Double(all), bass: bass * bass)
            }
        }
        rest.removeFirst(steps * factor)
        return result
    }

    /// How much sound hasn't filled a step yet, in seconds.
    var waiting: Double { Double(rest.count - (taps.count - factor)) / soundRate }

    /// A second-order filter, as the Audio EQ Cookbook has it.
    private struct Biquad: Sendable {
        private let b: (Double, Double, Double)
        private let a: (Double, Double)
        private var state = (0.0, 0.0)

        init(isHigh: Bool, frequency: Double, q: Double, rate: Double) {
            let w = 2 * .pi * frequency / rate
            let alpha = sin(w) / (2 * q)
            let side = (isHigh ? 1 + cos(w) : 1 - cos(w)) / 2
            let whole = 1 + alpha
            b = (side / whole, (isHigh ? -2 : 2) * side / whole, side / whole)
            a = (-2 * cos(w) / whole, (1 - alpha) / whole)
        }

        mutating func apply(to samples: inout [Double]) {
            let (b, a) = (b, a)
            var state = state
            samples.withUnsafeMutableBufferPointer { samples in
                // A `for` over a range takes several times as long in a Debug build, and the tests hear hours of sound.
                var index = 0
                while index < samples.count {
                    let x = samples[index]
                    let y = b.0 * x + state.0
                    state = (b.1 * x - a.0 * y + state.1, b.2 * x - a.1 * y)
                    samples[index] = y
                    index += 1
                }
            }
            self.state = state
        }
    }
}

nonisolated extension UnsafeBufferPointer<Float> {
    /// The same sound with silence for every sample that isn't a number, or that is 60 dB louder than full scale and so
    /// comes from something broken. Nil if there is none, which is nearly always.
    ///
    /// Whoever adds up or filters sound never gets a number again after one of those, so this goes before all of them.
    var repaired: [Float]? {
        let most: Float = 1_000
        // Not a number either if one of them isn't.
        guard !(vDSP.sumOfSquares(self) <= most * most) else { return nil }
        return map { abs($0) <= most ? $0 : 0 }
    }
}

/// The levels of the last 16 seconds, which one thread writes and the frame loop reads. They have a lock of their own,
/// so that nobody waits for sound to be resampled.
///
/// They begin anew with every song. The ear can be two seconds behind, so those of the last one stay for a while.
nonisolated final class HeardLevels: Sendable {
    private struct Kept {
        var levels = Levels(seconds: 16)
        /// Those from before, and the host time until which each of them counts. The oldest first.
        var past: [(levels: Levels, until: Double)] = []
    }
    private let kept = Mutex(Kept())

    /// For the tests. Whoever reads anything else as well asks for it in `read`.
    var end: Double { kept.withLock { $0.levels.end } }

    func append(_ steps: [LevelMeter.Step], rate: Double, until end: Double) {
        kept.withLock { kept in
            kept.levels.append(steps, rate: rate, until: end)
            while let first = kept.past.first, end - first.until > FrameMoment.memory {
                kept.past.removeFirst()
            }
        }
    }

    /// What comes from the host time `time` on has nothing to do with what there was.
    func clear(at time: Double) {
        kept.withLock { kept in
            if kept.levels.end > -.infinity { kept.past.append((kept.levels, time)) }
            kept.levels.clear()
        }
    }

    /// Nobody hears any of it any more.
    func forget() {
        kept.withLock { kept in
            kept.levels.clear()
            kept.past = []
        }
    }

    /// Everything a frame wants to know, with the lock taken once. They are those of the song that played at the host
    /// time `time`, or without one those of the last.
    func read<Result: Sendable>(at time: Double = .infinity, _ body: (Levels) -> Result) -> Result {
        kept.withLock { kept in body(kept.past.first { time < $0.until }?.levels ?? kept.levels) }
    }
}
