import Foundation

/// Measures how much of what changes in a picture repeats with the beat, and where in the beat it does.
///
/// Everything that gets brighter from one frame to the next is added up over a coarse grid, and so is
/// everything that gets darker. Each of the two sums is then sorted by its place in the beat, twelve places
/// to a beat. If the picture follows the beat, a place has much the same value in every beat, and the
/// places differ. The share is the part of the variance that the place explains: 1 for a picture that does
/// exactly the same thing on every beat, 0 for one that ignores it. A picture that moves on every second
/// beat is as good, because that is how the clock counts fast songs.
///
/// The beats should be the true ones and not the picture's own count, or a clock that is wrong would go
/// unnoticed. The first two seconds after a Drop don't count, because there the Drop itself is what changes.
nonisolated struct BeatMeter {
    private static let columns = 40
    private static let rows = 25
    private static let places = 12.0
    /// Tempos the song doesn't have. A picture that scores on these too is only flickering.
    private static let wrongTempos = [0.87, 1.13, 1.21]

    /// The square root of linear luminance, which is closer to what the eye sees.
    private static let bright: [Float] = (0..<256).map {
        let x = Float($0) / 255
        return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
    }

    private var beats: [Double] = []
    private var rises: [Double] = []
    private var falls: [Double] = []
    private var last: [Float] = []

    /// How bright each cell of a frame of BGRA bytes is, from 0 to 1.
    static func cells(_ bytes: [UInt8], width: Int, height: Int) -> [Float] {
        var sum = [Float](repeating: 0, count: Self.columns * Self.rows)
        var count = sum
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let i = (y * width + x) * 4
                let cell = (y * Self.rows / height) * Self.columns + x * Self.columns / width
                let green = 0.7152 * Self.bright[Int(bytes[i + 1])]
                sum[cell] +=
                    (0.2126 * Self.bright[Int(bytes[i + 2])] + green + 0.0722 * Self.bright[Int(bytes[i])])
                    .squareRoot()
                count[cell] += 1
            }
        }
        return zip(sum, count).map { $0 / max($1, 1) }
    }

    /// Takes in one frame of BGRA bytes and the beat count at that moment.
    mutating func add(_ bytes: [UInt8], width: Int, height: Int, beat: Double, sinceDrop: Float) {
        let now = Self.cells(bytes, width: width, height: height)
        defer { last = now }
        guard !last.isEmpty, sinceDrop > 2 else { return }
        var (rise, fall) = (0.0, 0.0)
        for (new, old) in zip(now, last) {
            rise += Double(max(new - old, 0))
            fall += Double(max(old - new, 0))
        }
        beats.append(beat)
        rises.append(rise)
        falls.append(fall)
    }

    /// The share for the song's own beat, and the best one that a wrong tempo gets.
    func share() -> (beat: Double, wrong: Double) {
        func best(_ tempo: Double) -> Double { max(explained(tempo), explained(tempo / 2)) }
        return (best(1), Self.wrongTempos.map(best).max()!)
    }

    /// When in the beat the 50 ms begin in which the picture changes most, in seconds after a beat. Negative
    /// before it. `period` is the length of a beat.
    func lag(period: Double) -> Double {
        let places = 48
        // Every second beat only if that explains clearly more.
        let tempo = explained(0.5) > explained(1) + 0.1 ? 0.5 : 1
        var sum = [Double](repeating: 0, count: places)
        var count = sum
        for (i, beat) in beats.enumerated() {
            let at = beat * tempo
            let place = Int((at - at.rounded(.down)) * Double(places))
            sum[place] += rises[i] + falls[i]
            count[place] += 1
        }
        let mean = zip(sum, count).map { $0 / max($1, 1) }
        let width = max(1, Int((0.05 * tempo / period * Double(places)).rounded()))
        let windows = mean.indices.map { start in
            (0..<width).reduce(0) { $0 + mean[(start + $1) % places] }
        }
        let first = windows.indices.max { windows[$0] < windows[$1] }!
        let place = Double(first) / Double(places) / tempo
        return (place - place.rounded()) * period
    }

    private func explained(_ tempo: Double) -> Double {
        max(explained(rises, tempo), explained(falls, tempo))
    }

    private func explained(_ values: [Double], _ tempo: Double) -> Double {
        let smooth = values.indices.map { i in
            0.25 * values[max(i - 1, 0)] + 0.5 * values[i] + 0.25 * values[min(i + 1, values.count - 1)]
        }
        let place = beats.map { beat -> Int in
            let at = beat * tempo
            return Int((at - at.rounded(.down)) * Self.places)
        }
        var sum = [Double](repeating: 0, count: Int(Self.places))
        var count = sum
        for (value, p) in zip(smooth, place) {
            sum[p] += value
            count[p] += 1
        }
        let mean = smooth.reduce(0, +) / Double(max(smooth.count, 1))
        let all = smooth.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
        let byPlace = zip(sum, count).reduce(0) { total, bin in
            guard bin.1 > 0 else { return total }
            let off = bin.0 / bin.1 - mean
            return total + bin.1 * off * off
        }
        return byPlace / max(all, 1e-12)
    }
}
