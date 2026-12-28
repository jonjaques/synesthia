import Foundation

@testable import Synesthia

/// Music that nobody plays: what the frame loop would be told about it. Its beat is as steady as can be.
nonisolated struct MadeUpMusic {
    /// Seconds per beat.
    var period = 0.5
    var beatsPerBar = 4
    /// The bars on which a Section begins, for a song with a map. A First Play has one every 16 bars.
    var sections: [Int]?
    /// The bars that begin with a Drop. With a map it is known beforehand. On a First Play it is heard a little later,
    /// and begins then for whoever is told.
    var drops: [Int] = []
    static let heardLate = 0.07
    /// A beat after a Drop it turns out to have been a fifth of a beat later.
    var isCorrected = false
    var energy: @Sendable (_ bar: Int) -> Double = { _ in 0.7 }
    /// Seconds from Hit to Hit, over and over again, where nobody knows the beat.
    var gaps: [Double]?
    /// No Hits from here on.
    var stopsAt = Double.infinity

    var secondsPerBar: Double { period * Double(beatsPerBar) }

    /// The music at `time`, which begins at 0.
    func moment(at time: Double) -> SongMoment {
        var moment = SongMoment()
        // A hair, so that no beat comes a frame late because of rounding.
        moment.beats = time / period + 1e-6
        moment.period = period
        let (beat, bar) = (Int(moment.beats), Int(moment.beats) / beatsPerBar)
        (moment.beatInBar, moment.bar, moment.beatsPerBar) = (beat % beatsPerBar, bar, beatsPerBar)
        moment.toBar = Double((bar + 1) * beatsPerBar) - moment.beats
        if let gaps { return hits(gaps, moment, at: time) }
        (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
        (moment.pulses, moment.sincePulse) = (beat, moment.beatPhase * period)
        moment.energy = energy(bar)

        func event(on next: Int?) -> SongMoment.Ahead.Event? {
            next.map {
                .init(
                    seconds: Double($0) * secondsPerBar - time, energy: sections == nil ? nil : energy($0))
            }
        }
        let late = sections == nil ? Self.heardLate : 0
        let heard = drops.filter { Double($0) * secondsPerBar + late <= time + 1e-6 }
        if let last = heard.last {
            moment.sinceDrop = (time - Double(last) * secondsPerBar - late) / period + 1e-6
            if isCorrected, moment.sinceDrop > 1 { moment.sinceDrop -= 0.2 }
        }
        if let sections {
            moment.section = sections.count { $0 <= bar }
            moment.ahead.sections = sections.filter { $0 > bar }.prefix(2).compactMap(event)
            moment.ahead.drop = event(on: drops.first { $0 > bar })
        } else {
            // A Drop begins one, unless one has just begun on its bar line. The next 16 bars count from there.
            var begun = 0
            while let next = [heard.first { $0 > begun } ?? .max, begun + 16].min(), next <= bar {
                begun = next
                moment.section += 1
            }
            moment.ahead.sections = [event(on: begun + 16)].compactMap { $0 }
        }
        return moment
    }

    private func hits(_ gaps: [Double], _ start: SongMoment, at time: Double) -> SongMoment {
        var (moment, hit) = (start, 0.0)
        while hit + gaps[moment.pulses % gaps.count] <= min(time, stopsAt) + 1e-6 {
            hit += gaps[moment.pulses % gaps.count]
            moment.pulses += 1
        }
        moment.sincePulse = moment.pulses > 0 ? time - hit : .infinity
        moment.energy = energy(Int(time / secondsPerBar))
        return moment
    }
}

/// Numbers that look as if they had been rolled, and are the same in every run.
nonisolated struct Dice: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// From 0 up to but not including 1.
    mutating func roll() -> Double { .random(in: 0..<1, using: &self) }
}
