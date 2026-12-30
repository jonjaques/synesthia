import Foundation
import simd

/// Turns what is heard, where the music is and a `VisualizerTuning` into the
/// `VizUniforms` a visualizer is handed, and owns the small amount of state that takes:
/// last frame's envelopes, the pulse and frame counters, the Reduce Motion smoother and
/// the way from one cover to the next.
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
/// calls stay in the coordinator, where the frame loop is. So the tests can look at the
/// very floats that a visualizer gets, and `make visualizers` draws with them.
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
    /// How many Pulses the clock had counted in the last frame, or nil before the first.
    private var previousPulses: Int?
    private var beatCount: Float = 0
    private var frameCount: Float = 0
    /// Slow-moving copies of the level features, which take their place in Reduce
    /// Motion so that brightness drifts instead of strobing. They follow the
    /// music whether or not it is on, and whichever visualizer is showing, so
    /// neither turning it on nor a switch starts from a wrong brightness.
    private var smoothed = SIMD4<Float>(repeating: 0)
    /// The colors of the cover that is showing, and those that the picture had when it came.
    private var cover: (now: CoverColors, before: CoverColors, sinceChange: Float)?
    private var rise = Rise()
    private var sinceRise = VizUniforms.farAway
    /// The Drop as the last moment had it, and whether a Rise has stood for that one already.
    private var sinceDrop = SongMoment.farAway
    private var hadRise = false
    /// What this frame's uniforms have in common.
    private var shared = VizUniforms()

    /// How long a visualizer with nothing to fade from takes to fade in.
    static let introDuration: Float = 0.7
    /// How long the colors of one cover take to turn into those of the next. All at once,
    /// it would look like a cut to another visualizer.
    static let coverDuration: Float = 0.8

    /// Takes in the music for a new frame. Once per frame, however many
    /// visualizers draw in it. `cover` is nil while none is showing.
    ///
    /// `music` moves on with it. It has no default, because a host that forgot it would
    /// have pictures in which the past stands still, and nobody would be told.
    mutating func advance(
        snapshot: AudioSnapshot, moment: SongMoment, cover: CoverColors? = nil,
        time: Float, dt: Float, reduceMotion: Bool, music: MusicTextures?
    ) {
        music?.advance(to: moment, hearing: snapshot, passed: Double(dt))
        hearDrop(moment)
        shared = VizUniforms()
        shared.time = time
        shared.dt = dt
        shared.bass = snapshot.bass
        shared.mid = snapshot.mid
        shared.treble = snapshot.treble
        shared.level = snapshot.level
        shared.kick = snapshot.beat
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
        take(moment)
        count(snapshot, pulses: moment.pulses)
        listen(to: snapshot, moment, dt: dt)
        turn(to: cover, dt: dt)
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
        let palette = descriptor.palette(for: tuning.paletteIndex, cover: cover?.now)
        uniforms.palette = Float(palette)
        if palette == Palettes.own { uniforms.cover = descriptor.ownPalette }
        uniforms.intro = min(max(sinceBuild / Self.introDuration, 0), 1)
        // Each option names its own slot, so the popover's order is free to
        // change without remapping what the shader reads. `setParameter` is
        // bounds-checked, so a runtime-registered plugin declaring a slot
        // outside the block loses that option rather than trapping.
        for option in descriptor.options {
            uniforms.setParameter(option.slot, to: Float(tuning.value(for: option)))
        }
        // The other half of `calm`. Bars, whose columns are exact,
        // takes the quarter back (`MeterBridge.exact`).
        if uniforms.reduceMotion > 0.5 {
            uniforms.speed *= 0.5
            uniforms.sensitivity *= 0.75
        }
        return uniforms
    }

    /// Where the music is. How strong a Pulse is, and whether macOS wants flashing lights
    /// dimmed, `SongClock` has already seen to.
    private mutating func take(_ moment: SongMoment) {
        shared.beat = Float(moment.pulse)
        // Just before a beat a Float rounds up to it, a few minutes into the music already. The
        // phase and the bar would still be those of the beat before, and whatever goes by both
        // would be a whole beat ahead for one frame and then go back.
        shared.beats = min(Float(moment.beats), Float(moment.beats.rounded(.down) + 1).nextDown)
        shared.beatPhase = min(Float(moment.beatPhase), Float(1).nextDown)
        shared.beatStrength = Float(moment.strength)
        shared.beatInBar = Float(moment.beatInBar)
        shared.beatsPerBar = Float(moment.beatsPerBar)
        shared.bar = Float(moment.bar)
        shared.barPhase = Float(moment.barPhase)
        shared.bpm = Float(moment.bpm)
        // The clock has none when it has just begun, and after every Reading that misses. It goes on all
        // the same, and so do the Count and the Pulses. Only 0 says that there is no beat to go by. It also
        // says so while the Count is on its way to a new grid, because a Pulse is a Hit until it gets
        // there, and a visualizer would take that for one on the beat.
        shared.clockConfidence =
            moment.isOnTheBeat ? max(Float(moment.confidence), VizUniforms.leastConfidence) : 0
        shared.listens = moment.isListenedTo || moment.hasGrid ? 1 : 0
        shared.hadRise = hadRise ? 1 : 0
        shared.section = Float(moment.section)
        shared.sectionPhase = Float(moment.sectionPhase)

        shared.energy = Float(moment.energy)
        shared.build = Float(moment.build)
        shared.drop = Float(moment.drop)
        // A song can be longer than what counts as far away.
        shared.sinceDrop = min(Float(moment.sinceDrop), VizUniforms.farAway)
        shared.toDrop = min(Float(moment.toDrop), VizUniforms.farAway)
        shared.vocal = Float(moment.vocal)
        shared.drum = Float(moment.drum)
        shared.bassLine = Float(moment.bassLine)
        shared.other = Float(moment.other)
    }

    /// Fills in the fields no visualizer should have to derive itself: the frames in which
    /// something starts, and the counters.
    ///
    /// `beat`, `kick` and `trebleBeat` decay smoothly, so a shader or a kernel sees only
    /// "loud-ish", never "a kick landed on *this* frame" — and an impulse (a comet fling,
    /// a shockwave launch) has to happen on exactly one frame or it either misfires or
    /// applies forever. That takes the previous frame, which the host has and the GPU does
    /// not.
    private mutating func count(_ snapshot: AudioSnapshot, pulses: Int) {
        let kickHit = snapshot.hasHit(since: previousBeat)
        // A threshold, not `>`, as in `hasHit`.
        let trebleHit = snapshot.trebleBeat > previousTrebleBeat + 0.30
        previousBeat = snapshot.lastEnvelope(snapshot.beat, after: previousBeat)
        previousTrebleBeat = snapshot.lastEnvelope(snapshot.trebleBeat, after: previousTrebleBeat)
        // A window that opens in the middle of a song hasn't seen the last Pulse begin.
        let beatHit = pulses != previousPulses ?? pulses
        previousPulses = pulses
        if beatHit { beatCount = Self.next(beatCount) }
        frameCount = Self.next(frameCount)

        shared.beatHit = beatHit ? 1 : 0
        shared.kickHit = kickHit ? 1 : 0
        shared.trebleHit = trebleHit ? 1 : 0
        shared.beatCount = beatCount
        shared.frame = frameCount
    }

    /// One more, and 0 well inside the range where a Float still counts whole numbers
    /// exactly (2^24), so a long session can't start skipping.
    static func next(_ count: Float) -> Float { count + 1 < 1_048_576 ? count + 1 : 0 }

    /// Hears the bass come back, for as long as nobody knows of a Drop. It listens all the same while somebody does, or
    /// it would take the next kick for one when the song that is known ends.
    private mutating func listen(to snapshot: AudioSnapshot, _ moment: SongMoment, dt: Float) {
        let isRise = rise.comes(snapshot.bass, energy: shared.energy, dt) && !moment.hasGrid
        sinceRise = isRise ? 0 : min(sinceRise + dt, VizUniforms.farAway)
        shared.riseHit = isRise ? 1 : 0
        shared.sinceRise = sinceRise
    }

    /// Whether a Rise has stood for this Drop already, see `VizUniforms.hadRise`. One that comes after the Rise is
    /// another one. A Drop that is heard while its beat is still on begins at 0, and that beat can have begun half a beat ago.
    private mutating func hearDrop(_ moment: SongMoment) {
        // However late it is heard. `SongMoment.isDrop` only has those that are still worth a burst.
        if moment.sinceDrop < sinceDrop - 0.5 {
            hadRise = Double(sinceRise) < max(moment.sinceDrop, 0.5) * moment.period + 0.1
        }
        sinceDrop = moment.sinceDrop
    }

    /// The colors on their way from the last cover to this one.
    private mutating func turn(to next: CoverColors?, dt: Float) {
        guard let next else {
            cover = nil
            return
        }
        var turning = cover ?? (next, next, Self.coverDuration)
        turning.sinceChange += dt
        func shown() -> CoverColors {
            // Exactly the new ones at the end, for whoever draws something again when they change.
            guard turning.sinceChange < Self.coverDuration else { return turning.now }
            let t = turning.sinceChange / Self.coverDuration
            return turning.before.mixed(with: turning.now, t * t * (3 - 2 * t))
        }
        if next != turning.now { turning = (next, shown(), 0) }
        cover = turning
        shared.cover = shown()
    }

    /// Honors the system Reduce Motion setting. A beat-reactive visualizer
    /// that flashes on every transient carries a genuine photosensitivity
    /// risk, so when Reduce Motion is on we damp the transient features
    /// (which drive the flashing), slow the animation clock, and smooth the
    /// sustained ones so brightness drifts rather than strobes.
    ///
    /// Damping the *inputs* covers most of it, and it needs no cooperation
    /// from any shader. Some effects can only be toned down structurally,
    /// though — a camera that leans in has no audio feature to damp — so
    /// `uniforms.reduceMotion` also tells them outright (see `isCalm` in
    /// `StarNursery`).
    private mutating func calm() {
        // Transients are the flash source; keep a hint of them, no punch. `beatStrength` is
        // what a shader scales its own by, and with little of it `leaps` hardly leaps.
        shared.beat *= 0.25
        shared.beatStrength *= 0.25
        shared.drop *= 0.25
        shared.kick *= 0.25
        shared.trebleBeat *= 0.25
        shared.flux *= 0.25
        shared.bass = smoothed.x
        shared.mid = smoothed.y
        shared.treble = smoothed.z
        shared.level = smoothed.w
    }
}
