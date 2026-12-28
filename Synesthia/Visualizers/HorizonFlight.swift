import Foundation
import simd

/// Where the camera is, how far the disk has turned and which rings are on their way through it: the part
/// of Event Horizon that has a memory.
nonisolated struct HorizonFlight {
    /// What the shaders get to know of it. Mirrored by `HorizonFrame` in EventHorizon.metal.
    struct Frame: Equatable {
        /// From the hole to the camera, and how far that is.
        var away = SIMD4<Float>(1, 0, 0, 16)
        /// To the right in the picture, and the focal length for half its height.
        var right = SIMD4<Float>(0, 0, 1, 2)
        /// Up in it, and what the sine of an angle at the camera is multiplied by to get how far from the hole
        /// a ray would pass if it went straight.
        var above = SIMD4<Float>(0, 1, 0, 16)
        /// Of the rings that the last four beats have sent out: where, how wide and how bright.
        var ringAt = SIMD4<Float>(repeating: 0)
        var ringWide = SIMD4<Float>(repeating: 1)
        var ringLight = SIMD4<Float>(repeating: 0)
        /// How far the disk has turned, in beats: whole ones in a circle, and the rest.
        var turn: Float = 0
        var turnRest: Float = 0
        /// Where in the picture the hole is, off its middle.
        var aimX: Float = 0
        var aimY: Float = 0
        /// 0 to 1 while the disk starves before a Drop.
        var dark: Float = 0
        /// The wave of a Drop, like a ring.
        var waveAt: Float = 0
        var waveLight: Float = 0
        /// How hot a Drop has left the disk.
        var blaze: Float = 0
        /// The ring that falls in before a Drop that somebody knows of.
        var fallAt: Float = 0
        var fallLight: Float = 0
        /// The colors before and after the front of a new Section, and where that is.
        var mood: Float = 0
        var moodBefore: Float = 0
        var moodAt: Float = 100
        var glow: Float = 0
        /// How far the bass has blown up the inner disk.
        var swell: Float = 0
        /// `now` of `frame.music`, and how far it has the comets' tails reach.
        var now: Float = 0
        var pace: Float = 1
        /// How far apart the circles are that the comets run on. See `lanes`.
        var comets: Float = 0.32
        var calm: Float = 0
        /// How much of the arch under the hole there is to see below the front of the disk, from 0 to 1.
        var arch: Float = 0
    }

    /// Where the camera stands during a Section, and how hot the disk is.
    struct Pose: Equatable {
        /// Above the plane of the disk, as an angle.
        var height: Float
        var roll: Float
        var distance: Float
        /// Where the hole is in the picture, off its middle. Sideways it takes a window wider than it is high.
        var aim: SIMD2<Float>
        var heat: Float
    }

    static let poses = [
        Pose(height: 0.13, roll: 0.10, distance: 15, aim: [-0.14, 0.02], heat: 0),
        Pose(height: 0.38, roll: -0.20, distance: 18.5, aim: [0.12, 0.04], heat: 0.34),
        Pose(height: 0.055, roll: -0.05, distance: 13.4, aim: [0, 0], heat: -0.10),
        Pose(height: 0.24, roll: 0.42, distance: 16.5, aim: [-0.10, 0.06], heat: 0.12),
        Pose(height: -0.10, roll: 0.14, distance: 14.5, aim: [0.18, 0], heat: 0.55),
        Pose(height: 0.66, roll: 0.12, distance: 19.5, aim: [0, 0.02], heat: -0.05),
    ]

    static let circle = 4096.0
    static let inner: Float = 3
    static let lens: Float = 2.1
    /// With Reduce Motion it stays there.
    static let calmDistance: Float = 16

    private var turn = 0.0
    private var place: Double?
    private var strength: Float = 0
    private var beat: Double?
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0
    private var orbit = 1.75

    /// Seconds since each of them set out, and how bright it was then. The newest is the first.
    private var rings: [(age: Float, light: Float)] = []

    private var distance = Spring(value: 16)
    private var height = Spring(value: 0.13)
    private var roll = Spring(value: 0.1)
    private var hasPose = false
    private var aim = (x: Spring(value: 0), y: Spring(value: 0))
    private var heat: Float = 0
    private var heatBefore: Float = 0
    /// Seconds since the front of the newest Section set out.
    private var sinceFront: Float = 100
    private var drift = 0.0
    private var fall: Float = 0
    private var dark: Float = 0
    private var glow: Float = 0
    private var swell: Float = 0
    private var blaze: Float = 0
    private var sinceDrop = Float(SongMoment.farAway)
    private var sinceBounce: Float = 100
    private var rise = Rise()
    /// How strong the wave is that set out then: 1 for a Drop, less for a rise.
    private var bounce: Float = 1
    /// How far a quiet part has taken the camera away, where only the Hits lead.
    private var quiet: Float = 0
    /// How far it has left its place next to the hole, in a wide window.
    private var retreat: Float = 0

    /// Where a ring is so many seconds after its beat. Its area grows evenly, so most of it appears at once and not
    /// at the end.
    static func reach(_ age: Float) -> Float { (inner * inner + 4.5 + 78 * age).squareRoot() }

    /// Where the front of another heat is so many seconds after it set out. It begins within the hairline around the
    /// hole, which changes with it.
    static func front(_ age: Float) -> Float { 1.5 + 6 * age }
    /// There is no disk any more, at any Disk Size.
    static let farthest: Float = 19

    /// How much further away the camera is in this window than in one of 16:10, so that the disk still fits in, and
    /// closer where it is wider.
    static func room(aspect: Float) -> Float {
        aspect < 1.6 ? pow(1.6 / max(aspect, 0.2), 0.8) : max(pow(1.6 / aspect, 0.2), 0.84)
    }

    /// How far apart the circles of the comets are in a picture of this many pixels. In front of the hole the disk is
    /// seen from the side, and where they crowd there, nothing can be left of them. So a small window has half as many.
    static func lanes(height: Float) -> Float {
        0.32 * exp2(min(max(log2(950 / max(height, 1)), 0).rounded(), 2))
    }

    /// The camera's exposure where the hole is seen from so far above the plane, as a sine. A disk that lies open
    /// has several times the light of one seen from the side, and the picture would be as much brighter in some
    /// Sections than in others.
    static func exposure(above sine: Float) -> Float { 0.9 * pow(0.24 / (abs(sine) + 0.05), 0.4) }

    mutating func advance(_ u: VizUniforms, now: Float = 0) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.calm = isCalm ? 1 : 0
        frame.now = now

        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        let onlyHits = u.clockConfidence == 0
        let isRise = rise.comes(u, dt) && onlyHits && !isDrop
        if isDrop || isRise { bounce = isDrop ? 1 : 0.6 }
        sinceBounce = isDrop || isRise ? 0 : min(sinceBounce + dt, 100)
        // There is no Build and no Drop for the Hits. So a quiet part is seen from further away and is darker, until
        // the bass comes back or it has been loud for a while.
        if isRise { quiet = 0 }
        follow(
            &quiet, onlyHits ? 1 - simd_smoothstep(0.25, 0.75, u.energy) : 0, up: 3, down: onlyHits ? 8 : 1,
            dt)

        // Seconds of the song's own time: every beat has as many as it lasts, and most of them right at its start.
        let gone = Float(spin(u, Double(dt), isCalm: isCalm) * 60 / Double(max(u.bpm, 1)))
        let circled = turn.truncatingRemainder(dividingBy: Self.circle)
        frame.turn = Float(circled.rounded(.down))
        frame.turnRest = Float(circled - circled.rounded(.down))

        send(u, dt, isCalm: isCalm)
        for (index, ring) in rings.enumerated() {
            frame.ringAt[index] = Self.reach(ring.age)
            frame.ringWide[index] = 0.32 + 0.10 * (frame.ringAt[index] - Self.inner)
            frame.ringLight[index] = ring.light * exp(-1.5 * ring.age)
        }

        let aspect = u.resolution.x / max(u.resolution.y, 1)
        // `EventHorizonVisualizer.Opt` has them in these slots.
        let (tilt, size) = (u.p0, max(u.p1, 0.5))
        frame.comets = Self.lanes(height: u.resolution.y / Self.room(aspect: aspect) / (0.55 + 0.45 * size))

        let build = simd_smoothstep(0.04, 0.55, u.build)
        follow(&dark, build, up: 0.5, down: 0.10, dt)
        frame.dark = dark
        // In a dense mix there can be half a minute without a Hit. Then the gas makes up for the light of the rings, or
        // the loudest part of a song would be darker than the one before it.
        let alone = onlyHits ? 0.3 * u.energy * simd_smoothstep(1, 3, Float(sinceKick)) : 0
        let light = (0.35 * Self.heard(u.level, u) + 0.65 * u.energy) * (1 - 0.5 * quiet) + alone
        follow(&glow, light, up: 0.35, down: 1.2, dt)
        frame.glow = glow
        follow(&swell, Self.heard(u.bass, u), up: 0.05, down: 0.45, dt)
        frame.swell = swell * (isCalm ? 0.4 : 1)
        frame.pace = min(max(u.speed, 0.4), 2.5)
        blaze = isDrop ? 1 : isRise ? max(blaze, 0.5) : blaze * exp(-dt / 1.6)
        frame.blaze = blaze
        // In a dark disk they would flash, crossing what falls in, and so close after a Drop they are too large not to.
        // Right after one they are no brighter with more Ring Strength either.
        frame.ringLight *= 1 - max(0.65 * dark, blaze * (1 - 0.25 / max(u.p3, 1)))
        frame.waveAt = (Self.inner * Self.inner + 60 * sinceBounce).squareRoot()
        frame.waveLight = bounce * exp(-1.1 * sinceBounce) * (isCalm ? 0.35 : 1)
        // Something falls in for the last eight beats, and is through the horizon when it comes.
        let falls = u.clockConfidence > 0 && u.toDrop < 8
        follow(&fall, falls ? 1 : 0, up: 0.5, down: 0.05, dt)
        frame.fallAt = falls ? 1.6 + 12.5 * pow(u.toDrop / 8, 0.75) : 1.6
        frame.fallLight = fall

        // Another Section has another heat, and it comes from the hole. If the last one is still on its way out, the next
        // one waits until that is through, or what it hasn't reached yet would change color at once.
        let pose = Self.poses[((Int(u.section) % Self.poses.count) + Self.poses.count) % Self.poses.count]
        sinceFront = min(sinceFront + gone, 100)
        if !hasPose {
            (hasPose, heat, heatBefore) = (true, pose.heat, pose.heat)
            (height.value, roll.value) = (pose.height, pose.roll)
            distance.value = isCalm ? Self.calmDistance : pose.distance
            (aim.x.value, aim.y.value) = (pose.aim.x, pose.aim.y)
        } else if pose.heat != heat, Self.front(sinceFront) > Self.farthest {
            (heatBefore, heat, sinceFront) = (heat, pose.heat, 0)
        }
        (frame.mood, frame.moodBefore, frame.moodAt) = (heat, heatBefore, Self.front(sinceFront))

        // The camera. A Drop throws it at the hole, and to where it stands next.
        let bounces = sinceBounce < 4 && !isCalm
        if (isDrop || isRise) && !isCalm { distance.velocity -= isDrop ? 20 : 15 }
        let stand = pose.distance + 5 * build + 4.5 * quiet - (onlyHits ? 4 * blaze : 0)
        distance.go(
            to: isCalm ? Self.calmDistance : stand, pace: bounces ? 5 : 1.4, damping: bounces ? 0.5 : 1,
            dt: bounces ? dt : gone)
        // Any other way it goes a little with every beat, or its long glide would drown them.
        let (pace, step): (Float, Float) = bounces ? (2.4, dt) : (isCalm ? 0.2 : 0.4, gone)
        height.go(to: pose.height, pace: pace, dt: step)
        roll.go(to: pose.roll, pace: pace, dt: step)
        aim.x.go(to: pose.aim.x, pace: pace, dt: step)
        aim.y.go(to: pose.aim.y, pace: pace, dt: step)
        orbit += Double(dt * u.speed * (isCalm ? 0.006 : 0.014))
        drift += Double(dt * u.speed * (isCalm ? 0.02 : 0.07))

        frame.aimX = aim.x.value * min(max(aspect - 1, 0), 1) * 1.6
        frame.aimY = aim.y.value
        // It may go right through the plane of the disk: what is left of the picture then is the light that is bent.
        let wide = min(max((aspect - 1.6) / 2, 0), 1), open = abs(height.value)
        let el = min(
            max(height.value / (1 + 1.8 * wide * open) * tilt + 0.022 * Float(sin(drift)), -1.4), 1.4)
        let az = Float(orbit.truncatingRemainder(dividingBy: 2 * .pi))
        // In a wide window it stands closer, but less so around a Drop. The streaks went by so large that they
        // flashed. A larger disk takes more room.
        follow(&retreat, 0.5 * max(build, blaze), up: 0.3, down: 0.6, dt)
        let close = (1 - wide * min(0.42 * open, 0.24)) * min(Self.room(aspect: aspect), 1)
        let far =
            max(distance.value, 9) * simd_mix(close, 1, retreat) * max(Self.room(aspect: aspect), 1)
            * (0.55 + 0.45 * size)
        let away = SIMD3(cos(az) * cos(el), sin(el), sin(az) * cos(el))
        let level = simd_normalize(simd_cross(-away, SIMD3(0, 1, 0)))
        let upright = simd_cross(level, -away)
        let lean = roll.value * (1 - 0.6 * wide)
        let right = level * cos(lean) + upright * sin(lean)
        let up = upright * cos(lean) - level * sin(lean)
        frame.away = SIMD4(away, far)
        frame.right = SIMD4(right, Self.lens)
        frame.above = SIMD4(up, far / (1 - 1 / far).squareRoot())
        // How far down the front of the disk goes, and how far that arch does, both as the camera sees them.
        let end = 9.8 * size
        frame.arch = simd_smoothstep(
            0.75, 0.5, abs(sin(el)) * far * end / max(far - end, 0.5) / (3.2 + 1.3 * size))
        return frame
    }

    /// Turns the disk, and says how many beats that was at Speed 1.
    private mutating func spin(_ u: VizUniforms, _ dt: Double, isCalm: Bool) -> Double {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        if count != beat { (beat, strength) = (count, u.beatStrength) }
        let gone: Double
        if u.clockConfidence > 0 {
            let here = count + (isCalm ? phase : NightRide.way(phase: phase, strength: Double(strength)))
            // No further than a beat, because the Count can jump.
            gone = min(max(here - (place ?? here), 0), 1)
            place = here
        } else {
            place = nil
            if u.beatHit > 0.5 { (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat)) }
            let pace = Double(u.bpm) / 60
            gone =
                NightRide.roll(sinceKick + dt, pace: pace, strength: kick)
                - NightRide.roll(sinceKick, pace: pace, strength: kick)
            sinceKick += dt
        }
        turn += gone * Double(u.speed)
        return gone
    }

    /// Sends a ring off on every Pulse, or on every other one with Reduce Motion.
    private mutating func send(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        for index in rings.indices { rings[index].age += dt }
        guard u.beatHit > 0.5 else { return }
        let (inBar, perBar) = u.clockConfidence > 0 ? (Int(u.beatInBar), Int(u.beatsPerBar)) : (kicks % 4, 4)
        kicks += 1
        guard !isCalm || NightRide.isLitInCalm(inBar, of: perBar) else { return }
        // Every Hit is a strong one, also in a quiet part. The clock's beats are weaker there by themselves.
        let loud = u.clockConfidence > 0 ? 1 : 0.20 + 0.85 * u.energy
        // The strongest beats are held back a little, or they would flash.
        rings.insert((0, loud * (1 - exp(-1.6 * u.beat)) * (inBar == 0 ? 1.15 : 1)), at: 0)
        rings = Array(rings.prefix(4))
    }

    /// A value with the user's Sensitivity, as `heard` in Shared.h has it: above 1 that lifts what is quiet.
    static func heard(_ value: Float, _ u: VizUniforms) -> Float {
        let (value, gain) = (min(max(value, 0), 1), u.sensitivity)
        return gain <= 1 ? value * gain : 1 - pow(1 - value, gain)
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}

/// Hears the bass come back after a quieter stretch, which is what a Drop looks like where nobody knows of one: with
/// system audio in a shipped app there are only the Hits.
nonisolated struct Rise {
    /// Seconds between two of them, at the least.
    static let distance: Float = 10

    private var bass: (now: Float, usual: Float) = (0, 0)
    /// The least `energy` lately. It comes up to 1 within 20 seconds.
    private var least: Float = 1
    private var since: Float = 0

    /// Whether it comes in this frame. That is about 0.1 s after the first kick, on all three test songs, and nowhere
    /// else in them but where a song begins anew.
    mutating func comes(_ u: VizUniforms, _ dt: Float) -> Bool {
        bass.now += (u.bass - bass.now) * (1 - exp(-dt / 0.12))
        bass.usual += (u.bass - bass.usual) * (1 - exp(-dt / 6))
        least = min(u.energy, least + dt / 20)
        since += dt
        guard since > Self.distance, least < 0.75, u.energy > least + 0.04, bass.now > bass.usual + 0.17
        else { return false }
        since = 0
        return true
    }
}
