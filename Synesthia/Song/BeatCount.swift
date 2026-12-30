import Foundation

/// The beats and bars that visualizers see. The count never jumps or goes back, whatever the Beat Clock or a Song Map
/// says.
///
/// On a new grid it goes for the next beat or the last one, whichever is sooner done, up to a quarter faster or
/// slower. That takes two beats at most, and four in a fast song, because no two beats may come closer than
/// 340 ms. When the bar line moves, the bar in progress gets longer or shorter. Without a grid it runs on at the
/// last tempo.
///
/// `Count` in `scripts/songs/first_play.py` is the reference, and a test compares the two frame for frame.
nonisolated struct BeatCount: Sendable {
    private(set) var beats = 0.0
    private(set) var beatInBar = 0
    private(set) var bar = 0
    /// Seconds per beat.
    private(set) var period = 0.5
    /// What the count is ahead of the numbers of the `grid`.
    private var offset = 0.0
    private var grid = GridID.none

    /// The way through the bar, if it has so many beats.
    func through(_ bar: Int) -> Double {
        min((Double(beatInBar) + beats - beats.rounded(.down)) / Double(bar), 0.999)
    }

    /// Beats until the next bar line, by the `clock` that this follows at `time`.
    func toBar(on clock: some BeatGrid, at time: Double) -> Double {
        guard clock.period(at: time) != nil else { return toBar }
        let next = beats.rounded(.down) + 1
        // No bar has more than seven beats.
        let line = (0..<7).first { clock.beginsBar(Int(next - offset) + $0) } ?? 0
        return next + Double(line) - beats
    }

    /// The same where nobody knows the beat. A bar has four beats then.
    var toBar: Double { Double(max(4 - beatInBar, 1)) - (beats - beats.rounded(.down)) }

    /// Goes on by `passed` seconds, up to `time`. If a beat began in them, says how long before `time` that was.
    mutating func follow(_ clock: some BeatGrid, to time: Double, passed: Double) -> Double? {
        guard let clockPeriod = clock.period(at: time), let target = clock.beat(at: time) else {
            return move(by: passed / period, passed: passed) { count, _ in count.beatInBar >= 3 }
        }
        // A hair less than the shortest beat allows, or rounding would leave out every other pulse.
        let fastest = min(1.25, clockPeriod / (BeatClock.shortest + 1e-6))
        let id = clock.id(at: time)
        if id != grid {
            grid = id
            let ahead = beats - target
            let (last, following) = (ahead.rounded(.down), ahead.rounded(.up))
            let isSooner = (following - ahead) * 0.25 < (ahead - last) * (fastest - 1)
            offset = isSooner ? following : last
        }
        period = clockPeriod
        let tempo = passed / clockPeriod
        let step = min(max(target + offset - beats, 0.75 * tempo), fastest * tempo)
        return move(by: step, passed: passed) { count, beat in clock.beginsBar(Int(beat - count.offset)) }
    }

    /// Goes on to a place that somebody else has picked, in bars of four.
    mutating func move(to beats: Double, period: Double, passed: Double) -> Double? {
        self.period = period
        return move(by: beats - self.beats, passed: passed) { count, _ in count.beatInBar >= 3 }
    }

    /// A Section begins on a multiple of four bars. So what changes every four bars does it when the music does.
    mutating func beginSection() { bar = (bar + 3) / 4 * 4 }

    /// After a time in which nobody looked there can be many beats in one step.
    private mutating func move(
        by step: Double, passed: Double, beginsBar: (BeatCount, Double) -> Bool
    ) -> Double? {
        let before = beats.rounded(.down)
        beats += max(step, 0)
        let now = beats.rounded(.down)
        guard now > before else { return nil }
        for beat in stride(from: before + 1, through: now, by: 1) {
            if beginsBar(self, beat) {
                (beatInBar, bar) = (0, bar + 1)
            } else {
                beatInBar += 1
            }
        }
        // By how fast the count was really going, not by the tempo, or two beats that are exactly 340 ms apart
        // would seem closer.
        return (beats - now) / step * passed
    }
}

/// What a beat sets off in a picture, or a Hit as long as nobody knows the beat.
///
/// There are never more than three in a second, because more would be flashing. One that comes too soon is left
/// out. And a pulse keeps the strength it began with, so that none grows after it has begun.
nonisolated struct Pulse: Sendable {
    /// The least there is between two, in seconds.
    static let distance = BeatClock.shortest

    /// How many there have been.
    private(set) var count = 0
    /// Seconds since the last one began, which can be a moment before the frame that it began in.
    private(set) var age = Double.infinity
    private(set) var strength = 0.0

    /// Goes on by `passed` seconds. `start` is how long ago something happened that should set one off.
    mutating func step(passed: Double, start: Double?, strength: @autoclosure () -> Double) {
        age += passed
        guard let start, age - start >= Self.distance else { return }
        age = start
        self.strength = strength()
        count += 1
    }
}
