import AVFAudio
import Accelerate

/// The last 16 seconds of sound, as Music Understanding wants them: one channel, 16,000 samples a second. In 16
/// bits each, that is half a megabyte, and it is all the sound that an app that ships ever keeps. A local build can
/// keep a whole Track while it plays (see `TrackRecorder`).
///
/// What it is told about the time of a block is never more than a fraction of a millisecond off, but a source can
/// pause, and the clock of a sound card isn't the Mac's. So the end of it always goes by the last block. A short
/// gap is filled with silence, so that the beats before it stay where they were, and after a long one it begins
/// anew.
///
/// It can't be copied, because two would share a converter. That is also why it is safe to hand it to another
/// thread, which Swift can't see.
nonisolated struct SongSound: ~Copyable, @unchecked Sendable {
    static let rate = 16_000.0
    /// 16 seconds.
    static let capacity = 256_000
    /// Less than this is silence: -60 dB.
    private static let threshold: Float = 0.001
    /// In seconds. A time that is off by less is a wobble, and by more than the second, another recording.
    private static let (wobble, longGap) = (0.005, 2.0)

    /// Given back when a song ends, so that none of its sound stays behind.
    private(set) var ring: [Int16] = []
    /// Where the next sample goes.
    private var head = 0
    private var held = 0
    private var resampler: Resampler?
    /// When the last block ended, which is a millisecond after `end`.
    private(set) var heardUntil = 0.0
    /// When the first block of this song began, silent or not. Nil until there has been one.
    private(set) var heardFrom: Double?
    /// When the last block ended that wasn't silent. Nil until there has been one in this song.
    private(set) var soundUntil: Double?
    /// Sound from before that belongs to another song, and can still come in after it.
    private var since = 0.0
    /// When the last sample ends that is in here.
    private(set) var end = 0.0
    /// How loud it all was, for whoever listens for a Drop. It comes from here because this is where the gaps are filled.
    let levels: HeardLevels
    private var meter: LevelMeter?

    init(levels: HeardLevels = HeardLevels()) { self.levels = levels }

    /// How much there is, in seconds.
    var length: Double { Double(held) / Self.rate }
    /// How much silence there has been since the last sound.
    var silence: Double { soundUntil.map { heardUntil - $0 } ?? .infinity }

    /// Whether there has been sound. The first bit of it is still in the resampler. And somebody can change the
    /// rate of the speakers, which brings another resampler and no other song.
    private var hasBegun: Bool { held > 0 || resampler?.hasBegun ?? false }

    /// Forgets everything, and whatever else comes in from before `time`.
    mutating func startOver(at time: Double) {
        clear(at: time)
        (since, heardFrom, soundUntil) = (time, nil, nil)
    }

    /// Lets go of all the sound. The next sample, from the host time `time` or later, is the first of a new piece, and
    /// maybe of the same song.
    private mutating func clear(at time: Double) {
        (ring, head, held, resampler, meter) = ([], 0, 0, nil, nil)
        levels.clear(at: time)
    }

    /// Takes in one channel of samples, the first of them from the host time `time`.
    mutating func append(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double) {
        guard count > 0, sampleRate > 0 else { return }
        let until = time + Double(count) / sampleRate
        var skipped = max(0, Int((since - time) * sampleRate))
        if abs(time - heardUntil) > Self.longGap { clear(at: time) }
        let gap = hasBegun ? time - heardUntil : 0
        if resampler?.rate != sampleRate { resampler = Resampler(from: sampleRate) }
        guard let resampler else { return }
        if gap > Self.wobble {
            resampler.convert(nil, count: Int(gap * sampleRate)) { store($0) }
            measure(nil, count: Int(gap * sampleRate), sampleRate: sampleRate, until: time)
        } else if gap < -Self.wobble {
            skipped = max(skipped, Int(-gap * sampleRate))
        }
        guard skipped < count else { return }
        var loudness: Float = 0
        vDSP_rmsqv(samples + skipped, 1, &loudness, vDSP_Length(count - skipped))
        heardUntil = until
        if heardFrom == nil { heardFrom = time + Double(skipped) / sampleRate }
        measure(samples + skipped, count: count - skipped, sampleRate: sampleRate, until: until)
        if loudness > Self.threshold { soundUntil = until }
        // A song begins with its first sound. The silence before it says nothing about it.
        if hasBegun || loudness > Self.threshold {
            resampler.convert(samples + skipped, count: count - skipped) { store($0) }
            end = until - resampler.delay
        }
    }

    /// Nil is silence.
    private mutating func measure(
        _ samples: UnsafePointer<Float>?, count: Int, sampleRate: Double, until end: Double
    ) {
        if meter?.soundRate != sampleRate { meter = LevelMeter(rate: sampleRate) }
        guard let steps = meter?.measure(samples, count: count), let meter else { return }
        levels.append(steps, rate: meter.stepRate, until: end - meter.waiting)
    }

    /// The last `seconds` of what is in here, or all of it, in the order it was played.
    func window(_ seconds: Double = .infinity) -> SoundWindow {
        let count = seconds < length ? Int(seconds * Self.rate) : held
        let first = (head - count + Self.capacity) % Self.capacity
        let untilWrap = min(count, Self.capacity - first)
        let samples = Array(ring[first..<first + untilWrap]) + Array(ring[0..<count - untilWrap])
        return SoundWindow(samples: samples, start: end - Double(count) / Self.rate)
    }

    private mutating func store(_ samples: UnsafeBufferPointer<Int16>) {
        // Only now, because in a shipped app it may never come to this.
        if ring.isEmpty { ring = [Int16](repeating: 0, count: Self.capacity) }
        for part in [samples.prefix(Self.capacity - head), samples.dropFirst(Self.capacity - head)] {
            ring.replaceSubrange(head..<head + part.count, with: part)
            head = (head + part.count) % Self.capacity
        }
        held = min(held + samples.count, Self.capacity)
    }

    /// Goes from one sample rate to 16,000, block by block and without a seam.
    final class Resampler {
        let rate: Double
        private let converter: AVAudioConverter
        private let input: AVAudioPCMBuffer
        private let output: AVAudioPCMBuffer
        private var taken = 0
        private var given = 0

        init?(from rate: Double) {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                let target = AVAudioFormat(
                    commonFormat: .pcmFormatInt16, sampleRate: SongSound.rate, channels: 1, interleaved: true),
                let converter = AVAudioConverter(from: format, to: target),
                let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096),
                let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096)
            else { return nil }
            (self.rate, self.converter, self.input, self.output) = (rate, converter, input, output)
        }

        var hasBegun: Bool { taken > 0 }
        /// How much sound has gone in and not come out yet, in seconds. It needs a little of what comes next.
        var delay: Double { Double(taken) / rate - Double(given) / SongSound.rate }

        /// Nil is silence.
        func convert(
            _ samples: UnsafePointer<Float>?, count: Int, store: (UnsafeBufferPointer<Int16>) -> Void
        ) {
            var done = 0
            while done < count {
                let part = min(count - done, Int(input.frameCapacity))
                input.frameLength = AVAudioFrameCount(part)
                let target = input.floatChannelData![0]
                if let samples {
                    target.update(from: samples + done, count: part)
                } else {
                    target.update(repeating: 0, count: part)
                }
                done += part
                taken += part
                var rest: AVAudioPCMBuffer? = input
                var status = AVAudioConverterOutputStatus.haveData
                while status == .haveData {
                    var error: NSError?
                    status = converter.convert(to: output, error: &error) { _, status in
                        defer { rest = nil }
                        status.pointee = rest == nil ? .noDataNow : .haveData
                        return rest
                    }
                    store(
                        UnsafeBufferPointer(
                            start: output.int16ChannelData![0], count: Int(output.frameLength)))
                    given += Int(output.frameLength)
                }
            }
        }
    }
}
