import Foundation
import simd

/// Where the flock is drawn to, how fast it goes and what frightens it: the part of Murmuration that has a memory on
/// the CPU. The birds are on the GPU, and every one of them finds its own way (Murmuration.metal).
///
/// Lengths are in heights of the picture. x is 0 in the middle, y is 0 on the horizon, and z runs away from the
/// camera, which stands at -`distance`.
nonisolated struct StarlingFlight {
    /// What a step of 1/60 s needs to know. Mirrored by `StarlingStep` in Murmuration.metal.
    struct Step: Equatable {
        /// The falcon, and how much they fear it.
        var falcon = SIMD4<Float>(0, 5, 0, 0)
        /// From there to where it is going to be in a moment. They make way for it before it comes.
        var strike = SIMD4<Float>(repeating: 0)
        /// Across the plane that parts them, and how hard it throws them apart: 0 but in the step in which it does.
        var parting = SIMD4<Float>(1, 0, 0, 0)
        /// What the coil turns around, and how fast.
        var spin = SIMD4<Float>(0, 1, 0, 0)
        /// Where its middle is, and how much of a coil the flock is, 0 to 1.
        var eye = SIMD4<Float>(repeating: 0)
        /// What of the picture they may use, as it is seen: half its width, the lowest place and the highest one.
        var walls = SIMD4<Float>(0.75, 0.06, 0.72, 0)
        /// How much time goes by for the birds.
        var time: Float = 1.0 / 60
        /// How hard they are drawn to their places.
        var pull: Float = 5.5
        /// How hard the bass pushes them out of the heart of the flock.
        var heart: Float = 0
        /// How much the treble ruffles its edge.
        var ruffle: Float = 0
        /// How close together they may be.
        var crowd: Float = 1
        var fastest: Float = 0.3
        var slowest: Float = 0.16
        var count: Float = 130_000
        /// How hard they push each other away after a Drop.
        var burst: Float = 0
        /// Where in the wind they are, and in its gusts, and how strong it is. Each starts over where it has come
        /// round.
        var blows: Float = 0
        var gust: Float = 0
        var air: Float = 1
    }

    /// One place along the flock, and from there to its edge. Mirrored by `StarlingAnchor`.
    struct Anchor: Equatable {
        /// In w is how thick the flock is there.
        var at: SIMD4<Float>
        var across: SIMD4<Float>
    }

    /// What drawing them takes. Mirrored by `StarlingFrame`.
    struct Frame: Equatable {
        /// Where the waves of banking birds of the last three Pulses set out as it is seen, and in w how far each has
        /// come.
        var waves = simd_float3x4(columns: (SIMD4(0, 0, 0, -9), SIMD4(0, 0, 0, -9), SIMD4(0, 0, 0, -9)))
        /// How strong they are, and how much of the last step hasn't come yet, in seconds of the birds.
        var strengths = SIMD4<Float>(repeating: 0)
        /// The falcon, and half its span. 0 is none.
        var falcon = SIMD4<Float>(0, 5, 0, 0)
        /// Which way it flies, and how far its wings are drawn in, 0 to 1.
        var falconWay = SIMD4<Float>(1, 0, 0, 0)
        /// How much bass there is, and how much the treble ruffles them.
        var heart: Float = 0
        var ruffle: Float = 0
        /// Seconds, for the wings.
        var clock: Float = 0
        /// How far all of them bank at once: the Pulse.
        var bank: Float = 0
    }

    /// What a Build and a Drop do to the flock. The light goes by it as well.
    struct Mood: Equatable {
        /// How far a Build has made a coil of it.
        var tight: Float = 0
        /// How far that has been wound up since then. In a First Play a Build stays under 0.6, and little comes of this.
        var wound: Float = 0
        /// How hard the flock parts in this frame: 1 for a Drop, less where one is only heard, and 0 in all other
        /// frames.
        var parted: Float = 0
    }

    /// The camera is so far from the middle of the flock.
    static let distance: Float = 1.3
    /// Places along each half of the flock that the birds are drawn to.
    static let anchors = 8
    static let step: Float = 1.0 / 60
    /// How fast a Pulse wears off, per second. `SongMoment.pulse` has the same number.
    static let fade: Float = 7
    /// No more than so many in a frame. After a long one the flock is late, and nobody can tell.
    static let mostSteps = 6
    /// The ways in which a Drop parts the flock: the angle at which the halves lie in the room that there is, and how
    /// much farther away one of them is than the middle. No two of them look alike on the screen. The upper half is
    /// always the one farther away, because it is smaller there and has room.
    static let partings: [(angle: Float, depth: Float)] = [
        (0.06, 0.03), (0.90, 0.06), (-0.90, -0.06), (1.36, 0.07),
    ]
    /// Beats after which the halves begin to look for each other, and after which they are one again.
    static let away: (from: Float, to: Float) = (4, 12)
    /// Seconds that the falcon takes for its dive through the gap.
    private static let dive: Float = 0.38

    private var owed: Float = 0
    /// How far the head of the flock has come: sideways, where a wide window has a longer way, and in all else.
    private var way = SIMD2<Double>(repeating: 0)
    /// What it still has to take of its way before the music leads it. See `begin`.
    private var detour = SIMD2<Double>(repeating: 0)
    private var hasBegun = false
    private var windWay = 0.0
    /// Where the middle of the flock has been led to, and where that of the coil is.
    private var led = SIMD3<Float>(repeating: 0)
    private var eye = SIMD3<Float>(repeating: 0)
    private var clock = 0.0
    private var pulse: Float = 0
    /// Seconds since the last Pulse, and the swells of the bass that stand in for them. See `swells`.
    private var sinceHit: Float = 0
    private var swell: (now: Float, bass: Float, since: Float) = (0, 0, 0)
    /// How much of the Pulses the birds haven't flown yet, in seconds at full strength.
    private var surge: Float = 0
    private var stretch: Float = 0.5
    private var heart: Float = 0
    private var ruffle: Float = 0
    private(set) var mood = Mood()
    /// How far the coil has turned.
    private var turned = 0.0
    private var energy: Float = 0.3

    private var sinceDrop = Float(SongMoment.farAway)
    /// How the halves lie, how far they are apart, and how many beats ago they parted.
    private var parting = SIMD3<Float>(1, 0, 0)
    private var kind = 0
    private var apart = Spring(value: 0)
    private var howFar: Float = 0
    private var beatsApart: Float = 1000
    private var burst: Float = 0
    /// They part in the next step, and not every frame has one.
    private var isParting = false
    /// How much time the last step was for the birds.
    private var lastStep: Float = 0

    /// Passes of the falcon through the flock.
    private var hunt = 0.3
    private var falcon = SIMD3<Float>(0, 5, 0)
    /// Where it was a step before. It is drawn between the two, like the birds.
    private var falconBefore = SIMD3<Float>(0, 5, 0)
    private var falconWay = SIMD3<Float>(1, 0, 0)
    /// The curve that it dives along after a Drop, and how far it is on it, 0 to 1.
    private var stoop: (at: Float, from: SIMD3<Float>, over: SIMD3<Float>, to: SIMD3<Float>)?
    /// It has gone through, and comes back when the halves are one again.
    private(set) var isGone = false

    private var waves: [(age: Float, strength: Float, from: SIMD3<Float>)] = []

    private(set) var steps: [Step] = []
    private(set) var ropes: [[Anchor]] = []
    private(set) var frame = Frame()
    /// The last of the ropes.
    private(set) var rope: [Anchor] = []

    /// Where the head of the flock is in the picture, and how far away. The numbers have no common period.
    static func place(_ way: SIMD2<Double>, walls: SIMD4<Float>) -> SIMD3<Float> {
        var x = 0.70 * sin(way.x) + 0.30 * sin(2.13 * way.x + 1.0)
        var y = 0.60 * sin(1.61 * way.y + 1.0) + 0.40 * sin(2.77 * way.y + 2.2)
        // Not into the corners.
        (x, y) = (x * (1 - 0.35 * y * y), y * (1 - 0.35 * x * x))
        let z = 0.68 * cos(1.13 * way.y) + 0.32 * sin(2.41 * way.y)
        let (low, high) = (walls.y + 0.11, walls.z - 0.08)
        let seen = SIMD2(Float(x) * max(walls.x - 0.15, 0.1), (low + high) / 2 + Float(y) * (high - low) / 2)
        return world(seen, 0.04 + 0.40 * Float(z))
    }

    /// How fast it goes sideways there, next to everything else. A wide window is wider, and the birds aren't any
    /// faster: a head that ran away from them left a trail of dust behind.
    private static func pace(_ walls: SIMD4<Float>) -> SIMD2<Double> {
        SIMD2(Double(min(0.70 / max(walls.x - 0.15, 0.1), 1)), 1)
    }

    /// The place that is seen there when it is so far behind the middle.
    static func world(_ seen: SIMD2<Float>, _ z: Float) -> SIMD3<Float> {
        let scale = (distance + z) / distance
        return SIMD3(seen.x * scale, seen.y * scale, z)
    }

    static func seen(_ place: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(place.x, place.y) * distance / max(distance + place.z, 0.1)
    }

    /// The middle and the treble are at 0.1 to 0.3 in most music, and that is to be seen as well as a loud bass is.
    static func lifted(_ level: Float, _ half: Float) -> Float { level / (level + half) }

    static func walls(aspect: Float) -> SIMD4<Float> {
        SIMD4(max(0.5 * aspect - 0.03, 0.12), 0.055, 0.755, 0)
    }

    /// From the middle to one of the halves. They go a good half of the way to the edge, and in a narrow window more
    /// up and down and into the depth instead.
    static func parting(_ kind: Int, walls: SIMD4<Float>) -> SIMD3<Float> {
        let (angle, depth) = partings[kind]
        let narrow = max(1 - walls.x / 0.75, 0)
        return SIMD3(
            cos(angle) * min(0.55 * walls.x, 0.9),
            sin(angle) * 0.25 * (walls.z - walls.y) * (1 + 0.2 * narrow),
            depth)
    }

    /// `sun` is where the light is on the horizon.
    mutating func advance(_ u: VizUniforms, sun: Float = 0) {
        let dt = min(max(u.dt, 0), 0.1)
        (steps, ropes) = ([], [])
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        let walls = Self.walls(aspect: aspect)
        let isCalm = u.reduceMotion > 0.5
        if !hasBegun { begin(u) }

        follow(&stretch, Self.lifted(HorizonFlight.heard(u.mid, u), 0.25), up: 0.10, down: 0.7, dt)
        follow(&heart, HorizonFlight.heard(u.bass, u), up: 0.04, down: 0.30, dt)
        follow(&ruffle, Self.lifted(HorizonFlight.heard(u.treble, u), 0.10), up: 0.03, down: 0.22, dt)
        follow(&energy, u.energy, up: 0.6, down: 1.5, dt)
        follow(&mood.tight, simd_smoothstep(0.02, 0.42, u.build), up: 0.45, down: 0.12, dt)
        follow(&mood.wound, simd_smoothstep(0.42, 1, u.build), up: 0.45, down: 0.12, dt)

        if rope.isEmpty {
            rope = formation(walls, sun, reach: 0)
            fly(around: led, walls, 1)
            falconBefore = falcon
        }
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        let isRise = u.riseHit > 0.5 && !isDrop
        mood.parted = isDrop ? 1 : isRise ? 0.6 : 0
        if mood.parted > 0 {
            // Another way than the last time, and not the same one after it in every song.
            kind = (kind + 1 + Int(max(u.section, 0)) % (Self.partings.count - 1)) % Self.partings.count
            let to = Self.parting(kind, walls: walls)
            howFar = simd_length(to) * (isDrop ? 1 : 0.85)
            parting = simd_normalize(to)
            (beatsApart, burst) = (0, mood.parted)
            apart.velocity += 6 * howFar
            isParting = true
            dive(through: led, walls)
        }
        beatsApart = min(beatsApart + dt * u.bpm / 60, 1000)

        let isSwell = swells(u, dt)
        // Every Hit is a strong one, also in a quiet part. The clock's beats are weaker there by themselves.
        let loud = u.clockConfidence > 0 ? 1 : 0.5 + 0.5 * u.energy
        let beat = max(u.beat * loud, swell.now * (isCalm ? 0.25 : 1))
        for index in waves.indices { waves[index].age += dt }
        if u.beatHit > 0.5 || isSwell, !isCalm {
            waves.insert((0, beat, origin(walls) - led), at: 0)
            if waves.count > 3 { waves.removeLast() }
        }

        // The falcon is in the middle of the flock on the first beat of every second bar.
        let beatsAPass = 2 * Double(max(u.beatsPerBar, 2))
        hunt += Double(dt) * (u.clockConfidence > 0 ? Double(u.bpm) / 60 : 1.9) / beatsAPass
        if mood.parted > 0 { hunt = hunt.rounded() }
        if u.clockConfidence > 0 {
            let music = Double(u.bar.truncatingRemainder(dividingBy: 2) + u.barPhase) / 2
            var off = music - (hunt - hunt.rounded(.down))
            // Every second bar begins such a pass, and which of the two is up to the last Drop.
            off -= (off * 2).rounded() / 2
            hunt += off * Double(1 - exp(-dt / 0.6))
        }

        // A surge is as long at any frame rate. Where nobody knows the beat, a Pulse came halfway through its frame.
        let faded = pulse * exp(-Self.fade * dt)
        if beat > faded + 0.01 {
            let since = u.clockConfidence > 0 ? min(u.beatPhase * 60 / max(u.bpm, 1), dt) : dt / 2
            let rest = exp(-Self.fade * since)
            surge += (pulse * (1 - exp(-Self.fade * (dt - since))) + beat / rest * (1 - rest)) / Self.fade
        } else {
            surge += (pulse - faded) / Self.fade
        }
        pulse = beat
        owed += dt
        let share = surge * min(Self.step / owed, 1)
        let count = min(Int(owed / Self.step + 1e-3), Self.mostSteps)
        owed = max(min(owed - Float(count) * Self.step, Self.step), 0)
        // At three times the speed the flock gets so far on every beat that a small window flickers. So it gets half
        // of what the slider has above 1. In the last beat before a Drop that somebody knows of it holds its breath.
        let held = 1 - 0.92 * mood.wound * simd_smoothstep(-0.95, -0.55, -u.toDrop)
        let speed = max(min(u.speed, 0.5 + 0.5 * u.speed), 0.1) * held
        let alone = 0.25 * alone(u)
        let fear = min(max(u.p2, 0), 2)
        for _ in 0..<count { go(walls, sun, speed: speed, drift: 0.36 + alone, surge: share, fear: fear) }
        surge -= share * Float(count)
        clock += Double(dt)
        frame = Frame()
        // Not every frame has a step, and some have two. So everything is drawn between the last two of them.
        let short = 1 - owed / Self.step
        frame.strengths.w = short * lastStep
        for (index, wave) in waves.enumerated() {
            let from = Self.seen(led + wave.from)
            frame.waves[index] = SIMD4(from.x, from.y, 0, 0.03 + 1.75 * wave.age)
            frame.strengths[index] = min(wave.strength, 1) * exp(-wave.age / 0.42)
        }
        let hunter = simd_mix(falcon, falconBefore, SIMD3(repeating: short))
        frame.falcon = SIMD4(hunter, fear > 0.02 && !isGone ? 0.023 : 0)
        frame.falconWay = SIMD4(falconWay, stoop == nil ? 0 : 1)
        (frame.heart, frame.ruffle) = (heart, ruffle)
        frame.bank = isCalm ? 0 : beat
        frame.clock = Float(clock.truncatingRemainder(dividingBy: 1024))
    }

    /// A step without any music, for a flock that nobody sees yet.
    mutating func settle(aspect: Float) {
        (steps, ropes) = ([], [])
        go(Self.walls(aspect: aspect), 0, speed: 1, drift: 0.36, surge: 0.003, fear: 1)
    }

    /// No two visits begin alike. Every flock is settled on the same way, before there is any music, so the first
    /// seconds take each of them somewhere else on it.
    private mutating func begin(_ u: VizUniforms) {
        hasBegun = true
        var dice = WinterShore.Dice(visit: u)
        detour = SIMD2(Double(dice.about(2.5)), Double(dice.about(2.5)))
        windWay = Double(dice.next() * 64)
        hunt = Double((dice.next() * 64).rounded(.down)) + 0.3
    }

    /// How much the bands have to lead, because it is loud and no Pulse has come for a while. In a dense mix the Hits
    /// stay away for half a minute, and that is the loudest part of it.
    private func alone(_ u: VizUniforms) -> Float {
        u.clockConfidence > 0 ? 0 : u.energy * simd_smoothstep(1, 2.5, sinceHit)
    }

    /// Then the bass swells take the place of the Pulses, and come no more often than those do. Whether one comes in
    /// this frame.
    private mutating func swells(_ u: VizUniforms, _ dt: Float) -> Bool {
        sinceHit = u.beatHit > 0.5 ? 0 : min(sinceHit + dt, 100)
        let bass = HorizonFlight.heard(u.bass, u)
        let rises = bass > swell.bass + 0.05
        swell.bass += (bass - swell.bass) * (1 - exp(-dt / (bass > swell.bass ? 0.25 : 0.06)))
        swell.since += dt
        swell.now *= exp(-Self.fade * dt)
        let alone = alone(u)
        guard rises, swell.since > 0.42, alone > 0.1 else { return false }
        (swell.now, swell.since) = (0.6 * alone, 0)
        return true
    }

    private mutating func go(
        _ walls: SIMD4<Float>, _ sun: Float, speed: Float, drift: Float, surge: Float, fear: Float
    ) {
        burst *= exp(-Self.step / 0.55)
        // Between two beats they nearly hang in the air.
        let time = (drift * Self.step + 2.1 * surge) * speed
        lastStep = time
        way += Double(time) * 0.62 * Self.pace(walls)
        let some = detour * Double(Self.step / 1.1)
        (way, detour) = (way + some, detour - some)
        windWay += Double(time)
        let target = howFar * (1 - simd_smoothstep(Self.away.from, Self.away.to, beatsApart))
        apart.go(to: target, pace: 9, damping: 0.75, dt: Self.step)

        let fastest = 0.30 * (1 + 0.35 * energy + 0.7 * mood.tight + 2.2 * burst)
        // The birds at its rim fly nearly as fast as they can.
        let turn = 0.80 * fastest / coil(walls)
        turned = (turned + Double(turn * time)).truncatingRemainder(dividingBy: 2 * .pi)
        rope = formation(walls, sun, reach: fastest * time)
        let before = falcon
        falconBefore = falcon
        fly(around: led, walls, Self.step)
        var step = Step()
        step.time = time
        step.walls = walls
        step.falcon = SIMD4(falcon, isGone ? 0 : fear * (stoop == nil ? 1 - 0.6 * mood.tight : 2))
        let ahead = (falcon - before) * 5
        step.strike = SIMD4(ahead * min(0.16 / max(simd_length(ahead), 1e-4), 1), 0)
        step.parting = SIMD4(parting, isParting ? burst : 0)
        isParting = false
        step.blows = Float(windWay.truncatingRemainder(dividingBy: 20 * .pi))
        step.gust = Float((windWay * 9).truncatingRemainder(dividingBy: 64))
        step.air = (0.9 + 0.7 * energy) * (1 - 0.85 * mood.tight)
        (step.spin, step.eye) = (SIMD4(axis, turn * mood.tight), SIMD4(eye, mood.tight))
        // In a narrow window there is less room to swell.
        let room = min(walls.x / 0.75, 1)
        step.heart = heart * room
        step.ruffle = ruffle
        step.pull = 5.5 * (1 + 2.6 * mood.tight + 1.2 * burst + 2 * mood.wound)
        // They fly closer together where there is no bass. On every beat before a Drop the coil gives a little, and
        // is pressed together again.
        let packed = (3.8 + 4 * mood.wound - 1.1 * min(pulse, 1)) * mood.tight
        step.crowd = (1.45 - 0.8 * heart + packed) * (1.8 - 0.8 * room)
        step.burst = burst
        step.fastest = fastest
        step.slowest = 0.15 * (1 + 0.8 * mood.tight)
        steps.append(step)
        ropes.append(rope)
    }

    /// How wide the coil is, from its eye to its edge. In a narrow window as large a one would flash with the beat.
    private func coil(_ walls: SIMD4<Float>) -> Float { (0.195 - 0.095 * mood.wound) * min(walls.x / 0.6, 1) }

    /// What it turns around. One looks into its eye from below, and more so the further it is wound up.
    private var axis: SIMD3<Float> {
        let lean = Float((way.y * 0.9).truncatingRemainder(dividingBy: 2 * .pi))
        return simd_normalize(SIMD3(0.35 * sin(lean), 0.62 - 0.27 * mood.wound, -0.72 + 0.15 * cos(lean)))
    }

    /// The places that the birds are drawn to: a ribbon that follows its head, turns over on the way and is wider in
    /// one place than in another. In a Build it winds up into a coil. After a Drop it is two, and each does what the
    /// other one does, seen in a mirror. The middle of it comes no farther than `reach` in a step, which is what a
    /// bird can fly.
    private mutating func formation(_ walls: SIMD4<Float>, _ sun: Float, reach: Float) -> [Anchor] {
        let long = Double(0.6 + 1.1 * stretch) * Self.pace(walls)
        var whole = (0..<(2 * Self.anchors)).map {
            Self.place(way - (Double($0) + 0.5) / Double(2 * Self.anchors) * long, walls: walls)
        }
        let middle = whole.reduce(SIMD3<Float>(repeating: 0), +) / Float(whole.count)
        // Where its way turns back the head comes near the tail, and a flock that is folded up there is a lump.
        let size = whole.map { simd_distance($0, middle) }.max() ?? 1
        let longer = (1 + pow(0.17 / max(size, 0.03), 2)).squareRoot()
        for index in whole.indices { whole[index] = middle + (whole[index] - middle) * longer }
        // The coil is under way as well, and before a Drop that somebody knows of it hangs over the last light.
        let sky = (walls.y + walls.z) / 2
        let wander = SIMD2(
            0.24 * walls.x * Float(sin(way.y * 1.3)), sky + 0.05 * Float(sin(way.y * 1.9)))
        let over = Self.world(simd_mix(wander, SIMD2(sun, 0.31), SIMD2(repeating: mood.wound)), -0.05)
        let hub = simd_mix(middle, over, SIMD3(repeating: mood.tight))
        let mix = howFar > 0 ? min(max(apart.value / howFar, 0), 1) : 0
        // Only as far toward the middle of the picture as the halves need.
        let near = Self.seen(hub), room = max(walls.x - abs(parting.x) * howFar - 0.25, 0)
        let there = Self.world(SIMD2(min(max(near.x, -room), room), near.y + (sky - near.y) * 0.7), 0)
        let center = simd_mix(hub, there, SIMD3(repeating: mix))
        // The bass makes a wide flock of it.
        let wide: Float = 0.155 * min(walls.x / 0.75, 1.15) * (0.50 + 1.3 * heart)
        let (axis, rim) = (axis, coil(walls))
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), axis)), up = simd_cross(axis, right)
        var all = (0..<(2 * Self.anchors)).map { index in
            let half = index / Self.anchors
            let share = (Float(index) + 0.5) / Float(2 * Self.anchors)
            let own = (Float(index % Self.anchors) + 0.5) / Float(Self.anchors)
            // Its head is the first to go round, and it reels in the rest. The tail ends up near the eye.
            let caught = simd_smoothstep(0, 1, mood.tight * 1.9 - 0.9 * share)
            let round = Float(turned) - 2 * .pi * 1.6 * share
            let coiled =
                hub + (right * cos(round) + up * sin(round)) * rim * (1 - 0.72 * share)
                + axis * 0.10 * (share - 0.5)
            var at = simd_mix(whole[index], coiled, SIMD3(repeating: caught))
            if mix > 0 {
                let side: Float = half == 0 ? 1 : -1
                var local = (Self.place(way - Double(own) * long, walls: walls) - middle) * 0.42
                if side < 0 { local -= 2 * simd_dot(local, parting) * parting }
                at = simd_mix(at, center + parting * side * apart.value + local, SIMD3(repeating: mix))
            }
            let along = simd_mix(share, own, mix)
            let turn = way.y * 1.25 + Double(along) * 2.6
            var across = SIMD3(
                Float(cos(turn) * sin(way.y * 0.71)), Float(sin(turn)), Float(cos(turn) * cos(way.y * 0.71)))
            let ahead = index == 0 ? whole[0] - whole[1] : whole[index - 1] - whole[index]
            let tangent = ahead / (simd_length(ahead) + 1e-4)
            across -= tangent * simd_dot(across, tangent) * 0.9
            let bulge = 0.62 + 0.38 * Float(sin(Double(along) * 8.5 - way.y * 1.9))
            // It comes to a point at both ends. With the full width there it was a sheet with corners.
            let whole = (0.28 + 1.1 * bulge) * (0.08 + 0.92 * sin(.pi * along)) * (1 - 0.85 * caught)
            across *= wide * whole
            return Anchor(at: SIMD4(at, 0.062 * whole * (0.8 + 0.5 * heart)), across: SIMD4(across, 0))
        }
        // The eye goes wherever the rest goes.
        all.append(Anchor(at: SIMD4(hub, 0), across: .zero))
        all = Self.inside(all, walls)
        eye = Self.three(all.removeLast().at)
        // Only now is it known where all of it is to be. To the coil before a Drop, and back to its way after it, it
        // can be a whole picture, and where its way turns back `inside` moves it as well. Birds that are led there in
        // one step are left behind, and so is the falcon that hunts them.
        let to = Self.middle(all), far = simd_distance(to, led)
        guard far > reach, !rope.isEmpty else { led = to; return all }
        led += (to - led) * (reach / far)
        let late = SIMD4(led - to, 0)
        eye += led - to
        return Self.together(all.map { Anchor(at: $0.at + late, across: $0.across) }, around: led, walls)
    }

    /// All of it moved into the picture, and drawn together if there is no room for it. Its form stays what it is:
    /// places that were held back one by one would press the flock flat against the edge.
    private static func inside(_ rope: [Anchor], _ walls: SIMD4<Float>) -> [Anchor] {
        var (low, high) = (SIMD2<Float>(repeating: .infinity), SIMD2<Float>(repeating: -.infinity))
        for anchor in rope {
            // The flock is thicker than the ribbon is, and comes along a little later.
            let thick =
                SIMD2(min(0.06 + 0.15 * walls.x, 0.2), 0.11) * distance / max(distance + anchor.at.z, 0.1)
            for side in [Float(-1), 1] {
                let seen = seen(three(anchor.at) + side * three(anchor.across))
                (low, high) = (simd_min(low, seen - thick), simd_max(high, seen + thick))
            }
        }
        let (first, last) = (SIMD2(-walls.x, walls.y), SIMD2(walls.x, walls.z))
        let fit = min(simd_reduce_min((last - first) / (high - low)), 1)
        let middle = (low + high) / 2, half = (high - low) / 2 * fit
        let to = simd_min(simd_max(middle, first + half), last - half)
        return rope.map { anchor in
            let seen = (seen(three(anchor.at)) - middle) * fit + to
            return Anchor(at: SIMD4(world(seen, anchor.at.z), anchor.at.w * fit), across: anchor.across * fit)
        }
    }

    /// The same for one that isn't where it should be yet, so its middle has to stay.
    private static func together(
        _ rope: [Anchor], around middle: SIMD3<Float>, _ walls: SIMD4<Float>
    ) -> [Anchor] {
        let center = seen(middle)
        let (first, last) = (SIMD2(-walls.x, walls.y) - center, SIMD2(walls.x, walls.z) - center)
        var rope = rope
        // What comes nearer to the middle is seen from another distance as well, so once isn't quite enough.
        for _ in 0..<3 {
            var most: Float = 1
            for anchor in rope {
                for side in [Float(-1), 1] {
                    let off = seen(three(anchor.at) + side * three(anchor.across)) - center
                    most = max(most, simd_reduce_max(simd_max(off / last, off / first)))
                }
            }
            guard most > 1 else { break }
            rope = rope.map { anchor in
                let at = middle + (three(anchor.at) - middle) / most
                return Anchor(at: SIMD4(at, anchor.at.w / most), across: anchor.across / most)
            }
        }
        return rope
    }

    private static func three(_ four: SIMD4<Float>) -> SIMD3<Float> { SIMD3(four.x, four.y, four.z) }

    private static func middle(_ rope: [Anchor]) -> SIMD3<Float> {
        rope.reduce(SIMD3(repeating: 0)) { $0 + SIMD3($1.at.x, $1.at.y, $1.at.z) } / Float(rope.count)
    }

    /// Where a wave sets out: at the end of the flock that is nearer to the falcon, or at that edge of the coil.
    private func origin(_ walls: SIMD4<Float>) -> SIMD3<Float> {
        guard let first = rope.first, let last = rope.last else { return led }
        let (head, tail) = (Self.three(first.at), Self.three(last.at))
        let end = simd_distance(head, falcon) < simd_distance(tail, falcon) ? head : tail
        let edge = eye + simd_normalize(falcon - eye + SIMD3(0, 1e-4, 0)) * (coil(walls) + 0.05)
        return simd_mix(end, edge, SIMD3(repeating: mood.tight))
    }

    /// On a Drop the falcon goes down between the halves, toward the camera and out of the picture below.
    private mutating func dive(through middle: SIMD3<Float>, _ walls: SIMD4<Float>) {
        let center = Self.seen(middle)
        // Out of sight it comes from above.
        if isGone { falcon = Self.world(SIMD2(center.x * 0.5, 1), 0.1) }
        falconBefore = falcon
        // Along the plane that parts them, and down.
        let line = SIMD2(parting.y, -parting.x) * (parting.x < 0 ? -1 : 1)
        let down = simd_normalize(SIMD2(line.x, min(line.y, -0.4)))
        let far = min((center.y + 0.34) / -down.y, (walls.x + 0.2 + abs(center.x)) / max(abs(down.x), 1e-3))
        let to = Self.world(center + down * far, -0.35)
        // A curve through the middle, a third of the way along.
        let over = (middle - 0.4444 * falcon - 0.1111 * to) / 0.4444
        (stoop, isGone) = ((0, falcon, over, to), false)
    }

    /// The falcon goes round in loops that all lead through the flock, each a little further on than the last one.
    private mutating func fly(around middle: SIMD3<Float>, _ walls: SIMD4<Float>, _ dt: Float) {
        if var curve = stoop {
            curve.at = min(curve.at + dt / Self.dive, 1)
            let (t, rest) = (curve.at, 1 - curve.at)
            let to = rest * rest * curve.from + 2 * t * rest * curve.over + t * t * curve.to
            falconWay = simd_normalize(to - falcon + SIMD3(0, -1e-5, 0))
            falcon = to
            (stoop, isGone) = (t < 1 ? curve : nil, t >= 1)
            return
        }
        let pass = hunt.rounded(.down), phase = Float(hunt - pass)
        let out = pow(sin(.pi * phase), 0.8)
        let angle = Float((pass * 1.9 * .pi).truncatingRemainder(dividingBy: 2 * .pi)) + phase * 0.9 * .pi
        let ring = Float((windWay * 4.0).truncatingRemainder(dividingBy: 2 * .pi)),
            near = 1 - 0.3 * mood.wound
        var off = SIMD3(cos(angle) * 0.50, sin(angle) * 0.26, sin(angle + 0.8) * 0.30) * out
        // Before a Drop it waits above the coil, and comes closer.
        off = simd_mix(
            off, SIMD3(cos(ring) * 0.26, 0.17 + 0.06 * sin(ring * 2), sin(ring) * 0.24) * near,
            SIMD3(repeating: mood.tight))
        var to = middle + off
        var seen = Self.seen(to)
        seen.x = min(max(seen.x, -walls.x), walls.x)
        seen.y = min(max(seen.y, walls.y + 0.02), walls.z)
        to = Self.world(seen, max(to.z, -0.7))
        if isGone {
            guard beatsApart > Self.away.to else { return }
            // It comes back from the side.
            (falcon, isGone) = (
                Self.world(SIMD2(seen.x < 0 ? -walls.x - 0.15 : walls.x + 0.15, 0.5), 0.1), false
            )
            falconBefore = falcon
        }
        let moved = to - falcon
        let fast = simd_length(moved)
        // Fast, but nobody is to see it jump.
        falcon = fast > 3 ? to : falcon + moved * min(1 - exp(-dt / 0.05), 2.4 * dt / max(fast, 1e-4))
        if fast > 1e-4 { falconWay += (moved / fast - falconWay) * (1 - exp(-dt / 0.06)) }
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
