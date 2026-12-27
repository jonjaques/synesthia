import Foundation
import simd

/// Turns `AudioSnapshot`s plus a `VisualizerTuning` into the `VizUniforms` a
/// visualizer is handed, and owns the small amount of state that takes: last
/// frame's envelopes, the beat and frame counters, and the Reduce Motion
/// smoother.
///
/// That happens in two steps. `advance` runs once per frame and works out what is
/// the same for everybody: the music, the clock and the counters. `uniforms` runs
/// once per visualizer and adds what belongs to that one, because now and then two
/// of them draw in the same frame (see `Lineup`). Looking for hits once for each would
/// give every hit to the first and none to the second, and run the clock of the
/// smoother at double speed.
///
/// It takes `time`, `dt` and `sinceBuild` as values rather than reading a
/// clock, which is what makes it deterministic — the `CACurrentMediaTime()`
/// calls stay in the coordinator, where the frame loop is. Before that split
/// this was three private methods on a `Coordinator` whose only initializer
/// wanted a live `MTLDevice` *and* the `AppState` singleton, so none of it
/// could be exercised at all: `VizUniformsTests` pinned the byte layout, and
/// nothing pinned the values.
struct FrameComposer {
    /// Last frame's transient envelopes, for the rising-edge detection below.
    /// The analyzer publishes `beat`/`trebleBeat` as envelopes that decay
    /// smoothly between hits, so "high" is not the same as "a hit just
    /// landed"; only a frame where the value *jumps* is a new hit. Every
    /// visualizer that wanted impulses used to redo this itself — and a GPU
    /// simulation kernel, which has no memory of the previous frame, could not
    /// have done it at all.
    private var previousBeat: Float = 0
    private var previousTrebleBeat: Float = 0
    private var beatCount: Float = 0
    private var frameCount: Float = 0
    /// Slow-moving copies of the level features, which take their place in Reduce
    /// Motion so that brightness drifts instead of strobing. They follow the
    /// music whether or not it is on, and whichever visualizer is showing, so
    /// neither turning it on nor a switch starts from a wrong brightness.
    private var smoothed = SIMD4<Float>(repeating: 0)
    /// What this frame's uniforms have in common.
    private var shared = VizUniforms()

    /// How long a visualizer with nothing to fade from takes to fade in.
    static let introDuration: Float = 0.7

    /// Whether a kick landed on this frame.
    var hasBeatHit: Bool { shared.beatHit > 0.5 }

    /// Takes in the music for a new frame. Once per frame, however many
    /// visualizers draw in it.
    mutating func advance(snapshot: AudioSnapshot, time: Float, dt: Float, reduceMotion: Bool) {
        shared = VizUniforms()
        shared.time = time
        shared.dt = dt
        shared.bass = snapshot.bass
        shared.mid = snapshot.mid
        shared.treble = snapshot.treble
        shared.level = snapshot.level
        shared.beat = snapshot.beat
        // `components[1]`, `[3]` and `[6]` have no uniform of their own; the
        // eight analyzer components are deliberately narrowed to the five the
        // shaders use. Changing this mapping changes every visualizer, so it
        // is written out rather than looped.
        shared.subBass = snapshot.components[0]
        shared.lowMid = snapshot.components[2]
        shared.highMid = snapshot.components[4]
        shared.presence = snapshot.components[5]
        shared.air = snapshot.components[7]
        shared.trebleBeat = snapshot.trebleBeat
        shared.flux = snapshot.flux
        shared.centroid = snapshot.centroid
        count(snapshot)
        shared.reduceMotion = reduceMotion ? 1 : 0

        // One-pole smoothing with a ~0.4 s time constant, frame-rate
        // independent so it behaves the same at 60 and 120 fps.
        let alpha = 1 - exp(-dt / 0.4)
        let target = SIMD4(shared.bass, shared.mid, shared.treble, shared.level)
        smoothed += (target - smoothed) * alpha
        // After `count` has read the transients.
        if reduceMotion { calm() }
    }

    /// The uniforms for one visualizer in the frame that `advance` took in.
    func uniforms(
        tuning: VisualizerTuning,
        descriptor: VisualizerDescriptor,
        resolution: SIMD2<Float>,
        sinceBuild: Float
    ) -> VizUniforms {
        var uniforms = shared
        uniforms.resolution = resolution
        uniforms.sensitivity = Float(tuning.sensitivity)
        uniforms.speed = Float(tuning.speed)
        uniforms.palette = Float(tuning.paletteIndex)
        uniforms.intro = min(max(sinceBuild / Self.introDuration, 0), 1)
        // Each option names its own slot, so the popover's order is free to
        // change without remapping what the shader reads. `setParameter` is
        // bounds-checked, so a runtime-registered plugin declaring a slot
        // outside the block loses that option rather than trapping.
        for option in descriptor.options {
            uniforms.setParameter(option.slot, to: Float(tuning.value(for: option)))
        }
        // The other half of `calm`. Bars reads the damped `sensitivity` in its
        // CPU simulation.
        if uniforms.reduceMotion > 0.5 {
            uniforms.speed *= 0.5
            uniforms.sensitivity *= 0.75
        }
        return uniforms
    }

    /// Fills in the fields no visualizer should have to derive itself: the
    /// rising edges of the two transient envelopes, and the beat and frame
    /// counters.
    ///
    /// The hits are the interesting ones. `beat` and `trebleBeat` decay
    /// smoothly, so a shader or a kernel sees only "loud-ish", never "a kick
    /// landed on *this* frame" — and an impulse (a comet fling, a shockwave
    /// launch) has to happen on exactly one frame or it either misfires or
    /// applies forever. Detecting the jump needs the previous frame's value,
    /// which the host has and the GPU does not.
    private mutating func count(_ snapshot: AudioSnapshot) {
        // Thresholds, not `>`: the envelopes wobble slightly while decaying,
        // and a bare comparison would fire on the wobble.
        let beatHit = snapshot.beat > previousBeat + 0.25
        let trebleHit = snapshot.trebleBeat > previousTrebleBeat + 0.30
        previousBeat = snapshot.beat
        previousTrebleBeat = snapshot.trebleBeat
        if beatHit { beatCount += 1 }
        // Wrapped well inside the range where a Float still counts whole
        // numbers exactly (2^24), so a long session can't start skipping.
        if beatCount >= 1_048_576 { beatCount = 0 }
        frameCount += 1
        if frameCount >= 1_048_576 { frameCount = 0 }

        shared.beatHit = beatHit ? 1 : 0
        shared.trebleHit = trebleHit ? 1 : 0
        shared.beatCount = beatCount
        shared.frame = frameCount
    }

    /// Honors the system Reduce Motion setting. A beat-reactive visualizer
    /// that flashes on every transient carries a genuine photosensitivity
    /// risk, so when Reduce Motion is on we damp the transient features
    /// (which drive the flashing), slow the animation clock, and smooth the
    /// sustained ones so brightness drifts rather than strobes.
    ///
    /// Damping the *inputs* covers most of it, and it needs no cooperation
    /// from any shader. Some effects can only be toned down structurally,
    /// though — a particle sim's turbulence has no audio feature to damp —
    /// so `uniforms.reduceMotion` also tells them outright (see `calm` in
    /// `nebulaStep`).
    private mutating func calm() {
        // Transients are the flash source; keep a hint of them, no punch.
        shared.beat *= 0.25
        shared.trebleBeat *= 0.25
        shared.flux *= 0.25
        shared.bass = smoothed.x
        shared.mid = smoothed.y
        shared.treble = smoothed.z
        shared.level = smoothed.w
    }
}
