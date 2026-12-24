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
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A tone that is played on one side only is still there, at the same pitch. Read
    /// as if it weren't interleaved, it would come out an octave lower.
    @Test func stereoIsMixedDownWithoutLosingItsPitch() async {
        let (tapped, plain) = (AudioAnalyzer(), AudioAnalyzer())
        for analyzer in [tapped, plain] { analyzer.setAutoGainEnabled(false) }
        let feed = TapFeed(analyzer: tapped)
        for block in 0..<40 {
            let tone = (0..<512).map { Float(sin(Double(block * 512 + $0) * 1000 * 2 * .pi / 48_000)) }
            write(tone.flatMap { [$0, 0] }, channels: 2, to: feed)
            plain.append(tone.map { $0 / 2 }, count: 512, sampleRate: 48_000)
        }
        await settle { tapped.latest().level > 0.5 && tapped.latest().bands.max()! > 0.5 }
        func loudest(_ analyzer: AudioAnalyzer) -> Int? {
            let bands = analyzer.latest().bands
            return bands.indices.max { bands[$0] < bands[$1] }
        }
        #expect(loudest(tapped) == loudest(plain))
        #expect(abs(tapped.latest().level - plain.latest().level) < 0.02)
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
