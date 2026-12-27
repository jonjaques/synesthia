import Foundation

/// Says how well a Beat Clock did on a song whose beats are known. The rule is the one in `scripts/songs/judge.py`,
/// name for name.
///
/// `scripts/songs/score-clock.sh` compiles this file too, so it does without the Testing framework.
nonisolated struct SongJudge {
    /// Seconds that a beat may be off, and until the clock has to run.
    static let (close, start) = (0.035, 10.0)

    /// The share of the announced beats that is right.
    var announcedAndRight: Double
    /// The share of the beats after the start that was announced.
    var found: Double
    /// Every second beat is as good, as long as it is the same half all through the song.
    var isAtHalfTempo: Bool

    /// Nil if nothing was announced. What the clock says about the time after the last beat doesn't count.
    init?(announced all: [Double], true beats: [Double]) {
        let announced = all.filter { $0 < (beats.last ?? 0) + 0.03 }
        guard let first = announced.first else { return nil }
        let ways = [(1, 0), (2, 0), (2, 1)].map { every, offset in
            let counted = stride(from: offset, to: beats.count, by: every).map { beats[$0] }
            let right = Self.pair(announced, counted.filter { $0 >= first - 0.05 })
            let late = counted.filter { $0 >= Self.start }
            let found = Self.pair(announced, late)
            return Self(
                right: Double(right) / Double(announced.count), found: Double(found) / Double(late.count),
                isAtHalfTempo: every == 2)
        }
        self = ways.dropFirst().reduce(ways[0]) { best, way in way.isBetter(than: best) ? way : best }
    }

    private init(right: Double, found: Double, isAtHalfTempo: Bool) {
        (announcedAndRight, self.found, self.isAtHalfTempo) = (right, found, isAtHalfTempo)
    }

    private func isBetter(than other: Self) -> Bool {
        func worse(_ way: Self) -> Double { (100 * min(way.announcedAndRight, way.found)).rounded() }
        if worse(self) != worse(other) { return worse(self) > worse(other) }
        return !isAtHalfTempo && other.isAtHalfTempo
    }

    /// How many of the true beats were announced, when each announced one counts once.
    private static func pair(_ announced: [Double], _ true: [Double]) -> Int {
        var isUsed = [Bool](repeating: false, count: announced.count)
        var next = 0
        for beat in `true` {
            // Both are in order, so the nearest one is never before the last nearest.
            while next + 1 < announced.count, abs(announced[next + 1] - beat) < abs(announced[next] - beat) {
                next += 1
            }
            if !isUsed[next], abs(announced[next] - beat) <= close { isUsed[next] = true }
        }
        return isUsed.count(where: { $0 })
    }
}
