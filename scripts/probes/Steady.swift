import Accelerate
import Foundation

/// The beats of a steady song, from its sound alone. `steady.py` in `scripts/songs`, in Swift.
///
/// It is ported and not left to the script, because the clicks have to be heard
/// against the sound, and the sound never leaves the memory. `probes.sh check` runs
/// both over the three test songs and compares them.
///
/// Looks for the tempo, within one BPM of the one given, and the phase on which kick
/// (30 to 120 Hz) and body (150 to 2,000 Hz) start most strongly over the whole song.
nonisolated struct Steady: Sendable {
    /// Seconds per beat, and when the first one is.
    var period: Double
    var first: Double
    /// How far each quarter of the sound is from the grid by itself, in seconds. If the
    /// last one is far off, the tempo isn't steady, and the song says nothing about the
    /// clock.
    var quarters: [Double]
    /// How strong the places halfway between the beats are, against the beats. Near or
    /// above 1, a clock can take them for the beats.
    var offBeat: Double
    /// The best tempo was at the end of what was looked at, so the one given is
    /// probably wrong.
    var isAtTheEdge: Bool

    var bpm: Double { 60 / period }

    func beats(until end: Double) -> [Double] {
        Array(stride(from: first, to: end, by: period))
    }

    init?(samples: [Float], rate: Double, about: Double) {
        guard about > 30, Double(samples.count) > 10 * rate else { return nil }
        let kick = Self.onsets(samples, rate: Int(rate), low: 30, high: 120)
        let body = Self.onsets(samples, rate: Int(rate), low: 150, high: 2000)
        let strength = Self.smooth(zip(kick.rise, body.rise).map(+))
        let onsets = Onsets(strength: strength, step: kick.step)

        var best = (score: -Double.infinity, bpm: about, phase: 0.0)
        func look(_ bpm: Double, _ phase: Double) {
            let score = onsets.score(bpm: bpm, phase: phase)
            if score > best.score { best = (score, bpm, phase) }
        }
        for step in 0...100 {
            let bpm = about - 1 + Double(step) * 0.02
            for phase in stride(from: 0, to: 60 / bpm, by: 0.005) { look(bpm, phase) }
        }
        isAtTheEdge = abs(best.bpm - about) > 0.97
        let (_, bpm, phase) = best
        for faster in -10...10 {
            for later in -12...12 {
                look(bpm + Double(faster) * 0.002, max(phase + Double(later) * 0.001, 0))
            }
        }
        period = 60 / best.bpm
        first = best.phase

        let found = best
        let period = period
        offBeat = onsets.score(bpm: found.bpm, phase: found.phase + period / 2) / found.score
        let length = Double(samples.count) / rate
        quarters = (0..<4).map { quarter in
            let since = Double(quarter) * length / 4
            // The first beat of the grid in this quarter.
            let start = found.phase + ((since - found.phase) / period).rounded(.up) * period
            let shifts = stride(from: -0.45 * period, to: 0.45 * period, by: 0.001)
            return shifts.max {
                onsets.score(bpm: found.bpm, phase: start + $0, until: since + length / 4)
                    < onsets.score(bpm: found.bpm, phase: start + $1, until: since + length / 4)
            }!
        }
    }

    private struct Onsets {
        var strength: [Double]
        /// Seconds between two of them.
        var step: Double

        /// The mean strength on the beats of a grid.
        func score(bpm: Double, phase: Double, until end: Double = .infinity) -> Double {
            let end = min(end, Double(strength.count - 2) * step)
            var sum = 0.0
            var count = 0
            strength.withUnsafeBufferPointer { strength in
                while true {
                    let time = phase + Double(count) * 60 / bpm
                    guard time < end else { break }
                    let at = max(time, 0) / step
                    let index = Int(at)
                    let part = at - Double(index)
                    sum += (1 - part) * strength[index] + part * strength[index + 1]
                    count += 1
                }
            }
            return count > 0 ? sum / Double(count) : 0
        }
    }

    /// How much louder a band gets, every 1/344 s.
    private static func onsets(
        _ x: [Float], rate: Int, low: Double, high: Double
    ) -> (rise: [Double], step: Double) {
        let hop = rate / 344
        let size = rate / 43
        let padded = [Float](repeating: 0, count: size / 2) + x + [Float](repeating: 0, count: size)
        let bins = (0...size / 2).filter {
            let frequency = Double($0) * Double(rate) / Double(size)
            return frequency >= low && frequency < high
        }
        // A handful of bins out of a transform whose size isn't a power of two, so they
        // are worked out one by one.
        let window = hann(size)
        let waves: [[[Float]]] = bins.map { bin in
            let turn = 2 * Double.pi * Double(bin) / Double(size)
            return [
                (0..<size).map { Float(window[$0] * cos(turn * Double($0))) },
                (0..<size).map { Float(window[$0] * sin(turn * Double($0))) },
            ]
        }
        let count = (padded.count - size) / hop + 1
        var level = [Double](repeating: 0, count: count)
        padded.withUnsafeBufferPointer { padded in
            for frame in 0..<count {
                let start = padded.baseAddress! + frame * hop
                for wave in waves {
                    var real: Float = 0
                    var imaginary: Float = 0
                    vDSP_dotpr(start, 1, wave[0], 1, &real, vDSP_Length(size))
                    vDSP_dotpr(start, 1, wave[1], 1, &imaginary, vDSP_Length(size))
                    level[frame] += log1p(200 * Double(hypot(real, imaginary)))
                }
                level[frame] /= Double(waves.count)
            }
        }
        var rise = [0.0]
        for frame in 1..<count { rise.append(max(level[frame] - level[frame - 1], 0)) }
        let mean = rise.reduce(0, +) / Double(count)
        let deviation = (rise.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(count)).squareRoot()
        guard deviation > 0 else { return (rise, Double(hop) / Double(rate)) }
        return (rise.map { $0 / deviation }, Double(hop) / Double(rate))
    }

    private static func smooth(_ x: [Double]) -> [Double] {
        let window = hann(9)
        let sum = window.reduce(0, +)
        return x.indices.map { center in
            var total = 0.0
            for n in 0..<9 where x.indices.contains(center + n - 4) {
                total += x[center + n - 4] * window[n] / sum
            }
            return total
        }
    }

    private static func hann(_ size: Int) -> [Double] {
        (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)) }
    }
}
