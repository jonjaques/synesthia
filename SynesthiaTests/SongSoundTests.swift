import Foundation
import Testing

@testable import Synesthia

/// The last 16 seconds, and that every sample in them is where it was played. A beat that is 35 ms off counts as
/// wrong, so nothing here may add more than a fraction of that.
nonisolated struct SongSoundTests {
    /// A quiet hum with a click in it every half second, played by a card whose clock is off by `drift`.
    private struct Clicks {
        var rate = 48_000.0
        var drift = 0.0
        var size = 512
        /// The host time of the first one.
        let start = 1_000.0

        func samples(from first: Int, count: Int) -> [Float] {
            (first..<first + count).map { index in
                let clicks = Int((Double(index) / rate / 0.5).rounded())
                return index == Int((Double(clicks) * 0.5 * rate).rounded()) ? 0.9 : 0.002
            }
        }

        /// Plays the blocks from one number to another.
        func play(_ blocks: Range<Int>, into sound: inout SongSound, late: Double = 0) {
            for block in blocks {
                samples(from: block * size, count: size).withUnsafeBufferPointer {
                    sound.append(
                        $0.baseAddress!, count: size, sampleRate: rate,
                        at: start + Double(block * size) / rate * (1 + drift) + late)
                }
            }
        }

        func blocks(in seconds: Double) -> Int { Int(seconds * rate) / size }
    }

    /// When the clicks in it were, in host time.
    private func clicks(in window: SoundWindow) -> [Double] {
        var found: [Double] = []
        for index in window.samples.indices where window.samples[index] > 3_000 {
            let isPeak =
                (index == 0 || window.samples[index] >= window.samples[index - 1])
                && (index + 1 == window.samples.count || window.samples[index] > window.samples[index + 1])
            if isPeak { found.append(window.start + Double(index) / SongSound.rate) }
        }
        return found
    }

    private func expectOnHalfSeconds(_ clicks: [Double], within tolerance: Double = 0.0002) {
        for click in clicks {
            #expect(abs(click - (2 * click).rounded() / 2) < tolerance, "\(click)")
        }
    }

    @Test(arguments: [16_000, 22_050, 44_100, 48_000, 96_000.0], [160, 512, 4_800, 20_000])
    func everySampleIsWhereItWasPlayed(rate: Double, size: Int) {
        var sound = SongSound()
        let clicks = Clicks(rate: rate, size: size)
        clicks.play(0..<clicks.blocks(in: 6), into: &sound)
        let found = self.clicks(in: sound.window())
        let end = 1_000 + Double(clicks.blocks(in: 6) * size) / rate
        #expect(abs(sound.end - end) < 0.002 && abs(sound.length - (end - 1_000)) < 0.002)
        #expect(found.count >= Int(2 * (end - 1_000)))
        expectOnHalfSeconds(found)
    }

    /// Never more than 16 seconds, and always the newest.
    @Test func itKeepsTheLastSixteenSeconds() {
        var sound = SongSound()
        let clicks = Clicks()
        clicks.play(0..<clicks.blocks(in: 41.3), into: &sound)
        #expect(sound.length == 16)
        let window = sound.window()
        #expect(window.samples.count == 256_000)
        #expect(window.end == sound.end && abs(sound.end - 1_041.3) < 0.02)
        let found = self.clicks(in: window)
        #expect(found.count == 32)
        expectOnHalfSeconds(found)
    }

    /// Two hundred parts in a million, which is more than any sound card is off. After an hour that would be
    /// 0.7 s if it counted samples. Inside of the window it is up to 3 ms.
    @Test func aCardWhoseClockIsOffDoesNotAddUp() {
        var sound = SongSound()
        let clicks = Clicks(drift: 0.0002, size: 4_800)
        clicks.play(0..<clicks.blocks(in: 600), into: &sound)
        let found = self.clicks(in: sound.window()).map { 1_000 + ($0 - 1_000) / 1.0002 }
        #expect(found.count == 32)
        expectOnHalfSeconds(found, within: 0.0035)
        expectOnHalfSeconds(found.suffix(2), within: 0.0005)
    }

    /// A tap that is replaced leaves a gap in the middle of a song. What came before stays where it was.
    @Test func aShortGapIsFilled() {
        var sound = SongSound()
        let clicks = Clicks()
        clicks.play(0..<300, into: &sound)
        clicks.play(420..<600, into: &sound)
        let found = self.clicks(in: sound.window())
        expectOnHalfSeconds(found)
        #expect(found.contains { $0 < 1_003.2 } && found.contains { $0 > 1_004.4 })
        #expect(!found.contains { $0 > 1_003.2 && $0 < 1_004.4 })
        #expect(sound.length > 6.3)
    }

    /// Nobody looked at the canvas for a while. 16 seconds that are half silence are no use to anybody.
    @Test func afterALongGapItBeginsAnew() {
        var sound = SongSound()
        let clicks = Clicks()
        clicks.play(0..<300, into: &sound)
        clicks.play(600..<900, into: &sound)
        #expect(abs(sound.length - 3.2) < 0.01)
        expectOnHalfSeconds(self.clicks(in: sound.window()))
    }

    /// Two taps can overlap for a moment, and one block can come twice.
    @Test func whatHasBeenHeardIsNotHeardTwice() {
        var sound = SongSound()
        let clicks = Clicks()
        clicks.play(0..<300, into: &sound)
        clicks.play(290..<600, into: &sound)
        clicks.play(599..<600, into: &sound)
        #expect(abs(sound.length - 6.4) < 0.01)
        expectOnHalfSeconds(self.clicks(in: sound.window()))
    }

    /// The time of a block is a measurement. A wobble of 2 ms is no gap.
    @Test func aWobbleIsNoGap() {
        var sound = SongSound()
        let clicks = Clicks()
        for block in 0..<900 {
            clicks.play(block..<block + 1, into: &sound, late: block % 2 == 0 ? 0.002 : 0)
        }
        #expect(abs(sound.length - 9.6) < 0.01)
        expectOnHalfSeconds(self.clicks(in: sound.window()), within: 0.0025)
    }

    /// Somebody changes the rate of the speakers.
    @Test func anotherSampleRateIsNoGap() {
        var sound = SongSound()
        let (slow, fast) = (Clicks(rate: 44_100, size: 441), Clicks(rate: 96_000, size: 960))
        slow.play(0..<300, into: &sound)
        fast.play(300..<600, into: &sound)
        #expect(abs(sound.length - 6) < 0.01)
        expectOnHalfSeconds(self.clicks(in: sound.window()), within: 0.0015)
    }

    /// But the sound stops for a moment meanwhile, and that is one.
    @Test func aGapBeforeAnotherSampleRateCounts() {
        var sound = SongSound()
        let (slow, fast) = (Clicks(rate: 44_100, size: 441), Clicks(rate: 96_000, size: 960))
        slow.play(0..<300, into: &sound)
        fast.play(360..<600, into: &sound)
        #expect(abs(sound.length - 6) < 0.01)
        expectOnHalfSeconds(self.clicks(in: sound.window()), within: 0.0015)
    }

    /// Sound of the old song that was still on its way isn't the beginning of the new one.
    @Test func whatIsOlderThanTheNewSongIsLeftOut() {
        var sound = SongSound()
        let clicks = Clicks(size: 4_800)
        clicks.play(0..<30, into: &sound)
        sound.startOver(at: 1_003.05)
        // We promise that the old one is gone, and that means its samples as well.
        #expect(sound.length == 0 && sound.ring.isEmpty)
        clicks.play(29..<30, into: &sound)
        #expect(sound.length == 0 && sound.soundUntil == nil)
        clicks.play(30..<60, into: &sound)
        #expect(abs(sound.window().start - 1_003.05) < 0.0002)
        expectOnHalfSeconds(self.clicks(in: sound.window()))
    }

    /// A song begins with its first sound, and silence is counted from the last.
    @Test func silenceIsNoBeginning() {
        var sound = SongSound()
        let silence = [Float](repeating: 0.0005, count: 4_800)
        func wait(_ tenths: Range<Int>) {
            for tenth in tenths {
                sound.append(silence, count: 4_800, sampleRate: 48_000, at: 1_000 + Double(tenth) / 10)
            }
        }
        wait(0..<50)
        #expect(sound.length == 0)
        Clicks(size: 4_800).play(50..<70, into: &sound)
        #expect(sound.silence == 0 && abs(sound.window().start - 1_005) < 0.0002)
        wait(70..<100)
        #expect(abs(sound.silence - 3) < 1e-6)
        #expect(abs(sound.length - 5) < 0.01)
    }
}
