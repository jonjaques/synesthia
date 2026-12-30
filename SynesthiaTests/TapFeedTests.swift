import AVFAudio
import CoreAudio
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import Synesthia

/// The way from the audio thread to the Analyzer. The tap itself needs a permission
/// and somebody playing, so what is tested here is what happens to its samples.
@MainActor
struct TapFeedTests {
    /// A tone that is played on one side only is still there, at the same pitch. Read
    /// as if it weren't interleaved, it would come out an octave lower.
    ///
    /// The Analyzer rises in steps, so both get the same number of blocks.
    @Test func stereoIsMixedDownWithoutLosingItsPitch() async {
        let (tapped, plain) = (AudioAnalyzer(), AudioAnalyzer())
        for analyzer in [tapped, plain] { analyzer.setAutoGainEnabled(false) }
        let feed = TapFeed(intake: SoundIntake(analyzer: tapped))
        for block in 0..<100 {
            let time = 1_000 + Double(block * 512) / 48_000
            let tone = (0..<512).map { Float(sin(Double(block * 512 + $0) * 1000 * 2 * .pi / 48_000)) }
            feed.write(tone.flatMap { [$0, 0] }, channels: 2, at: time)
            plain.append(tone.map { $0 / 2 }, count: 512, sampleRate: 48_000, at: time)
            await feed.settle()
        }
        let (heard, expected) = (tapped.latest(at: 1_001.07), plain.latest(at: 1_001.07))
        #expect(expected.level > 0.5)
        #expect(heard.level == expected.level)
        #expect(heard.bands == expected.bands)
    }

    /// How the channels of a sound can lie in what Core Audio hands over.
    enum Layout: CaseIterable { case one, interleaved, apart, around }

