import Foundation

/// Goes along with a song that nobody has heard before, beat by beat, and tells the ear for Drops how loud the bass
/// was.
///
/// This is what `listen` in `scripts/songs/first_play.py` does with the sound.
nonisolated struct FirstPlay: Sendable {
    private var ear = DropEar()
    private var beat: Beat?

    /// The beat that is heard at the moment.
    private struct Beat {
        /// In host time.
        var began: Double
        /// Whether the ear has been asked if this is a Drop, and whether it is.
        var isKnown = false
        var isDrop = false
    }

    /// Goes on to the host time `time`, or as far as there is sound. If a Drop has been heard, says how many beats ago
    /// that was.
    ///
    /// A frame that is on time knows it 0.06 seconds after the beat and gets 0, because for the picture it begins now.
    /// One that comes much later still hears all the beats before it, as long as their sound is there.
    mutating func hear(_ levels: Levels, on grid: some BeatGrid, to time: Double) -> Double? {
        let now = min(time, levels.end)
        guard now.isFinite, let period = grid.period(at: now), let place = grid.beat(at: now),
            let start = grid.when(place.rounded(.down), near: now)
        else { return nil }
        let (number, bar) = (Int(place.rounded(.down)), grid.beatsPerBar(at: now))
        var drop: Double?
        // When the grid moves, a beat can turn up twice. It counts once.
        while let last = beat, start - last.began > period / 2 {
            // A millisecond, because rounding must not make this go round for ever.
            guard last.began > levels.start - 0.001 else {
                // Nobody has looked for so long that its sound is gone.
                let left = max(((start - levels.start) / period).rounded(.down), 0)
                beat = Beat(began: start - left * period)
                continue
            }
            let missed = max(((start - last.began) / period).rounded() - 1, 0)
            let next = Beat(began: start - missed * period)
            let before = Int(missed) + 1
            let bass = BeatBass(of: levels, from: last.began, to: next.began)
            if !last.isKnown, ear.hearsDrop(in: bass, bar: bar, onBarLine: grid.beginsBar(number - before)) {
                drop = place - Double(number - before)
            }
            ear.endBeat(bass)
            beat = next
        }
        let current = beat ?? Beat(began: start)
        beat = current
        let passed = now - current.began
        if !current.isDrop, passed >= BeatBass.least, passed <= period / 2 {
            beat?.isKnown = true
            let level = levels.bass(from: current.began, to: now)
            let beginning = BeatBass.beginning(after: passed)
            if ear.hearsDrop(level, beginning: beginning, bar: bar, onBarLine: grid.beginsBar(number)) {
                beat?.isDrop = true
                drop = 0
            }
        }
        return drop
    }

    /// From 0 to 0.6. See `DropEar`.
    func build(on grid: some BeatGrid, at time: Double) -> Double {
        grid.period(at: time).map { ear.build(bar: grid.beatsPerBar(at: time), period: $0) } ?? 0
    }
}
