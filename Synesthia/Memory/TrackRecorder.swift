#if PLAYER_INTEGRATION

import Accelerate
import Foundation
import Synchronization

/// The sound of one Track, in memory and nowhere else: one channel, 16,000 samples a second, 16 bits each. That is 2 MB
/// a minute.
///
/// Several may be busy with it at once. `erase` takes it away from all of them, so nobody has to wait until an analysis
/// lets go of it.
nonisolated final class Recording: Sendable {
    /// The host time of its first sample.
    let start: Double
    private let samples: Mutex<[Int16]>

    /// `seconds` is how long it is going to be. Room for all of it is set aside at once, because an array that has to
    /// grow is in memory twice for a moment. What nobody has written to yet costs nothing.
    init(start: Double, seconds: Double = 0) {
        self.start = start
        var samples: [Int16] = []
        samples.reserveCapacity(Int(seconds * SongSound.rate))
        self.samples = Mutex(samples)
    }

    /// In seconds. 0 once it has been erased.
    var length: Double { Double(samples.withLock(\.count)) / SongSound.rate }

    func erase() { samples.withLock { $0 = [] } }

    fileprivate func append(_ sound: UnsafeBufferPointer<Int16>) { samples.withLock { $0 += sound } }

    fileprivate func cut(to seconds: Double) {
        samples.withLock { $0.removeLast(max(0, $0.count - max(0, Int(seconds * SongSound.rate)))) }
    }

    /// So many seconds of it from `start` on, whose time is seconds from the start of the Track. It is shorter at the end,
    /// and nil when there is nothing.
    func window(from start: Double, _ seconds: Double) -> SoundWindow? {
        let first = max(0, Int(start * SongSound.rate))
        let part = samples.withLock { samples in
            first < samples.count
                ? Array(samples[first..<min(first + Int(seconds * SongSound.rate), samples.count)]) : []
        }
        return part.isEmpty ? nil : SoundWindow(samples: part, start: Double(first) / SongSound.rate)
    }

    /// From its start, for whoever wants all of it.
    func play() -> any WholeSound { Reel(self) }

    private final class Reel: WholeSound, @unchecked Sendable {
        let rate = SongSound.rate
        let length: Double
        private let recording: Recording
        private var position = 0.0

        init(_ recording: Recording) { (self.recording, length) = (recording, recording.length) }

        func next() throws -> [Float]? {
            guard let window = recording.window(from: position, 1) else { return nil }
            position += 1
            return vDSP.divide(
                vDSP.integerToFloatingPoint(window.samples, floatingPointType: Float.self), 32_768)
        }
    }
}

/// Keeps the sound of a Track while it plays, for `SongMemory`, which says when one begins and when it is over. In between
/// it only gives up: at the first gap, or when the Track has gone on for longer than it is.
///
/// It takes the sound of system audio, next to the Analyzer and the listener. Nothing that comes in before `begin` is
/// kept, and nothing after `finish` or `drop`.
nonisolated final class TrackRecorder: Sendable {
    /// In seconds. That is 23 MB. A longer Track is a mix or a book.
    static let longest = 12 * 60.0
    /// In seconds. The times of a tap's blocks are right to a fraction of a millisecond.
    private static let gap = 0.02

    /// It can't be shared, because its resampler can't, and the lock around it sees to that.
    private struct Tape: @unchecked Sendable {
        /// Sound from before that belongs to the Track before.
        let since: Double
        /// How long the Track is.
        let length: Double
        var recording: Recording?
        var resampler: SongSound.Resampler?
        /// When the last block ended, and the last sample in the recording a moment before.
        var heardUntil = 0.0
        var end = 0.0

        /// False when it is of no use any more.
        mutating func take(
            _ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double
        ) -> Bool {
            guard count > 0, sampleRate > 0 else { return true }
            var skipped = 0
            if recording == nil {
                skipped = max(0, Int((since - time) * sampleRate))
                guard skipped < count else { return true }
                recording = Recording(
                    start: time + Double(skipped) / sampleRate,
                    seconds: length + 2 * PlayersWord.tolerance)
                resampler = SongSound.Resampler(from: sampleRate)
            } else if abs(time - heardUntil) > TrackRecorder.gap || resampler?.rate != sampleRate {
                return false
            }
            guard let recording, let resampler else { return false }
            resampler.convert(samples + skipped, count: count - skipped) { recording.append($0) }
            heardUntil = time + Double(count) / sampleRate
            end = heardUntil - resampler.delay
            // No more than there is room for. Somebody has gone back in it, or it is over and nobody has said so.
            return recording.length <= length + 2 * PlayersWord.tolerance
        }
    }

    private let tape = Mutex<Tape?>(nil)

    /// How much sound it holds, in seconds.
    var held: Double { tape.withLock { $0?.recording?.length ?? 0 } }
    var isRecording: Bool { tape.withLock { $0 != nil } }

    /// Whatever it had is gone, and it keeps everything from the host time `time` on, of a Track that is so many seconds
    /// long.
    func begin(at time: Double, length: Double) {
        guard length <= Self.longest else { return drop() }
        tape.withLock { tape in
            tape?.recording?.erase()
            tape = Tape(since: time, length: length)
        }
    }

    /// One channel of samples, the first of them from the host time `time`. It resamples, so not on Core Audio's own
    /// thread.
    func hear(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double) {
        tape.withLock { tape in
            guard tape?.take(samples, count: count, sampleRate: sampleRate, at: time) == false else { return }
            tape?.recording?.erase()
            tape = nil
        }
    }

    /// The Track ended at the host time `time`. Whoever gets the recording has the only one, and nil means that there
    /// isn't all of it.
    func finish(at time: Double) -> Recording? {
        let last = tape.withLock { tape in
            defer { tape = nil }
            return tape
        }
        guard let last, let recording = last.recording else { return nil }
        // The next Track has begun by then.
        recording.cut(to: min(recording.length - (last.end - time), last.length))
        guard abs(recording.start - last.since) <= PlayersWord.tolerance,
            abs(recording.length - last.length) <= PlayersWord.tolerance
        else {
            recording.erase()
            return nil
        }
        return recording
    }

    func drop() {
        tape.withLock { tape in
            tape?.recording?.erase()
            tape = nil
        }
    }
}

#endif
