import Foundation
import Testing

@testable import Synesthia

/// How loud the sound and its bass were, which is what a Drop is told by.
nonisolated struct LevelsTests {
    /// A sine at 0.5 is at -9 dB, whatever its pitch.
    private static let sine = 10 * log10(0.5 * 0.5 / 2)

    /// Blocks as large as the tap's, of a tone that begins at the time 0.
    private func measure(
        _ frequency: Double, rate: Double, seconds: Double = 3, block: Int = 512
    ) -> Levels {
        var (meter, levels) = (LevelMeter(rate: rate), Levels())
        let count = Int(seconds * rate)
        for first in stride(from: 0, to: count, by: block) {
            let samples = (first..<min(first + block, count)).map {
                Float(0.5 * sin(2 * .pi * frequency * Double($0) / rate))
            }
            let steps = meter.measure(samples, count: samples.count)
            let end = Double(first + samples.count) / rate - meter.waiting
            levels.append(steps, rate: meter.stepRate, until: end)
        }
        return levels
    }

    /// The bass is what a kick and a bass line are made of. A voice isn't, and a rumble that nobody hears isn't. It
    /// has to be the same at every rate, or a song has other Drops on other speakers.
    @Test(
        arguments: [16_000, 44_100, 48_000, 96_000],
        [(12, -32), (50, -1), (65, -1.5), (100, -3.9), (300, -66)])
    func bassIsFrom30To150Hz(rate: Double, tone: (frequency: Double, difference: Double)) {
        let levels = measure(tone.frequency, rate: rate)
        #expect(abs(levels.loudness(from: 1, to: 2.5) - Self.sine) < 0.1)
        let bass = levels.bass(from: 1, to: 2.5) - Self.sine
        #expect(abs(bass - tone.difference) < 0.3 + abs(tone.difference) / 20, "\(bass)")
    }

    @Test func aVoiceHasNoBass() {
        #expect(measure(1_000, rate: 48_000).bass(from: 1, to: 2.5) < -80)
    }

    /// A Drop is timed by it.
    @Test(arguments: [44_100, 48_000, 96_000.0], [160, 512, 4_096])
    func aStepIsWhereItWasPlayed(rate: Double, block: Int) {
        // A second of nothing, and then a tone.
        var (meter, levels) = (LevelMeter(rate: rate), Levels())
        let count = Int(2 * rate)
        for first in stride(from: 0, to: count, by: block) {
            let samples = (first..<min(first + block, count)).map { index in
                Double(index) < rate ? 0 : Float(0.5 * sin(2 * .pi * 1_000 * Double(index) / rate))
            }
            let steps = meter.measure(samples, count: samples.count)
            levels.append(
                steps, rate: meter.stepRate, until: Double(first + samples.count) / rate - meter.waiting)
        }
        #expect(abs(levels.end - 2) < 0.0012)
        #expect(abs(levels.start) < 0.0012)
        #expect(levels.loudness(from: 0, to: 0.998) == Levels.nothing)
        #expect(abs(levels.loudness(from: 1.002, to: 1.052) - Self.sine) < 0.3)
    }

    /// The frame loop asks about the last bars, and a song can go on for hours.
    @Test func itKeepsWhatItWasToldTo() {
        var levels = Levels(seconds: 16)
        let second = [LevelMeter.Step](repeating: .init(all: 0.01, bass: 0.001), count: 1_000)
        for end in 1...100 {
            levels.append(second, rate: 1_000, until: Double(end))
            #expect(levels.end == Double(end))
            #expect(levels.end - levels.start <= 20)
            #expect(levels.end - levels.start >= Double(min(end, 16)) - 0.01)
        }
        #expect(abs(levels.loudness(from: 90, to: 95) + 20) < 1e-6)
        #expect(abs(levels.bass(from: 90, to: 95) + 30) < 1e-6)
    }

    /// Nobody has heard any of it, and that must not look like silence before a Drop or like a Drop.
    @Test func whatIsNotKnownDoesNotCount() {
        var levels = Levels(seconds: 16)
        #expect(levels.loudness(from: 0, to: 1) == Levels.nothing)
        levels.append(.init(repeating: .init(all: 0.1, bass: 0.1), count: 1_000), rate: 1_000, until: 11)
        #expect(abs(levels.loudness(from: 5, to: 20) + 10) < 1e-6)
        #expect(levels.loudness(from: 5, to: 10) == Levels.nothing)
        #expect(levels.loudness(from: 11, to: 12) == Levels.nothing)
        levels.clear()
        #expect(levels.loudness(from: 10, to: 11) == Levels.nothing)
    }

    /// Whatever isn't a number would stay in the sums for good. Music that is only loud stays as it is.
    @Test func whatIsNotANumberIsSilence() {
        func repaired(_ samples: [Float]) -> [Float]? { samples.withUnsafeBufferPointer(\.repaired) }
        #expect(
            repaired([0.1, .nan, 4, .infinity, -.infinity, 1e30, -2e3, -0.5]) == [
                0.1, 0, 4, 0, 0, 0, 0, -0.5,
            ])
        #expect(repaired([]) == nil && repaired([0.1, -1, 8]) == nil)
        #expect(repaired([Float](repeating: 900, count: 4))?.allSatisfy { $0 == 900 } != false)
    }

    /// `SongSound` hands over the sound, and with it the gaps, a new song and what comes in twice.
    @Test func itGoesAlongWithTheSound() {
        var sound = SongSound()
        let rate = 48_000.0
        func play(_ seconds: Double, at time: Double, rate: Double) {
            let samples = (0..<Int(seconds * rate)).map { Float(0.5 * sin(2 * .pi * 60 * Double($0) / rate)) }
            sound.append(samples, count: samples.count, sampleRate: rate, at: time)
        }
        func loudness(_ start: Double, _ end: Double) -> Double {
            sound.levels.read { $0.loudness(from: start, to: end) }
        }
        play(1, at: 100, rate: rate)
        play(1, at: 102, rate: rate)
        #expect(abs(sound.levels.end - 103) < 0.002)
        #expect(abs(loudness(100.1, 100.9) - Self.sine) < 0.1)
        #expect(loudness(101.01, 101.99) == Levels.nothing)
        #expect(abs(loudness(102.1, 102.9) - Self.sine) < 0.1)
        // Half of it has been heard.
        play(1, at: 102.5, rate: rate)
        #expect(abs(sound.levels.end - 103.5) < 0.002)
        #expect(abs(loudness(100.1, 100.9) - Self.sine) < 0.1)

        // Steps of another length can't stand next to these.
        play(1, at: 103.5, rate: 44_100)
        #expect(abs(sound.levels.end - 104.5) < 0.002)
        #expect(abs(loudness(103.6, 104.4) - Self.sine) < 0.1)

        sound.startOver(at: 104.6)
        #expect(loudness(100, 105) == Levels.nothing)
        play(1, at: 104.4, rate: rate)
        #expect(sound.levels.read { $0.start } > 104.59)
    }
}
