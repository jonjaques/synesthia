import AVFAudio
import Accelerate
import QuartzCore
import Synchronization

/// Where every Source puts its sound: into the Analyzer, and where the app listens for the beat, into the
/// `SongListener` as well. In a local build system audio also goes to a `TrackRecorder`, which does nothing with it
/// unless it was told to. Who gets it is `SongClock`'s decision.
///
/// Every piece of sound comes with the host time of its first sample. The Beat Clock can't do without it, and a
/// picture that is drawn for the ear has to know which sound belongs to it. A file also says which place in the song
/// that is, because a Song Map is worth nothing without.
///
/// Host time is the clock that sound and pictures share. Core Audio counts it in ticks. Everywhere in the app it is in
/// seconds, as `CACurrentMediaTime()` and `presentedTime` have it.
nonisolated struct SoundIntake: Sendable {
    let analyzer: AudioAnalyzer
    var listener: SongListener?
    #if PLAYER_INTEGRATION
    var recorder: TrackRecorder?
    #endif
    /// What a time of AVAudioEngine's is in host time. An engine that draws into memory has none, so the tests give it
    /// one.
    var hostTime: @Sendable (AVAudioTime) -> Double? = {
        $0.isHostTimeValid ? AVAudioTime.seconds(forHostTime: $0.hostTime) : nil
    }
    /// What time it is, for the same reason.
    var now: @Sendable () -> Double = { CACurrentMediaTime() }

    /// One channel of samples. Callable from any thread but the one Core Audio has its deadlines on, because the
    /// Analyzer takes a lock and the listener does too.
    func take(
        _ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double,
        position: Double? = nil
    ) {
        func hand(_ samples: UnsafePointer<Float>) {
            analyzer.append(samples, count: count, sampleRate: sampleRate, at: time)
            listener?.hear(samples, count: count, sampleRate: sampleRate, at: time, position: position)
            #if PLAYER_INTEGRATION
            recorder?.hear(samples, count: count, sampleRate: sampleRate, at: time)
            #endif
        }
        // There can be anything in a file, and in what another app plays.
        if let repaired = UnsafeBufferPointer(start: samples, count: count).repaired {
            hand(repaired)
        } else {
            hand(samples)
        }
    }

    /// What AVAudioEngine's tap on a microphone hands over, mixed down. Neither spectrum nor beat cares about stereo.
    func take(_ buffer: AVReadOnlyAudioPCMBuffer, at time: AVAudioTime) {
        let n = buffer.frameLength
        let rate = buffer.format.sampleRate
        let channelCount = Int(buffer.format.channelCount)
        guard n > 0, channelCount > 0, rate > 0 else { return }
        var mono = [Float](repeating: 0, count: n)
        for c in 0..<channelCount {
            guard case .float(let samples) = buffer.channelData(c) else { return }
            samples.withUnsafeBufferPointer {
                vDSP_vadd(mono, 1, $0.baseAddress!, buffer.stride, &mono, 1, vDSP_Length(n))
            }
        }
        var scale = 1.0 / Float(channelCount)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(n))
        // Without a time of its own, it ended just now.
        let start = hostTime(time) ?? now() - Double(n) / rate
        mono.withUnsafeBufferPointer { take($0.baseAddress!, count: n, sampleRate: rate, at: start) }
    }

    /// Another song begins with the sound from now on.
    func startOver() { listener?.startOver(at: now()) }

    /// That song goes round and round, and this is its map. The sound says where in it the music is.
    func know(_ map: SongMap) { listener?.know(map, repeats: true) }
}

/// Lets sound through until it is closed. An engine or a tap takes a while to stop, or doesn't at all if Core Audio has
/// stopped answering, and nobody waits for that.
nonisolated final class Gate: Sendable {
    private let isOpen = Mutex(true)

    func pass(_ body: () -> Void) { isOpen.withLock { if $0 { body() } } }
    /// When this comes back, nothing gets through any more.
    func close() { isOpen.withLock { $0 = false } }
}
