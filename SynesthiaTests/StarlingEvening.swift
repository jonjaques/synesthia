import simd

@testable import Synesthia

/// An evening of Murmuration as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
@MainActor
struct StarlingEvening {
    /// The song. `go` moves its Count on.
    var moment = SongMoment()
    var snapshot = AudioSnapshot()
    var isCalm = false
    var resolution = SIMD2<Float>(1920, 1200)
    var speed = 1.0
    /// The Option.
    var falconry = 1.0
    /// The beat with a Drop on it that a Song Map knows of. The Build before it is 16 beats long.
    var drop: Double?

    private(set) var flight = StarlingFlight()
    private(set) var u = VizUniforms()
    /// Which way the flock was parted, each time that it was.
    private(set) var partings: [SIMD3<Float>] = []
    private var composer = FrameComposer()
    private var follower = SongFollower()
    private var time: Double

    /// 120 beats a minute from the first beat of a bar on, and everybody knows it. `time` is when somebody turns to
    /// this visualizer.
    init(perBar: Int = 4, at time: Double = 0) {
        self.time = time
        (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
        (moment.beatsPerBar, moment.pulseStrength, moment.energy) = (perBar, 1, 0.7)
        (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.5, 0.4, 0.3, 0.6)
        // Where nobody listens the energy comes from this.
        snapshot.loudness = -14
        moment.beats = time * 2
    }

    /// The next frame of a song whose beat is known.
    mutating func go(_ dt: Double = 1.0 / 64) {
        time += dt
        let before = moment.beats.rounded(.down)
        moment.beats += dt / moment.period
        let beat = moment.beats.rounded(.down)
        moment.beatInBar = Int(beat) % moment.beatsPerBar
        moment.bar = Int(beat) / moment.beatsPerBar
        moment.sincePulse += dt
        if beat > before {
            moment.pulses += 1
            moment.sincePulse = moment.beatPhase * moment.period
        }
        if let drop {
            let left = drop - moment.beats
            moment.toDrop = left > 0 ? left : SongMoment.farAway
            moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
            moment.build = left > 0 ? max(1 - left / 16, 0) : 0
        }
        draw(dt)
    }

    mutating func go(to beat: Double) {
        while moment.beats < beat { go() }
    }

    /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the last
    /// one was, in seconds.
    mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
        time += dt
        var heard = snapshot
        heard.beat = Float(exp(-8 * sinceHit))
        follower.advance(to: time, hearing: heard, of: nil, most: 1)
        moment = follower.moment
        draw(dt)
    }

    private mutating func draw(_ dt: Double) {
        composer.advance(
            snapshot: snapshot, moment: moment, time: Float(time), dt: Float(dt), reduceMotion: isCalm,
            music: nil)
        var tuning = VisualizerTuning.defaults(for: MurmurationVisualizer.descriptor)
        tuning.speed = speed
        tuning.options["falcon"] = falconry
        u = composer.uniforms(
            tuning: tuning, descriptor: MurmurationVisualizer.descriptor, resolution: resolution,
            sinceBuild: 1)
        flight.advance(u, sun: 0.3)
        partings += flight.steps.filter { $0.parting.w > 0 }.map { $0.parting.xyz }
    }

    var middle: SIMD3<Float> { Self.middle(flight.rope[...]) }
    /// How far the places are from their middle at the most.
    var reach: Float { flight.rope.map { simd_distance($0.at.xyz, middle) }.max()! }
    /// The middles of its halves.
    var halves: (first: SIMD3<Float>, second: SIMD3<Float>) {
        let count = StarlingFlight.anchors
        return (Self.middle(flight.rope.prefix(count)), Self.middle(flight.rope.suffix(count)))
    }
    /// How far apart they are.
    var gap: Float { simd_distance(halves.first, halves.second) }
    var falcon: SIMD3<Float> { flight.frame.falcon.xyz }
    var hasFalcon: Bool { flight.frame.falcon.w > 0 }
    /// The half of the picture's width, in heights.
    var side: Float { resolution.x / resolution.y / 2 }

    static func middle(_ rope: ArraySlice<StarlingFlight.Anchor>) -> SIMD3<Float> {
        rope.reduce(SIMD3(repeating: 0)) { $0 + $1.at.xyz } / Float(rope.count)
    }

    /// Music in which everything changes all the time, and that has a Drop every half minute.
    mutating func change(at time: Float) {
        snapshot.mid = 0.5 + 0.5 * sin(time * 0.7)
        snapshot.bass = 0.5 + 0.5 * sin(time * 1.9)
        snapshot.treble = 0.5 + 0.5 * sin(time * 1.3)
        moment.section = Int(time / 15)
        if drop.map({ moment.beats > $0 + 20 }) ?? true { drop = moment.beats + 40 }
    }
}

nonisolated extension SIMD4<Float> {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
