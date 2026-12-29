import Foundation
import Testing

@testable import Synesthia

/// Tests for what stands for a Drop where nobody knows of one: the bass that comes back. `FerroPoolSongTests` plays a
/// whole song through it.
struct RiseTests {
    /// When it comes, in seconds. `music` says how much bass there is and how lively it is at a moment.
    private func rises(for seconds: Int, _ music: (Double) -> (bass: Float, energy: Float)) -> [Double] {
        var (rise, times) = (Rise(), [Double]())
        for frame in 0..<(seconds * 60) {
            let time = Double(frame) / 60
            let (bass, energy) = music(time)
            if rise.comes(bass, energy: energy, 1 / 60) { times.append(time) }
        }
        return times
    }

    /// Two kicks a second, between which the bass falls a little.
    private func kicks(_ time: Double) -> Float {
        0.74 - 0.12 * Float((time * 2).truncatingRemainder(dividingBy: 1))
    }

    @Test func itComesWithTheBass() {
        let times = rises(for: 60) { time in
            switch time {
            case ..<20: (kicks(time), 0.95)
            case ..<35: (0.3, 0.4)
            default: (kicks(time), min(0.4 + 0.15 * Float(time - 35), 0.95))
            }
        }
        #expect(times.count == 1 && (35...35.5).contains(times.first ?? 0), "\(times)")
    }

    /// The Director brings a visualizer on a few seconds before a Drop, and it has to hear that one as well.
    @Test(arguments: [2.0, 5, 9]) func aCanvasThatHasJustComeUpHearsItToo(quiet: Double) {
        let times = rises(for: 30) { time in time < quiet ? (0.3, 0.4) : (kicks(time), 0.9) }
        #expect(times.count == 1 && (quiet...(quiet + 0.5)).contains(times.first ?? 0), "\(times)")
    }

    /// What is loud when somebody picks a visualizer has been so before, even if the Energy says so a little later.
    @Test(arguments: [Float(0), 0.4, 0.95]) func loudMusicIsNoRise(energy: Float) {
        let times = rises(for: 40) { time in (kicks(time), min(energy + 0.2 * Float(time), 0.95)) }
        #expect(times.isEmpty, "\(times)")
    }

    /// A song that begins with everything at once fades in for the Analyzer.
    @Test func theStartOfASongIsNoRise() {
        let times = rises(for: 40) { time in
            time < 0.4 ? (0, 0) : (Float(1 - exp(-time)) * kicks(time), Float(1 - exp(-2 * time)))
        }
        #expect(times.isEmpty, "\(times)")
    }

    /// The quiet part before one doesn't count again ten seconds later, when the bass only pauses for two seconds in
    /// the middle of a loud one.
    @Test func aPauseOfTheBassIsNoSecondOne() {
        let times = rises(for: 40) { time in
            time < 5 ? (0.3, 0.15) : (15.5..<17.6).contains(time) ? (0.3, 0.9) : (0.8, 0.9)
        }
        #expect(times.count == 1 && (5...5.5).contains(times.first ?? 0), "\(times)")
    }

    /// Nor does one kick that is left out, even where the song is on its way up from a quieter part.
    @Test func aKickThatIsLeftOutIsNoRise() {
        let times = rises(for: 40) { time in
            (
                (time * 2).truncatingRemainder(dividingBy: 8) >= 7 ? 0.2 : kicks(time),
                min(0.3 + 0.03 * Float(time), 0.95)
            )
        }
        #expect(times.isEmpty, "\(times)")
    }
}
