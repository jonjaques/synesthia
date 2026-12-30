import Foundation
import simd

/// Where the camera is in the nave, how that is bent and which light is on its way: the part of Cathedral
/// that has a memory.
nonisolated struct CathedralWalk {
    /// What the shaders get to know of it. Mirrored by `CathedralFrame` in Cathedral.metal.
    struct Frame: Equatable {
        /// The camera. z is 0 there, and w has its focal length for half the height of the picture.
        var eye = SIMD4<Float>(0, 2.6, 0, 1.25)
        /// Its three directions. The spare numbers of the last two are how the nave curves to the side and
        /// up, as one over the radius.
        var right = SIMD4<Float>(1, 0, 0, 0)
        var above = SIMD4<Float>(0, 1, 0, 0)
        var ahead = SIMD4<Float>(0, 0, 1, 0)
        /// The light that the last four beats have sent down the nave: how many bays ahead it is, and how
        /// bright.
        var ringAt = SIMD4<Float>(repeating: -100)
        var ringLight = SIMD4<Float>(repeating: 0)
        /// The bay that the camera is in, and how much of it is behind.
        var bay: Float = 0
        var along: Float = 0
        /// `now` of `frame.music`.
        var now: Float = 0
        /// Meters that the flight makes in a second.
        var quick: Float = 0
        /// From -1 to 1: which side the sun is on.
        var sun: Float = 1
        /// 0 to 1 while the light goes before a Drop.
        var dark: Float = 0
        /// Bays ahead of the camera from which on the windows are out: the end of a Build that is known ahead.
        var nightAt: Float = CathedralWalk.nowhere
        /// How much is going on, slowly: 0 is a quiet part and 1 a loud one.
        var glow: Float = 0
        /// The light of a Drop on its way down the nave.
        var waveAt: Float = -100
        var waveLight: Float = 0
        /// How far the ribs of the vault have unfolded, from 0 to 1.
        var fan: Float = 1
        /// How often the windows are divided, and which light it is: before and after the front of a new
        /// Section, and where that is.
        var folds: Float = 2
        var foldsBefore: Float = 2
        var mood: Float = 0
        var moodBefore: Float = 0
        var moodAt: Float = 100
        /// How far the dust has drifted.
        var drift: Float = 0
        /// How far the nave turns around its middle, per meter.
        var twist: Float = 0
        /// Bays from the one that the camera is in to the great rose.
        var roseAt: Float = 100
        var exposure: Float = 1
    }

    /// Further away than any window that is drawn, in bays.
    static let nowhere: Float = 26

    /// Where the camera is during a Section, and what the nave looks like from there.
    struct Pose: Equatable {
        /// Above the floor and off the middle, in meters.
        var height: Float
        var aside: Float
        /// Where it looks: up, and to the right.
        var pitch: Float
        var yaw: Float
        var lens: Float
        /// How far up and down it goes on its way, in meters.
        var climb: Float
        /// How the nave curves to the right and up, as one over the radius, and how it turns, per meter.
        var bend: SIMD2<Float>
        var twist: Float
        var sun: Float
        var folds: Float
        /// All of them are about equally bright.
        var exposure: Float = 1
    }

    /// The sun is on the other side in every one of them, or the light would lie the same way across the picture
    /// for minutes.
    static let poses = [
        // Next to the gallery, in a long curve.
        Pose(
            height: 9.6, aside: 0, pitch: 0.05, yaw: 0, lens: 1.20, climb: 1.8, bend: [0.016, 0], twist: 0,
            sun: 1, folds: 2),
        // On the floor, and the floor rises like a wave.
        Pose(
            height: 3.6, aside: -0.4, pitch: 0.26, yaw: 0.04, lens: 1.12, climb: 1.2, bend: [0, 0.011],
            twist: 0, sun: -1, folds: 3, exposure: 1.07),
        // A spiral.
        Pose(
            height: 9, aside: 0, pitch: 0, yaw: 0, lens: 1.20, climb: 1.0, bend: [0, 0], twist: 0.030, sun: 1,
            folds: 2, exposure: 1.12),
        // Under the vault, which sinks away.
        Pose(
            height: 13.6, aside: 0, pitch: 0.08, yaw: 0, lens: 1.10, climb: 1.4, bend: [-0.008, -0.011],
            twist: -0.010, sun: -1, folds: 2, exposure: 0.95),
        // Between the piers, around a bend to the left.
        Pose(
            height: 5.6, aside: 0.5, pitch: 0.18, yaw: -0.05, lens: 1.15, climb: 1.6, bend: [-0.014, 0.003],
            twist: 0, sun: 1, folds: 2, exposure: 1.12),
        // The other spiral, which climbs.
        Pose(
            height: 8, aside: 0, pitch: 0.10, yaw: 0, lens: 1.15, climb: 1.4, bend: [0.004, 0.010],
            twist: -0.020, sun: -1, folds: 3, exposure: 1.04),
    ]

    /// How many bays go by in a beat.
    static let step = 0.22
    /// That at another Speed. Above 1 it holds back a little, because the piers next to the camera flicker.
    static func step(speed: Double) -> Double { step * min(speed, 0.25 + 0.75 * speed) }
    /// The first great rose, and how many bays there are from one to the next: a minute and a half or two.
    static let (firstRose, roses) = (16.0, 48.0)

    /// After so many bays the windows are the same ones again. A multiple of `roses`, and `kCircle` in the shader.
    static let circle = 4080.0

    /// Bays since the start.
    private(set) var way: Double
    private var place: Double?
    private var strength: Float = 0
    private var beat: Double?
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0
    /// Bays that a Drop still has to throw the camera ahead.
    private var throwing = 0.0

    /// Beats since each of them set out, and how bright it was then. The newest is the first.
    private var rings: [(age: Float, light: Float)] = []

    private var hasPose = false
    private var height = Spring(value: 9.6)
    private var climb = Spring(value: 0)
    private var aside = Spring(value: 0)
    private var pitch = Spring(value: 0.05)
    private var yaw = Spring(value: 0)
    private var lens = Spring(value: 1.2)
    private var bend = (x: Spring(value: 0), y: Spring(value: 0))
    private var twist = Spring(value: 0)
    /// How far the camera leans to one side because the nave turns.
    private var lean: Float = 0
    private var sun = Spring(value: 1)
    private var fan = Spring(value: 0)
    private var exposure = Spring(value: 1)

    private var mood: (now: Int, before: Int, folds: Float, foldsBefore: Float) = (0, 0, 2, 2)
    private var sinceFront: Float = 100
    private var dark: Float = 0
    private var glow: Float = 0
    /// What a Drop has left.
    private var blaze: Float = 0
    private var night = Self.nowhere
    private var drops = 0
    private var sinceDrop = Float(SongMoment.farAway)
    private var sinceBounce: Float = 100
    private var bounce: Float = 1
    private var drift = 0.0

    /// Where a visit can begin. Whether something flashes depends on where in the church it is, and these are the places
    /// from which all of it was measured.
    static let beginnings: [Double] = [0, 8, 14, 17, 20, 24]

    init(way: Double = 0) { self.way = way }

    /// Bays ahead of the camera: where the light of a beat is so many beats later, which is as far as the sound
    /// has come (`kPace` in the shader), and where that of a Drop and of a new Section are after so many seconds.
    static func reach(_ beats: Float) -> Float { 0.5 + 5 * beats }
    static func wave(_ age: Float) -> Float { 0.7 + 7 * age }
    static func front(_ age: Float) -> Float { 9 * age }
    /// How many bays the front of a new Section is long: the last window behind it has turned completely.
    static let frontLength: Float = 5.5

    /// Whether a bay of one of the two upper rows is in the sun, as `cathedralIsSunny` has it.
    static func isSunny(_ bay: Int, row: Int) -> Bool {
        let circle = Int(Self.circle)
        let here = ((bay + row) % circle + circle) % circle
        // `scramble` of Shared.h.
        let s = UInt32(here / 3 * 8 + row * 2) &* 747_796_405 &+ 2_891_336_453
        let w = ((s >> ((s >> 28) + 4)) ^ s) &* 277_803_737
        return here % 3 == Int(((w >> 22) ^ w) >> 31)
    }

    /// How much brighter the shafts make the picture whose light falls around this place in the nave, 0.21 on the
    /// average. Those of the middle row come right at the camera.
    static func sun(at way: Double) -> Float {
        var (sum, all) = (0.0, 0.0)
        for bay in Int(way) - 2...Int(way) + 2 {
            let near = max(1 - abs(Double(bay) + 0.5 - way) / 1.2, 0)
            all += near
            sum += near * ((isSunny(bay, row: 1) ? 0.36 : 0) + (isSunny(bay, row: 2) ? 0.27 : 0))
        }
        return Float(sum / all)
    }

    /// How far a great rose is behind the camera, or less than 0 for how far it is still ahead.
    private static func pastRose(_ way: Double) -> Double {
        (way - firstRose) - roses * ((way - firstRose) / roses).rounded(.up)
    }

    /// The air is full of light when a great rose comes near or a shaft falls right in front of the camera. The eye
    /// gets used to that, or a song would be much brighter in one place than in another.
    static func pupil(at way: Double) -> Float {
        let past = pastRose(way)
        let glare = Float(simd_smoothstep(-10, -7, past) - simd_smoothstep(-2.5, -0.5, past))
        return (1 - 0.22 * glare) * (1.21 - sun(at: way + 1))
    }

    /// How much is going on, from 0 to 1. Where nobody listens `energy` is close to 1 in most of a song, and a breakdown
    /// has a half of that. Where somebody does both are lower, also before the beat is found. When this went by the beat,
    /// a song began in a dark church, and music without one stayed there. `level` says nothing beside it, because the
    /// automatic gain keeps that where it is, except in silence.
    static func lively(_ u: VizUniforms) -> Float {
        let energy =
            u.listens > 0.5
            ? simd_smoothstep(0.10, 0.62, u.energy) : simd_smoothstep(0.38, 0.92, u.energy)
        return energy * simd_smoothstep(0, 0.35, HorizonFlight.heard(u.level, u))
    }

    mutating func advance(_ u: VizUniforms, now: Float = 0) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.now = now

        let isDrop = u.isDrop(after: sinceDrop)
        sinceDrop = u.sinceDrop
        let isRise = u.riseHit > 0.5 && !isDrop
        if isDrop || isRise {
            bounce = isDrop ? 1 : 0.6
            drops += 1
            throwing = isCalm ? 0 : Double(bounce) * 0.5
        }
        sinceBounce = isDrop || isRise ? 0 : min(sinceBounce + dt, 100)

        let gone = Float(go(u, Double(dt), isCalm: isCalm) * 60 / Double(max(u.bpm, 1)))
        frame.quick = Float(Self.step(speed: Double(u.speed)) * Double(CathedralStone.bay)) * u.bpm / 60
        let bay = way.rounded(.down)
        frame.bay = Float(bay - Self.circle * (bay / Self.circle).rounded(.down))
        frame.along = Float(way - bay)
        // How far it is to the great rose, and from the last one.
        let past = Self.pastRose(way)
        frame.roseAt = Float((-past + way - bay).rounded())

        send(u, dt, isCalm: isCalm)
        for (index, ring) in rings.enumerated() {
            frame.ringAt[index] = Self.reach(ring.age)
            frame.ringLight[index] = ring.light * exp(-0.5 * ring.age)
        }

        // On a first play `build` gets to a half at the most, and often only to a third. All of it is there by
        // then. If somebody knows when the Drop comes, there is more to come.
        let build = simd_smoothstep(0.02, 0.32, u.build)
        let late = min(max((u.build - 0.5) / 0.5, 0), 1)
        let out = simd_mix(Self.nowhere, 2.6, pow(late, 0.7))
        night = out < night ? night + (out - night) * (1 - exp(-dt / 0.25)) : min(night + 12 * dt, out)
        frame.nightAt = night
        follow(&dark, build, up: 0.5, down: 0.7, dt)
        // A low Sensitivity leaves little light. If a Build took that as well, the Drop would be a flash, and so
        // would every beat that is as bright as ever.
        let quiet = 1 - min(u.sensitivity, 1)
        frame.dark = dark * (1 - 0.6 * quiet)
        follow(&glow, Self.lively(u), up: 0.35, down: 1.2, dt)
        frame.glow = glow
        blaze = isDrop ? 1 : isRise ? max(blaze, 0.5) : blaze * exp(-dt / 2.2)
        frame.ringLight *= (1 - max(0.75 * dark, 0.7 * blaze)) * (1 - 0.65 * quiet)
        frame.waveAt = Self.wave(sinceBounce)
        frame.waveLight = bounce * exp(-0.9 * sinceBounce) * (1 - exp(-4 * sinceBounce)) * (isCalm ? 0.3 : 1)
        frame.waveLight *= 1 - 0.85 * quiet

        follow(
            section: Int(u.section), dt: dt, gone: gone, build: build, late: late,
            isDrop: isDrop || isRise, isCalm: isCalm)
        (frame.mood, frame.moodBefore) = (Float(mood.now % 3), Float(mood.before % 3))
        (frame.folds, frame.foldsBefore, frame.moodAt) = (
            mood.folds, mood.foldsBefore, Self.front(sinceFront)
        )
        frame.fan = min(max(fan.value, 0), 1.15)
        frame.sun = min(max(sun.value, -1), 1)
        frame.twist = twist.value
        // The light of a Drop is brighter than glass and stone can get in the picture, so the eye opens for it.
        frame.exposure = exposure.value * Self.pupil(at: way) * (1 + 0.9 * frame.waveLight)
        drift += Double(dt * u.speed * (isCalm ? 0.3 : 1))
        frame.drift = Float(drift.truncatingRemainder(dividingBy: 4096))

        // From one side of the nave to the other in 16 bars or so, and up and down on the way, with an eye for
        // where it goes. It goes by the bays, so in steps with the beat like everything else.
        let sway: Float = isCalm ? 0 : 1
        func wave(_ bays: Double, _ start: Double = 0) -> (at: Float, toward: Float) {
            let turn = way / bays * 2 * .pi + start
            return (sway * Float(sin(turn)), sway * Float(cos(turn)))
        }
        let (across, along) = (wave(27), wave(19, 2))
        // The nave starts to turn at once on a Drop, and the camera leans into it a moment later. Without that moment
        // the picture jumped by 30 pixels at its corners.
        lean += (0.4 * twist.velocity - lean) * (1 - exp(-dt / 0.08))
        let roll = 0.03 * wave(17).at + (isCalm ? 0 : lean)
        // Under a great rose there is only an arch to go through. It is `past` bays behind, or less than 0 ahead.
        let passes = Float(
            max(
                simd_smoothstep(-7.5, -1, past),
                1 - simd_smoothstep(0.5, 5, past + Self.roses)))
        let side = simd_mix(1, 0.45, passes) * (aside.value + 1.7 * across.at)
        let high = simd_mix(height.value + climb.value * along.at, 9, passes)
        let up = pitch.value + 0.03 * climb.value * along.toward + 0.08 * passes
        let turn = yaw.value + 0.09 * across.toward - 0.05 * across.at
        let ahead = SIMD3(sin(turn) * cos(up), sin(up), cos(turn) * cos(up))
        let level = SIMD3(cos(turn), 0, -sin(turn))
        let upright = simd_cross(ahead, level)
        let right = level * cos(roll) + upright * sin(roll)
        let above = upright * cos(roll) - level * sin(roll)
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        // In a wide window the walls would be drawn out to the sides, and in a narrow one there would be
        // none.
        let room = aspect > 1.6 ? pow(aspect / 1.6, 0.5) : pow(max(aspect, 0.2) / 1.6, 0.35)
        frame.eye = SIMD4(side, high, 0, lens.value * room)
        frame.right = SIMD4(right, 0)
        frame.above = SIMD4(above, bend.x.value)
        frame.ahead = SIMD4(ahead, bend.y.value)
        return frame
    }

    /// Goes on down the nave, and says how many beats that was at Speed 1.
    private mutating func go(_ u: VizUniforms, _ dt: Double, isCalm: Bool) -> Double {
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
        let thrown = throwing * (1 - exp(-dt / 0.35))
        throwing -= thrown
        way += gone * Self.step(speed: Double(u.speed)) + thrown
        return gone
    }

    /// Sends light down the nave on every Pulse, or on every other one with Reduce Motion.
    private mutating func send(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        for index in rings.indices { rings[index].age += dt * u.bpm / 60 }
        guard u.beatHit > 0.5 else { return }
        let (inBar, perBar) = u.clockConfidence > 0 ? (Int(u.beatInBar), Int(u.beatsPerBar)) : (kicks % 4, 4)
        kicks += 1
        guard !isCalm || NightRide.isLitInCalm(inBar, of: perBar) else { return }
        // Every Hit is a strong one, also in a quiet part. The clock's beats are weaker there by themselves.
        let loud = u.clockConfidence > 0 ? 1 : 0.20 + 0.85 * u.energy
        rings.insert((0, 0.8 * loud * (1 - exp(-1.6 * u.beat)) * (inBar == 0 ? 1.2 : 1)), at: 0)
        rings = Array(rings.prefix(4))
    }

    /// Bends the nave and moves the camera the way this Section has it.
    private mutating func follow(
        section: Int, dt: Float, gone: Float, build: Float, late: Float, isDrop: Bool, isCalm: Bool
    ) {
        let index = ((section % Self.poses.count) + Self.poses.count) % Self.poses.count
        let pose = Self.poses[index]
        sinceFront = min(sinceFront + dt, 100)
        if !hasPose {
            hasPose = true
            mood = (index, index, pose.folds, pose.folds)
            (height.value, aside.value, pitch.value, yaw.value) = (
                pose.height, pose.aside, pose.pitch, pose.yaw
            )
            (lens.value, sun.value, exposure.value) = (pose.lens, pose.sun, pose.exposure)
            climb.value = pose.climb
            (bend.x.value, bend.y.value) = (pose.bend.x, pose.bend.y)
            (twist.value, fan.value) = (isCalm ? 0 : pose.twist, 1)
        } else if index != mood.now,
            Self.front(sinceFront) > Float(CathedralVisualizer.bays) + Self.frontLength
        {
            // Not before the last one has come to the end of the nave, or what is there would turn at once.
            mood = (index, mood.now, pose.folds, mood.folds)
            sinceFront = 0
        }
        // Before a Drop the nave is a straight and narrow one, and closes over the camera. Then it springs
        // open.
        let bounces = sinceBounce < 5 && !isCalm
        let straight = isCalm ? 1 : 1 - 0.85 * build
        if isDrop && !isCalm {
            twist.velocity += (drops.isMultiple(of: 2) ? 0.07 : -0.07) * bounce
            lens.velocity -= 1.0 * bounce
        }
        // Otherwise it goes a little with every beat, or the long glide would drown them.
        let (pace, damping, step): (Float, Float, Float) =
            bounces ? (2.4, 0.75, dt) : (isCalm ? 0.35 : 0.8, 1, gone)
        twist.go(to: isCalm ? 0 : pose.twist * straight, pace: pace, damping: damping, dt: step)
        // It never stays the same bend for long.
        let wander =
            SIMD2(0.006 * Float(sin(way * 0.31)), 0.004 * Float(sin(way * 0.23 + 1))) * (isCalm ? 0 : 1)
        bend.x.go(to: (pose.bend.x + wander.x) * straight, pace: pace, damping: damping, dt: step)
        bend.y.go(to: (pose.bend.y + wander.y) * straight, pace: pace, damping: damping, dt: step)
        lens.go(
            to: pose.lens * (1 + (isCalm ? 0 : 0.25 * build + 0.35 * late)), pace: pace, damping: damping,
            dt: step)
        let glide: (pace: Float, step: Float) = bounces ? (1.3, dt) : (isCalm ? 0.35 : 0.8, gone)
        height.go(
            to: pose.height - (isCalm ? 0 : 0.3 * build * pose.height), pace: glide.pace, dt: glide.step)
        climb.go(to: pose.climb * (1 - 0.7 * build), pace: glide.pace, dt: glide.step)
        aside.go(to: pose.aside, pace: glide.pace, dt: glide.step)
        pitch.go(to: pose.pitch, pace: glide.pace, dt: glide.step)
        yaw.go(to: pose.yaw, pace: glide.pace, dt: glide.step)
        sun.go(to: pose.sun, pace: glide.pace, dt: glide.step)
        exposure.go(to: pose.exposure, pace: glide.pace, dt: glide.step)
        // The ribs fold up in a Build and in quiet parts.
        let open = isCalm ? 1 : (1 - build) * simd_smoothstep(0.05, 0.45, glow)
        fan.go(to: open, pace: bounces ? 6 : 1.5, damping: bounces ? 0.5 : 1, dt: bounces ? dt : gone)
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
