import Foundation
import Testing

@testable import Synesthia

/// Tests for the ear of Lissajous: which two notes there are in each third of the spectrum, and which small
/// numbers they come closest to.
nonisolated struct IntervalsTests {
    private typealias Tone = (frequency: Double, left: Double, right: Double)

    /// Sines on both sides, as many samples as a Snapshot has.
    private static func sound(_ tones: [Tone], rate: Double = 48_000) -> [SIMD2<Float>] {
        (0..<AudioSnapshot.stereoCount).map { index in
            tones.reduce(into: SIMD2<Float>.zero) { sum, tone in
                let wave = sin(2 * .pi * tone.frequency * Double(index) / rate + tone.frequency)
                sum += SIMD2(Float(tone.left * wave), Float(tone.right * wave))
            }
        }
    }

    private static func ratio(_ pair: Intervals.Pair) -> [Int] {
        let ratio = Intervals.Ratio(pair.high.frequency / pair.low.frequency)
        return [ratio.low, ratio.high]
    }

    /// Two notes of an equally tempered piano, which are up to 14 cents off the small numbers.
    @Test(arguments: [
        (12, [1, 2]), (7, [2, 3]), (5, [3, 4]), (4, [4, 5]), (3, [5, 6]), (9, [3, 5]), (19, [1, 3]),
        (16, [2, 5]),
        (24, [1, 4]),
    ])
    func everyIntervalHasItsNumbers(semitones: Int, numbers: [Int]) {
        var intervals = Intervals()
        for low in [330.0, 380, 470] {
            for rate in [44_100.0, 48_000, 50_000] {
                let high = low * exp2(Double(semitones) / 12)
                let sound = Self.sound([(low, 0.3, 0.3), (high, 0.2, 0.2)], rate: rate)
                let pair = intervals.listen(to: sound, rate: rate)[1]
                #expect(abs(pair.low.frequency / Float(low) - 1) < 0.02, "\(low) at \(rate)")
                #expect(abs(pair.high.frequency / Float(high) - 1) < 0.02, "\(high) at \(rate)")
                #expect(Self.ratio(pair) == numbers, "\(low) and \(high) at \(rate)")
            }
        }
    }

    /// An octave further down is the same interval, and there is a figure for it.
    @Test func widerIntervalsAreTakenAnOctaveCloser() {
        #expect(Intervals.Ratio(8) == Intervals.Ratio(low: 1, high: 4))
        #expect(Intervals.Ratio(1) == Intervals.Ratio(low: 1, high: 1))
        for numbers in Intervals.Ratio.all {
            #expect(numbers.high <= Oscilloscope.waves, "a figure has too few waves for it")
            #expect(Intervals.Ratio(Float(numbers.high) / Float(numbers.low)) == numbers)
        }
    }

    /// A chord that lasts, or the same two notes on the next beat, would be the same figure.
    @Test func theSameRatioDoesNotComeTwice() {
        for numbers in Intervals.Ratio.all {
            let factor = Float(numbers.high) / Float(numbers.low)
            let other = Intervals.Ratio(factor, after: numbers)
            #expect(other != numbers && Intervals.Ratio(factor, after: other) == numbers)
        }
        // A third isn't among those with few lines, and a fourth is the closest of them.
        #expect(Intervals.Ratio(1.25, among: Intervals.Ratio.open) == Intervals.Ratio(low: 3, high: 4))
    }

    /// The Snapshot has a fixed number of samples, and at 192 kHz they were once a quarter as long as at 48 kHz. The two
    /// notes of a bass were one then.
    @Test(arguments: [44_100.0, 48_000, 96_000, 192_000], [(7, [2, 3]), (12, [1, 2])])
    func aBassHasItsIntervalAtAnyRate(rate: Double, interval: (semitones: Int, numbers: [Int])) {
        let analyzer = AudioAnalyzer()
        let high = 110 * exp2(Double(interval.semitones) / 12)
        let sound = (0..<Int(rate / 2)).flatMap { index in
            let time = 2 * Double.pi * Double(index) / rate
            let wave = Float(0.3 * sin(110 * time) + 0.2 * sin(high * time))
            return [wave, wave]
        }
        let mix = stride(from: 0, to: sound.count, by: 2).map { sound[$0] }
        analyzer.append(mix, count: mix.count, sampleRate: rate, at: 0, stereo: sound)
        let snapshot = analyzer.latest(at: 0.4)
        var intervals = Intervals()
        let pair = intervals.listen(to: snapshot.stereo, rate: snapshot.stereoRate)[0]
        #expect(abs(pair.low.frequency / 110 - 1) < 0.02 && abs(pair.high.frequency / Float(high) - 1) < 0.02)
        #expect(Self.ratio(pair) == interval.numbers, "\(pair)")
    }

    @Test func eachThirdHasNotesOfItsOwn() {
        var intervals = Intervals()
        let pairs = intervals.listen(
            to: Self.sound([
                (60, 0.3, 0.3), (120, 0.3, 0.3), (500, 0.1, 0.1), (750, 0.1, 0.1), (3_000, 0.02, 0.02),
                (4_000, 0.02, 0.02),
            ]), rate: 48_000)
        #expect(pairs.map(Self.ratio) == [[1, 2], [2, 3], [3, 4]])
        // As loud as they are, whatever is next to them. Two sines of 0.3 are as loud as one of 0.42.
        #expect(abs(pairs[0].loudness - 0.42) < 0.03)
        #expect(abs(pairs[1].loudness - 0.14) < 0.01)
        #expect(abs(pairs[2].loudness - 0.028) < 0.002)
    }

    @Test func itHearsWhereANoteComesFrom() {
        var intervals = Intervals()
        let pair = intervals.listen(
            to: Self.sound([(440, 0.3, 0), (660, 0, 0.3)]), rate: 48_000)[1]
        #expect(pair.low.place < -0.98 && pair.high.place > 0.98)
        let middle = intervals.listen(to: Self.sound([(440, 0.3, 0.3)]), rate: 48_000)[1]
        // Only one note. The other one has next to nothing of it.
        #expect(abs(middle.low.strength > middle.high.strength ? middle.low.place : middle.high.place) < 0.01)
        #expect(
            min(middle.low.strength, middle.high.strength) < 0.001
                * max(middle.low.strength, middle.high.strength))
    }

    /// The figures change 30 ms after a beat, with the notes of that beat and not with those before it.
    @Test(arguments: [44_100.0, 48_000]) func newNotesAreHeardWithinThirtyMilliseconds(rate: Double) {
        var intervals = Intervals()
        let (old, new) = (
            Self.sound([(400, 0.2, 0.2), (500, 0.2, 0.2)], rate: rate),
            Self.sound([(600, 0.2, 0.2), (800, 0.2, 0.2)], rate: rate)
        )
        let change = old.count - Int(0.03 * rate)
        #expect(Self.ratio(intervals.listen(to: old, rate: rate)[1]) == [4, 5])
        #expect(
            Self.ratio(intervals.listen(to: Array(old[..<change] + new[change...]), rate: rate)[1]) == [3, 4])
    }

    /// What the tremor starts at, or it would be another one in every frame.
    @Test(arguments: [440.7, 3_000, 7_777], [44_100.0, 50_000])
    func itFindsWhereANoteIsAtItsHighest(frequency: Double, rate: Double) {
        var intervals = Intervals()
        for sides in [SIMD2<Float>(0.3, 0.3), SIMD2(0.3, 0), SIMD2(0, 0.3)] {
            for last in stride(from: 0.0, to: 1, by: 0.2) {
                // At its highest so many waves before the newest sample.
                let sound = (0..<AudioSnapshot.stereoCount).map { sample in
                    let ago = Double(AudioSnapshot.stereoCount - 1 - sample)
                    return sides * Float(cos(2 * .pi * (ago * frequency / rate - last)))
                }
                _ = intervals.listen(to: sound, rate: rate)
                let waves = Double(intervals.crest(of: Float(frequency))) * frequency / rate - last
                #expect(abs(waves - waves.rounded()) < 0.03, "\(waves) waves too early or too late")
            }
        }
    }

    @Test func silenceHasNoNotes() {
        var intervals = Intervals()
        #expect(
            intervals.listen(to: [SIMD2<Float>](repeating: .zero, count: 4096), rate: 48_000)
                == [Intervals.Pair](repeating: .init(), count: 3))
        #expect(intervals.listen(to: [], rate: 48_000).count == 3)
        #expect(intervals.listen(to: AudioSnapshot().stereo, rate: 0).count == 3)
    }
}
