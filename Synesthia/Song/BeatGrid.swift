import Foundation

/// Whoever says where the beats and the bar lines are: the Beat Clock, or a song whose map is known.
///
/// Beats have numbers, with the way to the next one behind the point, and the numbers only mean something within one
/// `GridID`. All times are host time.
nonisolated protocol BeatGrid: Sendable {
    /// Another one, and the beats have other numbers.
    func id(at time: Double) -> GridID
    /// Seconds per beat. Nil if the beat isn't known, and then neither of the next two is.
    func period(at time: Double) -> Double?
    func beat(at time: Double) -> Double?
    /// When that beat is, whether it has been or is to come. `time` is one on the same grid.
    func when(_ beat: Double, near time: Double) -> Double?
    func beginsBar(_ beat: Int) -> Bool
    func beatsPerBar(at time: Double) -> Int
}

nonisolated enum GridID: Sendable, Equatable {
    case none
    /// So many grids the Beat Clock has had.
    case clock(Int)
    /// A Song Map, from one leap to the next and only for one round of a loop.
    case map(number: Int, leaps: Int, round: Int)
}

nonisolated extension BeatClock: BeatGrid {
    func id(at time: Double) -> GridID { .clock(grids) }
    func period(at time: Double) -> Double? { period }
    func when(_ beat: Double, near time: Double) -> Double? { when(beat) }
    func beatsPerBar(at time: Double) -> Int { beatsPerBar }
}
