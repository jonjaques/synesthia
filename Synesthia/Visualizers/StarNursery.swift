import Foundation
import simd

/// Which part of the cloud Nebula shows, where its camera is, what falls together before a Drop and how
/// far the light of the last beats has got: the part of it that has a memory.
///
/// All places are in the camera's own units: it stands around the origin, looks along z, and most of what
/// it sees is between 1 and 6 of them away.
nonisolated struct StarNursery {
    /// What the shaders get to know of it. Mirrored by `NebulaFrame` in Nebula.metal.
    struct Frame: Equatable {
        /// The camera and its lens; to the right in the picture, with half its width; up, with half its
        /// height; ahead.
        var eye = SIMD4<Float>(0, 0, 0, StarNursery.lens)
        var right = SIMD4<Float>(1, 0, 0, 1.6)
        var up = SIMD4<Float>(0, 1, 0, 1)
        var ahead = SIMD4<Float>(0, 0, 1, 0)
        /// The same in the last frame.
        var eyeBefore = SIMD4<Float>(0, 0, 0, StarNursery.lens)
        var rightBefore = SIMD4<Float>(1, 0, 0, 1.6)
        var upBefore = SIMD4<Float>(0, 1, 0, 1)
        var aheadBefore = SIMD4<Float>(0, 0, 1, 0)
        /// Where the next star is born, and how far the front of its part of the cloud has got. 0 is not
        /// on its way yet.
        var birth = SIMD4<Float>(0, 0, 2.6, 0)
        /// Of the part behind that front: how much its star has blown clear, how fast that grows (0 to 1), how
        /// wide the part was made, and which one it is.
        var inner = SIMD4<Float>(0, 0, 2, 0)
        /// The same of the part that is there before it.
        var outer = SIMD4<Float>(0, 0, 2, 0)
        /// How far that has fallen together around the place of birth, now and in the last frame, and from 0 to 1
        /// how dark it has become behind the front and how much the place itself glows.
        var fall = SIMD4<Float>(repeating: 0)
        /// What runs through the gas after a Drop: which star it is from, how far it has got, how wide it is and how
        /// bright.
        var shock = SIMD4<Float>(4, 0, 0.1, 0)
        /// Of the light of the last four beats: how far it has got, how wide it is, how strong, and which
        /// star it is from.
        var waveAt = SIMD4<Float>(repeating: 0)
        var waveWide = SIMD4<Float>(repeating: 1)
        var waveLight = SIMD4<Float>(repeating: 0)
        /// How much of the gas around the star lights up at once.
        var waveFlash = SIMD4<Float>(repeating: 0)
        var waveFrom = SIMD4<Float>(repeating: 4)
        /// The middle of the spectrum in eight parts, from the lowest on. The edges of the dust follow
        /// them, each where it is.
        var lowMiddle = SIMD4<Float>(repeating: 0)
        var highMiddle = SIMD4<Float>(repeating: 0)
        /// The treble in the gas around each of the four stars of a part. It goes down slowly, because a hi-hat comes
        /// far too often for anything that large.
        var glints = SIMD4<Float>(repeating: 0)
        /// Within which distance of the front there is next to no gas.
        var frontSoft: Float = 0.2
        /// How much of its newest look a place takes, from 0 to 1.
        var stir: Float = 1
        /// How far the gas has drifted.
        var flow: Float = 0
        var bass: Float = 0
        /// How bright all of it is.
        var glow: Float = 0
        /// How much of its first light a new star still has.
        var blaze: Float = 0
        /// How far the gas is wound around its star.
        var swirl: Float = 0
        /// How far behind the front the dust is still gathering. Ahead of it, it thins out over half of that.
        var fresh: Float = 0
        /// Which one of four pixels is looked at in this frame, and where in it.
        var turnX: Float = 0
        var turnY: Float = 0
        var jitterX: Float = 0
        var jitterY: Float = 0
        /// The same as `fall.z`, for the part that is there before the front. On a Drop it doesn't light up again:
        /// what is new comes out of the dark, and the front gets there soon enough.
        var dark: Float = 0
        /// How far the last bars before a Drop have got that somebody knows of. The star that is there goes out in them.
        var late: Float = 0
    }

    /// The parts of the cloud: for each the four young stars that light it, the brightest first, and how much
    /// light they have. The shader has their gas in `nebulaSolid` and their colors in `kNebulaOwn`, in the same
    /// order.
    static let sites: [[SIMD4<Float>]] = [
        // Three pillars
        [
            SIMD4(0.62, 0.62, 2.75, 1), SIMD4(-1.15, 0.72, 2.9, 0.05), SIMD4(0.28, -0.12, 3.0, 0.04),
            SIMD4(1.35, -0.45, 2.7, 0.05),
        ],
        // Cliffs
        [
            SIMD4(-0.42, 0.56, 2.7, 1), SIMD4(0.72, 0.62, 2.8, 0.07), SIMD4(1.25, 0.30, 3.0, 0.05),
            SIMD4(-1.25, -0.10, 2.6, 0.05),
        ],
        // A bowl
        [
            SIMD4(0.20, -0.05, 2.45, 1), SIMD4(0.36, 0.06, 2.5, 0.10), SIMD4(0.10, 0.12, 2.6, 0.07),
            SIMD4(-0.55, -0.42, 2.6, 0.05),
        ],
        // A veil
        [
            SIMD4(-0.58, -0.20, 2.8, 1), SIMD4(0.55, 0.45, 2.7, 0.10), SIMD4(1.05, -0.35, 2.9, 0.06),
            SIMD4(-0.15, 0.68, 2.6, 0.05),
        ],
        // A ring
        [
            SIMD4(0.10, 0.12, 2.7, 1), SIMD4(-0.12, -0.05, 2.7, 0.10), SIMD4(0.30, -0.10, 2.8, 0.10),
            SIMD4(0.05, 0.32, 2.6, 0.08),
        ],
        // A curtain
        [
            SIMD4(0.55, 0.40, 3.1, 1), SIMD4(-0.95, 0.20, 3.2, 0.10), SIMD4(-0.30, 0.66, 3.3, 0.06),
            SIMD4(1.30, 0.62, 3.0, 0.06),
        ],
    ]

    static let lens: Float = 1.9
    /// Where the front is done: it has passed everything that is ever seen.
    static let farthest: Float = 8
    /// How far out a Drop blows its cavity.
    static let room: Float = 0.62
    /// So many seconds before a Drop nothing else may begin, or the next part wouldn't be there in time.
    static let ahead: Float = 9
    /// So many beats before a Drop that somebody knows of, the last half of the way begins.
    static let last: Float = 14

    /// Which part is shown and which comes after it. They go around in a circle.
    private(set) var here: Int
    var next: Int { (here + 1) % Self.sites.count }
    /// Whether the next one is coming, and the shaders need both.
    var isCrossing: Bool { front > 0 }
    /// Whether somebody has made the next one. Until then it can't come.
    var hasNext = false

    /// How far each of them was made, for the shaders.
    var wide: (here: Float, next: Float) = (2, 2)

    private var cavity: (here: Float, next: Float) = (0, 0)
    private var isBlown: (here: Float, next: Float) = (0, 0)
    private var front: Float = 0
    private var pace: Float = 0
    private var shock: (at: Float, pace: Float, light: Float, part: Int) = (0, 0, 0, 0)
    /// Another part has to come, and couldn't yet: for so many seconds.
    private var due: Float?
    private var section: Float?
    private var sinceChange: Float = 100

    private var fallen: Float = 0
    private var pull: Float = 0
    private var dark: Float = 0
    private var late: Float = 0
    private var ember: Float = 0
    /// After a Drop everything is let go, whatever `build` says, until the front has taken the place of it all.
    private var letsGo = false
    private var blaze: Float = 0
    private var flare: Float = 0
    private var sinceDrop = Float(SongMoment.farAway)
    /// The most `energy` lately.
    private var most: Float = 0

    /// Seconds since each of them set out, how bright it was then, and in which part.
    private var waves: [(age: Float, light: Float, part: Int)] = []
    private var kicks = 0

    private var orbit = 0.0
    private var place: Double?
    private var strength: Float = 0
    private var beat: Double?
    private var sinceKick = 100.0
    private var kick = 0.0
    private var flow = 0.0
    private var lean = Spring(value: 0)
    private var bass: Float = 0
    private var breath = 0.0
    private var middle = [Float](repeating: 0, count: 8)
    private var glints = SIMD4<Float>(repeating: 0)
    private var glow: Float = 0.5
    /// Nil in the first frame, which has no last picture to go by.
    private var before: Frame?
    private var tick = 0

    init(first: Int = 0) { here = first % Self.sites.count }

    /// Half the height of the picture that is seen in a window of this shape. A wide one looks closer, or
    /// the clouds would be a stripe in the middle of nothing.
    static func high(aspect: Float) -> Float { min(pow(1.75 / max(aspect, 0.3), 0.55), 1) }

    /// How wide a part has to be made for such a window. The rest is for the camera, which wanders.
    static func width(aspect: Float) -> Float { max(aspect * high(aspect: aspect), 1) * 1.24 + 0.06 }

    /// The same, unless a part that is already `made` will do: it has all of the picture, and isn't so
    /// wide that its detail is lost.
    static func width(aspect: Float, made: Float) -> Float {
        let wide = width(aspect: aspect)
        return made >= wide - 0.01 && wide > 0.72 * made ? made : wide
    }

    /// Where the light of a beat is so many seconds after it.
    static func reach(_ age: Float) -> Float { (0.04 + 2.8 * age).squareRoot() }

    /// The eight stars of the last frame for the shaders: four of the part behind the front and four of
    /// the other.
    private(set) var stars = [SIMD4<Float>](repeating: .zero, count: 8)

    /// How loud each of the eight parts of the middle is. A single band would light up a line that is as
    /// thin as a hair.
    static func middle(of bands: [Float]) -> [Float] {
        (0..<8).map { part in
            let here = (21 + 3 * part..<21 + 3 * part + 6).filter(bands.indices.contains).map { bands[$0] }
            let mean = here.reduce(0, +) / Float(max(here.count, 1))
            return 0.5 * (mean + (here.max() ?? 0))
        }
    }

    /// The band of each of the four stars of a part, as `nebulaOwnBand` has it.
    static func glints(of bands: [Float]) -> SIMD4<Float> {
        guard bands.count == AudioSnapshot.bandCount else { return .zero }
        func band(_ x: Float) -> Float {
            let at = x * Float(bands.count - 1), low = Int(at)
            return bands[low] + (bands[low + 1] - bands[low]) * (at - Float(low))
        }
        var each = SIMD4<Float>.zero
        for star in 0..<4 {
            let x = 0.66 + 0.09 * Float(star)
            each[star] = 0.5 * (band(x) + band(x + 0.045))
        }
        return each
    }

    /// The frame for these uniforms and the bands of that moment.
    mutating func advance(_ u: VizUniforms, bands: [Float]) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5

        let (isDrop, isDropOfRise) = (u.isDrop(after: sinceDrop), u.isDropOfRise(after: sinceDrop))
        sinceDrop = u.sinceDrop
        let isRise = u.riseHit > 0.5 && !isDrop
        let comes = isDrop || isRise
        // Where nothing has fallen together, the old part is still as bright as ever, and all of the light on top of it
        // flashed on a third of a field.
        let force: Float = isDrop && pull > 0.25 ? 1 : 0.7
        let gone = Float(spin(u, Double(dt), isCalm: isCalm) * 60 / Double(max(u.bpm, 1)))

        change(u, dt, blows: comes ? force : 0, isDropOfRise: isDropOfRise, isCalm: isCalm)
        send(u, dt, isCalm: isCalm)
        for (index, wave) in waves.enumerated() {
            let at = Self.reach(wave.age), isNew = wave.part == next && front > 0
            frame.waveAt[index] = at
            frame.waveWide[index] = 0.06 + 0.13 * at
            let light =
                wave.light * (1 - 0.85 * (isNew ? pull : dark))
                * (1 - 0.85 * flare.squareRoot())
            frame.waveLight[index] = light * exp(-2.4 * wave.age)
            frame.waveFlash[index] = 1.2 * light * (1 - exp(-wave.age / 0.03)) * exp(-5 * wave.age)
            frame.waveFrom[index] = isNew ? 0 : 4
        }

        // Everything falls toward the place where the next star is born. Where somebody knows of the Drop, half of the
        // way is left for the last bars. On a first play nobody knows how long it takes, and the Drop comes at a half.
        if comes { letsGo = true } else if u.build < 0.02, front == 0 { letsGo = false }
        let isKnown = u.toDrop < 1000
        let last = isKnown ? max(1 - u.toDrop / Self.last, 0) * simd_smoothstep(0.1, 0.5, u.build) : 0
        let build =
            simd_smoothstep(0.04, 0.5, u.build) * (isKnown ? 0.5 : 0.82)
            + (isKnown ? 0.5 * last * last : 0.18 * simd_smoothstep(0.5, 1, u.build))
        follow(&pull, letsGo ? 0 : build, up: 0.5, down: front > 0 ? 0.15 : 0.6, dt)
        dark = letsGo && front > 0 ? max(pull, dark * exp(-dt / 4)) : pull
        follow(&late, letsGo ? (front > 0 ? late : 0) : last * last, up: 0.2, down: 0.6, dt)
        let fallenBefore = fallen
        // What a Drop meets on its way stays where it has got to, until the front has taken its place.
        if front == 0 || !letsGo {
            let way = (pull * pull - fallen) * (1 - exp(-dt / 0.25))
            // In a Build that is under way already it begins from the start, and not all at once.
            fallen += min(way, 0.3 * dt)
        }
        if fallen < 1e-4 { fallen = 0 }
        // It goes out where the next part takes over, because the place after that is another one.
        follow(&ember, min(pull * pull, fallen) * (1 - simd_smoothstep(1, 4, front)), up: 0.3, down: 0.1, dt)
        frame.fall = SIMD4(fallen, fallenBefore, pull, ember)
        (frame.dark, frame.late) = (dark, late)

        for (part, loud) in Self.middle(of: bands).enumerated() {
            follow(&middle[part], HorizonFlight.heard(loud, u), up: 0.03, down: 0.22, dt)
        }
        frame.lowMiddle = SIMD4(middle[0], middle[1], middle[2], middle[3])
        frame.highMiddle = SIMD4(middle[4], middle[5], middle[6], middle[7])
        let treble = Self.glints(of: bands)
        for star in 0..<4 {
            follow(&glints[star], HorizonFlight.heard(treble[star], u), up: 0.08, down: 1, dt)
        }
        frame.glints = glints
        follow(&bass, HorizonFlight.heard(u.bass, u), up: 0.08, down: 0.5, dt)
        // Where nobody listens nothing falls together before a Drop, so what is quiet has to be darker, or a Drop is no
        // more than another part. Where somebody does, a song that has just begun has a half of its Energy, which isn't
        // quiet.
        let quiet = u.listens > 0.5 ? 0 : 1 - simd_smoothstep(0.5, 0.95, u.energy / max(most, 0.1))
        let level = (0.4 * HorizonFlight.heard(u.level, u) + 0.6 * u.energy) * (1 - 0.45 * quiet)
        follow(&glow, level, up: 0.4, down: 1.2, dt)
        frame.glow = glow
        // Where nothing plays, its gas goes on breathing.
        breath += Double(dt * u.speed * 1.5)
        frame.bass = bass + 0.16 * Float(1 - cos(breath)) * max(1 - 5 * glow, 0)
        blaze = comes ? force * (isCalm ? 0.4 : 1) : blaze * exp(-dt / 1.3)
        // Not all of it at once.
        flare += (blaze - flare) * (1 - exp(-dt / (blaze > flare ? 0.06 : 0.02)))
        frame.blaze = flare

        camera(&frame, u, dt, gone, isCalm: isCalm)

        frame.birth = Self.sites[next][0]
        frame.birth.w = front
        frame.inner = SIMD4(cavity.next, growth(isBlown.next, cavity.next), wide.next, Float(next))
        frame.outer = SIMD4(cavity.here, growth(isBlown.here, cavity.here), wide.here, Float(here))
        // A slow one dissolves what it meets, and a fast one sweeps it away.
        frame.frontSoft = pace > 2 ? 0.16 : 0.4
        frame.fresh = pace > 2 ? 1.2 : 1
        frame.shock = SIMD4(
            shock.part == next && front > 0 ? 0 : 4, shock.at, 0.05 + 0.05 * shock.at,
            // It gets thinner the larger it is. A bright one would be a flash where it leaves the picture.
            shock.light * (1 - simd_smoothstep(0.4, 2.2, shock.at)))

        stars = Self.sites[next] + Self.sites[here]
        tick = (tick + 1) % 4096
        // Across the corner first, so that every two frames have been in both rows and both columns.
        let turn: [SIMD2<Float>] = [[0, 0], [1, 1], [1, 0], [0, 1]]
        (frame.turnX, frame.turnY) = (turn[tick % 4].x, turn[tick % 4].y)
        let round = Float(tick / 4 % 256)
        frame.jitterX = (round * 0.7548777).truncatingRemainder(dividingBy: 1) - 0.5
        frame.jitterY = (round * 0.5698403).truncatingRemainder(dividingBy: 1) - 0.5
        // While everything falls together, it is another picture all the time.
        frame.stir = before == nil ? 1 : 0.06 + 0.14 * min(4 * pull, 1)
        flow += Double(dt * u.speed * u.p2)
        frame.swirl = 1.3 * max(u.p2 - 1, 0)
        // Nothing jumps when this begins again, because the shaders multiply it by thousandths.
        frame.flow = Float(flow.truncatingRemainder(dividingBy: 1000))
        before = frame
        if front > Self.farthest { settle() }
        return frame
    }

    /// Whether another part would be in the way now: in a Build, before a Drop that a Song Map knows of, and by the Hits in
    /// a quiet stretch, because what comes after that may well be one.
    private func hasToWait(_ u: VizUniforms) -> Bool {
        if u.build >= 0.02 || pull > 0.05 || u.toDrop * 60 / max(u.bpm, 1) < Self.ahead { return true }
        // While somebody listens and hasn't heard any drums yet, a loud song has a half of that.
        let little = (u.listens > 0.5 ? 0.4 : 0.8) * most
        return u.clockConfidence == 0 && u.energy < little && (due ?? 0) < 30
    }

    /// The front of another part sets out, or goes on.
    private mutating func change(
        _ u: VizUniforms, _ dt: Float, blows: Float, isDropOfRise: Bool, isCalm: Bool
    ) {
        sinceChange += dt
        most = max(u.energy, most - dt / 180)
        let isOther = section != nil && section != u.section
        section = u.section
        // The Section that a Drop begins can be counted a moment before it or after it, and much later where the clock hears
        // the Drop of a Rise late.
        if isOther, sinceChange > 4, front == 0, !(isDropOfRise && u.isSinceRise(sinceChange)) { due = 0 }
        due? += dt
        if blows > 0 {
            if front == 0, hasNext { (front, sinceChange) = (0.02, 0) }
            (due, pace) = (nil, isCalm ? 0.9 : 4.2)
            // Also where no other part comes, or where that is halfway here, something has to be seen of it.
            shock = (0.02, pace, isCalm ? 0 : blows, front > 0 ? next : here)
            if front > 0 { isBlown.next = blows } else { isBlown.here = blows }
        } else if due != nil, hasNext, front == 0, !hasToWait(u) {
            (front, pace, sinceChange, due) = (0.02, 1.4, 0, nil)
            isBlown.next = 0
        }
        // It is in a hurry once most of the picture is behind it.
        if front > 0 { front += pace * (1 + 0.5 * max(front - 3, 0)) * dt }
        if shock.light > 0 { shock.at += shock.pace * dt }
        shock.light = shock.light < 0.002 || shock.at > Self.farthest ? 0 : shock.light * exp(-dt / 0.35)
        cavity.here += (Self.room * isBlown.here - cavity.here) * (1 - exp(-dt / 0.45))
        cavity.next += (Self.room * isBlown.next - cavity.next) * (1 - exp(-dt / 0.45))
    }

    /// From 0 to 1, how much of a cavity is still to be blown clear.
    private func growth(_ isBlown: Float, _ cavity: Float) -> Float {
        let left = abs(isBlown - cavity / Self.room)
        return left < 0.02 ? 0 : min(3 * left, 1)
    }

    /// The new part is the only one now.
    private mutating func settle() {
        here = next
        (cavity.here, isBlown.here, wide.here) = (cavity.next, isBlown.next, wide.next)
        (cavity.next, isBlown.next, front, pace, fallen) = (0, 0, 0, 0, 0)
        hasNext = false
    }

    private mutating func camera(
        _ frame: inout Frame, _ u: VizUniforms, _ dt: Float, _ gone: Float, isCalm: Bool
    ) {
        orbit += Double(gone * u.speed * 0.10)
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        // It leans in while everything falls together.
        lean.go(to: isCalm ? 0 : 0.34 * pull, pace: pull > 0.1 ? 1.5 : 3, damping: 0.9, dt: dt)
        // Nothing jumps when this begins again, because every factor below is in hundredths.
        let angle = Float(orbit.truncatingRemainder(dividingBy: 200 * .pi))
        let eye = SIMD3(
            (isCalm ? 0.15 : 0.35) * sin(angle), (isCalm ? 0.055 : 0.12) * sin(0.71 * angle + 0.6),
            0.07 * sin(0.43 * angle) + lean.value)
        // It goes around what it looks at, so what is near passes in front of what is far.
        let ahead = simd_normalize(
            SIMD3(0.03 * sin(0.31 * angle) - 0.9 * eye.x, -0.9 * eye.y, 2.9 - eye.z))
        let right = simd_normalize(simd_cross(SIMD3(0.035 * sin(0.37 * angle), 1, 0), ahead))
        let up = simd_cross(ahead, right)
        let high = Self.high(aspect: aspect)
        frame.eye = SIMD4(eye, Self.lens)
        frame.right = SIMD4(right, aspect * high)
        frame.up = SIMD4(up, high)
        frame.ahead = SIMD4(ahead, 0)
        let last = before ?? frame
        (frame.eyeBefore, frame.rightBefore) = (last.eye, last.right)
        (frame.upBefore, frame.aheadBefore) = (last.up, last.ahead)
    }

    /// How many beats the camera has gone on.
    private mutating func spin(_ u: VizUniforms, _ dt: Double, isCalm: Bool) -> Double {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        if count != beat { (beat, strength) = (count, u.beatStrength) }
        if u.clockConfidence > 0 {
            let at = count + (isCalm ? phase : NightRide.way(phase: phase, strength: Double(strength)))
            defer { place = at }
            // No further than a beat, because the Count can jump.
            return min(max(at - (place ?? at), 0), 1)
        }
        place = nil
        if u.beatHit > 0.5 { (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat)) }
        let pace = Double(u.bpm) / 60
        defer { sinceKick += dt }
        return NightRide.roll(sinceKick + dt, pace: pace, strength: kick)
            - NightRide.roll(sinceKick, pace: pace, strength: kick)
    }

    /// Light sets out from the star on every Pulse, or on every other one with Reduce Motion.
    private mutating func send(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        for index in waves.indices { waves[index].age += dt }
        guard u.beatHit > 0.5 else { return }
        let (inBar, perBar) = u.clockConfidence > 0 ? (Int(u.beatInBar), Int(u.beatsPerBar)) : (kicks % 4, 4)
        kicks += 1
        guard !isCalm || NightRide.isLitInCalm(inBar, of: perBar) else { return }
        let loud = u.clockConfidence > 0 ? 1 : 0.20 + 0.85 * u.energy
        // Close to three a second they are close to a flicker, and less light is more.
        let often = min(125 / max(u.bpm, 1), 1)
        let light = loud * often * (1 - exp(-1.6 * u.beat)) * (inBar == 0 ? 1.15 : 1)
        waves.insert((0, light, front > 0.8 ? next : here), at: 0)
        waves = Array(waves.prefix(4))
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
