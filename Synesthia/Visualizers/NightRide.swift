import Foundation
import simd

/// Where the car is, where the sun stands and which hour it is: the part of Night Drive that has a
/// memory. The rest is in NightDrive.metal, which works out every hill and every pixel anew.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
nonisolated struct NightRide {
    /// What the shaders get to know of it. Mirrored by `NightFrame` in NightDrive.metal.
    struct Frame: Equatable {
        /// The rows that the last four beats have lit, counted from `row`, how bright each of them
        /// still is, and 1 where the beat was the first of its bar.
        var litRows = SIMD4<Float>(repeating: -100)
        var litLight = SIMD4<Float>(repeating: 0)
        var litFirst = SIMD4<Float>(repeating: 0)
        /// The row of the grid that the camera is over, and how much of it is behind.
        var row: Float = 0
        var along: Float = 0
        /// How deep a row is, in the world's units. A column beside the road is 1 wide.
        var rowLength: Float = 1
        /// Rows that go by in a beat: 1, unless Speed is far from it.
        var rowsPerBeat: Float = 1
        /// How the road bends, how far the car leans into it, and how far it is off the middle.
        var bend: Float = 0
        var lean: Float = 0
        var aside: Float = 0
        /// Of the camera above the road, and its focal length for half the height of the picture.
        var height: Float = NightRide.height
        var lens: Float = NightRide.lens
        /// The middle of the sun above the horizon, as a slope.
        var sun: Float = NightRide.sun
        /// How far the stripes of the sun have moved.
        var stripes: Float = 0
        /// How far the clouds have.
        var drift: Float = 0
        /// 0 to 1 while the light goes away before a Drop.
        var dark: Float = 0
        /// How loud it is, slowly enough for a light as large as the sky.
        var glow: Float = 0
        /// Dusk, night and dawn, together 1.
        var dusk: Float = 1
        var night: Float = 0
        var dawn: Float = 0
        /// Columns of the land on either side, and where nothing but haze is left.
        var columns: Float = 64
        var end: Float = NightRide.end
        /// Where the ripple of a Drop is on its way to the horizon, and how much is left of it.
        var ripple: Float = 0
        var rippleStrength: Float = 0
        /// 1 with Reduce Motion.
        var calm: Float = 0
        /// The row that belongs to the beat that is playing, counted from `row`. From there the
        /// shader finds the bars, as far as `sure` lets it: 0 while nobody knows the beat.
        var beatRow: Float = 0
        var sure: Float = 0
        /// Where the gate of a Drop stands, counted from `row`, the beats until that Drop, less than 0
        /// after it, and how much of the gate is there.
        var gate: Float = 0
        var gateLeft: Float = 0
        var gateLight: Float = 0
        /// Where in `frame.music.past` this moment is.
        var now: Float = 0
        /// How much of a voice there is, slowly.
        var voice: Float = 0
        /// And how much treble.
        var shimmer: Float = 0
        /// Seconds since a star may have fallen, and which one it is.
        var star: Float = 100
        var starNumber: Float = 0

        /// Strips of land until there is nothing but haze.
        var rows: Int { Int((end / rowLength).rounded(.up)) + 1 }
    }

    static let height: Float = 2.05
    static let lens: Float = 1.55
    static let sun: Float = 0.215
    /// How deep a row is at Speed 1.
    static let rowLength = 1.7
    /// How far the land goes.
    static let end: Float = 172
    /// How far ahead a row is when a beat lights it, or a little more, because it is a whole number of
    /// rows. Any closer and it is out of the picture at once, below the camera.
    static let front = 5.0
    /// And the gate on its Drop. From here on all of it fits into a square window, also with the long
    /// lens at the end of a Build.
    static let gate = 11.0
    /// After this many rows the hills are the same again. They are farther apart than anybody sees,
    /// and a Float knows every one of them.
    static let circle = 4096.0

    // The road. All of these count rows since the start.
    private var road = 0.0
    /// What the road is ahead of the rows that belong to the Count, once it has caught up, and what
    /// it still lacks until then.
    private var offset = 0.0
    private var lag = 0.0
    /// The `rowsPerBeat` that `offset` was made for. Nil while the Hits lead.
    private var grid: Double?
    private var sure: Float = 0

    private var beat: Double?
    private var strength: Float = 0
    /// Where only the Hits lead: how many Pulses there have been, seconds since the last, and its strength.
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0

    /// The rows that beats have lit, the newest first.
    private var lit: [(row: Double, isFirst: Bool, strength: Float, age: Double)] = []
    private var gate: (row: Double, left: Double, light: Float)?
    private var star: (number: Double, age: Float) = (0, 100)

    private var hours = SIMD3<Float>(1, 0, 0)
    private var hasHour = false
    private var sunHeight = Spring(value: Self.sun)
    private var cameraHeight = Spring(value: Self.height)
    private var lens = Spring(value: Self.lens)
    private var dark: Float = 0
    private var glow: Float = 0
    private var voice: Float = 0
    private var shimmer: Float = 0
    private var drift: Double = 0
    private var sinceDrop = Float(SongMoment.farAway)
    /// Seconds since the last Drop that was seen here.
    private var sinceBounce: Float = 100

    /// How many rows go by in a beat, and how deep each of them is. It is one row a beat for as long
    /// as that looks like a grid. Anything else is a power of two, so a row still arrives with a beat.
    static func rows(speed: Double) -> (perBeat: Double, length: Double) {
        let speed = max(speed, 0.05)
        let perBeat = speed > 1.5 ? 2 : min(exp2((log2(speed) + 1).rounded(.down)), 1)
        return (perBeat, rowLength * speed / perBeat)
    }

    /// How much of a beat's way is behind the car: more than its time at first and less later on, so
    /// that every beat gives it a push. It never stands still in between, because someone may look at
    /// this for an hour.
    static func way(phase: Double, strength: Double) -> Double {
        let push = 1 - pow(1 - phase, 4)
        return phase + (push - phase) * 0.62 * min(1, 1.6 * strength)
    }

    /// The same where only the Hits lead, in beats and `time` seconds after one. Nobody knows when the
    /// next one comes, so the car can't be anywhere in particular by then. A push is all it gets, and
    /// what that gains is lost again within half a second, or it would be faster than the song.
    static func roll(_ time: Double, pace: Double, strength: Double) -> Double {
        let push = 0.42 * (1 - exp(-5 * time)) - 0.56 * (1 - exp(-2 * time))
        return pace * (time + min(1, 1.6 * strength) * push)
    }

    /// Whether Reduce Motion leaves this beat its light: the first of a bar and every other one
    /// after it, but never two in a row. In a waltz that is the first alone.
    static func isLitInCalm(_ beat: Int, of bar: Int) -> Bool {
        beat == 0 || beat.isMultiple(of: 2) && beat < bar - 1
    }

    /// Columns that it takes until the haze has swallowed the land on either side.
    static func columns(aspect: Float) -> Int {
        let reach = max(aspect, 1) * 62 + 14
        // The inverse of `columnAt` in the shader.
        let wide = reach <= 36 ? reach : 36 + log(1 + (reach - 36) * 0.07) / log(1.07)
        return min(Int(wide.rounded(.up)), 100)
    }

    /// The frame for these uniforms. `now` is that of `frame.music`.
    mutating func advance(_ u: VizUniforms, now: Float = 0) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.now = now
        frame.calm = isCalm ? 1 : 0

        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop

        let (perBeat, length) = Self.rows(speed: Double(u.speed))
        drive(u, Double(dt), perBeat: perBeat, isCalm: isCalm)
        let row = road.rounded(.down)
        frame.row = Float(row - Self.circle * (row / Self.circle).rounded(.down))
        frame.along = Float(road - row)
        frame.rowLength = Float(length)
        frame.rowsPerBeat = Float(perBeat)
        frame.stripes = Float((road * 0.21).truncatingRemainder(dividingBy: 1))

        let front = max((Self.front / length).rounded(.up), 3)
        light(u, Double(dt), front: front, isCalm: isCalm)
        for (index, one) in lit.enumerated() {
            frame.litRows[index] = Float(one.row - row)
            frame.litLight[index] = Self.light(one.strength, one.age, bpm: u.bpm) * (isCalm ? 2 : 1)
            frame.litFirst[index] = one.isFirst ? 1 : 0
        }
        let count = Double(u.beats.rounded(.down))
        frame.beatRow = Float(count * perBeat + offset + front - row)
        follow(&sure, grid == nil ? 0 : 1, up: 0.6, down: 0.2, dt)
        frame.sure = sure

        build(u, Double(dt), count: count, ahead: (Self.gate / length).rounded(.up), isDrop: isDrop)
        if let gate {
            (frame.gate, frame.gateLeft, frame.gateLight) = (
                Float(gate.row - row), Float(gate.left), gate.light
            )
        }

        // Every sixteen beats a star may fall. It takes its own time, because the Count can wait.
        let turn = (count / 16).rounded(.down)
        star = (turn, turn == star.number ? min(star.age + dt, 100) : 0)
        frame.star = star.age
        frame.starNumber = Float(turn.truncatingRemainder(dividingBy: 65_536))

        // Long bends, each a few bars, and never two alike.
        if !isCalm {
            let bend = 0.62 * sin(road * 0.0491) + 0.38 * sin(road * 0.0213 + 1.3)
            frame.bend = Float(bend * 0.0011)
            frame.lean = Float(bend * 0.012)
            frame.aside = Float(sin(road * 0.0491 + 0.6) * 0.5)
        }

        // A Drop.
        sinceBounce = isDrop ? 0 : min(sinceBounce + dt, 100)
        // Without a Song Map a Drop comes when `build` is at about a half, so the sun has to be gone
        // by then.
        let build = simd_smoothstep(0.04, 0.55, u.build)
        let darkBefore = dark
        follow(&dark, build, up: 0.5, down: 0.12, dt)
        frame.dark = dark

        let bounces = sinceBounce < 5 && !isCalm
        if isDrop && !isCalm {
            // Without a Build it is up here already, and after a short one nearly. The whole push took the lines of
            // the road past the same places so often then that they flashed.
            let push = 0.4 + 0.6 * simd_smoothstep(0.35, 0.9, darkBefore)
            cameraHeight.velocity += 5.5 * push
            lens.velocity -= 4 * push
        }
        sunHeight.go(
            to: Self.sun - 0.52 * build, pace: bounces ? 10 : 3, damping: bounces ? 0.32 : 1, dt: dt)
        cameraHeight.go(
            to: Self.height - (isCalm ? 0 : 0.75 * build), pace: bounces ? 5 : 2, damping: bounces ? 0.45 : 1,
            dt: dt)
        lens.go(
            to: Self.lens + (isCalm ? 0 : 0.32 * build), pace: bounces ? 6 : 2, damping: bounces ? 0.6 : 1,
            dt: dt)
        frame.sun = sunHeight.value
        frame.height = max(cameraHeight.value, 0.9)
        frame.lens = max(lens.value, 1)
        frame.ripple = 4 + u.sinceDrop * 27
        frame.rippleStrength = exp(-0.5 * u.sinceDrop) * (isCalm ? 0.35 : 1)

        // Another Section is another hour. On a Drop it is there at once, because halfway from a blue sun
        // to a golden one is a gray one.
        let hour = ((Int(u.section) % 3) + 3) % 3
        var wanted = SIMD3<Float>(repeating: 0)
        wanted[hour] = 1
        hours += (wanted - hours) * (hasHour ? 1 - exp(-dt / (sinceBounce < 2 ? 0.12 : 1.1)) : 1)
        hasHour = true
        (frame.dusk, frame.night, frame.dawn) = (hours.x, hours.y, hours.z)

        follow(&glow, 0.55 * u.level + 0.45 * u.energy, up: 0.35, down: 1.2, dt)
        frame.glow = glow
        follow(&voice, u.vocal, up: 1.5, down: 1.5, dt)
        frame.voice = voice
        follow(&shimmer, min(1.7 * u.treble, 1), up: 0.3, down: 0.8, dt)
        frame.shimmer = shimmer
        // Backward into the distance a little faster when much goes on. It is added up, because
        // the time times a speed that changes would throw the clouds about.
        drift += Double(dt * (isCalm ? 0.008 : 0.014 + 0.02 * u.energy) * u.speed)
        frame.drift = Float(drift.truncatingRemainder(dividingBy: 4096))
        frame.columns = Float(Self.columns(aspect: u.resolution.x / max(u.resolution.y, 1)))
        return frame
    }

    /// Moves the road on. With the clock it goes by the Count, so that a row arrives with every beat.
    /// Where only the Hits lead, the Count waits for the next one, and the car goes on without it.
    private mutating func drive(_ u: VizUniforms, _ dt: Double, perBeat: Double, isCalm: Bool) {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        // The strength of a beat for as long as it takes. A Drop that is heard a moment late
        // changes `beatStrength` in the middle of one, and the car would leap ahead.
        if count != beat { (beat, strength) = (count, u.beatStrength) }

        guard u.clockConfidence > 0 else {
            grid = nil
            if u.beatHit > 0.5 { (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat)) }
            let pace = Double(u.bpm) / 60 * perBeat
            road += Self.roll(sinceKick + dt, pace: pace, strength: kick)
            road -= Self.roll(sinceKick, pace: pace, strength: kick)
            sinceKick += dt
            return
        }
        (sinceKick, kick) = (100, 0)
        let way = isCalm ? phase : Self.way(phase: phase, strength: Double(strength))
        let place = (count + way) * perBeat
        // At a low Speed not every beat has a row. The first of a bar gets one, if the bars allow it.
        let first = (count - Double(u.beatInBar)) * perBeat
        let bar = Double(u.beatsPerBar) * perBeat
        let hasBars = bar == bar.rounded()
        let isOff = hasBars && abs(first + offset - (first + offset).rounded()) > 0.01
        if grid != perBeat || isOff {
            // On to the next place where a row fits to the Count, and never back.
            let fraction = hasBars ? first.rounded(.up) - first : 0
            offset = (road - place - fraction).rounded(.up) + fraction
            lag = place + offset - road
            grid = perBeat
        }
        lag *= exp(-dt / 0.4)
        road = place + offset - lag
    }

    /// Lights a row on every Pulse: the one that belongs to the beat, or, where only the Hits lead, the
    /// one that is there.
    private mutating func light(_ u: VizUniforms, _ dt: Double, front: Double, isCalm: Bool) {
        for index in lit.indices { lit[index].age += dt }
        guard u.beatHit > 0.5 else { return }
        var (row, age, strength) = (road.rounded() + front, 0.0, u.beat)
        var (inBar, perBar) = (kicks % 4, 4)
        kicks += 1
        if let grid {
            row = Double(u.beats.rounded(.down)) * grid + offset + front
            guard abs(row - row.rounded()) < 0.01 else { return }
            (row, age, strength) = (row.rounded(), Double(u.beatPhase * 60 / u.bpm), u.beatStrength)
            (inBar, perBar, kicks) = (Int(u.beatInBar), Int(u.beatsPerBar), 0)
        }
        guard !isCalm || Self.isLitInCalm(inBar, of: perBar) else { return }
        // At a low Speed two Hits can find the same row.
        lit.removeAll { $0.row == row }
        lit.insert((row, inBar == 0, strength, age), at: 0)
        lit = Array(lit.prefix(4))
    }

    /// How bright a row still is that a beat has lit: a flash at first, and an afterglow that is there
    /// until it has gone by.
    static func light(_ strength: Float, _ age: Double, bpm: Float) -> Float {
        let age = Float(age)
        return strength * (0.75 * exp(-7 * age) + 0.45 * exp(-1.5 * age * bpm / 60))
    }

    /// If a Song Map says when a Drop comes, a gate stands on the row that will be `ahead` rows away
    /// then. It stays there after the Drop, until the car has gone through.
    private mutating func build(_ u: VizUniforms, _ dt: Double, count: Double, ahead: Double, isDrop: Bool) {
        let next = grid != nil && u.toDrop < 200 ? Double(u.toDrop) : nil
        func row(of next: Double) -> Double {
            (count + Double(u.beatPhase) + next) * (grid ?? 1) + offset + ahead
        }
        guard var gate else {
            if let next { gate = (row(of: next), next, 0) }
            return
        }
        // From the Drop on `toDrop` is that of the one after, or nobody knows of any.
        if gate.left <= 0 || gate.left < 2 && isDrop || gate.left < 0.3 && (next ?? .infinity) > 1 {
            gate.left = min(gate.left, 0) - dt * Double(u.bpm) / 60
        } else if let next, abs(next - gate.left) < 2 {
            gate = (row(of: next), next, min(gate.light + Float(dt / 0.6), 1))
        } else {
            // Somebody has jumped to another place in the song, or the map wasn't right.
            gate.light -= Float(dt / 0.4)
        }
        self.gate = gate.light >= 0 && gate.row > road ? gate : nil
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
