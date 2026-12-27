import CoreAudio
import Foundation
import Testing

@testable import Synesthia

/// The way from the audio thread to the Analyzer. The tap itself needs a permission
/// and somebody playing, so what is tested here is what happens to its samples.
@MainActor
struct TapFeedTests {
    /// Blocks of interleaved stereo, which is what a tap delivers.
    private func write(_ samples: [Float], channels: UInt32, to feed: TapFeed) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            feed.write(&list)
        }
    }

    private func settle(until condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A tone that is played on one side only is still there, at the same pitch. Read
    /// as if it weren't interleaved, it would come out an octave lower.
    ///
    /// The tone goes on until both Analyzers say the same. Without sound for a quarter
    /// of a second an Analyzer fades, and the main actor can be away for longer than
    /// that while other tests have it.
    @Test func stereoIsMixedDownWithoutLosingItsPitch() async {
        let (tapped, plain) = (AudioAnalyzer(), AudioAnalyzer())
        for analyzer in [tapped, plain] { analyzer.setAutoGainEnabled(false) }
        let feed = TapFeed(analyzer: tapped)
        var (heard, expected) = (tapped.latest(), plain.latest())
        func loudest(_ snapshot: AudioSnapshot) -> Int? {
            snapshot.bands.indices.max { snapshot.bands[$0] < snapshot.bands[$1] }
        }
        func levelsDiffer() -> Float { abs(heard.level - expected.level) }
        var block = 0
        await settle {
            let tone = (0..<512).map { Float(sin(Double(block * 512 + $0) * 1000 * 2 * .pi / 48_000)) }
            write(tone.flatMap { [$0, 0] }, channels: 2, to: feed)
            plain.append(tone.map { $0 / 2 }, count: 512, sampleRate: 48_000)
            block += 1
            (heard, expected) = (tapped.latest(), plain.latest())
            return expected.level > 0.5 && levelsDiffer() < 0.02 && loudest(heard) == loudest(expected)
        }
        #expect(expected.level > 0.5)
        #expect(levelsDiffer() < 0.02)
        #expect(loudest(heard) == loudest(expected))
    }

    /// This is what tells a permission from a quiet Mac.
    @Test func onlyASampleThatIsNotZeroCountsAsHearing() async {
        let feed = TapFeed(analyzer: AudioAnalyzer())
        write([Float](repeating: 0, count: 1024), channels: 2, to: feed)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!feed.hasHeard)
        write([0, 0, 0, 1e-6], channels: 2, to: feed)
        await settle { feed.hasHeard }
        #expect(feed.hasHeard)
    }

    /// Nothing may be written over that hasn't been read, however far behind the
    /// Analyzer is.
    @Test func aBlockThatDoesNotFitIsLeftOut() async {
        let feed = TapFeed(analyzer: AudioAnalyzer())
        write([Float](repeating: 1, count: 1 << 17), channels: 1, to: feed)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!feed.hasHeard)
        write([Float](repeating: 1, count: 512), channels: 1, to: feed)
        await settle { feed.hasHeard }
        #expect(feed.hasHeard)
    }
}
