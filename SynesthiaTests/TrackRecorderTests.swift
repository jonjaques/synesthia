import Foundation
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// The sound of one Track: when it is kept, and that nothing of it stays.
nonisolated struct TrackRecorderTests {
    /// Tones that can be told apart, one a second, and each a little higher than the one before.
    private struct Tape {
        let recorder = TrackRecorder()
        var rate = 48_000.0
        var time = 1_000.0
        /// Counts the samples since the start.
        private var played = 0

        /// Plays so many seconds in blocks as large as the tap's.
        mutating func play(_ seconds: Double) {
            var left = Int(seconds * rate)
            while left > 0 {
                let block = (0..<min(512, left)).map { Self.sample(Double(played + $0) / rate) }
                recorder.hear(block, count: block.count, sampleRate: rate, at: time)
                time += Double(block.count) / rate
                played += block.count
                left -= block.count
            }
        }

        static func frequency(_ second: Int) -> Double { 400 + 25 * Double(second) }
        private static func sample(_ time: Double) -> Float {
            Float(0.5 * sin(2 * .pi * frequency(Int(time)) * time.truncatingRemainder(dividingBy: 1)))
        }
    }

    /// How much of a tone is in there, from 0 to 1.
    private static func amount(of frequency: Double, in sound: SoundWindow) -> Double {
        var (real, imaginary, all) = (0.0, 0.0, 0.0)
        for (index, sample) in sound.samples.enumerated() {
            let (value, angle) = (Double(sample), 2 * .pi * frequency * Double(index) / SongSound.rate)
            real += value * cos(angle)
            imaginary += value * sin(angle)
            all += value * value
        }
        return 2 * (real * real + imaginary * imaginary) / (all * Double(sound.samples.count))
    }

    @Test(arguments: [48_000, 44_100, 96_000.0])
    func itHasAllOfATrackAndNothingElse(rate: Double) throws {
        var tape = Tape(rate: rate)
        tape.play(3)
        #expect(tape.recorder.held == 0)
        tape.recorder.begin(at: tape.time, length: 40)
        tape.play(20)
        #expect(tape.recorder.isRecording && abs(tape.recorder.held - 20) < 0.02)
        tape.play(20)
        let end = tape.time
        // The Player's word comes a moment later than the next Track.
        tape.play(1)
        let recording = try #require(tape.recorder.finish(at: end))
        #expect(!tape.recorder.isRecording && tape.recorder.held == 0)
        #expect(abs(recording.length - 40) < 0.01 && abs(recording.start - 1_003) < 0.001)
        // Second for second, to the end.
        for second in [0, 7, 38] {
            let window = try #require(recording.window(from: Double(second) + 0.1, 0.8))
            #expect(abs(window.start - Double(second) - 0.1) < 0.001)
            #expect(Self.amount(of: Tape.frequency(second + 3), in: window) > 0.95)
        }
        #expect(recording.window(from: 39.5, 6).map { $0.end - $0.start < 0.51 } == true)
        #expect(recording.window(from: 41, 6) == nil)
    }

    @Test func whoeverWantsAllOfItGetsItSecondBySecond() throws {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: 30.5)
        tape.play(30.5)
        let recording = try #require(tape.recorder.finish(at: tape.time))
        let sound = recording.play()
        #expect(sound.rate == 16_000 && sound.length == recording.length)
        var (blocks, count, loudest) = (0, 0, Float(0))
        while let block = try sound.next() {
            (blocks, count, loudest) = (blocks + 1, count + block.count, max(loudest, block.max() ?? 0))
        }
        #expect(blocks == 31 && Double(count) / 16_000 == recording.length)
        #expect(abs(loudest - 0.5) < 0.01)
    }

    /// It gives up by itself, and what it had is gone.
    @Test(arguments: ["a gap", "an overlap", "another rate"])
    func itGivesUpAt(what: String) {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: 40)
        tape.play(20)
        switch what {
        case "a gap": tape.time += 0.05
        case "an overlap": tape.time -= 0.05
        default: tape.rate = 44_100
        }
        tape.play(0.1)
        #expect(!tape.recorder.isRecording && tape.recorder.held == 0)
        tape.play(20)
        #expect(tape.recorder.held == 0 && tape.recorder.finish(at: tape.time) == nil)
    }

    /// The times of the blocks are a fraction of a millisecond off.
    @Test func aWobbleIsNoGap() throws {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: 30)
        for _ in 0..<30 {
            tape.play(1)
            tape.time += Double.random(in: -0.002...0.002)
        }
        #expect(tape.recorder.finish(at: tape.time) != nil)
    }

    @Test(arguments: [
        // The tap came up in the middle, or went away before the end.
        (late: 5.0, length: 40.0, end: 40.0), (late: 0, length: 40, end: 30),
    ])
    func whatIsNotWholeIsNoRecording(late: Double, length: Double, end: Double) {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: length)
        tape.time += late
        tape.play(end - late)
        #expect(tape.recorder.finish(at: 1_000 + length) == nil && tape.recorder.held == 0)
    }

    @Test func aTrackThatIsTooLongIsNotKept() {
        var tape = Tape(rate: 16_000)
        tape.recorder.begin(at: tape.time, length: TrackRecorder.longest + 1)
        tape.play(1)
        #expect(!tape.recorder.isRecording)
    }

    /// Somebody has gone back in it, or it is over, and the Player hasn't said so.
    @Test func aTrackThatGoesOnForLongerThanItIsIsNotKeptEither() {
        var tape = Tape(rate: 16_000)
        tape.recorder.begin(at: tape.time, length: 40)
        // A notification can be late.
        tape.play(43)
        #expect(tape.recorder.isRecording)
        tape.play(2)
        #expect(!tape.recorder.isRecording && tape.recorder.held == 0)
        tape.play(1)
        #expect(tape.recorder.finish(at: tape.time) == nil)
    }

    @Test func anotherTrackTakesThePlaceOfTheLast() {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: 40)
        tape.play(20)
        tape.recorder.begin(at: tape.time, length: 40)
        #expect(tape.recorder.held == 0)
        tape.play(1)
        #expect(abs(tape.recorder.held - 1) < 0.02)
        tape.recorder.drop()
        #expect(tape.recorder.held == 0 && !tape.recorder.isRecording)
    }

    /// Whoever is in the middle of analyzing it finds nothing more in it.
    @Test func erasingTakesItAwayFromEverybody() throws {
        var tape = Tape()
        tape.recorder.begin(at: tape.time, length: 30)
        tape.play(30)
        let recording = try #require(tape.recorder.finish(at: tape.time))
        let sound = recording.play()
        #expect(try sound.next() != nil)
        recording.erase()
        #expect(try sound.next() == nil)
        #expect(recording.length == 0 && recording.window(from: 0, 1) == nil)
    }
}

#endif
