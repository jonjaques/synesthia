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

    /// Sound mixed down to one channel, and in `stereo` both of them, left and right in turns, if there are two.
    /// Neither spectrum nor beat cares about stereo, so the listener and the recorder get the mix alone. The Analyzer
    /// keeps the channels for visualizers that draw them.
    ///
    /// Callable from any thread but the one Core Audio has its deadlines on, because the Analyzer takes a lock and the
    /// listener does too.
    func take(
        _ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double,
        position: Double? = nil, stereo: UnsafePointer<Float>? = nil
    ) {
        func hand(_ samples: UnsafePointer<Float>, _ stereo: UnsafePointer<Float>?) {
            analyzer.append(samples, count: count, sampleRate: sampleRate, at: time, stereo: stereo)
            listener?.hear(samples, count: count, sampleRate: sampleRate, at: time, position: position)
            #if PLAYER_INTEGRATION
            recorder?.hear(samples, count: count, sampleRate: sampleRate, at: time)
            #endif
        }
        // There can be anything in a file, and in what another app plays. The mix alone doesn't show all of it, because
        // two channels that are far too loud can cancel out.
        let mix = UnsafeBufferPointer(start: samples, count: count)
        let channels = stereo.map { UnsafeBufferPointer(start: $0, count: 2 * count) }
        let (repaired, repairedChannels) = (mix.repaired, channels?.repaired)
        if repaired == nil, repairedChannels == nil {
            hand(samples, stereo)
        } else {
            hand(repaired ?? Array(mix), repairedChannels ?? channels.map { Array($0) })
        }
    }

    /// What AVAudioEngine's tap on a microphone hands over.
    func take(_ buffer: AVReadOnlyAudioPCMBuffer, at time: AVAudioTime) {
        let n = buffer.frameLength
        let rate = buffer.format.sampleRate
        let channelCount = Int(buffer.format.channelCount)
        guard n > 0, channelCount > 0, rate > 0 else { return }
        var mono = [Float](repeating: 0, count: n)
        // Left and right in turns. A microphone with one channel has no use for them.
        var stereo: [Float]? = channelCount > 1 ? [Float](repeating: 0, count: 2 * n) : nil
        for c in 0..<channelCount {
            guard case .float(let samples) = buffer.channelData(c) else { return }
            samples.withUnsafeBufferPointer {
                vDSP_vadd(mono, 1, $0.baseAddress!, buffer.stride, &mono, 1, vDSP_Length(n))
                guard c < 2 else { return }
                stereo?.withUnsafeMutableBufferPointer { [samples = $0.baseAddress!] stereo in
                    let side = stereo.baseAddress! + c
                    vDSP_vadd(side, 2, samples, buffer.stride, side, 2, vDSP_Length(n))
                }
            }
        }
        var scale = 1.0 / Float(channelCount)
        vDSP_vsmul(mono, 1, &scale, &mono, 1, vDSP_Length(n))
        // Without a time of its own, it ended just now.
        let start = hostTime(time) ?? now() - Double(n) / rate
        take(mono, count: n, sampleRate: rate, at: start, stereo: stereo)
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