    /// Left stays left and right stays right, in the right order, all the way to the end of the ring and around. What
    /// is mixed of them is the same to the last bit as if nobody had asked for the two.
    @Test(arguments: Layout.allCases, [512, 471])
    func leftAndRightGetThroughAsTheyAre(layout: Layout, frames: Int) async {
        let (tapped, plain) = (AudioAnalyzer(), AudioAnalyzer())
        let feed = TapFeed(intake: SoundIntake(analyzer: tapped))
        let sound = (0..<frames * 160).map {
            SIMD2(Float(sin(Double($0) / 31)), 0.5 * Float(sin(Double($0) / 47)))
        }
        for first in stride(from: 0, to: sound.count, by: frames) {
            let block = sound[first..<first + frames]
            let (left, right) = (block.map(\.x), block.map(\.y))
            // The last two are what comes out of the speakers behind.
            let channels: [[Float]] =
                switch layout {
                case .one: [left]
                case .interleaved, .apart: [left, right]
                case .around: [left, right, left.map { $0 / 3 }, right.map { $0 / 7 }]
                }
            let time = 1_000 + Double(first) / 48_000
            if layout == .interleaved {
                feed.write(block.flatMap { [$0.x, $0.y] }, channels: 2, at: time)
            } else {
                feed.write(apart: channels, at: time)
            }
            let mix = left.indices.map { frame in
                channels.reduce(0) { $0 + $1[frame] } * (1 / Float(channels.count))
            }
            plain.append(mix, count: frames, sampleRate: 48_000, at: time)
            await feed.settle()
        }
        let end = 1_000 + Double(sound.count) / 48_000
        let (heard, expected) = (tapped.latest(at: end), plain.latest(at: end))
        #expect(heard.samples == expected.samples && heard.bands == expected.bands)
        #expect(
            heard.stereo == sound.suffix(4_096).map { layout == .one ? SIMD2($0.x, $0.x) : $0 })
    }

    /// Something that isn't a number, or far too loud, is silence. It counts for its own side alone, and in the mix of
    /// two that cancel each other out nothing is wrong with it.
    @Test func whatIsBrokenOnOneSideIsSilentThere() async {
        let analyzer = AudioAnalyzer()
        let feed = TapFeed(intake: SoundIntake(analyzer: analyzer))
        var block = [SIMD2<Float>](repeating: SIMD2(0.5, 0.25), count: 1_024)
        block[1_000].y = .nan
        block[1_010] = SIMD2(1e9, -1e9)
        feed.write(block.flatMap { [$0.x, $0.y] }, channels: 2, at: 1_000)
        await feed.settle()
        let stereo = analyzer.latest(at: 1_000.03).stereo.suffix(1_024).map { $0 }
        for (index, sample) in stereo.enumerated() {
            #expect(
                sample == (index == 1_000 ? SIMD2(0.5, 0) : index == 1_010 ? .zero : SIMD2(0.5, 0.25)))
        }
        #expect(analyzer.latest(at: 1_000.03).samples.allSatisfy { $0.isFinite && $0 < 1 })
    }

    /// This is what tells a permission from a quiet Mac.
    @Test func onlyASampleThatIsNotZeroCountsAsHearing() async {
        let feed = TapFeed(intake: SoundIntake(analyzer: AudioAnalyzer()))
        feed.write([Float](repeating: 0, count: 1024), channels: 2, at: 0)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!feed.hasHeard)
        feed.write([0, 0, 0, 1e-6], channels: 2, at: 0)
        await eventually { feed.hasHeard }
        #expect(feed.hasHeard)
    }

    /// Nothing may be written over that hasn't been read, however far behind the
    /// Analyzer is.
    @Test func aBlockThatDoesNotFitIsLeftOut() async {
        let feed = TapFeed(intake: SoundIntake(analyzer: AudioAnalyzer()))
        feed.write([Float](repeating: 1, count: 1 << 17), channels: 1, at: 0)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!feed.hasHeard)
        feed.write([Float](repeating: 1, count: 512), channels: 1, at: 0)
        await eventually { feed.hasHeard }
        #expect(feed.hasHeard)
    }

    // MARK: - The time of every block

    /// Writes down what comes out at the other end.
    private nonisolated final class Notes: SoundReader {
        let windows = Mutex<[SoundWindow]>([])

        func read(_ window: SoundWindow) async throws -> Reading {
            windows.withLock { $0.append(window) }
            return Reading()
        }
    }

    /// However the blocks lie in the ring, a click is where it was played, which is nowhere near now.
    @Test(arguments: [512, 471, 4096], [44_100.0, 48_000])
    func soundKeepsItsTime(frames: Int, rate: Double) async throws {
        let notes = Notes()
        let feed = TapFeed(
            intake: SoundIntake(analyzer: AudioAnalyzer(), listener: SongListener(reader: notes)))
        feed.setRate(rate)
        let (start, clicks) = (1_000.0, stride(from: 0.25, to: 4.2, by: 0.5))
        let count = Int(4.3 * rate)
        var sound = [Float](repeating: 0.002, count: count)
        for click in clicks { sound[Int((click * rate).rounded())] = 1 }
        for first in stride(from: 0, to: count, by: frames) {
            let block = sound[first..<min(first + frames, count)]
            feed.write(block.flatMap { [$0, $0] }, channels: 2, at: start + Double(first) / rate)
            await feed.settle()
        }
        await eventually { !notes.windows.withLock { $0.isEmpty } }
        let window = try #require(notes.windows.withLock { $0.first })
        #expect(abs(window.start - start) < 0.0002)
        for click in clicks where click < 3.9 {
            let around = Int((click - 0.01) * 16_000)..<Int((click + 0.01) * 16_000)
            let loudest = try #require(around.max { window.samples[$0] < window.samples[$1] })
            #expect(abs(window.start + Double(loudest) / 16_000 - start - click) < 0.0001)
        }
    }

    /// Core Audio marks the fields it has filled in. A stamp without a host time says 0, which
    /// was when the Mac was switched on.
    @Test func aBlockWithoutATimeEndedJustNow() async throws {
        let analyzer = AudioAnalyzer()
        let feed = TapFeed(intake: SoundIntake(analyzer: analyzer))
        let before = CACurrentMediaTime()
        feed.write([Float](repeating: 0.5, count: 2048), channels: 1, at: nil)
        await feed.settle()
        #expect(analyzer.latest(at: before + 0.2).loudness > -20)
        #expect(analyzer.latest(at: CACurrentMediaTime() + 0.26).loudness == AudioSnapshot.silence)
    }

    /// AVAudioEngine's taps have a time with every buffer, and that is the only one a file or a microphone has. It can
    /// be without a host time as well, and then the buffer ended just now.
    @Test(arguments: [true, false])
    func aBufferFromAnEngineKeepsItsTime(hasHostTime: Bool) async throws {
        let notes = Notes()
        let intake = SoundIntake(analyzer: AudioAnalyzer(), listener: SongListener(reader: notes))
        let (rate, frames) = (48_000.0, 5 * 48_000)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try AVReadOnlyAudioPCMBuffer(format: format, frameCapacity: frames) { list in
            let samples = list.pointee.mBuffers.mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames { samples[frame] = 0.1 }
            list.pointee.mBuffers.mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
        }
        let time =
            hasHostTime
            ? AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1_000))
            : AVAudioTime(sampleTime: 0, atRate: rate)
        let before = CACurrentMediaTime()
        intake.take(buffer, at: time)
        let after = CACurrentMediaTime()
        await eventually { !notes.windows.withLock { $0.isEmpty } }
        let window = try #require(notes.windows.withLock { $0.first })
        if hasHostTime {
            #expect(abs(window.start - 1_000) < 0.0002)
        } else {
            #expect(window.start > before - 5.0002 && window.start < after - 4.9998)
        }
    }

    /// There is room for so many blocks, however small they are. What comes after them is heard again.
    @Test func aBlockTooManyIsLeftOut() async {
        let feed = TapFeed(intake: SoundIntake(analyzer: AudioAnalyzer()))
        for _ in 0..<5000 { feed.write([0], channels: 1, at: 0) }
        #expect(feed.backlog <= 1024)
        await feed.settle()
        #expect(!feed.hasHeard)
        feed.write([0.5], channels: 1, at: 0)
        await feed.settle()
        #expect(feed.hasHeard)
    }
}

extension TapFeed {
    /// Waits until the queue has taken everything.
    nonisolated func settle() async { while backlog > 0 { await Task.yield() } }

    /// The same with a buffer for every channel, which is what an audio unit gets.
    nonisolated func write(apart channels: [[Float]], at time: Double) {
        let list = AudioBufferList.allocate(maximumBuffers: channels.count)
        defer { free(list.unsafeMutablePointer) }
        for (index, samples) in channels.enumerated() {
            let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: samples.count)
            _ = copy.initialize(from: samples)
            list[index] = AudioBuffer(copy, numberOfChannels: 1)
        }
        defer { for buffer in list { free(buffer.mData) } }
        var stamp = AudioTimeStamp()
        (stamp.mHostTime, stamp.mFlags) = (AVAudioTime.hostTime(forSeconds: time), .hostTimeValid)
        write(list.unsafePointer, at: stamp)
    }

    /// What Core Audio's callback does, with interleaved channels, which is what a tap delivers. `time` is the
    /// host time of the first sample, and without one the stamp says so.
    nonisolated func write(_ samples: [Float], channels: UInt32, at time: Double?) {
        var samples = samples
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            var stamp = AudioTimeStamp()
            if let time {
                stamp.mHostTime = AVAudioTime.hostTime(forSeconds: time)
                stamp.mFlags = .hostTimeValid
            }
            write(&list, at: stamp)
        }
    }
}
