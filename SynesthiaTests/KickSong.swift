import Foundation

@testable import Synesthia

/// A song of kicks that are loudest at their beginning, as real ones are, and of nothing else but one low note. The
/// test songs are too fast for that to make a difference, and have a bass line.
nonisolated struct KickSong {
    static let rate = 8_000.0

    var bpm: Double
    var bars: Int
    /// In how many seconds a kick falls to a third.
    var decay = 0.05
    /// These bars have no kicks.
    var away = 0..<0
    /// How loud the note is, in dB, and whether it only plays while the kicks are away.
    var note = Levels.nothing
    var isNoteEverywhere = false

    var length: Double { Double(4 * bars) * 60 / bpm }
    var beats: [Double] { (0..<4 * bars).map { Double($0) * 60 / bpm } }
    /// When the kicks come back.
    var drop: Double { Double(4 * away.upperBound) * 60 / bpm }

    var sound: [Float] {
        let (beat, height) = (60 / bpm, 2.0.squareRoot() * pow(10, note / 20))
        return (0..<Int(length * Self.rate)).map { index in
            let time = Double(index) / Self.rate
            let since = time.truncatingRemainder(dividingBy: beat)
            let isAway = away.contains(Int(time / (4 * beat)))
            let kick = isAway ? 0 : 0.6 * exp(-since / decay) * sin(2 * .pi * 60 * since)
            return Float(kick + (isAway || isNoteEverywhere ? height * sin(2 * .pi * 80 * time) : 0))
        }
    }

    static func levels(of sound: [Float]) -> Levels {
        var (levels, meter) = (Levels(), LevelMeter(rate: rate))
        let steps = meter.measure(sound, count: sound.count)
        levels.append(steps, rate: meter.stepRate, until: Double(sound.count) / rate - meter.waiting)
        return levels
    }

    func map(levels: Levels) -> SongMap? {
        let bars = stride(from: 0, to: beats.count, by: 4).map { beats[$0] }
        return SongMapper.map(of: .init(beats: beats, bars: bars), levels: levels, length: length)
    }
}
