import Accelerate
import Foundation

/// One frame of analyzed audio, safe to hand to the render thread.
///
/// This is a plain value type on purpose: the render loop takes a *copy* once
/// per frame via `AudioAnalyzer.latest(at:)`, so it can read every field for the
/// rest of the frame with no locking and no chance of the audio thread
/// mutating it mid-read. It is the newest one there is, or an older one where the
/// sound takes a while to get to the ear (see `FrameMoment`).
///
/// All values are pre-normalized to roughly 0...1 (waveform: -1...1) so
/// visualizers can use them directly as intensities without knowing anything
/// about decibels or FFT bin math.
/// `nonisolated` because this is read from the audio thread and the render
/// loop, not the main actor — without it the project-wide
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` makes even `bandCount` and
/// `init()` main-actor isolated, which is a hard error under Swift 6.
nonisolated struct AudioSnapshot: Sendable {
    static let bandCount = 64
    static let waveformCount = 256
    static let sampleCount = 1024
    static let stereoCount = 4096
    static let componentCount = 8
    /// What `stereo` is while there is nothing to hear. All of them share it.
    private static let quiet = [SIMD2<Float>](repeating: .zero, count: stereoCount)

    /// The frequency spectrum, reduced to 64 bands covering ~30 Hz–16 kHz.
    /// From about 800 Hz up they are *log-spaced* (each octave spans the same
    /// number of bands), because that matches how pitch is perceived — linear FFT
    /// bins would cram all the musically interesting low end into the first few
    /// entries. Below that each band is one bin of the FFT, 23 Hz wide at 48 kHz.
    /// Values are smoothed and normalized to roughly 0...1.
    var bands = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// Recent time-domain samples, -1...1 — the raw wiggle of the speaker
    /// cone, downsampled to 256 points. Good for drawing oscilloscope-style
    /// shapes; useless for "how loud is the bass" questions (use `bands`).
    var waveform = [Float](repeating: 0, count: AudioSnapshot.waveformCount)
    /// The newest samples as they came in, all 1,024 that `waveform` takes every fourth of.
    /// `MusicTextures` hands them to the shaders.
    var samples = [Float](repeating: 0, count: AudioSnapshot.sampleCount)
    /// The left and the right channel, 4,096 samples of each, for whoever draws the one against the
    /// other. Everything else here is about the two mixed together. A source with one channel has the
    /// same in both, and of more than two these are the first two. They are as they came in up to 50 kHz.
    /// Of faster sound they are the means of two samples, or of four, or it would be too short a moment
    /// to have two low notes in it.
    ///
    /// There is a pass every 21 ms, and a trace that moved on in such steps would stutter. So this
    /// ends at the moment that was asked for, plus the `AudioAnalyzer.lateness` that `samples` are
    /// ahead of it too, or with the newest sample there is.
    var stereo = AudioSnapshot.quiet
    /// How many of `stereo` make a second.
    var stereoRate = 48_000.0
    /// How many samples a second there were in the sound. Which hertz a band has depends on it.
    var sampleRate = 48_000.0
    /// Overall loudness (RMS mapped through dB), 0...1. When loudness
    /// normalization is on (the default) the mapping slowly adapts to the
    /// source's program level, so "how loud the music feels" rather than
    /// "how hot the signal is".
    var level: Float = 0
    /// Loudness in dB below full scale, as it came in. Normalization makes a quiet
    /// room as loud as music, so `level` can't say whether anybody is playing.
    var loudness = AudioSnapshot.silence
    static let silence: Float = -180
    /// Average energy of the low / middle / high thirds of the spectrum.
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    /// Eight named sub-band energies, 0...1 each:
    /// sub-bass, bass, low-mid, mid, high-mid, presence, treble, air. At 48 kHz they
    /// end at about 210, 420, 660, 1,150, 2,700, 6,000, 9,800 and 14,500 Hz.
    /// A finer-grained alternative to bass/mid/treble when a visualizer wants,
    /// say, hi-hats ("air") separately from vocals ("presence").
    var components = [Float](repeating: 0, count: AudioSnapshot.componentCount)
    /// Beat envelope: jumps to 1 on a detected bass transient (a kick drum
    /// hit), then decays exponentially. It is the drum and not the beat, and
    /// nothing limits how often it comes, so the uniforms call it `kick`. What is
    /// meant to pulse on the beat goes by `VizUniforms.beat`.
    var beat: Float = 0
    /// Treble transient envelope (hi-hats, snares' snap); same idea as `beat`
    /// but triggered from the top of the spectrum and decaying faster.
    var trebleBeat: Float = 0
    /// Whether the picture waits for the sound, which is late all of a sudden (see `FrameTimer`). What there was fades
    /// then, and is back when it goes on.
    var isWaiting = false
    /// Spectral flux: how much *new* energy arrived this frame, 0...1.
    /// Spikes on any onset (a note starting, a chord change), not just bass
    /// hits, so it catches events `beat` misses.
    var flux: Float = 0
    /// Spectral centroid mapped to 0...1: the "center of mass" of the
    /// spectrum. Low = dark/bassy sound, high = bright/airy. Useful for
    /// steering color temperature.
    var centroid: Float = 0

    /// Whether a Hit has landed since `beat` was at `previous`. A jump and not any rise, because the envelope
    /// wobbles a little on its way down.
    func hasHit(since previous: Float) -> Bool { beat > previous + 0.25 }

    /// What the next frame's envelope is compared with, if this one's is at `value` and the last one's was at
    /// `previous`. What fades while the picture waits doesn't count, or its coming back would be a Hit.
    func lastEnvelope(_ value: Float, after previous: Float) -> Float {
        isWaiting ? max(value, previous) : value
    }
}

/// Streams mono samples in from any audio thread, runs a windowed FFT, and
/// keeps the `AudioSnapshot`s of the last three seconds under a lock. Of the
/// two channels it only keeps the samples, for `AudioSnapshot.stereo`.
///
/// ### The pipeline
/// 1. Every Source hands its samples to a `SoundIntake`, which calls `append`
///    from whatever thread they came in on.
/// 2. The analyzer keeps a sliding window of the most recent 2048 samples
///    (~43 ms at 48 kHz). Every 1024 new samples (the "hop") it runs one
///    analysis pass: Hann window → FFT → 64 log-spaced bands → auto-gain
///    dB mapping → smoothing → derived features (beat, flux, centroid, …).
///    A block can bring several hops at once, and a microphone's does, because
///    AVAudioEngine hands over a tenth of a second at a time. Each gets its pass.
/// 3. Every pass goes into a history with the host time that it stands for.
/// 4. The render loop (main thread) calls `latest(at:)` each frame with the
///    moment that the frame is about, and gets a value-type copy of what the
///    Analyzer said then.
///
/// It never looks at a clock itself. Every block comes with the host time of its
/// first sample, and whoever asks for a snapshot says for which moment.
///
/// ### Threading model
/// This class is deliberately *not* on the main actor (`nonisolated`) and is
/// shared between the capture threads and the render thread. One `NSLock`
/// guards all mutable state; both `append` and `latest(at:)` hold it briefly.
/// Audio never publishes into SwiftUI — the render loop *pulls*, which keeps
/// per-buffer work tiny and allocation-free on the audio thread.
///
/// `@unchecked Sendable` because the compiler can't verify hand-rolled lock
/// discipline; the invariant is that every access to mutable state happens
/// with `lock` held.
nonisolated final class AudioAnalyzer: @unchecked Sendable {
    static let shared = AudioAnalyzer()

    private let lock = NSLock()
    /// What every pass said, back to three seconds ago.
    private var history = SnapshotHistory()
    /// And both channels, for as long.
    private var channels = StereoHistory()

    /// How far before the end of its sound a snapshot is about, in samples: it is about the middle of its window.
    ///
    /// A pass doesn't know a kick until there is enough of it in the window, whose ends count for little, and there is
    /// only one pass in 1,024 samples. As of the end of the window a kick is 15 milliseconds late if there is nothing
    /// else to hear, and 23 to 27 in the test songs, where it has to stand out from a bass line. The middle takes 21
    /// of them away. `aKickAndItsPictureMeet` in the tests measures it.
    static let lateness = 1024

    /// FFT input length. 2048 samples ≈ 43 ms at 48 kHz — long enough to
    /// resolve bass frequencies (bin spacing = sampleRate / fftSize ≈ 23 Hz),
    /// short enough to feel instantaneous. Must be a power of two.
    private let fftSize = 2048
    /// log2(fftSize); vDSP's radix-2 FFT wants the exponent, not the size.
    private let log2n = vDSP_Length(11)
    private let fftSetup: FFTSetup
    /// Hann window: a raised-cosine fade applied to the input so the chunk's
    /// hard edges don't smear energy across the whole spectrum ("spectral
    /// leakage"). Without it, a pure sine tone shows up in every band.
    private var window = [Float](repeating: 0, count: 2048)

    /// Sliding window of the most recent `fftSize` mono samples.
    private var recent = [Float](repeating: 0, count: 2048)
    /// New samples between two passes. Consecutive FFTs overlap by 50%, a standard
    /// trade-off between update rate and cost: ~47 analyses/sec at 48 kHz.
    private static let hop = 1024
    /// Samples received since the last analysis pass.
    private var pending = 0
    private var sampleRate: Double = 48_000

    // Scratch buffers for vDSP's split-complex FFT (real and imaginary parts
    // live in separate arrays), reused across passes to avoid allocation.
    private var real = [Float](repeating: 0, count: 1024)
    private var imag = [Float](repeating: 0, count: 1024)
    private var magnitudes = [Float](repeating: 0, count: 1024)
    /// Scratch for the Hann-windowed FFT input, reused every pass.
    private var windowed = [Float](repeating: 0, count: 2048)
    /// This pass's unsmoothed band values. Swapped with `previousRaw` at the
    /// end of each pass (instead of copied) so neither ever reallocates.
    private var raw = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// 65 FFT-bin indices delimiting the 64 log-spaced bands.
    private var bandEdges = [Int]()
    /// Which band indices make up each of the 8 named `components`.
    private var componentRanges = [Range<Int>]()
    /// Per-band values after asymmetric attack/release smoothing (see
    /// `processLocked`); this is what ships in `snapshot.bands`.
    private var smoothed = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// Previous pass's *unsmoothed* bands, kept for the spectral-flux delta.
    private var previousRaw = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    // Running averages and decaying envelopes for the transient detectors.
    private var beatAverage: Float = 0
    private var beatEnvelope: Float = 0
    /// One-shot latches with hysteresis: set on the pass that fires the
    /// envelope, cleared only once the energy falls back below the release
    /// threshold. While set, the detector cannot re-fire — without this a
    /// *held* note hovering at the trigger threshold re-fires every few
    /// passes and the envelope sawtooths 1 → 0.8 → 1 at several hertz,
    /// which the visualizers faithfully render as constant shaking (Nebula's
    /// edge-triggered shockwaves and comets are the worst hit).
    private var beatLatched = false
    private var trebleAverage: Float = 0
    private var trebleEnvelope: Float = 0
    private var trebleLatched = false
    private var fluxEnvelope: Float = 0
    private var centroidSmoothed: Float = 0.4

    // Loudness normalization (a slow AGC). The fixed dB mappings below
    // assume mastered-music levels; when enabled, these adapt them to the
    // actual program level so a quiet mic and a loud master both land in
    // the useful visual range without retuning Sensitivity.
    /// Whether the auto-gain stage runs; see `setAutoGainEnabled`.
    private var agcEnabled = true
    /// Slow-moving estimate of the program's peak short-term level, in dB.
    private var agcPeakDB: Float = AudioAnalyzer.agcReferenceDB
    /// Set on the tracker's first audible pass; until then the peak *snaps*
    /// to the observed level instead of decaying toward it, so a freshly
    /// reset analyzer adapts to a new source in about a second, not ten.
    private var agcPrimed = false
    /// The gain currently added to both dB mappings, in dB. Smoothed toward
    /// its target every pass so the visuals drift rather than pump.
    private var agcGainDB: Float = 0

    /// Where the tracker steers program peaks: with the tracked peak at
    /// −8 dB the applied gain is zero and the mappings match the fixed
    /// historical ones, so loud mastered music looks the same as ever.
    private static let agcReferenceDB: Float = -8
    /// The tracker only updates above this; silence must *hold* the gain,
    /// not wind it up to maximum and then blast the next loud thing.
    static let agcGateDB: Float = -55
    /// Gain clamp. The boost cap keeps a whisper-quiet source from having
    /// its noise floor amplified into the visible range.
    private static let agcMaxBoostDB: Float = 24
    private static let agcMaxCutDB: Float = 12
    /// Peak decay per analysis pass (~47/s), ≈ 2.5 dB/s: quiet passages
    /// within a song brighten over seconds, so musical dynamics survive.
    private static let agcPeakDecayDB: Float = 0.053

    /// The host time up to which there has been sound.
    private var heardUntil = -Double.infinity
    /// After so long without any, in seconds, the source has stopped, and what it left behind fades.
    private static let patience = 0.25

    init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        rebuildBandEdges()
    }

    /// Returns a copy of what the Analyzer says about the sound that `frame` is about. Where that is later than
    /// everything it has heard, it is the newest snapshot there is. Called once per rendered frame.
    func latest(at frame: FrameMoment) -> AudioSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = history.last(before: frame.time) else { return AudioSnapshot() }
        var snapshot = entry.snapshot
        let ahead = ((frame.time - entry.time) * snapshot.stereoRate).rounded()
        let last = entry.last + Int(min(ahead, Double(entry.step)))
        snapshot.stereo = channels.samples(until: last)
        // Decay toward silence if the source stopped feeding us: without this
        // the last frame of audio would freeze on screen when capture stops.
        let silence = max(frame.known - entry.end, frame.standing) - Self.patience
        if silence > 0 { snapshot.fade(for: silence) }
        snapshot.isWaiting = frame.standing > 0
        return snapshot
    }

    /// The same for the host time `time`, where the ear and the eye are both there at once.
    func latest(at time: Double) -> AudioSnapshot { latest(at: FrameMoment(time: time)) }

    /// Turns loudness normalization on/off (the "Normalize Loudness"
    /// setting). Callable from any thread; takes effect on the next analysis
    /// pass, and the applied gain ramps back rather than jumping.
    func setAutoGainEnabled(_ enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }
        agcEnabled = enabled
    }

    /// Clears all analysis state; called when the user switches audio sources
    /// so the old source's tail doesn't bleed into the new one.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        history.clear()
        channels.addSilence()
        heardUntil = -.infinity
        smoothed = [Float](repeating: 0, count: AudioSnapshot.bandCount)
        previousRaw = [Float](repeating: 0, count: AudioSnapshot.bandCount)
        recent = [Float](repeating: 0, count: fftSize)
        beatAverage = 0
        beatEnvelope = 0
        beatLatched = false
        trebleAverage = 0
        trebleEnvelope = 0
        trebleLatched = false
        fluxEnvelope = 0
        centroidSmoothed = 0.4
        agcPeakDB = Self.agcReferenceDB
        agcPrimed = false
        agcGainDB = 0
    }

    /// Appends mono samples to the sliding window, the first of them from the
    /// host time `time`. Every time enough have accumulated (one hop of 1024), runs an
    /// analysis pass while still holding the lock. Callable from any thread.
    ///
    /// `stereo` is the same sound before it was mixed, left and right in turns, so twice as many
    /// samples. Without it both sides are the mix.
    func append(
        _ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double,
        stereo: UnsafePointer<Float>? = nil
    ) {
        guard count > 0, sampleRate > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        let silence = time - heardUntil - Self.patience
        if silence > 0, heardUntil > -.infinity { forget(for: silence) }
        heardUntil = time + Double(count) / sampleRate
        // Band edges depend on the sample rate (bin N means a different
        // frequency at 44.1 kHz than at 48 kHz), so rebuild them if it changes.
        if sampleRate != self.sampleRate {
            self.sampleRate = sampleRate
            rebuildBandEdges()
            history.makeRoom(rate: sampleRate / Double(Self.hop))
            channels.makeRoom(rate: sampleRate)
        }
        var taken = 0
        while taken < count {
            let part = min(count - taken, Self.hop - pending)
            recent.withUnsafeMutableBufferPointer { recent in
                // Slide the window: drop the oldest, append the new ones.
                let recent = recent.baseAddress!
                recent.update(from: recent + part, count: fftSize - part)
                (recent + fftSize - part).update(from: samples + taken, count: part)
            }
            channels.add(samples + taken, stereo.map { $0 + 2 * taken }, count: part)
            taken += part
            pending += part
            if pending == Self.hop {
                pending = 0
                processLocked(until: time + Double(taken) / sampleRate)
            }
        }
    }

    /// Nobody has sent anything for longer than `patience`, by so many seconds. What there is of the sound before has
    /// faded like the snapshots in `latest(at:)`, and has nothing to do with the sound that comes now.
    private func forget(for silence: Double) {
        let fading = Fading(silence)
        for band in smoothed.indices { smoothed[band] *= fading.slow }
        beatEnvelope *= fading.middle
        trebleEnvelope *= fading.fast
        fluxEnvelope *= fading.fast
        for index in recent.indices { recent[index] = 0 }
        channels.addSilence()
        pending = 0
    }

    // MARK: - Analysis (call with lock held)

    /// Precomputes which FFT bins belong to which band.
    ///
    /// The FFT produces linearly spaced bins (bin i = i × sampleRate/fftSize
    /// Hz), but hearing is logarithmic — the octave 60→120 Hz matters as much
    /// as 8k→16k Hz. So the 64 band edges are placed geometrically between
    /// 30 Hz and 16 kHz: each band spans the same *ratio* of frequencies, unless
    /// that is less than a bin. Up to about 800 Hz it is, and each band is one bin.
    /// `fMax` is capped just under the Nyquist limit (half the sample rate),
    /// above which the FFT contains no information.
    private func rebuildBandEdges() {
        let binCount = fftSize / 2
        let hz = { (bin: Int) in Double(bin) * self.sampleRate / Double(self.fftSize) }
        let fMin = 30.0, fMax = min(16_000.0, sampleRate * 0.45)
        var edges = [Int]()
        for b in 0...AudioSnapshot.bandCount {
            // Geometric interpolation from fMin to fMax.
            let f = fMin * pow(fMax / fMin, Double(b) / Double(AudioSnapshot.bandCount))
            var bin = 0
            while bin < binCount - 1, hz(bin) < f { bin += 1 }
            // At the low end several bands can want the same bin (bins are
            // ~23 Hz apart); force each band to own at least one distinct bin.
            if let last = edges.last { bin = max(bin, last + 1) }
            edges.append(min(bin, binCount - 1))
        }
        bandEdges = edges

        // Map the eight named components onto the band axis as if all of it were log-spaced. Its lower half isn't, so
        // the first five cover higher frequencies than these. Every visualizer is tuned to them that way.
        let componentEdgesHz: [Double] = [30, 60, 150, 400, 1200, 3000, 6000, 10_000, 16_000]
        let bandIndex = { (f: Double) -> Int in
            let t = log(max(f, fMin) / fMin) / log(fMax / fMin)
            return max(0, min(AudioSnapshot.bandCount - 1, Int(t * Double(AudioSnapshot.bandCount))))
        }
        componentRanges = (0..<AudioSnapshot.componentCount).map { c in
            let lo = bandIndex(componentEdgesHz[c])
            let hi = max(bandIndex(componentEdgesHz[c + 1]), lo + 1)
            return lo..<hi
        }
    }

    /// One full analysis pass over the current 2048-sample window, which ends at the host time `end`.
    private func processLocked(until end: Double) {
        // 1. Window: multiply the samples by the Hann curve so the chunk
        //    fades in/out instead of starting and stopping abruptly.
        vDSP_vmul(recent, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))

        // 2. FFT. vDSP's real-input FFT wants the 2048 real samples packed as
        //    1024 complex numbers (even-indexed samples → real parts,
        //    odd-indexed → imaginary): that's what vDSP_ctoz does. zrip then
        //    transforms in place, and zvmags yields squared magnitudes per
        //    bin — "how much of this frequency is present", phase discarded.
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBytes { raw in
                    vDSP_ctoz(
                        raw.bindMemory(to: DSPComplex.self).baseAddress!, 2,
                        &split, 1, vDSP_Length(fftSize / 2))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
            }
        }

        // 3. Overall loudness: RMS (root-mean-square, the standard "average
        //    level" measure) in dB, and the auto-gain update it feeds —
        //    computed before the bands because they apply this pass's gain.
        var rms: Float = 0
        vDSP_rmsqv(recent, 1, &rms, vDSP_Length(fftSize))
        let levelDB = 20 * log10(max(rms, 1e-9))
        updateAutoGain(levelDB: levelDB)
        let level = max(0, min(1, (levelDB + agcGainDB + 60) / 60))

        // 4. Reduce 1024 bins to 64 bands, then map through decibels.
        //    Loudness perception is logarithmic, so raw magnitudes would make
        //    everything but the loudest peak invisible; converting to dB and
        //    normalizing -72 dB → 0, -6 dB → 1 spreads the useful range out.
        //    The auto-gain shifts that mapping to follow the source's level.
        let norm = 1.0 / Float(fftSize)
        for b in 0..<AudioSnapshot.bandCount {
            let lo = bandEdges[b], hi = max(bandEdges[b + 1], lo + 1)
            var sum: Float = 0
            for bin in lo..<hi { sum += magnitudes[bin] }
            let mag = sqrt(sum / Float(hi - lo)) * norm
            let db = 20 * log10(max(mag, 1e-9))
            raw[b] = max(0, min(1, (db + agcGainDB + 72) / 66))
        }
        // 5. Asymmetric smoothing (an "attack/release" envelope, borrowed
        //    from audio compressors): rise fast when a band jumps (65% of the
        //    way per pass) but fall slowly (12%). Fast attack keeps hits
        //    punchy; slow release stops the visuals flickering.
        for b in 0..<AudioSnapshot.bandCount {
            let v = raw[b]
            smoothed[b] =
                v > smoothed[b]
                ? smoothed[b] * 0.35 + v * 0.65
                : smoothed[b] * 0.88 + v * 0.12
        }

        func average(_ range: Range<Int>) -> Float {
            var s: Float = 0
            for i in range { s += smoothed[i] }
            return s / Float(range.count)
        }
        let bass = average(0..<10)
        let mid = average(20..<42)
        let treble = average(46..<AudioSnapshot.bandCount)

        // Spectral flux: sum of per-band energy *increases* since the last
        // pass (decreases don't count). Any onset — new note, chord change,
        // drum hit — shows up as a spike; steady tones contribute nothing.
        var fluxNow: Float = 0
        for b in 0..<AudioSnapshot.bandCount {
            fluxNow += max(0, raw[b] - previousRaw[b])
        }
        fluxEnvelope = max(min(fluxNow * 0.9, 1), fluxEnvelope * 0.86)

        // Spectral centroid: energy-weighted mean band index, i.e. where the
        // energy lives — 0 (dark) ... 1 (bright). Only updated when there's
        // enough total energy for the ratio to mean anything.
        var weighted: Float = 0, total: Float = 0
        for b in 0..<AudioSnapshot.bandCount {
            weighted += raw[b] * Float(b)
            total += raw[b]
        }
        if total > 0.02 {
            let instantCentroid = weighted / (total * Float(AudioSnapshot.bandCount - 1))
            centroidSmoothed = centroidSmoothed * 0.9 + instantCentroid * 0.1
        }

        // Treble-transient envelope (hi-hats/snare snap): same scheme as the
        // bass beat detector below, but over the top of the spectrum and with
        // a faster decay, since treble events are shorter. A real hi-hat is
        // over in a couple of passes, so its energy dips below the release
        // threshold and re-arms the latch well before the next hit.
        let trebleRange = componentRanges[6].lowerBound..<AudioSnapshot.bandCount
        var trebleInstant: Float = 0
        for b in trebleRange { trebleInstant += raw[b] }
        trebleInstant /= Float(trebleRange.count)
        trebleAverage = trebleAverage * 0.96 + trebleInstant * 0.04
        if !trebleLatched, trebleInstant > trebleAverage * 1.35, trebleInstant > 0.10 {
            trebleLatched = true
            trebleEnvelope = 1
        } else {
            if trebleInstant < trebleAverage * 1.1 { trebleLatched = false }
            trebleEnvelope *= 0.80
        }

        // Beat detection: compare the instantaneous bass energy to its own
        // slow-moving average; a value 30% above average (and above an
        // absolute floor, so silence can't trigger) means a bass transient —
        // in practice, the kick drum. The envelope jumps to 1 and decays —
        // once per onset: the latch blocks re-firing until the energy drops
        // back below 1.1× the average (the 1.1…1.3 band is the hysteresis).
        // A sustained bass note therefore fires exactly one pulse and then
        // settles, instead of strobing while its level rides the threshold;
        // real kick patterns dip between hits, so they re-arm every time.
        var instant: Float = 0
        for b in 0..<10 { instant += raw[b] }
        instant /= 10
        beatAverage = beatAverage * 0.975 + instant * 0.025
        if !beatLatched, instant > beatAverage * 1.3, instant > 0.15 {
            beatLatched = true
            beatEnvelope = 1
        } else {
            if instant < beatAverage * 1.1 { beatLatched = false }
            beatEnvelope *= 0.9
        }

        // Keep this pass's raw bands for the next flux computation. A swap,
        // not an assignment: assignment would share storage and force a
        // copy-on-write allocation when `raw` is refilled next pass.
        swap(&raw, &previousRaw)

        // Written over an old one in place, so a pass allocates nothing.
        let moment = end - Double(Self.lateness) / sampleRate
        history.add(at: moment, end: end, last: channels.count, step: Self.hop / channels.share) { snapshot in
            for b in 0..<AudioSnapshot.bandCount { snapshot.bands[b] = smoothed[b] }
            // The newest 1024 samples, and every fourth of them for the waveform.
            let start = fftSize - AudioSnapshot.sampleCount
            for i in 0..<AudioSnapshot.sampleCount { snapshot.samples[i] = recent[start + i] }
            let stride = AudioSnapshot.sampleCount / AudioSnapshot.waveformCount
            for i in 0..<AudioSnapshot.waveformCount { snapshot.waveform[i] = recent[start + i * stride] }
            for c in 0..<AudioSnapshot.componentCount { snapshot.components[c] = average(componentRanges[c]) }
            snapshot.stereoRate = sampleRate / Double(channels.share)
            snapshot.sampleRate = sampleRate
            snapshot.level = level
            snapshot.loudness = levelDB
            snapshot.bass = bass
            snapshot.mid = mid
            snapshot.treble = treble
            snapshot.beat = beatEnvelope
            snapshot.trebleBeat = trebleEnvelope
            snapshot.flux = min(fluxEnvelope, 1)
            snapshot.centroid = centroidSmoothed
        }
    }

    /// Advances the loudness-normalization tracker by one analysis pass.
    ///
    /// A deliberately slow AGC: track the program's recent peak short-term
    /// level, aim the gain at `reference − peak`, and smooth the applied
    /// value asymmetrically — down fast when a loud passage arrives (so the
    /// visuals don't pin at 1), up over ~1 s (so a kick drum's gaps aren't
    /// pumped). Below the gate nothing updates: silence holds the gain.
    /// When disabled the target is simply 0, so toggling ramps the mapping
    /// back to the fixed one instead of jump-cutting.
    private func updateAutoGain(levelDB: Float) {
        if agcEnabled, levelDB > Self.agcGateDB {
            if agcPrimed {
                agcPeakDB = max(levelDB, agcPeakDB - Self.agcPeakDecayDB)
            } else {
                agcPeakDB = levelDB
                agcPrimed = true
            }
        }
        let target =
            agcEnabled
            ? max(-Self.agcMaxCutDB, min(Self.agcMaxBoostDB, Self.agcReferenceDB - agcPeakDB))
            : 0
        agcGainDB += (target - agcGainDB) * (target < agcGainDB ? 0.15 : 0.02)
    }
}

/// How much is left of a sound that stopped so many seconds ago. By the time and not by the frame, or it would be gone
/// twice as fast on a display with 120 frames a second. The three are what 1.4 took away in every frame at 60.
private nonisolated struct Fading {
    let slow, middle, fast: Float

    init(_ seconds: Double) {
        func left(_ tau: Double) -> Float { Float(exp(-seconds / tau)) }
        (slow, middle, fast) = (left(0.20), left(0.16), left(0.10))
    }
}

nonisolated extension AudioSnapshot {
    /// The source has sent nothing any more for so many seconds, and a bit.
    fileprivate mutating func fade(for seconds: Double) {
        let fading = Fading(seconds)
        for i in bands.indices { bands[i] *= fading.slow }
        for i in components.indices { components[i] *= fading.slow }
        for i in waveform.indices { waveform[i] *= fading.middle }
        for i in samples.indices { samples[i] *= fading.middle }
        // Too many for a loop in a Debug build.
        stereo.withUnsafeMutableBytes { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            withUnsafePointer(to: fading.middle) {
                vDSP_vsmul(floats.baseAddress!, 1, $0, floats.baseAddress!, 1, vDSP_Length(floats.count))
            }
        }
        level *= fading.slow
        bass *= fading.slow
        mid *= fading.slow
        treble *= fading.slow
        beat *= fading.middle
        trebleBeat *= fading.fast
        flux *= fading.fast
        loudness = AudioSnapshot.silence
    }
}

/// The snapshots of the last three seconds, each with the host time that it is about.
///
/// A picture is drawn for the ear, and over AirPlay that is two seconds behind. The room for all of them is made
/// once, and again when the sound comes at another rate. After that the oldest one is written over.
nonisolated struct SnapshotHistory {
    struct Entry {
        /// The host time that it is about, and the end of the sound that it knows.
        var time = -Double.infinity
        var end = -Double.infinity
        /// How many samples of `StereoHistory` there had been by then, and how many it takes to the next one.
        var last = 0
        var step = 0
        var snapshot = AudioSnapshot()
    }

    private var entries: [Entry] = []
    private var newest = 0

    init() { makeRoom(rate: 48_000 / 1024) }

    /// For so many passes a second. Nothing that is in there gets lost, because what was heard before the speakers
    /// changed their rate is still on its way to the ear.
    mutating func makeRoom(rate: Double) {
        // And a little more, because a frame can be a bit late too.
        let count = Int(((FrameMoment.memory + 0.1) * rate).rounded(.up)) + 1
        guard count > entries.count else { return }
        // The oldest one is behind the newest, so the new ones go in between.
        let next = entries.isEmpty ? 0 : newest + 1
        entries.insert(contentsOf: (entries.count..<count).map { _ in Entry() }, at: next)
    }

    /// The next one is about `time`. `write` gets the oldest to write over.
    mutating func add(
        at time: Double, end: Double, last: Int, step: Int, _ write: (inout AudioSnapshot) -> Void
    ) {
        newest = (newest + 1) % entries.count
        (entries[newest].time, entries[newest].end) = (time, end)
        (entries[newest].last, entries[newest].step) = (last, step)
        write(&entries[newest].snapshot)
    }

    mutating func clear() {
        for index in entries.indices { (entries[index].time, entries[index].end) = (-.infinity, -.infinity) }
    }

    /// The last one that isn't about anything later than `moment`. Nil if nothing had been heard by then.
    func last(before moment: Double) -> Entry? {
        for age in entries.indices {
            let index = (newest - age + entries.count) % entries.count
            // The rest is from before the beginning.
            guard entries[index].time > -.infinity else { return nil }
            if entries[index].time <= moment { return entries[index] }
        }
        return nil
    }
}

/// Both channels of the last three seconds. In one piece and not in the snapshots, because each of those would have
/// 32 KB of them and most of what the one before it has.
nonisolated struct StereoHistory {
    /// The most samples a second that it keeps. A faster source has more than anybody can hear.
    static let highest = 50_000.0

    /// Left and right in turns, in a circle.
    private var circle: [Float] = []
    /// How many samples of each channel there is room for, and how many there have been.
    private var room = 0
    private(set) var count = 0
    /// So many samples that come in are one here, and the sum of those that aren't one yet.
    private(set) var share = 1
    private var sum = SIMD2<Float>.zero
    private var summed = 0

    init() { makeRoom(rate: 48_000) }

    /// For sound at this rate. Like `SnapshotHistory`, it keeps what it has.
    mutating func makeRoom(rate: Double) {
        share = max(Int((rate / Self.highest).rounded(.up)), 1)
        (sum, summed) = (.zero, 0)
        let needed =
            Int((FrameMoment.memory + 0.1) * rate) / share + 2 * AudioSnapshot.stereoCount
        guard needed > room else { return }
        var larger = [Float](repeating: 0, count: 2 * needed)
        // Each sample goes where its number says, which is another place in a larger circle.
        for number in max(count - room, 0)..<count {
            for side in 0...1 { larger[2 * (number % needed) + side] = circle[2 * (number % room) + side] }
        }
        (circle, room) = (larger, needed)
    }

    /// Adds samples of both channels, or the same ones to both.
    mutating func add(_ mix: UnsafePointer<Float>, _ stereo: UnsafePointer<Float>?, count: Int) {
        guard share > 1 else { return keep(mix, stereo, count: count) }
        for index in 0..<count {
            sum += stereo.map { SIMD2($0[2 * index], $0[2 * index + 1]) } ?? SIMD2(repeating: mix[index])
            summed += 1
            guard summed == share else { continue }
            let place = self.count % room
            (circle[2 * place], circle[2 * place + 1]) = (sum.x / Float(share), sum.y / Float(share))
            (sum, summed) = (.zero, 0)
            self.count += 1
        }
    }

    private mutating func keep(_ mix: UnsafePointer<Float>, _ stereo: UnsafePointer<Float>?, count: Int) {
        var done = 0
        while done < count {
            let place = self.count % room
            let part = min(count - done, room - place)
            circle.withUnsafeMutableBufferPointer { circle in
                let into = circle.baseAddress! + 2 * place
                if let stereo {
                    into.update(from: stereo + 2 * done, count: 2 * part)
                } else {
                    var split = DSPSplitComplex(
                        realp: UnsafeMutablePointer(mutating: mix + done),
                        imagp: UnsafeMutablePointer(mutating: mix + done))
                    into.withMemoryRebound(to: DSPComplex.self, capacity: part) {
                        vDSP_ztoc(&split, 1, $0, 2, vDSP_Length(part))
                    }
                }
            }
            done += part
            self.count += part
        }
    }

    /// What comes next has nothing to do with what there was.
    mutating func addSilence() {
        let silence = [Float](repeating: 0, count: 2 * AudioSnapshot.stereoCount)
        (sum, summed) = (.zero, 0)
        keep(silence, silence, count: AudioSnapshot.stereoCount)
    }

    /// The samples up to number `last`, or up to the newest one if it isn't there yet.
    func samples(until last: Int) -> [SIMD2<Float>] {
        let length = AudioSnapshot.stereoCount
        // From before the beginning there are zeros, which is also what Swift fills the circle with.
        let first = max(min(last, count) - length, count - room, 0)
        let known = max(min(last, count) - first, 0)
        return [SIMD2<Float>](unsafeUninitializedCapacity: length) { pairs, initialized in
            let into = UnsafeMutableRawPointer(pairs.baseAddress!)
            let pair = MemoryLayout<SIMD2<Float>>.stride
            memset(into, 0, (length - known) * pair)
            circle.withUnsafeBufferPointer { circle in
                var done = 0
                while done < known {
                    let place = (first + done) % room
                    let part = min(known - done, room - place)
                    memcpy(
                        into + (length - known + done) * pair, circle.baseAddress! + 2 * place, part * pair)
                    done += part
                }
            }
            initialized = length
        }
    }
}
