import Foundation
import simd

/// What the threads of Mycelium are up to: how they steer, what they are fed, where the light comes
/// from and how far the rings have run. The threads themselves are on the GPU, in Mycelium.metal.
///
/// They grow in steps of a sixtieth of a second, however many frames there are, and `steps` says how
/// many of them belong to this one.
nonisolated struct MyceliumGrowth {
    /// What the shaders get to know of it. Mirrored by `MyceliumFrame` in Mycelium.metal. Whatever comes in
    /// threes is for the colonies of bass, middle and treble.
    struct Frame: Equatable {
        /// The last four rings of light: seconds since they left the heart, and how bright they were.
        var waveAge = SIMD4<Float>(repeating: MyceliumGrowth.gone)
        var waveLight = SIMD4<Float>(repeating: 0)
        /// How far ahead a tip smells, in texels of the field. A thick thread comes of a long reach.
        var reach = SIMD3<Float>(26, 14, 6)
        /// How much it keeps to the way out from the heart, or to one that is `slant` radians off it.
        var lean = MyceliumGrowth.moods[0].lean
        var slant = SIMD3<Float>(repeating: 0)
        /// How loud its third of the spectrum is.
        var feed = SIMD3<Float>(repeating: 0.5)
        /// How high the noise is at the edge of a clearing: where threads begin and where all of them are
        /// there, for the middle and then for the treble. The bass has no clearings.
        var edges = SIMD4<Float>(0.2, 0.46, 0.42, 0.74)
        /// Where in the canvas everything runs together, 0...1 from the top left, and from which side it
        /// is lit.
        var heart = MyceliumGrowth.places[0]
        var light = MyceliumGrowth.toward(MyceliumGrowth.lights[0])
        /// Where in the noise the clearings are.
        var clearing = SIMD2<Float>(7, 0)
        /// How much a tip goes astray, and how many colonies keep to themselves.
        var wander: Float = 0.5
        var colonies: Float = 3
        /// How hard everything is drawn to the heart, how large the knot is that comes of it, 1 at the most,
        /// how far that turns in a step, in radians, and how hard all of it is thrown away again.
        var gather: Float = 0
        var knot: Float = 1
        var whirl: Float = 0
        var burst: Float = 0
        /// How many of the tips that leave the picture begin again at the heart, what makes up for steps that
        /// are more or fewer than sixty a second, and how much of its usual way a tip goes in a step.
        var reborn: Float = MyceliumGrowth.reborn
        var force: Float = 1
        var stroke: Float = 1
        /// How loud it is, slowly, how many of the tips are awake, and how hot the heart is right before a
        /// Drop.
        var glow: Float = 0.4
        var awake: Float = 0.7
        var heat: Float = 0
        /// 1 with Reduce Motion: a ring lights up what it runs over and doesn't push it.
        var calm: Float = 0
        /// Where in `frame.music.past` this moment is, and how much Sensitivity adds to it.
        var now: Float = 0
        var loud: Float = 1
        /// How much of what one sees is new in this frame.
        var share: Float = 1
        /// How bright the music is that runs through the threads, and how much whatever a Drop throws out glows if it has
        /// no ring of its own.
        var flow: Float = 1
        var ember: Float = 0
    }

    /// The four ways to grow. One takes over from another every four bars, and each Section begins with
    /// another one.
    struct Mood {
        var lean: SIMD3<Float>
        var slant: SIMD3<Float>
    }
    static let moods = [
        // Thick threads run out from the heart, and nets hang between them.
        Mood(lean: SIMD3(0.08, 0, 0), slant: SIMD3(0, 0, 0)),
        // Rivers: everything runs out.
        Mood(lean: SIMD3(0.12, 0.10, 0.06), slant: SIMD3(0, 0, 0)),
        // A web: the thin ones run across.
        Mood(lean: SIMD3(0.12, 0.12, 0.10), slant: SIMD3(0, .pi / 2, .pi / 2)),
        // A whirl. It turns the other way in every other Section.
        Mood(lean: SIMD3(0.13, 0.11, 0.08), slant: SIMD3(0.95, 0.95, 0.95)),
    ]
    /// Where the heart is and from where the light comes, in one Section after the other.
    static let places: [SIMD2<Float>] = [
        SIMD2(0.50, 0.50), SIMD2(0.40, 0.55), SIMD2(0.59, 0.45), SIMD2(0.56, 0.57),
    ]
    static let lights: [Float] = [-2.16, -0.85, -2.60, -1.30]

    /// The age of a ring that isn't there.
    static let gone: Float = 100
    /// How long a ring lasts.
    static let lifetime: Float = 1.6
    /// The least there is between a ring and that of the next beat, in seconds. Between two Pulses there is always a
    /// little more.
    static let apart: Float = 0.3
    /// More than three rings in this time flash. It is a second and a little more to be safe.
    static let moment: Float = 1.1
    static let stepsPerSecond = 60.0
    /// More than this a frame doesn't catch up on: after a hitch they would only make the next one.
    static let mostSteps = 6
    private static let leastPace: Float = 0.5
    private static let reborn: Float = 0.25
    private static let rest: Float = 0.35

    /// How many steps this frame has, and the number of the first of them.
    private(set) var steps = 0
    private(set) var tick: UInt32 = 0
    private var due = 0.0

    private var waves: [(age: Float, light: Float)] = []
    /// How much what the last Drop threw out glowed at first.
    private var thrown: Float = 0
    private(set) var frame = Frame()
    /// Which clearings the first Section has.
    private let firstClearing: Int
    /// For which clearing, heart and canvas `frame.edges` are.
    private var cleared = SIMD8<Float>(repeating: .nan)
    private var lightAngle = Self.lights[0]
    private var sinceDrop = Self.gone
    /// `sinceDrop` in beats, as the uniforms had it last.
    private var countedDrop = Self.gone

    /// `net` is the one that the tips begin on. With another one the clearings are elsewhere, too.
    init(net: UInt32 = 0) {
        firstClearing = Int(net % 16)
        frame.clearing = Self.clearing(firstClearing, 0)
        clear(aspect: 1.6)
    }

    /// `now` is `MusicTextures.now`. On the main actor, as reading an Option by its slot is.
    @MainActor mutating func advance(_ u: VizUniforms, now: Float) -> Frame {
        let dt = min(max(u.dt, 0), 0.1)
        // The middle that a Drop leaves empty has to fill again, however slow everything is. And in a knot
        // nothing runs about, because with a high Speed that flashed.
        let wanted = u.speed - max(u.speed - 1, 0) * min(frame.gather, 1)
        let speed = max(wanted, exp(-sinceDrop / 3), 0.05)
        tick &+= UInt32(steps)
        // With a low Speed they are smaller as well, because a handful of long ones a second would jerk.
        let pace = max(speed, Self.leastPace)
        due += Double(dt * pace) * Self.stepsPerSecond
        steps = min(Int(due), Self.mostSteps)
        due -= due.rounded(.down)
        // How rings run and what Builds and Drops do goes by the music and not by Speed.
        frame.force = 1 / pace
        frame.stroke = speed / pace
        frame.calm = u.reduceMotion > 0.5 ? 1 : 0
        frame.now = now
        frame.loud = max(u.sensitivity, 0)
        // Threads that move this fast nearly flash by themselves. So with a high Speed one sees more of where
        // they were a moment ago, and the rings are dimmer.
        let haste = max(speed - 1, 0)
        frame.share = 1 - exp(-dt / (0.12 + 0.04 * haste))

        // With a map it can go back a little without a Drop, when somebody finds out where in the song it is.
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: countedDrop)
        countedDrop = u.sinceDrop
        sinceDrop = isDrop ? 0 : min(sinceDrop + dt, Self.gone)
        let gain = max(u.sensitivity, 0)
        // They are dimmer on a knot, too, which has all the light of the picture in one place, and most of all
        // when it winds up. And with a low Sensitivity, because the threads are, and with a long Reach, which makes
        // sheets of them. A high one makes all threads bright, so there the rings have to be dimmer as well.
        let breadth = max(u[parameter: MyceliumVisualizer.Opt.reach] - 1, 0)
        let knotted = isDrop ? 0 : max(0.35 * min(frame.gather, 1), 0.5 * Self.tight(u))
        let dimmed =
            (1 - knotted) * (0.5 + 0.5 * min(gain, 1))
            / ((1 + 0.5 * haste) * (1 + 0.45 * breadth) * (1 + 0.2 * max(gain - 1, 0)))
        // Without Relief a thread has no dark side, so all of its width lights up. A small window flashed twice a
        // beat then, once from the ring and once from the music that comes after it.
        let relief = u[parameter: MyceliumVisualizer.Opt.relief]
        frame.flow = (0.5 + 0.5 * min(max(relief, 0), 1)) / (1 + 0.45 * breadth)
        send(u, isDrop: isDrop, dimmed: dimmed, dt)
        gather(u, dt)
        frame.burst = exp(-3.5 * sinceDrop) * (1 - 0.6 * frame.calm)
        frame.ember = thrown * frame.burst
        frame.reborn = Self.reborn + 0.45 * exp(-sinceDrop / 4)
        steer(u, dt)

        // A Sensitivity above 1 lifts what is quiet and leaves what is loud where it is.
        func heard(_ value: Float) -> Float {
            gain > 1 ? value * gain / (1 + value * (gain - 1)) : value * gain
        }
        let thirds = SIMD3(heard(u.bass), heard(u.mid), heard(min(1.7 * u.treble, 1)))
        // A colony without its third starves while the others feast. In silence all of them live on a little.
        let music = simd_smoothstep(0.02, 0.15, u.level)
        let feed = Self.rest + (thirds - Self.rest) * music
        for colony in 0..<3 { follow(&frame.feed[colony], feed[colony], up: 0.06, down: 0.6, dt) }
        follow(&frame.glow, 0.5 * min(u.level, 1) + 0.5 * u.energy, up: 0.35, down: 1.2, dt)
        follow(&frame.awake, 0.52 + 0.58 * simd_smoothstep(0.15, 0.75, u.energy), up: 0.5, down: 1.5, dt)
        return frame
    }

    /// A ring for every Pulse. They run on by the time and not by the Count, which waits when only the
    /// Hits lead.
    private mutating func send(_ u: VizUniforms, isDrop: Bool, dimmed: Float, _ dt: Float) {
        for index in waves.indices { waves[index].age += dt }
        let isAlone = waves.first.map { $0.age >= Self.apart } ?? true
        if isDrop {
            // Hardly brighter than the others. With twice their light and a flare at the heart, macOS took a
            // Drop for a flash, because everything around the knot is dark. `beatStrength` is low with Reduce
            // Motion, when macOS is to dim flashing lights and while the clock isn't sure.
            let light = min(max(u.beatStrength, 0), 1) * dimmed
            // On a first play a Drop is known a moment after its beat, whose ring is on its way by then. In a fast
            // song another one right behind it is the fourth within a second, and all of them run over the same
            // knot. So there the one of the beat gets the light, and what flies out glows. With a ring as well that would
            // be too much.
            if isAlone || waves.count(where: { $0.age < Self.moment }) < 3 {
                waves.insert((0, 1.2 * light), at: 0)
                thrown = 0
            } else {
                waves[0].light = max(waves[0].light, 1.2 * light)
                thrown = light
            }
        } else if u.beatHit > 0.5, isAlone {
            waves.insert((0, u.beat * dimmed), at: 0)
        }
        waves = Array(waves.filter { $0.age < Self.lifetime }.prefix(4))
        for index in 0..<4 {
            let wave = index < waves.count ? waves[index] : (Self.gone, 0)
            (frame.waveAge[index], frame.waveLight[index]) = wave
        }
    }

    /// What a Build does. On a first play `build` stays around a half. With a map it gets to 1, and then
    /// everybody knows when the Drop comes: the knot turns, and over the last four beats it winds up to half
    /// its size, faster and faster, while its heart gets hot.
    private mutating func gather(_ u: VizUniforms, _ dt: Float) {
        let tight = Self.tight(u), last = pow(simd_clamp(1 - u.toDrop / 4, 0, 1), 1.5)
        follow(
            &frame.gather, simd_smoothstep(0.04, 0.55, u.build) + 0.5 * tight + 0.5 * last, up: 0.5,
            down: 0.02, dt)
        // With Reduce Motion the throw is too weak to open a small knot again.
        follow(&frame.knot, frame.calm > 0 ? 1.9 : 1 - 0.6 * last, up: 0.05, down: 0.1, dt)
        follow(&frame.heat, last, up: 0.1, down: 0.3, dt)
        let turn = Self.side(u) * (0.1 * tight + 0.7 * last) * (1 - frame.calm) / Float(Self.stepsPerSecond)
        frame.whirl += (turn - frame.whirl) * (1 - exp(-dt / 0.1))
    }

    /// Which way things turn in this Section.
    private static func side(_ u: VizUniforms) -> Float { Int(u.section) % 2 == 0 ? 1 : -1 }

    /// Which way they grow, and what is different in another Section.
    @MainActor private mutating func steer(_ u: VizUniforms, _ dt: Float) {
        let section = max(Int(u.section), 0)
        let mood = Self.moods[(section + max(Int(u.bar / 4), 0)) % Self.moods.count]
        let whirl = Self.moods[3]
        // Wander at its default leaves the mood as it is.
        let wander = u[parameter: MyceliumVisualizer.Opt.wander]
        let hold = 1.4 / (1 + 0.8 * max(wander, 0))
        // Before a Drop that everybody sees coming, all of them wind up.
        let tight = Self.tight(u)
        // What a Drop throws out runs on for a moment. Then the thin ones turn aside, one colony to the left
        // and one to the right. All in the same way, they would lie side by side like the spokes of a wheel.
        let aside = exp(-sinceDrop / 1.5)
        let lean =
            simd_mix(mood.lean, whirl.lean, SIMD3(repeating: tight)) * hold
            + SIMD3(0.16 * exp(-2 * sinceDrop), 0.12 * aside, 0.12 * aside)
        let side = Self.side(u)
        let slant = simd_mix(
            simd_mix(
                mood.slant.x == 0 ? mood.slant : side * mood.slant, side * SIMD3(0, 0.8, -0.8),
                SIMD3(repeating: aside)),
            side * whirl.slant, SIMD3(repeating: tight))
        let ease = 1 - exp(-dt / 0.8)
        frame.lean += (lean - frame.lean) * ease
        frame.slant += (slant - frame.slant) * ease
        frame.reach =
            Frame().reach * u[parameter: MyceliumVisualizer.Opt.reach] * (1 + aside * SIMD3(0.2, 1.0, 1.5))
        frame.wander = wander
        frame.colonies = u[parameter: MyceliumVisualizer.Opt.colonies] + 1

        if frame.calm == 0 {
            let place = Self.places[section % Self.places.count]
            frame.heart += (place - frame.heart) * (1 - exp(-dt / 2.5))
        }
        lightAngle += (Self.lights[section % Self.lights.count] - lightAngle) * (1 - exp(-dt / 1.5))
        frame.light = Self.toward(lightAngle)
        frame.clearing = Self.clearing(firstClearing + section % 16, tick)
        clear(aspect: u.resolution.x / max(u.resolution.y, 1))
    }

    /// Asks the noise all over the canvas how high it is, so that each of the two thin colonies has as much
    /// room in every clearing. With the same heights for all of them, some left the hairs next to nothing for
    /// a whole Section. They hardly move, so this isn't worked out again in every frame.
    private mutating func clear(aspect: Float) {
        let place = SIMD8(
            lowHalf: SIMD4(lowHalf: 50 * frame.clearing, highHalf: 100 * frame.heart),
            highHalf: SIMD4(100 * aspect, 0, 0, 0)
        ).rounded(.toNearestOrEven)
        guard place != cleared else { return }
        cleared = place
        let (columns, rows) = (16, 10)
        // One in ten places has nothing of the middle, and one in three nothing of the treble.
        let shares: [(from: Float, to: Float)] = [(0.10, 0.40), (0.35, 0.65)]
        let asides = [frame.clearing, SIMD2(frame.clearing.y, frame.clearing.x) + 31]
        for (index, (aside, share)) in zip(asides, shares).enumerated() {
            let heights = (0..<columns * rows).map { cell in
                let place = SIMD2(Float(cell % columns) + 0.5, Float(cell / columns) + 0.5)
                let uv = place / SIMD2(Float(columns), Float(rows))
                return Self.noise(2.3 * (uv - frame.heart) * SIMD2(aspect, 1) + aside)
            }.sorted()
            func height(_ share: Float) -> Float { heights[Int(share * Float(heights.count - 1))] }
            frame.edges[2 * index] = height(share.from)
            frame.edges[2 * index + 1] = max(height(share.to), height(share.from) + 0.02)
        }
    }

    /// `myceliumNoise` in Mycelium.metal, to the last digit but one.
    static func noise(_ point: SIMD2<Float>) -> Float {
        func scatter(_ x: Int32, _ y: Int32) -> Float {
            let cell = UInt32(bitPattern: x) &* 1_597_334_677 ^ UInt32(bitPattern: y) &* 3_812_015_801
            let state = cell &* 747_796_405 &+ 2_891_336_453
            let word = ((state >> ((state >> 28) + 4)) ^ state) &* 277_803_737
            return Float((word >> 22) ^ word) / 4_294_967_296
        }
        let whole = point.rounded(.down)
        let part = point - whole
        let f = part * part * (3 - 2 * part)
        let (x, y) = (Int32(whole.x), Int32(whole.y))
        let near = simd_mix(scatter(x, y), scatter(x + 1, y), f.x)
        return simd_mix(near, simd_mix(scatter(x, y + 1), scatter(x + 1, y + 1), f.x), f.y)
    }

    /// They drift to and fro within some minutes, and another Section has others. The noise is only good near
    /// zero, so they don't drift away for good.
    static func clearing(_ section: Int, _ tick: UInt32) -> SIMD2<Float> {
        SIMD2(7 + 13.7 * Float(section % 16), Float(12 * sin(Double(tick) / 48_000)))
    }

    /// How close a Drop is that is known ahead.
    private static func tight(_ u: VizUniforms) -> Float { simd_smoothstep(0.55, 1, u.build) }

    static func toward(_ angle: Float) -> SIMD2<Float> { SIMD2(cos(angle), sin(angle)) }

    /// `up` and `down` are the seconds that two thirds of the way take.
    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
