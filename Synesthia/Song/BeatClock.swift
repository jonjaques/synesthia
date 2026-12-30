import Foundation

/// Says where the beats and the bar lines are, now and a few seconds ahead.
///
/// It gets a Reading of the last 16 seconds again and again, and keeps one steady grid through them. A Reading
/// can be wrong for a moment, it can count at half or a third of the tempo, and it finds beats in speech too.
/// So the clock starts when two agree, moves toward each later one, and stops when nothing confirms it any
/// more. Once it is sure it counts a song in one way, or every picture would double its pace in the middle of a
/// verse.
///
/// This is `scripts/songs/beat_clock.py` in Swift, name for name, and a test compares the two beat for beat. The
/// numbers in here were found with that file on eleven songs. Change them there first, and see what `score.py`
/// says. All times are seconds of host time (see `SoundIntake`), and nothing in here looks at a clock.
nonisolated struct BeatClock: Sendable, Equatable {
    /// Beats that are `period` seconds apart, one of them at `time`.
    struct Grid: Sendable, Equatable {
        var period: Double
        var time: Double
    }

    /// What came of a Reading.
    enum Verdict: Sendable {
        case fits, startsGrid, misses
    }

    /// The same song counted at the same speed, twice as fast, half as fast, and so on.
    private static let ratios = [1, 2, 1.0 / 2, 3, 1.0 / 3]
    private static let barLengths = Array(2...7)
    /// In eleven songs no two Readings in a row failed to fit. In speech, 22 did.
    private static let lost = 3
    /// So many Readings in vain, and the next ones come more slowly.
    private static let patience = 10
    /// The shortest beat. More than three pulses a second would be flashing. Music Understanding counts
    /// everything from 170 BPM up at half its tempo, so this is for the day when it doesn't.
    static let shortest = 0.34

    /// Seconds per beat. Nil while the clock doesn't run.
    private(set) var period: Double?
    /// When beat `number` is. The number isn't always whole.
    private var time = 0.0
    private var number = 0.0
    /// A grid that the last Reading saw and this clock doesn't have.
    private var rival: Grid?
    /// Readings in a row that fit this clock, and that didn't.
    private var agreed = 0
    private var misses = 0
    /// The period when it was last sure.
    private var settled: Double?
    /// How many grids there have been. The numbers of the beats start over with each.
    private(set) var grids = 0
    /// Votes for each of `ratios`, for each of `barLengths`, and for the beat that begins a bar of that length.
    private var counted = [Double](repeating: 0, count: ratios.count)
    private var barLength = [Double](repeating: 0, count: barLengths.count)
    private var barLines = barLengths.map { [Double](repeating: 0, count: $0) }

    // MARK: - What it says

    var isRunning: Bool { period != nil }

    /// The number of the beat at `time`, with the way to the next one behind the point. Nil while the clock
    /// doesn't run.
    func beat(at time: Double) -> Double? {
        period.map { number + (time - self.time) / $0 }
    }

    /// When that beat is, whether it has been or is to come.
    func when(_ beat: Double) -> Double? {
        period.map { time + (beat - number) * $0 }
    }

    /// From 0 to 1: how many of the last three Readings fit. At 1, 98.8% of the beats were right.
    var confidence: Double { isRunning ? Double(min(agreed, 3)) / 3 : 0 }

    /// As most Readings have it. Four, if they are undecided.
    var beatsPerBar: Int { Self.barLengths[electedLength] }

    /// Which beats begin a bar: those whose number has this remainder.
    var firstOfBar: Int { barLines[electedLength].firstIndexOfMax }

    func beginsBar(_ beat: Int) -> Bool { mod(beat, beatsPerBar) == firstOfBar }

    /// When to ask for the next Reading: every second until the clock runs, every two until three Readings
    /// agree, then every six.
    func nextReading(after end: Double) -> Double {
        guard isRunning else { return end + (misses < Self.patience ? 1 : 3) }
        return end + (agreed < 3 ? 2 : 6)
    }

    // MARK: - What it hears

    /// Takes in a Reading of the sound up to `end`: its beats, and those of them that begin a bar.
    @discardableResult
    mutating func read(beats: [Double], bars: [Double], end: Double) -> Verdict {
        guard var line = Self.fit(beats) else { return miss() }
        if line.period < Self.shortest || isSettled(on: 2 * line.period) {
            line = everySecond(of: line, bars: bars)
        } else if isSettled(on: line.period / 2) {
            line.period /= 2
        }
        // By the beat nearest the end.
        let beatsToEnd = ((end - line.time) / line.period).rounded(.toNearestOrEven)
        let grid = Grid(period: line.period, time: line.time + line.period * beatsToEnd)
        let before = grids
        if follow(grid) {
            vote(bars)
            return grids == before ? .fits : .startsGrid
        }
        if let rival, Self.isSame(grid, rival) {
            start(grid)
            vote(bars)
            return .startsGrid
        }
        rival = grid
        return miss()
    }

    /// For a new song. A new clock knows nothing of the old one, whatever else comes to be in here. But `grids` goes
    /// on, or whoever counts along would take the next grid for this one.
    mutating func startOver() {
        let grids = grids
        self = BeatClock()
        self.grids = grids
    }

    // MARK: - The grid

    /// A straight line through the last beats of a Reading, or nil if there is none.
    private static func fit(_ all: [Double]) -> Grid? {
        let beats = Array(all.suffix(16))
        guard beats.count >= 6 else { return nil }
        let steps = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        let middle = steps.count / 2
        var period = steps.count % 2 == 1 ? steps[middle] : (steps[middle - 1] + steps[middle]) / 2
        guard period > 0 else { return nil }
        let index = beats.map { (($0 - beats[0]) / period).rounded(.toNearestOrEven) }
        var keep = [Bool](repeating: true, count: beats.count)
        var start = beats[0]
        for _ in 0..<3 {
            // Least squares, measured from the means so that host times of a million seconds lose nothing.
            let kept = beats.indices.filter { keep[$0] }
            let count = Double(kept.count)
            let meanIndex = kept.reduce(0) { $0 + index[$1] } / count
            let meanBeat = kept.reduce(0) { $0 + (beats[$1] - beats[0]) } / count
            var (across, up) = (0.0, 0.0)
            for i in kept {
                across += (index[i] - meanIndex) * (index[i] - meanIndex)
                up += (index[i] - meanIndex) * (beats[i] - beats[0] - meanBeat)
            }
            guard across > 0, up > 0 else { return nil }
            period = up / across
            start = beats[0] + meanBeat - period * meanIndex
            for i in beats.indices { keep[i] = abs(beats[i] - (index[i] * period + start)) < 0.04 }
            guard keep.count(where: { $0 }) >= 5 else { return nil }
        }
        return Grid(period: period, time: start)
    }

    private func isSettled(on period: Double) -> Bool {
        settled.map { abs($0 / period - 1) < 0.03 } ?? false
    }

    /// Half of the beats of a Reading that is too fast, and always the same half. That is the one this clock
    /// has, or the one its rival has, or else the one with the bar lines on it.
    private func everySecond(of line: Grid, bars: [Double]) -> Grid {
        let known = period.map { Grid(period: $0, time: time) } ?? rival
        func off(_ half: Grid) -> Double {
            (known.map { [$0.time] } ?? bars).reduce(0) {
                $0 + abs(mod(($1 - half.time) / half.period + 0.5, 1) - 0.5)
            }
        }
        let first = Grid(period: 2 * line.period, time: line.time)
        let second = Grid(period: 2 * line.period, time: line.time + line.period)
        return off(second) < off(first) ? second : first
    }

    /// Moves toward a Reading that fits, and says whether it did.
    private mutating func follow(_ grid: Grid) -> Bool {
        guard let period, let beat = beat(at: grid.time) else { return false }
        let ratio = Self.ratio(period, grid.period)
        let isSameTempo = abs(period / grid.period / Self.ratios[ratio] - 1) < 0.03
        // A Reading that counts faster has beats between ours.
        let step = Self.ratios[ratio] > 1 ? 1 / Self.ratios[ratio] : 1
        let nearest = (beat / step).rounded(.toNearestOrEven) * step
        let error = grid.time - (time + (nearest - number) * period)
        guard isSameTempo, abs(error) < 0.10 * period + 0.015 else { return false }
        // Toward the Reading, not onto it: a jump of the grid is a jump on the screen.
        self.period = period + 0.5 * (grid.period * Self.ratios[ratio] - period)
        (time, number) = (grid.time - 0.6 * error, nearest)
        rival = nil
        agreed += 1
        misses = 0
        let countedAs = settledCount(ratio)
        if ratio != 0, countedAs == ratio { start(grid) }
        if confidence == 1 { settled = self.period }
        return true
    }

    private mutating func start(_ grid: Grid) {
        (period, time, number) = (grid.period, grid.time, 0)
        (rival, agreed, misses) = (nil, 0, 0)
        grids += 1
        counted = counted.map { _ in 0 }
        barLength = barLength.map { _ in 0 }
        barLines = barLines.map { $0.map { _ in 0 } }
    }

    private mutating func miss() -> Verdict {
        agreed = 0
        misses += 1
        if isRunning, misses >= Self.lost { (period, misses) = (nil, Self.patience) }
        return .misses
    }

    /// Which of `ratios` comes nearest to how much slower ours is.
    private static func ratio(_ ours: Double, _ theirs: Double) -> Int {
        ratios.map { -abs(log(ours / theirs / $0)) }.firstIndexOfMax
    }

    /// Whether two Readings mean the same beats, however they count them.
    private static func isSame(_ a: Grid, _ b: Grid) -> Bool {
        let ratio = ratios[ratio(a.period, b.period)]
        let faster = min(a.period, b.period)
        let phase = mod((a.time - b.time) / faster + 0.5, 1) - 0.5
        return abs(a.period / b.period / ratio - 1) < 0.03 && abs(phase) * faster < 0.035
    }

    /// The way of counting that most Readings use, seen from this clock's.
    private mutating func settledCount(_ ratio: Int) -> Int {
        for i in counted.indices { counted[i] *= 0.9 }
        counted[ratio] += 1
        let best = counted.firstIndexOfMax
        return counted[best] > counted[0] + 1 ? best : 0
    }

    // MARK: - The bar

    private var electedLength: Int {
        let most = barLength.max() ?? 0
        let four = 2
        return barLength[four] == most ? four : barLength.firstIndexOfMax
    }

    /// Bar lines wander more than beats do, so they are elected.
    private mutating func vote(_ bars: [Double]) {
        guard let period else { return }
        for i in barLength.indices {
            barLength[i] *= 0.88
            for j in barLines[i].indices { barLines[i][j] *= 0.88 }
        }
        var previous: Int?
        for bar in bars.suffix(8) {
            guard let exact = beat(at: bar) else { return }
            let beat = exact.rounded(.toNearestOrEven)
            guard abs(exact - beat) * period <= 0.06 else {
                previous = nil
                continue
            }
            for (i, length) in Self.barLengths.enumerated() { barLines[i][mod(Int(beat), length)] += 1 }
            if let previous, let length = Self.barLengths.firstIndex(of: Int(beat) - previous) {
                barLength[length] += 1
            }
            previous = Int(beat)
        }
    }
}

/// The remainder that is never negative, as Python's `%` has it.
nonisolated private func mod(_ a: Double, _ b: Double) -> Double { a - b * (a / b).rounded(.down) }
nonisolated private func mod(_ a: Int, _ b: Int) -> Int { ((a % b) + b) % b }

nonisolated extension [Double] {
    /// The first of the largest.
    fileprivate var firstIndexOfMax: Int { indices.reduce(0) { self[$1] > self[$0] ? $1 : $0 } }
}
