import Foundation
import simd

/// The fire of Holidays and what stands around it: what there is to burn and where, how the logs lie, which sparks fly,
/// what the lights in the garland do and which candles are lit. The gas itself is on the GPU, in Holidays.metal.
///
/// It takes the uniforms and the bands of a frame and gives back steps of a sixtieth of a second, none or several, so
/// the fire burns alike at any frame rate. There is no color in it, so another Palette or cover changes nothing here.
nonisolated struct HearthFire {
    /// One step of the gas. Mirrored by `HearthStep` in Holidays.metal.
    struct Step: BitwiseCopyable {
        /// Where each of the four logs begins and ends, and how thick it is there.
        var logs = [8 of SIMD4<Float>](repeating: SIMD4(repeating: 0))
        /// What the wood gives off from left to right.
        var feed = [16 of Float](repeating: 1)
        /// How far the gas goes, in seconds.
        var dt: Float = HearthFire.stepLength
        var number: Float = 0
        var supply: Float = 0.72
        /// How fast hot gas goes up.
        var lift: Float = 32
        /// What a beat adds at the foot of the flames.
        var puff: Float = 0
        /// How fast it burns out.
        var wear: Float = 2.9
        /// How much of it comes out of the coals and not out of the logs.
        var bed: Float = 0.3
        /// The sparks that begin in this step: the number of the first, how many, and how hard they are thrown.
        var firstSpark: Float = 0
        var sparks: Float = 0
        var throwing: Float = 0
        /// 1 when they come out of a log that breaks, in the middle, and 0 from anywhere.
        var isBreak: Float = 0
    }

    /// What the picture gets to know besides.
    struct Look {
        var logs = [8 of SIMD4<Float>](repeating: SIMD4(repeating: 0))
        /// How bright each of the four wires is.
        var wires = SIMD4<Float>(repeating: 0.6)
        /// How bright each candle is.
        var candles = SIMD4<Float>(repeating: 1)
        /// The light that runs along the chain: how far it is from the middle, in meters, and how strong.
        var wave = SIMD2<Float>(0, 0)
        /// How much the coals and the cracks in the wood glow.
        var glow: Float = 0.6
        /// What the last beat adds to the light of the fire.
        var swell: Float = 0
        /// Which colors the chain has, the ones it had before, and how much of the new ones there is.
        var scheme: Int = 0
        var former: Int = 0
        var turned: Float = 1
    }

    static let stepLength: Float = 1.0 / 60
    static let mostSteps = 4
    static let sparkCount = 1024
    /// Seconds without a beat until the chain glows up and down by itself.
    static let patience: Float = 1.1
    /// How fast a light runs along the chain, in meters per second. It is at the ends of the garland after a third of a
    /// second, and then goes on up the tree.
    static let running: Float = 2.9

    /// Four ways for the two upper logs to lie. Each breaks into the next one. The lower two stay where they are.
    private static let poses: [[SIMD4<Float>]] = [
        [
            SIMD4(-0.255, 0.235, -0.120, 0.041), SIMD4(0.115, 0.315, -0.330, 0.036),
            SIMD4(0.270, 0.245, -0.150, 0.034), SIMD4(-0.020, 0.365, -0.270, 0.029),
        ],
        [
            SIMD4(-0.215, 0.320, -0.325, 0.041), SIMD4(0.205, 0.230, -0.110, 0.036),
            SIMD4(0.300, 0.250, -0.330, 0.034), SIMD4(0.010, 0.345, -0.170, 0.029),
        ],
        [
            SIMD4(-0.290, 0.245, -0.300, 0.041), SIMD4(0.080, 0.300, -0.130, 0.036),
            SIMD4(0.255, 0.245, -0.110, 0.034), SIMD4(-0.070, 0.355, -0.300, 0.029),
        ],
        [
            SIMD4(-0.200, 0.235, -0.115, 0.041), SIMD4(0.200, 0.305, -0.300, 0.036),
            SIMD4(0.050, 0.350, -0.150, 0.034), SIMD4(-0.280, 0.255, -0.330, 0.029),
        ],
    ]
    private static let lower: [SIMD4<Float>] = [
        SIMD4(-0.350, 0.195, -0.335, 0.058), SIMD4(0.345, 0.188, -0.325, 0.053),
        SIMD4(-0.320, 0.178, -0.165, 0.044), SIMD4(0.325, 0.182, -0.155, 0.048),
    ]

    /// The patterns that a chain knows: whether a wire is lit in a step.
    private static let patterns: [@Sendable (_ wire: Int, _ step: Int) -> Bool] = [
        { $0 == $1 & 3 },  // one after the other …
        { ($0 + $1) & 1 == 0 },  // every other one
        { $0 == $1 & 3 || $0 == ($1 + 1) & 3 },  // two at a time
        { $0 == 3 - $1 & 3 },  // … and back
        { $0 <= $1 & 3 },  // more and more of them
        { $0 != $1 & 3 },  // all but one
    ]
    /// Which four of them a Section has, a bar each. No two are the same.
    private static let programs = [[0, 1, 3, 2], [1, 0, 4, 3], [2, 5, 1, 0], [4, 1, 5, 3]]
    /// Which candles a Section has lit.
    private static let candlesLit: [SIMD4<Float>] = [
        [1, 0, 1, 1], [1, 1, 1, 1], [0, 1, 0, 1], [1, 1, 0, 0],
    ]

    private var afterglow = Afterglow()
    private(set) var look = Look()
    /// The time since the last step, in seconds. It begins halfway between two steps. If it were on the border of one,
    /// the smallest unevenness of `dt` made frames with no step at all and then some with two.
    private var ahead = Self.stepLength / 2
    private(set) var number = 0
    private var supply: Float = 0.8
    /// How far the fire has burned down before a Drop, 0 to 1, and how much it flares up after one.
    private(set) var hold: Float = 0
    private(set) var surge: Float = 0
    private var sinceDrop = Float(SongMoment.farAway)
    private var silence: Float = 0

    private var pose = 0
    private var tumble = Spring(value: 1)

    private var sparksDue: Float = 0
    private var firstSpark = 0
    /// Seconds for which a broken log still throws sparks, and how many of them in a second.
    private var fountain: (left: Float, rate: Float) = (0, 0)

    private(set) var chainStep = 0
    private var place: Float?
    private var pace: Float = 1
    private var sinceStep: Float = 0
    private var glides: Float = 1
    /// The beat that is on, and how long ago the last light set out along the chain, in seconds, and how strong it is.
    private var beat: Float?
    private var wave: (age: Float, strength: Float) = (10, 0)
    private var glide: Float = 0
    /// Whether the first frame is still to come.
    private var isNew = true
    private var sinceSection: Float = 60
    private var blaze: Float = 0
    /// Which candles are lit, and how high they burn.
    private var lit = SIMD4<Float>(repeating: 1)
    private var flare: Float = 0.7

    init() { look.logs = logs }

    /// Steps of a fire that burns by itself, for the one that is there when the picture appears.
    static func warm(from number: Int, count: Int) -> [Step] {
        let logs = HearthFire().logs
        return (0..<count).map { index in
            var step = Step()
            step.logs = logs
            step.number = Float(number + index)
            return step
        }
    }

    /// The four logs, on their way from one pose into the next.
    private var logs: [8 of SIMD4<Float>] {
        let from = Self.poses[(pose + Self.poses.count - 1) % Self.poses.count], to = Self.poses[pose]
        let way = tumble.value
        // It jumps a little, and comes down with a thump.
        let hop = 0.05 * max(sin(.pi * min(max(way, 0), 1)), 0)
        var all = [8 of SIMD4<Float>](repeating: SIMD4(repeating: 0))
        for i in 0..<4 {
            all[i] = Self.lower[i]
            all[4 + i] = simd_mix(from[i], to[i], SIMD4(repeating: way)) + SIMD4(0, hop, 0, 0)
        }
        return all
    }

    /// The next frame.
    mutating func go(_ u: VizUniforms, _ snapshot: AudioSnapshot, sparks: Float, height: Float) -> [Step] {
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let slow = afterglow.soften(u, snapshot)
        silence = u.level < 0.02 ? silence + dt : 0

        // The Build and the Drop.
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        // Where only the Hits lead nobody knows of a Drop, but one hears the bass come back.
        let comesBack = u.riseHit > 0.5 && !isDrop
        let building = silence > 1.5 ? 0 : smooth(0.04, 0.5, u.build)
        hold += (building - hold) * (1 - exp(-dt / (building > hold ? 0.5 : 0.25)))
        surge *= exp(-dt / 2.2)
        fountain.left -= dt
        blaze *= exp(-dt / 0.6)
        if isDrop || comesBack {
            let strength: Float = isDrop ? 1 : 0.8
            surge = max(surge, strength)
            hold = 0
            if !isCalm {
                pose = (pose + 1) % Self.poses.count
                tumble = Spring(value: 0, velocity: 2)
                fountain = (0.45, 520)
                blaze = strength
            }
        }
        tumble.go(to: 1, pace: 13, damping: 0.5, dt: dt)
        look.logs = logs

        // The fire is as large as the music is loud. The automatic gain makes every part of a song as loud as the
        // next, and only the Energy knows better, also where nobody listens for the beat. `Afterglow` has a high
        // Sensitivity in its values already, and leaves a low one to whoever reads them.
        let gain = min(slow.uniforms.sensitivity, 1)
        func heard(_ value: Float) -> Float { min(value * gain, 1) }
        let loud = heard(slow.uniforms.level * 1.25), bass = heard(slow.uniforms.bass)
        let energy = Self.heard(u.energy, u.sensitivity)
        let wanted =
            (0.51 + 0.06 * loud + 0.12 * bass + 0.46 * energy * energy) * (1 - 0.84 * hold) + 0.42 * surge
        supply += (wanted - supply) * (1 - exp(-dt / (wanted > supply ? 0.12 : 0.5)))
        let pulse = max(u.beat - 0.3, 0) / 0.7
        look.glow = 0.15 + 1.20 * bass + 0.60 * hold + 0.30 * surge
        look.swell = u.beat

        chain(u, dt, isCalm)
        // The candles light much of the wall, so they follow the treble slowly.
        flare += (0.35 + 1.50 * heard(slow.uniforms.treble) - flare) * (1 - exp(-dt / 0.2))
        look.candles = lit * flare

        // Steps of the gas.
        ahead += dt
        var steps: [Step] = []
        var step = Step()
        step.logs = look.logs
        for k in 0..<16 {
            let x: Float = 0.331 + 0.338 * Float(k) / 15
            let band = slow.snapshot.bands.isEmpty ? 0 : Self.band(slow.snapshot.bands, x)
            step.feed[k] = 0.70 + 0.80 * heard(band)
        }
        let height = min(max(height, 0.3), 1.8)
        step.supply = supply * (0.55 + 0.45 * height)
        step.lift = 32 * (0.45 + 0.55 * height)
        step.wear = 2.9 / (0.4 + 0.6 * height)
        step.puff = pulse
        step.bed = 0.25 + 0.5 * hold
        // A fire of this size puffs by itself, about twice a second. Here the beat sets the pace: the gas hurries
        // when it comes and takes its time until the next.
        let speed = pow(max(u.speed, 0.1), 0.6) * (isCalm ? 0.8 : 1)
        step.dt = Self.stepLength * speed * (0.52 + 0.45 * u.beat)
        while ahead >= Self.stepLength, steps.count < Self.mostSteps {
            ahead -= Self.stepLength
            number += 1
            // It wraps so late that nobody waits for it, and before a Float can't count by ones.
            step.number = Float(number % 1_000_000)
            throwSparks(&step, u, sparks, isCalm)
            steps.append(step)
        }
        // What is still left after a long frame isn't caught up on.
        if ahead >= Self.stepLength { ahead = Self.stepLength / 2 }
        return steps
    }

    private mutating func throwSparks(_ step: inout Step, _ u: VizUniforms, _ share: Float, _ isCalm: Bool) {
        let treble = Self.heard(max(u.treble, 0.6 * u.presence + 0.4 * u.air), u.sensitivity)
        let hat = Self.heard(u.trebleBeat, u.sensitivity)
        var rate = 5 + 46 * treble + 26 * hat + 24 * max(u.beat - 0.4, 0)
        rate *= 1 - 0.7 * hold
        if isCalm { rate = 4 + 10 * treble }
        let breaks = fountain.left > 0
        if breaks { rate += fountain.rate }
        sparksDue += rate * share * Self.stepLength
        let count = min(Int(sparksDue), 64)
        sparksDue = min(sparksDue - Float(count), 1)
        (step.firstSpark, step.sparks) = (Float(firstSpark), Float(count))
        step.throwing = breaks ? 1 : 0.25 * u.beat
        step.isBreak = breaks ? 1 : 0
        firstSpark = (firstSpark + count) % Self.sparkCount
    }

    private mutating func chain(_ u: VizUniforms, _ dt: Float, _ isCalm: Bool) {
        // Colors and candles go with the Section. One that begins while they are still turning has to wait until they
        // are there, or the bulbs would jump.
        sinceSection += dt
        let section = Int(u.section) & 0xFFFF
        if isNew {
            isNew = false
            (look.scheme, look.former) = (section, section)
            lit = Self.candlesLit[section % Self.candlesLit.count]
        } else if section != look.scheme, look.turned == 1 {
            (look.former, look.scheme) = (look.scheme, section)
            sinceSection = 0
        }
        look.turned = smooth(0, isCalm ? 4 : 1.2, sinceSection)
        lit += (Self.candlesLit[look.scheme % Self.candlesLit.count] - lit) * (1 - exp(-dt / 0.9))

        // Before a Drop it runs twice and four times as fast. By the time it is twice as fast, nobody counts.
        let build = silence > 1.5 ? 0 : u.build
        let wanted: Float = isCalm || build < 0.12 ? 1 : build < 0.36 ? 2 : 4
        let now = floor(u.beats * pace + 0.0005)
        sinceStep += dt
        var steps = false
        if let place, place != now {
            chainStep += 1
            sinceStep = 0
            steps = true
        }
        if wanted != pace, steps || sinceStep > 0.5 { pace = wanted }
        place = floor(u.beats * pace + 0.0005)

        // Where no beat comes, each wire glows up and down in its turn.
        let isWaiting = sinceStep > Self.patience || u.beatStrength < 0.05
        glides += ((isWaiting ? 1 : 0) - glides) * (1 - exp(-dt / (isWaiting ? 0.7 : 0.08)))
        glide = (glide + dt * 0.21).truncatingRemainder(dividingBy: 1)

        // On the first beat of a bar, and for eight beats after a Drop on every one, a light runs from the middle to both
        // ends. The wires hold back a little there, or it would get lost among them.
        let strength = min(1, 1.6 * u.beatStrength), this = floor(u.beats)
        let isFirst = u.beatInBar < 0.5 || (u.sinceDrop < 8 && u.sinceDrop >= 0)
        wave.age += dt
        if let beat, beat != this, isFirst, !isCalm, wave.age > 0.2 {
            wave = (u.beatPhase * 60 / max(u.bpm, 30), strength)
        }
        beat = this
        look.wave = SIMD2(
            Self.running * wave.age, wave.strength * (1 - glides) * (1 - smooth(0.40, 0.62, wave.age)))

        let program = Self.programs[look.scheme % Self.programs.count]
        let pattern = Self.patterns[program[Int(max(u.bar, 0)) % program.count]]
        // At six or eight steps a second the light on the garland mustn't come and go as much, or it flashes. The bulbs
        // follow a steep curve, so one still sees them race.
        let (most, least): (Float, Float) = pace > 2 ? (0.5, 0.58) : (0.9, 0.74)
        for wire in 0..<4 {
            let isOn = pattern(wire, chainStep)
            // A bulb lights up at once and goes out as a wire cools.
            let kick = isCalm ? 0 : exp(-sinceStep / 0.13) * strength * (isFirst ? 0.4 : 1)
            let onBeat = isOn ? 0.92 + most * kick : 0.92 - least * strength
            let alone = 0.62 + 0.36 * sin(2 * .pi * (glide + Float(wire) / 4))
            var target = onBeat + (alone - onBeat) * glides
            target += 0.9 * blaze
            let quick: Float = isCalm ? 0.5 : target > look.wires[wire] ? 0.022 : 0.15
            look.wires[wire] += (target - look.wires[wire]) * (1 - exp(-dt / quick))
        }
    }

    private func smooth(_ low: Float, _ high: Float, _ x: Float) -> Float {
        let t = min(max((x - low) / (high - low), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// As `heard` in Shared.h.
    private static func heard(_ value: Float, _ sensitivity: Float) -> Float {
        let gain = min(max(sensitivity, 0), 3), v = min(max(value, 0), 1)
        return gain <= 1 ? v * gain : 1 - pow(1 - v, gain)
    }

    /// As `bandAt` in Shared.h.
    private static func band(_ bands: [Float], _ x: Float) -> Float {
        let place = min(max(x, 0), 0.9999) * Float(bands.count - 1)
        let index = Int(place)
        return bands[index] + (bands[min(index + 1, bands.count - 1)] - bands[index]) * (place - Float(index))
    }
}
