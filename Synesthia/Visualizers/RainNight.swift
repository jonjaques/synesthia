import Foundation
import simd

/// The part of Rain that has a memory, beside the water on the glass (`RainPane`): what the eye is focused
/// on, how much mist there is, the light that runs down the street on every beat, the hour, and the cars.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
nonisolated struct RainNight {
    /// What the shaders get to know of it. Mirrored by `RainFrame` in Rain.metal.
    struct Frame: Equatable {
        /// Seconds since each of the last four Pulses, how strong they were, and which side of the street
        /// they light: -1 the left, 1 the right, 0 both.
        var pulseAge = SIMD4<Float>(repeating: 100)
        var pulseLight = SIMD4<Float>(repeating: 0)
        var pulseSide = SIMD4<Float>(repeating: 0)
        /// The three hours, together 1.
        var hour = SIMD4<Float>(1, 0, 0, 0)
        /// Which way the gust blows, how far it has come along that way, and how much of it is still in the air.
        var gust = SIMD4<Float>(1, 0, 100, 0)
        /// Where the street ends in the picture, in heights of it from its middle.
        var look = SIMD2<Float>(0, 0)
        /// The focal length for the height of the picture.
        var lens: Float = 1
        /// How far out of focus the street is: 0 sharp, 1 as usual.
        var blur: Float = 1
        /// How much mist there is on the glass, and how much there was before the gust.
        var mist: Float = 0.5
        var mistBefore: Float = 0.5
        /// The same for the small beads.
        var beads: Float = 1
        var beadsBefore: Float = 1
        /// Of the traffic lights: 0 red, 1 yellow, 2 green.
        var signal: Float = 2
        /// How loud it is, slowly.
        var glow: Float = 0
        /// How far the last beat still shakes the pane.
        var shake: Float = 0
        /// Seconds, in a circle of 1,024.
        var clock: Float = 0
        /// How much larger everything on the glass is, for a small window.
        var scale: Float = 1
        /// The same for where the small beads sit and how the mist is grained. That stays until the next gust, because
        /// water on glass doesn't wander off when the canvas gets another size.
        var grain: Float = 1
        /// How dark it has got before a Drop.
        var hush: Float = 0
        /// How much water falls out there.
        var fall: Float = 0
        /// How many gusts there have been. After each one the beads are others.
        var gusts: Float = 0
    }

    struct Car: Equatable {
        var isComing: Bool
        var z: Float
        var speed: Float
        var seed: Float
        /// 1 while it brakes.
        var brakes: Float = 0
    }

    /// What `advance` has found, for the pane.
    struct Events {
        /// How hard the beat of this frame hits the water, or 0.
        var pulse: Float = 0
        var isFirst = false
        /// Which way a gust sets out in this frame.
        var gust: SIMD2<Float>?
    }

    private(set) var cars: [Car] = []

    private var pulses: [(age: Float, light: Float, side: Float)] = []
    private var count = 0
    private var sinceDrop: Float = 1000
    private var rise = Rise()
    /// Seconds since the glass was cleared, and how long the street stays in focus after that.
    private var sinceClear: Float = 100
    private var stays: Float = 3
    private var gusts: Int
    /// Which of the pictures the first Section has.
    private let first: Int
    private var blur = Spring(value: 1)
    private var mist: Float = 0.5
    private var mistBefore: Float = 0.5
    private var beads: Float = 1
    private var beadsBefore: Float = 1
    private var front: Float = 100
    private var way = SIMD2<Float>(1, 0)
    private var hush: Float = 0
    private var glow: Float = 0
    /// `energy`, slowly.
    private var loud: Float = 0
    private var hour = SIMD3<Float>(1, 0, 0)
    /// Whether there has been a frame.
    private var hasBegun = false
    private var scale: Float = 1
    private var grain: Float = 1
    private var isGrainOld = false
    private var place = (x: Spring(value: 0), y: Spring(value: 0), lens: Spring(value: 1))
    /// Which chair it is.
    private var sits = 0
    private var clock: Double = 0
    private var signal: (now: Float, age: Float) = (2, 0)
    private var spawned: UInt32 = 0
    private var untilCar = SIMD2<Float>(0, 0)

    /// `first` is the picture that it begins with. `gusts` is how many there have been before, below 1,024: other
    /// beads, other cars, and people in other places.
    init(first: Int = 0, gusts: Int = 0) {
        (self.first, self.gusts) = (first, gusts)
        (spawned, clock) = (UInt32(gusts) * 64, Double(gusts))
        // It has always been night here, so the street isn't empty.
        for z: Float in [150, 112, 84, 58, 27] { cars.append(makeCar(isComing: true, z: z)) }
        for z: Float in [16, 41, 67, 104, 140] { cars.append(makeCar(isComing: false, z: z)) }
    }

    /// The chairs: where the street ends in the picture, and how long the lens is. There are five for three hours, so
    /// both change with every Section, and it takes fifteen of them until a picture comes back.
    static let places = [
        SIMD3<Float>(0.10, -0.035, 0.95), SIMD3(-0.27, 0.05, 1.18), SIMD3(0.27, -0.095, 0.88),
        SIMD3(-0.05, -0.20, 1.42), SIMD3(0.46, 0.09, 1.30),
    ]
    static let hours = 3
    /// How the wind blows on a Drop: every time another way.
    static let ways = [SIMD2<Float>(1, -0.10), SIMD2(-1, -0.16), SIMD2(0.62, 0.78), SIMD2(-0.55, -0.84)]

    /// `bass` is what the Analyzer says. With Reduce Motion the one in the uniforms is a slow one, and in that
    /// nobody hears the bass come back.
    mutating func advance(
        _ u: VizUniforms, bass: Float, mist wanted: Float
    ) -> (frame: Frame, events: Events) {
        var (frame, events) = (Frame(), Events())
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        let period = 60 / max(u.bpm, 30)
        clock = (clock + Double(dt * u.speed)).truncatingRemainder(dividingBy: 1024)
        frame.clock = Float(clock)
        // The Render Scale changes how high the picture is from one frame to the next, and the water can't.
        let fits = Self.scale(height: u.resolution.y)
        scale += (fits - scale) * (hasBegun ? 1 - exp(-dt / 2) : 1)
        frame.scale = scale
        // Behind the gust there is nothing on the glass that could jump.
        if !hasBegun || isGrainOld && sinceClear > 0.5 { (grain, isGrainOld) = (fits, false) }
        frame.grain = grain

        // The beat.
        for index in pulses.indices { pulses[index].age += dt }
        if u.beatHit > 0.5 {
            let hasBars = u.clockConfidence > 0
            events.isFirst = hasBars ? u.beatInBar < 0.5 : count.isMultiple(of: 4)
            count += 1
            // With Reduce Motion a quarter of it is left, which is meant for light. The water goes slowly already.
            events.pulse = u.beat * (isCalm ? 3 : 1)
            let age = hasBars ? min(u.beatPhase * period, 0.1) : 0
            // The Hits of a roll come as fast as Pulses can, and then each one lights less.
            let gap = pulses.first?.age ?? 1
            let light = u.beat * (hasBars ? 1 : 0.35 + 0.65 * simd_smoothstep(0.25, 0.5, gap))
            pulses.insert((age, light, events.isFirst ? 0 : count.isMultiple(of: 2) ? 1 : -1), at: 0)
            pulses = Array(pulses.prefix(4))
        }
        // A Drop, or where nobody listens for one, the bass that comes back.
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        var heard = u
        heard.bass = bass
        let isRise = rise.comes(heard, dt) && u.clockConfidence == 0 && !isDrop
        sinceClear = min(sinceClear + dt, 100)
        front = min(front + dt * 6, 100)
        if isDrop || isRise {
            (mistBefore, beadsBefore) = (mist, beads)
            sinceClear = 0
            stays = min(max((isDrop ? 6 : 4) * period, 2.2), 4)
            signal = (2, 0)
            if !isCalm {
                way = simd_normalize(Self.ways[gusts % Self.ways.count])
                events.gust = way
                (mist, beads, front) = (0, 0, -10)
                gusts = (gusts + 1) % 1024
                isGrainOld = true
            }
        }
        frame.gusts = Float(gusts)

        // While the gust sweeps the window the lights hold back, or everything would get brighter and darker
        // at once.
        let held = 1 - 0.8 * exp(-sinceClear / 0.35)
        for (index, pulse) in pulses.enumerated() {
            frame.pulseAge[index] = pulse.age
            frame.pulseLight[index] = pulse.light * held
            frame.pulseSide[index] = pulse.side
        }
        if let last = pulses.first { frame.shake = last.light * exp(-last.age * 9) }

        // The Build. Without a Song Map its Drop comes when `build` is at about a half, and with one it goes
        // on.
        let build = 0.75 * simd_smoothstep(0.04, 0.55, u.build) + 0.25 * simd_smoothstep(0.4, 1, u.build)
        // The light comes back no faster than the gust crosses the window, or the mist that is left lights up.
        follow(&hush, build, up: 0.6, down: 0.5, dt)
        frame.hush = hush
        let isClear = sinceClear < stays
        // A quiet room fogs up, and while it is loud one sees out.
        loud += (u.energy - loud) * (hasBegun ? 1 - exp(-dt / 2.5) : 1)
        let quiet = 1 - simd_smoothstep(0.30, 0.60, loud)
        let full = min(wanted * (0.24 + 0.24 * quiet + 0.60 * build), 1)
        let covered = min(0.56 + 0.24 * quiet + 0.5 * build, 1)
        if !hasBegun { (mist, beads) = (full, covered) }
        if isCalm && isClear {
            follow(&mist, 0, up: 0.8, down: 0.8, dt)
            follow(&beads, 0.2, up: 0.8, down: 0.8, dt)
        } else {
            follow(&mist, isClear ? 0 : full, up: 4.5, down: 2, dt)
            follow(&beads, isClear ? 0.08 : covered, up: 4, down: 2, dt)
        }
        (frame.mist, frame.mistBefore) = (mist, mistBefore)
        (frame.beads, frame.beadsBefore) = (beads, beadsBefore)
        // It is sharp at once, and later the eye goes back to the glass.
        blur.go(to: isClear ? 0 : 1 + 0.35 * build, pace: isClear ? (isCalm ? 3 : 13) : 2.2, dt: dt)
        frame.blur = max(blur.value, 0)
        frame.gust = SIMD4(way.x, way.y, front, 1 - simd_smoothstep(1, 5, front))

        // Another Section is another hour, seen from another chair.
        let pictures = Self.hours * Self.places.count
        let picture = ((Int(u.section) + first) % pictures + pictures) % pictures
        var target = SIMD3<Float>(repeating: 0)
        let share = min(aspect / 1.6, 1)
        let sway = isCalm ? 0 : Float(sin(clock * 2 * .pi / 32) * 0.006)
        // A Drop is a cut to the next chair, which nobody sees through the mist. After that one sits still
        // until the street is out of focus again, because sharp edges that move are what flashes. With Reduce
        // Motion there is no cut, so one stays in the old chair until then.
        let isCut = (isDrop || isRise) && !isCalm || !hasBegun
        if isCut || !isClear && blur.value > 0.6 { sits = picture }
        target[(isCalm ? picture : sits) % Self.hours] = 1
        // The colors take as long as the gust. If all of them change in one frame, macOS's detector takes it for a
        // flash in the Palettes whose hours differ most.
        let turns: Float = sinceClear < 1 && !isCalm ? 0.2 : 1.4
        hour += (target - hour) * (hasBegun ? 1 - exp(-dt / turns) : 1)
        frame.hour = SIMD4(hour, 0)
        let chair = Self.places[sits % Self.places.count]
        if isCut { place = (Spring(value: chair.x), Spring(value: chair.y), Spring(value: chair.z)) }
        place.x.go(to: chair.x, pace: 1.3, dt: dt)
        place.y.go(to: chair.y, pace: 1.3, dt: dt)
        place.lens.go(to: chair.z, pace: 1.3, dt: dt)
        hasBegun = true
        frame.look = SIMD2((place.x.value + sway) * share, place.y.value)
        frame.lens = place.lens.value * Self.fit(aspect: aspect)

        follow(&glow, 0.5 * u.level + 0.5 * u.energy, up: 0.35, down: 1.2, dt)
        frame.glow = glow
        frame.fall = min(0.3 + 0.7 * glow + 0.5 * build, 1)

        drive(u, dt * u.speed.squareRoot(), build: build)
        frame.signal = signal.now
        return (frame, events)
    }

    /// In a small window everything on the glass is larger, or the drops would be a few pixels wide.
    private static func scale(height: Float) -> Float {
        min(max(pow(1000 / max(height, 1), 0.6), 0.9), 2.2)
    }

    /// A narrow window has a shorter lens, as far as the street has been drawn.
    static func fit(aspect: Float) -> Float { min(max(0.72 + 0.175 * aspect, 0.89), 1) }

    /// Where the gust is, which the pane knows.
    mutating func follow(_ gust: Float?) { if let gust { front = gust } }

    // MARK: - Cars

    /// From where to where they drive. One that leaves begins so far behind the window that its light comes into the
    /// picture from below, and not all at once.
    static let road: ClosedRange<Float> = -14...200

    private mutating func makeCar(isComing: Bool, z: Float) -> Car {
        spawned &+= 1
        let seed = Float(RainStreet.Dice.scramble(spawned) >> 8) / 16_777_216
        return Car(isComing: isComing, z: z, speed: 6, seed: seed)
    }

    /// They wait for the lights, and the lights wait for the Drop.
    private mutating func drive(_ u: VizUniforms, _ dt: Float, build: Float) {
        signal.age += dt
        // Behind a Drop the Build takes a moment to go, and by then they would brake again.
        let isWaiting = build > 0.15 && sinceClear > 2
        switch signal.now {
        case 2 where isWaiting || signal.age > 16: signal = (1, 0)
        case 1 where signal.age > 1.2: signal = (0, 0)
        case 0 where !isWaiting && signal.age > 6: signal = (2, 0)
        default: break
        }
        let pace = 6.5 + 4 * u.energy
        for isComing in [true, false] {
            // The one that is ahead comes first.
            var lane = cars.filter { $0.isComing == isComing }.sorted { isComing ? $0.z < $1.z : $0.z > $1.z }
            let stop = isComing ? RainStreet.crossing + 10 : RainStreet.crossing - 6
            var ahead: Float?
            for index in lane.indices {
                /// How far there is to go until it has to stand.
                var room: Float = 200
                if let ahead { room = abs(ahead - lane[index].z) - 6.5 }
                let left = isComing ? lane[index].z - stop : stop - lane[index].z
                if 1.5 > signal.now, left > (signal.now > 0.5 ? 6 : 0) { room = min(room, left) }
                let wanted = min(pace * (0.85 + 0.3 * lane[index].seed), max(room, 0) * 0.9)
                let change = min(max((wanted - lane[index].speed) * 2.2, -9), 3.4)
                lane[index].speed = max(lane[index].speed + change * dt, 0)
                lane[index].z += lane[index].speed * dt * (isComing ? -1 : 1)
                follow(
                    &lane[index].brakes, change < -0.8 || lane[index].speed < 0.5 ? 1 : 0, up: 0.1, down: 0.3,
                    dt)
                ahead = lane[index].z
            }
            lane.removeAll { isComing ? $0.z < 3 : $0.z > Self.road.upperBound }
            let side = isComing ? 0 : 1
            untilCar[side] -= dt
            let last = lane.last?.z
            let begins = isComing ? Self.road.upperBound : Self.road.lowerBound
            let isFree = last.map { abs($0 - begins) > 12 } ?? true
            if untilCar[side] < 0, isFree {
                lane.append(makeCar(isComing: isComing, z: begins))
                untilCar[side] = 2.2 + 4 * lane.last!.seed
            }
            cars = cars.filter { $0.isComing != isComing } + lane
        }
    }

    /// How far the people walk, in meters from the window: out of the picture on one side, and into the haze on
    /// the other.
    static let walk: ClosedRange<Float> = 2.9...92

    /// What stands in front of something else out there, from the last to the first: cars with their lamps, people
    /// under umbrellas, and the lamps of the street on their posts, which never move.
    func traffic(_ lamps: [RainStreet.Light]) -> [RainStreet.Light] {
        // Their light is on the road, and so under all the rest.
        let beams = cars.flatMap(Self.beams)
        var all: [(z: Float, lights: [RainStreet.Light])] = cars.map { ($0.z, Self.lights(of: $0)) }
        all += lamps.map { ($0.depth, [$0]) }
        let stretch = Self.walk.upperBound - Self.walk.lowerBound
        for index in 0..<11 {
            var dice = RainStreet.Dice(UInt32(300 + index))
            let (side, away, from) = (
                Float(index.isMultiple(of: 2) ? -1 : 1), dice.roll(7.6...9.4), dice.roll(0...stretch)
            )
            // A whole number of times through its stretch in 1,024 seconds.
            let laps = (dice.roll(9...13.4)).rounded() * (dice.roll() < 0.5 ? -1 : 1)
            var z = (from + Float(clock) * laps * stretch / 1024).truncatingRemainder(dividingBy: stretch)
            if z < 0 { z += stretch }
            z += Self.walk.lowerBound
            let seed = dice.roll()
            let hue = dice.roll()
            let color = hue < 0.4 ? RainStreet.red : hue < 0.7 ? RainStreet.cyan : RainStreet.amber
            let there = simd_smoothstep(0, 1, min((Self.walk.upperBound - z) / 20, 1))
            all.append(
                (
                    z,
                    [
                        RainStreet.facing(
                            side * away, 1.02, z, SIMD2(0.62, 1.05), .person, color, place: hue, band: 0.3,
                            power: there, seed: seed)
                    ]
                ))
        }
        return beams + all.sorted { $0.z > $1.z }.flatMap(\.lights)
    }

    /// What a car looks like from behind: half of its width and of its height, and where its lamps are.
    private struct Outline {
        var half: SIMD2<Float>
        var front: SIMD2<Float>
        var back: SIMD2<Float>
        /// Half of the size of a tail lamp.
        var lamp: SIMD2<Float>
    }

    /// Mirrored by the outlines in `rainLightFragment`: a low one, a high one and a van.
    private static let outlines = [
        Outline(half: [0.94, 0.75], front: [0.67, 0.66], back: [0.68, 0.70], lamp: [0.16, 0.075]),
        Outline(half: [0.95, 0.87], front: [0.70, 0.78], back: [0.76, 0.92], lamp: [0.085, 0.15]),
        Outline(half: [0.99, 1.06], front: [0.74, 0.76], back: [0.87, 1.00], lamp: [0.065, 0.20]),
    ]

    static func lights(of car: Car) -> [RainStreet.Light] {
        // Below the picture, or behind the window.
        guard car.z > 3 else { return [] }
        let (x, there) = lane(car)
        let z = car.z
        let band = RainStreet.band(depth: z)
        // They shine down onto the road, so from the window one hardly looks into the near ones.
        let glare = 0.22 + 0.78 * simd_smoothstep(8, 34, z)
        let kind = car.seed < 0.58 ? 0 : car.seed < 0.84 ? 1 : 2
        let outline = Self.outlines[kind]
        var lights = [
            RainStreet.facing(
                x, outline.half.y, z, outline.half, .car, .zero, place: 0, band: band, power: there,
                seed: Float(kind) + car.seed)
        ]
        for side: Float in [-1, 1] {
            let lamp = car.isComing ? outline.front : outline.back
            lights.append(
                car.isComing
                    ? RainStreet.facing(
                        x + lamp.x * side, lamp.y, z, SIMD2(0.13, 0.10), .front, SIMD3(0.86, 0.93, 1.0),
                        place: 0.04, band: band, power: 14 * there * glare, seed: car.seed)
                    : RainStreet.facing(
                        x + lamp.x * side, lamp.y, z, outline.lamp, .back, RainStreet.red, place: 0.92,
                        band: band, power: (3.6 + 3.2 * car.brakes) * there, seed: car.seed))
        }
        // Some are taxis. A lamp that comes into the picture before its car would hang there alone.
        if car.seed < 0.28 {
            lights.append(
                RainStreet.facing(
                    x, 1.58, z, SIMD2(0.22, 0.085), .bulb, RainStreet.warm, place: 0.05, band: band,
                    power: 3 * there * simd_smoothstep(7, 12, z), seed: 0))
        }
        return lights
    }

    /// What the lamps of a car throw on the road. Of one that leaves one sees what is ahead of it, around its
    /// outline, and a little red behind it.
    static func beams(of car: Car) -> [RainStreet.Light] {
        let (x, there) = lane(car)
        if car.isComing {
            return [beam(x, from: car.z - 0.6, SIMD3(0.80, 0.90, 1.0), place: 0.04, power: there)]
        }
        return [
            beam(x, from: car.z + 1.2, ahead: true, SIMD3(1.0, 0.92, 0.80), place: 0.04, power: 0.9 * there),
            beam(
                x, from: car.z - 0.4, RainStreet.red, place: 0.92, power: (0.07 + 0.13 * car.brakes) * there),
        ]
    }

    /// Which way it drives, and how far it has come out of the haze.
    private static func lane(_ car: Car) -> (x: Float, there: Float) {
        (car.isComing ? -2.3 : 2.3, simd_smoothstep(0, 1, min((200 - car.z) / 50, 1)))
    }

    /// Light on the road from there on, toward the window or `ahead`, with its lane in `seed`.
    private static func beam(
        _ lane: Float, from depth: Float, ahead: Bool = false, _ color: SIMD3<Float>, place: Float,
        power: Float
    ) -> RainStreet.Light {
        let ends = ahead ? (depth, depth + RainStreet.beam) : (depth - RainStreet.beam, depth)
        let (near, far) = (max(ends.0, 3), max(ends.1, 3.2))
        let (low, high) = (-RainStreet.eye / near, -RainStreet.eye / far)
        let sides = [lane - 3, lane + 3].flatMap { [$0 / near, $0 / far] }
        let (left, right) = (sides.min()!, sides.max()!)
        return RainStreet.Light(
            at: SIMD2(left + right, low + high) / 2, size: SIMD2(right - left, high - low) / 2, depth: depth,
            kind: (ahead ? RainStreet.Kind.ahead : .beam).rawValue, seed: lane, red: color.x, green: color.y,
            blue: color.z,
            place: place, band: 0, power: power, mirror: 0, streak: 0)
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
