import AVFAudio
import Accelerate
import QuartzCore

/// Where every Source puts its sound: into the Analyzer, and where the app listens for the beat, into the
/// `SongListener` as well. Which of the two is `SongClock`'s decision.
///
/// Every piece of sound comes with the host time of its first sample. The Beat Clock can't do without it, and a
/// picture that is drawn for the ear has to know which sound belongs to it.
///
/// Host time is the clock that sound and pictures share. Core Audio counts it in ticks. Everywhere in the app it is in
/// seconds, as `CACurrentMediaTime()` and `presentedTime` have it.
nonisolated struct SoundIntake: Sendable {
    let analyzer: AudioAnalyzer
    var listener: SongListener?

    /// One channel of samples. Callable from any thread but the one Core Audio has its deadlines on, because the
    /// Analyzer takes a lock and the listener does too.
    func take(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double) {
        analyzer.append(samples, count: count, sampleRate: sampleRate, at: time)
        listener?.hear(samples, count: count, sampleRate: sampleRate, at: time)
    }

    /// What one of AVAudioEngine's taps hands over, mixed down. Neither spectrum nor beat cares about stereo.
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
        let start =
            time.isHostTimeValid
            ? AVAudioTime.seconds(forHostTime: time.hostTime) : CACurrentMediaTime() - Double(n) / rate
        mono.withUnsafeBufferPointer { take($0.baseAddress!, count: n, sampleRate: rate, at: start) }
    }

    /// Another song begins with the sound from now on.
    func startOver() { listener?.startOver(at: CACurrentMediaTime()) }
}
