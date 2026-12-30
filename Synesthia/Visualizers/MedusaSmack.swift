import Foundation
import simd

/// A smack is what a group of jellyfish is called. This is the part of Medusa that has a memory: when each of them
/// takes a stroke, where it is, and what it has done in the last seconds. The rest is in Medusa.metal.
///
/// Everything that hangs from a jellyfish follows the way that its bell has taken through the water, as a rope does
/// that is towed. So a tentacle needs no simulation. A point of it is where the bell was a moment ago, and how long ago
/// says how far down it is. That is what the knots are for.
///
/// It takes the uniforms and the bands and nothing else, so it goes by the clock that they were made with.
nonisolated struct MedusaSmack {
    /// One moment in the life of one jellyfish. Mirrored by `MedusaKnot` in Medusa.metal.
    struct Knot: Equatable {
        /// How far it has got through the water, in 1/65,536 of a unit. Whole numbers that start over, because only the
        /// difference between two of them counts, and that stays exact all night.
        var x: Int32 = 0
        var y: Int32 = 0
        var z: Int32 = 0
        /// 1 is a bell that has closed for a full stroke, 0 one at rest, and below that it is spread wide.
        var squeeze: Float = 0
        /// Which way is up for it.
        var upX: Float = 0
        var upY: Float = 1
        var upZ: Float = 0
        /// How loud the lower, the middle and the upper third of its bands are.
        var low: Float = 0
        var middle: Float = 0
        var high: Float = 0
        /// The light that a stroke sends down.
        var pulse: Float = 0
        /// `squeeze` as it reaches what hangs from the edge: softer and a little later.
        var slack: Float = 0
    }

    /// One jellyfish as it is drawn. Mirrored by `MedusaBody`.
    struct Body: Equatable {
        /// In front of the camera, and how large it is.
        var place = SIMD4<Float>(0, 0, 5, 1)
        /// Whose knots it goes by, how many seconds behind, how far it is turned about itself, and a number of its own.
        var life = SIMD4<Float>(0, 0, 0, 0)
        /// The color of what is inside, and how bright it is.
        var core = SIMD4<Float>(1, 1, 1, 1)
        /// The color of the bell, and how loud its bands are, slowly.
        var glass = SIMD4<Float>(1, 1, 1, 0)
        /// How high the bell is, how many lappets it has, how long its arms are and how wide.
        var shape = SIMD4<Float>(0.7, 16, 3, 0.2)
        /// How long its tentacles are, how speckled it is, how large its organs are, and how fast it goes.
        var more = SIMD4<Float>(5, 0.5, 1, 1)
        /// How much of it the water has swallowed. That is also how one comes and goes, because it takes the daylight on
        /// the glass along. Then how many loops its organs have, how far they hang down, and how far all of it leans, in
        /// radians.
        var haze = SIMD4<Float>(0, 4, 0.7, 0)
    }

    /// Mirrored by `MedusaFrame`.
    struct Frame: Equatable {
        /// The axes of the water as the camera sees them: across, up and along.
        var across = SIMD4<Float>(1, 0, 0, 0)
        var up = SIMD4<Float>(0, 1, 0, 0)
        var along = SIMD4<Float>(0, 0, 1, 0)
        /// Where in the water the camera is, within a box that starts over.
        var way = SIMD4<Float>(0, 0, 0, 0)
        /// The colors of the water from the surface down, and of the light that falls into it.
        var top = SIMD4<Float>(0, 0, 0, 0)
        var middle = SIMD4<Float>(0, 0, 0, 0)
        var deep = SIMD4<Float>(0, 0, 0, 0)
        var sun = SIMD4<Float>(0, 0, 0, 0)
        /// Which way the light comes from, in the water. Its height is 1.
        var source = SIMD4<Float>(0, 1, 0, 0)
        /// Three that are large enough to throw a shadow, from the camera, and how large.
        var shade0 = SIMD4<Float>(0, 0, 0, 0)
        var shade1 = SIMD4<Float>(0, 0, 0, 0)
        var shade2 = SIMD4<Float>(0, 0, 0, 0)
        /// The newest knot, and how much of a step has passed since.
        var newest: Float = 0
        var ahead: Float = 0
        var lens: Float = MedusaSmack.lens
        /// How much light comes from above. After a Drop it comes back from there: it has got down to `reach` by now,
        /// and below that it is as dark as `dark` says. `flood` takes 0.7 s to come after one and then fades for seconds.
        var light: Float = 1
        var reach: Float = -100
        var flood: Float = 0
        var dark: Float = 1
        /// How far the shafts of light and the current have moved. Both start over where every multiple that the
        /// shaders use of them is whole.
        var drift: Float = 0
        var sway: Float = 0
        /// How much treble there is, for what glimmers.
        var sparkle: Float = 0
    }

    static let lens: Float = 1.7
    /// Steps a second, how many knots there is room for, and how old one may be that somebody asks for.
    static let rate = 60.0
    static let room = 1024
    static let oldest = 13.0
    /// Where the way of the light, that of the current and that of the camera start over. Every multiple of them that the
    /// shaders use is whole there.
    static let circles = (drift: 640.0, sway: 2 * Double.pi * 20, way: 64.0)
    /// Where the knots of a step belong. There is room for some seconds, and then they go around.
    static func place(of tick: Int) -> Int { ((tick % room) + room) % room }

    /// Those that have a life of their own. All others go by the knots of one of these, some time later.
    static let cast = 9

    /// As many as there can be in a picture: the far ones, those of two Drops, the cast and the one that is too close.
    static let mostBodies = mostFar + 2 * mostInBloom + cast + 1
    private static let mostFar = 44

    // MARK: - Who is there

    private struct Kind {
        let radius: Float
        let hue: Float
        /// 0 strokes on the beats that lead, 1 on the ones in between, 2 on every beat.
        let turn: Int
        let height: Float
        let lappets: Float
        let arms: SIMD2<Float>
        let tentacles: Float
        let speckles: Float
        let organs: Float
        /// How many loops its organs have, and how far they hang down, in radians.
        let loops: SIMD2<Float>
        /// Where among the bands it is if all nine are there, from the deepest to the highest.
        let pitch: Int
    }

    private static let kinds = [
        // A large one with long arms, for the bass
        Kind(
            radius: 1.0, hue: 0.80, turn: 0, height: 0.74, lappets: 16, arms: [3.6, 0.27], tentacles: 5.6,
            speckles: 0.35, organs: 0.85, loops: [4, 0.75], pitch: 0),
        // A flat one with a flower in it, for the middle
        Kind(
            radius: 0.86, hue: 0.42, turn: 1, height: 0.50, lappets: 16, arms: [1.7, 0.21], tentacles: 2.3,
            speckles: 0.15, organs: 1.25, loops: [6, 0.45], pitch: 4),
        // A small one with speckles, for the treble
        Kind(
            radius: 0.62, hue: 0.10, turn: 1, height: 0.86, lappets: 8, arms: [2.2, 0.19], tentacles: 5.0,
            speckles: 1.0, organs: 0.8, loops: [3, 0.95], pitch: 7),
        Kind(
            radius: 0.52, hue: 0.62, turn: 2, height: 0.70, lappets: 16, arms: [2.6, 0.22], tentacles: 4.0,
            speckles: 0.5, organs: 0.9, loops: [4, 0.60], pitch: 2),
        Kind(
            radius: 0.46, hue: 0.95, turn: 2, height: 0.62, lappets: 8, arms: [2.0, 0.22], tentacles: 4.4,
            speckles: 0.8, organs: 1.0, loops: [5, 0.80], pitch: 5),
        Kind(
            radius: 0.42, hue: 0.22, turn: 2, height: 0.80, lappets: 8, arms: [1.6, 0.20], tentacles: 4.0,
            speckles: 0.7, organs: 0.9, loops: [3, 0.70], pitch: 8),
        Kind(
            radius: 0.50, hue: 0.50, turn: 2, height: 0.52, lappets: 16, arms: [1.5, 0.20], tentacles: 2.5,
            speckles: 0.2, organs: 1.2, loops: [5, 0.45], pitch: 3),
        Kind(
            radius: 0.44, hue: 0.72, turn: 2, height: 0.75, lappets: 8, arms: [2.4, 0.2], tentacles: 4.5,
            speckles: 0.6, organs: 0.9, loops: [4, 0.90], pitch: 1),
        Kind(
            radius: 0.40, hue: 0.32, turn: 2, height: 0.70, lappets: 8, arms: [2.0, 0.2], tentacles: 4.0,
            speckles: 0.9, organs: 0.9, loops: [3, 0.80], pitch: 6),
    ]

    /// How the camera looks at them during a Section.
    private struct Pose {
        /// How far up it looks, and how far it leans to the side, in radians.
        let pitch: Float
        let roll: Float
        /// Where each one is in the picture, from -1 to 1 both ways, and the radius of its bell as a share of half the
        /// height.
        let places: [SIMD3<Float>]
        /// One that is so close that it is a blur, cut off by the edge.
        let near: SIMD3<Float>

        var mirrored: Pose {
            Pose(
                pitch: pitch, roll: -roll, places: places.map { $0 * [-1, 1, 1] }, near: near * [-1, 1, 1])
        }
    }

    private static let poses = [
        // From the side
        Pose(
            pitch: 0.10, roll: 0.05,
            places: [
                [0.27, 0.26, 0.47], [-0.50, 0.34, 0.29], [-0.24, -0.42, 0.27], [0.83, -0.30, 0.17],
                [-0.86, -0.36, 0.14], [0.70, 0.78, 0.14], [-0.10, 0.80, 0.09], [0.52, -0.72, 0.10],
                [-0.60, -0.82, 0.10],
            ], near: [1.14, -1.02, 0.78]),
        // From below, against the light
        Pose(
            pitch: 0.88, roll: -0.10,
            places: [
                [-0.26, 0.10, 0.52], [0.52, 0.40, 0.31], [0.42, -0.46, 0.28], [-0.82, -0.52, 0.17],
                [0.88, -0.14, 0.14], [-0.76, 0.72, 0.15], [0.12, 0.84, 0.09], [0.78, 0.86, 0.09],
                [-0.12, -0.82, 0.10],
            ], near: [-1.2, 0.95, 0.75]),
        // Close by
        Pose(
            pitch: -0.12, roll: -0.16,
            places: [
                [-0.62, 0.16, 0.56], [0.34, 0.42, 0.28], [0.60, -0.36, 0.28], [0.14, -0.30, 0.13],
                [0.90, 0.30, 0.13], [0.10, 0.78, 0.13], [0.68, 0.84, 0.09], [0.94, -0.78, 0.10],
                [0.30, -0.80, 0.09],
            ], near: [0, 0, 0]),
        // From above, where they rise out of the dark
        Pose(
            pitch: -0.72, roll: 0.10,
            places: [
                [0.10, 0.22, 0.45], [-0.58, -0.22, 0.30], [0.62, -0.30, 0.28], [-0.42, 0.68, 0.16],
                [0.70, 0.56, 0.15], [-0.86, 0.44, 0.15], [0.02, -0.72, 0.12], [0.94, 0.10, 0.10],
                [-0.86, -0.82, 0.10],
            ], near: [-1.15, -1.0, 0.7]),
        // One behind the other
        Pose(
            pitch: 0.36, roll: 0.30,
            places: [
                [0.44, -0.02, 0.50], [-0.12, 0.42, 0.30], [-0.52, -0.34, 0.28], [-0.52, 0.72, 0.16],
                [-0.86, 0.22, 0.13], [0.02, -0.66, 0.14], [-0.86, 0.90, 0.09], [0.86, 0.80, 0.11],
                [-0.90, -0.74, 0.11],
            ], near: [1.1, 1.05, 0.7]),
    ]
    /// Each of them, and then each of them in a mirror.
    private static let views = poses + poses.map(\.mirrored)

    // MARK: - A stroke

    /// The bell closes fast and opens slowly. It is a function of the time since it began, so it is the same at any
    /// frame rate.
    struct Stroke: Equatable {
        var began = -100.0
        /// How far closed the bell was at that moment.
        var from: Float = 0
        var depth: Float = 0
        var closes: Float = 0.13
        var opens: Float = 1

        func squeeze(at clock: Double) -> Float {
            let time = Float(clock - began)
            guard time > 0 else { return from }
            if time < closes {
                let left = 1 - time / closes
                return from + (depth - from) * (1 - left * left * left)
            }
            let x = min((time - closes) / opens, 1)
            // It opens past its rest and comes back to that.
            let flare = sin(.pi * simd_smoothstep(0.55, 1, x))
            return depth * (1 - simd_smoothstep(0, 0.82, x)) - 0.12 * depth * flare * flare
        }

        func pulse(at clock: Double) -> Float {
            let time = Float(clock - began)
            return time < 0 ? 0 : 1.1 * depth * (1 - exp(-time / 0.02)) * exp(-time / 0.16)
        }
    }

    private struct Jelly {
        var stroke = Stroke()
        /// Units per second that its strokes have given it, and how far ahead of its place it is.
        var surge: Float = 0
        var lift: Float = 0
        var way = SIMD3<Double>(repeating: 0)
        var lean = (x: Spring(value: 0), z: Spring(value: 0))
        /// Where it is in the picture, and how large.
        var place = (x: Spring(value: 0), y: Spring(value: 0), size: Spring(value: 0.1))
        var levels = SIMD3<Float>(repeating: 0)
        /// Between what these three went to and fro in the last seconds.
        var most = SIMD3<Float>(repeating: 0)
        var least = SIMD3<Float>(repeating: 0)
        var glow: Float = 0
        /// How fast it goes, over the last seconds.
        var pace: Float = 1
        var slack = SIMD2<Float>(repeating: 0.3)
        /// How far it is spread because it holds its breath before a Drop, 0 to 1.
        var breath: Float = 0
        /// 0 to 1 while it comes or goes, because somebody has changed how many there are.
        var isThere: Float = 0
        /// Whether it vanishes where it is and comes back somewhere else, because the large one is in its way, and how
        /// much of it one can see meanwhile.
        var dives = false
        var shown: Float = 1
        /// For how long it has been out of sight.
        var waits: Float = 0
        /// When it last took a stroke by itself, for as long as there is no beat.
        var rested: Double = 0

        func squeeze(at clock: Double) -> Float { stroke.squeeze(at: clock) - 0.26 * breath }

        var spot: SIMD3<Float> { SIMD3(place.x.value, place.y.value, place.size.value) }

        mutating func stand(at spot: SIMD3<Float>) {
            place = (Spring(value: spot.x), Spring(value: spot.y), Spring(value: spot.z))
        }

        func knot(at clock: Double) -> Knot {
            let up = Self.up(lean.x.value, lean.z.value)
            func whole(_ value: Double) -> Int32 {
                Int32(truncatingIfNeeded: Int64((value * 65_536).rounded()))
            }
            return Knot(
                x: whole(way.x), y: whole(way.y), z: whole(way.z), squeeze: squeeze(at: clock),
                upX: up.x, upY: up.y, upZ: up.z, low: levels.x, middle: levels.y, high: levels.z,
                pulse: stroke.pulse(at: clock), slack: slack.y)
        }

        static func up(_ x: Float, _ z: Float) -> SIMD3<Float> { simd_normalize(SIMD3(x, 1, z)) }
    }

    /// What comes with a Drop: the light from above and a bloom of small ones out of the deep.
    private struct Flood {
        var age: Float = 100
        /// 1 for a Drop, and less for what stands for one.
        var strength: Float = 1
        /// Whether the light comes with it.
        var isBright = true
        var number = 0
        var formation = Formation.carpet
        /// Where in the picture each of the small ones goes when they part, as soon as that is known.
        var homes: [SIMD2<Float>] = []

        var count: Int { Int(strength * Float(MedusaSmack.mostInBloom)) }
    }

    /// How they come up.
    enum Formation: Int, CaseIterable {
        case carpet, fountain, flocks, ring

        /// Another one than this, and not always the same one after it.
        func next(bar: Int) -> Formation {
            let all = Self.allCases
            return all[(rawValue + 1 + abs(bar) % (all.count - 1)) % all.count]
        }
    }

    private var jellies = [Jelly](repeating: Jelly(), count: cast)
    /// Seconds that it has lived, and those that its steps have got to.
    private var clock = 0.0
    private var stepped = 0.0
    /// How many steps there have been. The knots go around in a circle by this.
    private(set) var tick = 0
    /// The knots of the steps of this frame, one for each of the cast per step. They belong to the ticks up to `tick`.
    private(set) var fresh: [[Knot]] = []

    private var beats = 0
    private var sincePulse = 100.0
    private var sinceDrop = Float(SongMoment.farAway)
    /// The last Drop, or what stands for one where only the Hits lead, and the one before it while its bloom goes.
    private var flood = Flood()
    private var ebb: Flood?
    /// How dark it was when the light came back.
    private var darkness: Float = 0
    private var section: Float = 0
    private var sinceSection: Float = 100
    /// Whether nothing has come with this Section so far.
    private var isNews = false
    /// Which of `views` it is, and how many a `Rise` has moved it on.
    private var view = 0
    private var moves = 0
    private var hasBegun = false
    private var pitch = Spring(value: 0)
    private var roll = Spring(value: 0)
    private var heading = 0.0
    private var camera = SIMD3<Double>(repeating: 0)
    private var dark: Float = 0
    /// How much of a night a quiet part is, where nobody listens.
    private var night: Float = 0
    /// How far they have dimmed. After a Drop this takes longer to go than the dark, or all of them would light up at
    /// once.
    private var hush: Float = 0
    private var energy: Float = 0
    private var sparkle: Float = 0
    private var drift = 0.0
    private var sway = 0.0
    /// Whether they hold their breath, and for how long there has been nothing to hear.
    private var holds = false
    private var quiet: Float = 0
    private var near = (place: SIMD3<Float>(0, 0, 0), shown: Float(0))
    /// How far they have come together, 0 to 1.
    private var closeness: Float = 0

    /// `way` is how far they have got already. A night is about 30,000.
    init(startingAt way: Double = 0) {
        for index in jellies.indices { jellies[index].way = SIMD3(repeating: way) }
        camera = SIMD3(repeating: way)
    }

    // MARK: - A frame

    struct Picture {
        var frame: Frame
        /// From the farthest to the closest.
        var far: [Body]
        /// Dozens of small ones, after a Drop.
        var bloom: [Body]
        var cast: [Body]
        var near: [Body]
        /// What each of the cast is at this moment, between two steps.
        var knots: [Knot]
    }

    /// The picture for these uniforms and bands. `dyes` are the colors.
    mutating func advance(_ u: VizUniforms, _ bands: [Float], _ dyes: MedusaDyes) -> Picture {
        fresh = []
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let count = Self.count(u)
        if !hasBegun { begin(u, bands, count, isCalm: isCalm) }
        clock += Double(dt)
        play(u, dt, isCalm: isCalm)
        direct(u, dt, isCalm: isCalm)
        let step = 1 / Self.rate
        while stepped + step <= clock + 1e-9 {
            stepped += step
            live(Float(step), at: stepped, u, bands, count, isCalm)
        }
        // The steps come 60 times a second and frames do not. Everything that hangs from a bell is measured from where
        // it is now, so all of it went to and fro when that was the place of the last step.
        let now = lived(Float(max(clock - stepped, 0)), at: clock, u, bands, count, isCalm)
        return picture(u, dyes, now, isCalm: isCalm)
    }

    /// Hands the knots of this frame's steps to whoever has room for all of them, one of the cast after the other.
    func write(into ring: UnsafeMutablePointer<Knot>) {
        for (index, step) in fresh.enumerated() {
            let place = Self.place(of: tick - fresh.count + index)
            for (who, knot) in step.enumerated() { ring[who * Self.room + place] = knot }
        }
    }

    /// How many of the cast are there.
    private static func count(_ u: VizUniforms) -> Int { min(max(Int(u.p0.rounded()), 1), cast) }

    /// Lets them live for as long as anybody can look back, so that their tentacles are there in the first frame.
    private mutating func begin(_ u: VizUniforms, _ bands: [Float], _ count: Int, isCalm: Bool) {
        hasBegun = true
        view = Self.pose(u.section, isCalm: isCalm)
        let pose = Self.views[view]
        (pitch.value, roll.value) = (pose.pitch, pose.roll)
        energy = u.energy
        (sinceDrop, section) = (u.sinceDrop, u.section)
        // That is in beats.
        flood.age = min(u.sinceDrop * 60 / max(u.bpm, 30), 100)
        near = (pose.near, pose.near.z > 0 ? 1 : 0)
        for index in jellies.indices {
            jellies[index].stand(at: pose.places[index])
            jellies[index].isThere = index < count ? 1 : 0
            jellies[index].rested = -Double(index) * 0.7 - Self.oldest
        }
        (clock, stepped) = (-Self.oldest, -Self.oldest)
        let period = 60 / Double(max(u.bpm, 30))
        let hasBeat = u.beatStrength > 0
        var last = -1
        while stepped < -0.5 / Self.rate {
            stepped += 1 / Self.rate
            let beat = Int(((stepped + Self.oldest) / period).rounded(.down))
            if hasBeat, beat > last {
                (last, beats) = (beat, beat)
                for index in jellies.indices {
                    guard let wait = Self.wait(index, inBar: beat % 4, of: 4, isCalm: isCalm) else {
                        continue
                    }
                    strike(index, at: stepped, depth: 0.8, every: Float(period) * wait, isCalm: isCalm)
                }
            } else if !hasBeat {
                wander(at: stepped, isCalm: isCalm)
            }
            live(Float(1 / Self.rate), at: stepped, u, bands, count, isCalm)
        }
        (clock, stepped) = (0, 0)
    }

    // MARK: - When they stroke

    /// How many beats go by until its next stroke, if it is this one's turn on a beat.
    static func wait(_ index: Int, inBar: Int, of perBar: Int, isCalm: Bool) -> Float? {
        let isOdd = inBar.isMultiple(of: 2)
        switch (kinds[index].turn, perBar == 3) {
        // With Reduce Motion the larger ones take one in a bar, and the small ones one in two beats.
        case (0, _) where isCalm: return inBar == 0 ? Float(perBar) : nil
        case (1, _) where isCalm: return inBar == perBar / 2 ? Float(perBar) : nil
        case (_, true) where isCalm: return inBar == 0 ? 3 : nil
        case (_, false) where isCalm: return isOdd ? 2 : nil
        // Three beats don't go by twos, so in a waltz the large one takes them all.
        case (0, true): return 1
        case (1, true): return inBar == 0 ? nil : 1
        case (0, false): return isOdd ? 2 : nil
        case (1, false): return isOdd ? nil : 2
        default: return 1
        }
    }

    private mutating func strike(
        _ index: Int, at start: Double, depth: Float, every period: Float, isCalm: Bool
    ) {
        let from = jellies[index].squeeze(at: start)
        jellies[index].breath = 0
        jellies[index].stroke = Stroke(
            began: start, from: from, depth: depth * (isCalm ? 0.5 : 1), closes: isCalm ? 0.3 : 0.13,
            opens: min(max(period * 0.78, 0.3), 1.7))
        jellies[index].rested = start
        // The steps up to now didn't know of it yet.
        jellies[index].surge += push(index, jellies[index].stroke, from: start, to: stepped, isCalm: isCalm)
    }

    private mutating func play(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        sincePulse += Double(dt)
        flood.age += dt
        ebb?.age += dt
        if flood.age > Self.ebbing { ebb = nil }
        let (isDrop, isDropOfRise) = (u.isDrop(after: sinceDrop), u.isDropOfRise(after: sinceDrop))
        sinceDrop = u.sinceDrop
        let hasGrid = u.clockConfidence > 0
        let period = 60 / max(u.bpm, 30)
        let bar = Int(u.beats / max(u.beatsPerBar, 1))
        // Before a Drop that is known they hold their breath, but not for a song that somebody has stopped.
        holds = u.toDrop < 2 && !isCalm && quiet < Self.pause
        sinceSection += dt
        if u.section != section {
            // Where the clock hears the Drop of a Rise late, that has turned the view for this Section already.
            if isDropOfRise, u.isSinceRise(sinceSection) { moves -= Int(u.section - section) }
            (section, sinceSection, isNews) = (u.section, 0, true)
        }

        // By the Hits nobody knows of a Drop. But the bass that comes back after a quiet part can be heard, and that
        // is one in most songs.
        let isRise = u.riseHit > 0.5 && !isDrop
        if isDrop || isRise {
            flow(isDrop ? 1 : 0.6, bar: bar)
            // Its light is behind the front from here on, and the dark is below it.
            (darkness, dark) = (dark, 0)
            for index in jellies.indices {
                strike(
                    index, at: clock, depth: isDrop ? 1.25 : 1.1, every: period * 2.6, isCalm: isCalm)
            }
            sincePulse = 0
            if isRise { (moves, sinceSection) = (moves + 1, 0) }
        } else if !hasGrid, isNews, sinceSection > 8, night < 0.1, flood.age > 20 {
            // In a song where the bass never goes away a new Section brings a few of the small ones, and no light. A
            // Section often begins in the bars before a Drop. So this waits until that would have been there, and in a
            // night it is still to come.
            flow(0.4, bar: bar, isBright: false)
        }
        if flood.age == 0 || hasGrid { isNews = false }

        if u.beatHit > 0.5, !isDrop, !isRise {
            sincePulse = 0
            // The beat was a part of a frame ago. A phase close to 1 is one that comes a hair too early.
            let start = hasGrid && u.beatPhase < 0.5 ? clock - Double(u.beatPhase * period) : clock
            let perBar = hasGrid ? Int(u.beatsPerBar) : 4
            let inBar = hasGrid ? Int(u.beatInBar) : beats % 4
            beats += 1
            // `FrameComposer` leaves a quarter of the Pulse with Reduce Motion.
            let hit = min(u.beat * (isCalm ? 3 : 1), 1)
            let depth = (0.5 + 0.5 * hit) * (1 - 0.45 * simd_smoothstep(0, 0.45, u.build))
            // The stroke of a Drop is not cut short.
            guard !holds, flood.age > 1.6 * period || flood.strength < 0.5 else { return }
            for index in jellies.indices {
                guard let wait = Self.wait(index, inBar: inBar, of: perBar, isCalm: isCalm) else { continue }
                // A roll of the snare has more Hits than any of the larger ones can follow without flickering.
                let least = Self.kinds[index].turn == 2 ? 0.3 : 0.8
                guard hasGrid || start - jellies[index].rested > least else { continue }
                // The large one takes twice as many in a waltz, so they are half as deep, or its edge would flicker.
                let share: Float = perBar == 3 && Self.kinds[index].turn == 0 && !isCalm ? 0.45 : 1
                strike(index, at: start, depth: share * depth, every: wait * period, isCalm: isCalm)
            }
        } else if !holds {
            wander(at: clock, isCalm: isCalm)
        }
    }

    private mutating func flow(_ strength: Float, bar: Int, isBright: Bool = true) {
        ebb = flood.age < Self.stays ? flood : nil
        flood = Flood(
            age: 0, strength: strength, isBright: isBright, number: flood.number + 1,
            formation: flood.formation.next(bar: bar))
    }

    /// Without a beat each takes its strokes when it likes, and sooner while its bands are loud. When the last Hit is
    /// long ago they begin one by one. All at once would look like one that nobody has heard.
    private mutating func wander(at clock: Double, isCalm: Bool) {
        for index in jellies.indices where sincePulse > 1.7 + 0.9 * Double(Self.dice(index, 9)) {
            let kind = Self.kinds[index]
            let loud = jellies[index].glow
            let own = 0.8 + 0.4 * Self.dice(index, 3)
            let period = (3.4 - 2.2 * loud) * own * (0.6 + 0.4 * kind.radius) * (isCalm ? 1.6 : 1)
            if clock - jellies[index].rested > Double(period) {
                strike(
                    index, at: clock, depth: 0.62 + 0.3 * loud, every: min(period, 2), isCalm: isCalm)
            }
        }
    }

    /// How much faster it gets by what a stroke closes from one moment to another.
    private func push(_ index: Int, _ stroke: Stroke, from: Double, to: Double, isCalm: Bool) -> Float {
        let closing = to > from ? max(stroke.squeeze(at: to) - stroke.squeeze(at: from), 0) : 0
        return 1.25 * Self.kinds[index].radius * closing * (isCalm ? 0.3 : 1)
    }

    // MARK: - How they live

    private static func slice(_ index: Int, of count: Int) -> ClosedRange<Float> {
        let there = kinds.indices.filter { $0 < count }.sorted { kinds[$0].pitch < kinds[$1].pitch }
        let place = Float(there.firstIndex(of: index) ?? 0)
        return (place / Float(there.count))...((place + 1) / Float(there.count))
    }

    /// The average of the bands from one place of the spectrum to another.
    private static func level(_ bands: [Float], _ from: Float, _ to: Float) -> Float {
        guard bands.count > 1 else { return 0 }
        let first = min(max(Int((from * Float(bands.count)).rounded()), 0), bands.count - 1)
        let last = min(max(Int((to * Float(bands.count)).rounded()), first + 1), bands.count)
        let part = bands[first..<last]
        return 0.5 * (part.reduce(0, +) / Float(part.count) + (part.max() ?? 0))
    }

    private static func heard(_ level: Float, _ sensitivity: Float) -> Float {
        let value = min(max(level, 0), 1)
        return sensitivity <= 1 ? value * sensitivity : 1 - pow(1 - value, sensitivity)
    }

    /// One step for all of them.
    private mutating func live(
        _ dt: Float, at now: Double, _ u: VizUniforms, _ bands: [Float], _ count: Int, _ isCalm: Bool
    ) {
        jellies = lived(dt, at: now, u, bands, count, isCalm)
        tick += 1
        fresh.append(jellies.map { $0.knot(at: now) })
    }

    /// What they are `dt` seconds after their last step.
    private func lived(
        _ dt: Float, at now: Double, _ u: VizUniforms, _ bands: [Float], _ count: Int, _ isCalm: Bool
    ) -> [Jelly] {
        jellies.indices.map { lived($0, dt, at: now, u, bands, count, isCalm) }
    }

    private func lived(
        _ index: Int, _ dt: Float, at now: Double, _ u: VizUniforms, _ bands: [Float], _ count: Int,
        _ isCalm: Bool
    ) -> Jelly {
        let kind = Self.kinds[index]
        var jelly = jellies[index]
        // The bands
        let slice = Self.slice(index, of: count)
        let width = (slice.upperBound - slice.lowerBound) / 3
        for part in 0..<3 {
            let from = slice.lowerBound + Float(part) * width
            var level = Self.heard(Self.level(bands, from, from + width), u.sensitivity)
            // A band never falls far between two notes. What runs down the tentacles is how it goes up and down, or
            // all of a tentacle would be equally bright.
            jelly.most[part] = max(level, jelly.most[part] - (jelly.most[part] - level) * dt / 1.5)
            jelly.least[part] = min(level, jelly.least[part] + (level - jelly.least[part]) * dt / 1.5)
            let swing = max(jelly.most[part] - jelly.least[part], 0.18)
            level *= 1 - 0.85 * (jelly.most[part] - level) / swing
            jelly.levels[part] +=
                (level - jelly.levels[part]) * (1 - exp(-dt / (level > jelly.levels[part] ? 0.02 : 0.12)))
        }
        // The lowest one glows with the bass and nothing else, also where it is alone and has the rest in its arms and
        // tentacles. And it lets go sooner than the others, so that one can see what it follows.
        let isBass = kind.pitch == 0
        let top = isBass ? min(slice.upperBound, 0.3) : slice.upperBound
        var whole = Self.heard(Self.level(bands, slice.lowerBound, top), u.sensitivity)
        // The filters let a little of the rest into its bands.
        if isBass { whole = simd_smoothstep(0.2, 0.75, whole) }
        jelly.glow +=
            (whole - jelly.glow) * (1 - exp(-dt / (whole > jelly.glow ? 0.06 : isBass ? 0.35 : 0.6)))
        jelly.isThere += ((index < count ? 1 : 0) - jelly.isThere) * (1 - exp(-dt / 0.5))

        jelly.breath += ((holds ? 1 : 0) - jelly.breath) * (1 - exp(-dt / 0.5))
        let squeeze = jelly.squeeze(at: now)
        jelly.slack.x += (squeeze - jelly.slack.x) * (1 - exp(-dt / 0.11))
        jelly.slack.y += (jelly.slack.x - jelly.slack.y) * (1 - exp(-dt / 0.11))
        // The stroke pushes it, and the water holds it back.
        jelly.surge += push(index, jelly.stroke, from: now - Double(dt), to: now, isCalm: isCalm)
        jelly.surge *= exp(-2.4 * dt)
        jelly.lift += (jelly.surge - 1.2 * jelly.lift) * dt

        // It leans one way and another, and a little further with every stroke.
        let seed = Self.dice(index, 7) * 6.28
        let far: Float = isCalm ? 0.10 : 0.24
        jelly.lean.x.go(
            to: far * Self.wave(0.21, now, seed) + 0.5 * far * Self.wave(0.53, now, 2 * seed), pace: 1.4,
            dt: dt)
        jelly.lean.z.go(to: far * Self.wave(0.17, now, 1.7 * seed + 1.6), pace: 1.4, dt: dt)

        let up = Jelly.up(jelly.lean.x.value, jelly.lean.z.value)
        let speed = Self.speed(u) * (0.55 + 0.45 * kind.radius) + jelly.surge
        jelly.way += SIMD3<Double>(up * speed * dt)
        jelly.way.x += Double(0.10 * Self.wave(0.05, now) * dt)
        jelly.pace += (speed - jelly.pace) * (1 - exp(-dt / 2.5))
        return jelly
    }

    /// How fast the water goes by when nobody strokes.
    private static func speed(_ u: VizUniforms) -> Float { 0.42 + 0.30 * min(u.speed, 3) }

    // MARK: - Light and camera

    /// Which of the `poses` a Section has. With Reduce Motion they stay where they are.
    private static func pose(_ section: Float, isCalm: Bool) -> Int {
        isCalm ? 0 : ((Int(section) % poses.count) + poses.count) % poses.count
    }

    /// Whether one on its way from one place to another gets in front of the large one or behind it, while that is on
    /// its way as well. All of them are through a part of it at the same time.
    static func crosses(
        _ from: SIMD3<Float>, _ to: SIMD3<Float>, large: (from: SIMD3<Float>, to: SIMD3<Float>),
        aspect: Float
    ) -> Bool {
        (0...16).contains { step in
            let part = SIMD3<Float>(repeating: Float(step) / 16)
            let (one, large) = (simd_mix(from, to, part), simd_mix(large.from, large.to, part))
            let away = SIMD2((one.x - large.x) * aspect, one.y - large.y)
            return simd_length(away) < scale(aspect) * (large.z + 0.6 * one.z)
        }
    }

    /// How large they are goes by the shape of the window. No larger than at 16:10 in a wide one, where the edge of the
    /// large bell would flash.
    private static func scale(_ aspect: Float) -> Float { min(max(pow(aspect / 1.6, 0.8), 0.68), 1) }

    /// Goes on to another view, or to the same one in a mirror if fewer of them have to get past the large one for that.
    private mutating func turn(to pose: Int, aspect: Float) {
        func blocked(_ view: Int) -> [Int] {
            let places = Self.views[view].places
            return jellies.indices.dropFirst().filter {
                Self.crosses(
                    jellies[$0].spot, places[$0], large: (jellies[0].spot, places[0]), aspect: aspect)
            }
        }
        let mirrored = pose + Self.poses.count
        view = blocked(pose).count <= blocked(mirrored).count ? pose : mirrored
        for index in blocked(view) { jellies[index].dives = true }
    }

    private mutating func direct(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        func follow(_ value: inout Float, _ target: Float, up: Float, down: Float) {
            value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
        }
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        quiet = u.level > 0.01 ? 0 : quiet + dt
        follow(&energy, u.energy, up: 0.8, down: 1.6)
        // Where nobody listens there is no Build. A quiet part takes over some of what one does. The music gets
        // louder in the bars before a Drop, so that alone lets go of the night slowly, and the light is still to come
        // when the bass is back.
        let listens = u.listens > 0.5
        follow(
            &night, listens ? 0 : 0.75 * (1 - simd_smoothstep(0.35, 0.85, energy)), up: 0.8,
            down: listens ? 0.4 : 6)
        if flood.isBright, flood.age < 6 { night = 0 }
        let build = quiet < Self.pause ? simd_smoothstep(0.03, 0.5, u.build) : 0
        follow(&dark, max(build, night), up: 0.6, down: 0.4)
        follow(&hush, max(build, night), up: 0.6, down: 1.2)
        // Right after a Drop `u.build` still has a few frames to go, and the light must not wait for them.
        if flood.isBright, flood.age < 1 { dark = 0 }
        follow(&closeness, isCalm ? 0 : max(build, 0.5 * night), up: 1.0, down: 0.5)
        follow(&sparkle, Self.heard(1.6 * u.treble, u.sensitivity), up: 0.1, down: 0.4)

        // On a Drop the view stays for two beats, so that they take their stroke in a picture that the eye knows. A
        // Section can begin a moment before the Drop is known.
        let wanted = Self.pose(u.section + Float(moves), isCalm: isCalm)
        if wanted != view % Self.poses.count, sinceSection > 0.3,
            flood.age > 120 / max(u.bpm, 30) || flood.strength < 0.5
        {
            turn(to: wanted, aspect: aspect)
        }
        let pose = Self.views[view]
        let closeness = closeness
        /// Before a Drop they come together and sink.
        func gathered(_ place: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(
                place.x * (1 - 0.25 * closeness), place.y * (1 - 0.2 * closeness) - 0.16 * closeness,
                place.z * (1 - 0.18 * closeness))
        }
        // Not faster after a Drop either. The edges of all of them flashed when the view turned while they stroke.
        let pace: Float = 0.8
        pitch.go(to: pose.pitch, pace: pace, dt: dt)
        roll.go(to: pose.roll, pace: pace, dt: dt)
        for index in jellies.indices {
            let place = gathered(pose.places[index])
            guard jellies[index].dives else {
                jellies[index].shown = min(jellies[index].shown + dt / 0.5, 1)
                jellies[index].place.x.go(to: place.x, pace: pace, dt: dt)
                jellies[index].place.y.go(to: place.y, pace: pace, dt: dt)
                jellies[index].place.size.go(to: place.z, pace: pace, dt: dt)
                continue
            }
            // Out of sight it waits until the large one has gone by. In a window that is much higher than wide there is
            // no room beside that, and there it comes back all the same.
            jellies[index].shown = max(jellies[index].shown - dt / 0.25, 0)
            jellies[index].waits = jellies[index].shown == 0 ? jellies[index].waits + dt : 0
            let large = (from: jellies[0].spot, to: gathered(pose.places[0]))
            if jellies[index].shown == 0,
                jellies[index].waits > 3 || !Self.crosses(place, place, large: large, aspect: aspect)
            {
                jellies[index].stand(at: place)
                jellies[index].dives = false
            }
        }
        if isCalm || flood.age > Self.parting, flood.homes.isEmpty, flood.age < Self.stays {
            let bells = pose.places.prefix(Self.count(u)).map { $0 * SIMD3(1, 1, Self.scale(aspect)) }
            flood.homes = Self.homes(
                (0..<flood.count).map { Self.size($0) }, seed: flood.number, aspect: aspect,
                bells: bells)
        }
        if near.place != pose.near {
            near.shown -= dt / 0.8
            if near.shown <= 0 { near = (pose.near, 0) }
        } else if near.place.z > 0 {
            near.shown = min(near.shown + dt / 1.6, 1)
        }

        heading += Double(dt) * (isCalm ? 0.01 : 0.035) * Double(min(u.speed, 2))
        drift += Double(dt * (0.03 + 0.03 * energy) * min(u.speed, 2))
        sway += Double(dt * 0.6 * min(u.speed, 2))
        let speed = Self.speed(u) + 0.5 * jellies[0].surge
        camera += SIMD3(0.12 * Double(dt), Double(speed * dt), 0.05 * Double(dt))
    }

    /// A slow sine. The clock is a `Double`, so it is as smooth after a night.
    private static func wave(_ pace: Double, _ clock: Double, _ start: Float = 0) -> Float {
        Float(sin(pace * clock + Double(start)))
    }

    private static func dice(_ index: Int, _ salt: Int) -> Float {
        var value = UInt32(truncatingIfNeeded: index &* 7919 &+ salt &* 104_729 &+ 1)
        value = value &* 747_796_405 &+ 2_891_336_453
        value = ((value >> ((value >> 28) + 4)) ^ value) &* 277_803_737
        value = (value >> 22) ^ value
        return Float(value) / 4_294_967_296
    }

    private func picture(_ u: VizUniforms, _ dyes: MedusaDyes, _ now: [Jelly], isCalm: Bool) -> Picture {
        var frame = Frame()
        let depth = u.p3
        let long = u.p1
        let sun = u.p2
        let aspect = u.resolution.x / max(u.resolution.y, 1)

        // The water, turned about its own height first, then tipped and leaned.
        let turn = Float(heading.truncatingRemainder(dividingBy: 2 * .pi))
        func seen(_ p: SIMD3<Float>) -> SIMD4<Float> {
            let q = SIMD3(p.x * cos(turn) - p.z * sin(turn), p.y, p.x * sin(turn) + p.z * cos(turn))
            let (c, s) = (cos(pitch.value), sin(pitch.value))
            let r = SIMD3(q.x, q.y * c - q.z * s, q.y * s + q.z * c)
            let (cr, sr) = (cos(roll.value), sin(roll.value))
            return SIMD4(r.x * cr - r.y * sr, r.x * sr + r.y * cr, r.z, 0)
        }
        (frame.across, frame.up, frame.along) = (seen([1, 0, 0]), seen([0, 1, 0]), seen([0, 0, 1]))
        func circle(_ value: Double, _ length: Double) -> Float {
            Float(value - length * (value / length).rounded(.down))
        }
        let circles = Self.circles
        frame.way = SIMD4(
            circle(camera.x, circles.way), circle(camera.y, circles.way), circle(camera.z, circles.way), 0)

        (frame.top, frame.middle, frame.deep, frame.sun) = (
            SIMD4(dyes.top, 0), SIMD4(dyes.middle, 0), SIMD4(dyes.deep, 0), SIMD4(dyes.sun, 0)
        )
        // It falls from ahead of the camera, so that they stand against it. Where the camera looks up, one can see
        // where it comes from.
        let (ahead, aside) = (Self.slant.y, Self.slant.x)
        frame.source = SIMD4(
            cos(turn) * aside + sin(turn) * ahead, 1, cos(turn) * ahead - sin(turn) * aside, 0)
        frame.newest = Float(Self.place(of: tick - 1))
        frame.ahead = Float(min(max((clock - stepped) * Self.rate, 0), 1))
        let flood = flood.isBright && flood.age < 60 ? flood.strength * exp(-flood.age / 5) : 0
        // Up there it is much lighter than down here, and the eye gets used to both.
        let used = exp(-1.2 * pitch.value)
        frame.light = sun * used * (0.55 + 0.45 * energy) * (1 - 0.85 * dark)
        // It starts just above what one can see. That is far up for whoever looks up. While it started at 4 there as well,
        // all of a Drop's light was there in a single frame. Looking down one had to wait for it.
        let above = 1 + 9 * simd_smoothstep(0, 0.8, pitch.value)
        let start = 4 + 5 * min(pitch.value, 0) + above * exp(-self.flood.age / 0.07)
        frame.reach =
            self.flood.isBright ? start - (isCalm ? 3 : 6.5) * min(self.flood.age, 20) : -100
        // The daylight is back with the beat, and what a Drop has on top of that takes 0.7 s to come. Both at once were a
        // flash to macOS, in one song at one place of the slider for Sensitivity and at none next to it. In half a second
        // it nearly was one.
        frame.flood = flood * (isCalm ? 0.5 : 1) * simd_smoothstep(0, 0.7, self.flood.age)
        frame.dark = 1 - 0.85 * darkness
        (frame.drift, frame.sway) = (circle(drift, circles.drift), circle(sway, circles.sway))
        frame.sparkle = sparkle

        let scale = Self.scale(aspect)
        let rest = 1 - 0.55 * hush
        func body(
            _ index: Int, at place: SIMD3<Float>, radius: Float, light: Float, depth: Float = u.p3,
            blue: Float = 0
        ) -> Body {
            let kind = Self.kinds[index]
            // The water takes the other colors first.
            let far = SIMD3<Float>(repeating: blue * min(depth, 1))
            // The deeper the picture is meant to be, the more the near ones and the far ones differ.
            // Those far away get smaller for that and the large one no larger, because its edge flashes soonest.
            let middle: Float = depth > 1 ? 0.6 : 0.2
            let size = middle * pow(max(place.z, 0.001) / middle, 0.65 + 0.35 * depth)
            let z = Self.lens * radius / max(size * scale, 0.01)
            var body = Body()
            body.place = SIMD4(place.x * aspect * z / Self.lens, place.y * z / Self.lens, z, radius)
            body.life = SIMD4(Float(index), 0, Self.dice(index, 11) * 6.28, Self.dice(index, 5))
            body.core = SIMD4(simd_mix(dyes.core(kind.hue), dyes.far, far), light * rest)
            body.glass = SIMD4(simd_mix(dyes.glass(kind.hue), dyes.far, far), now[index].glow)
            body.shape = SIMD4(kind.height, kind.lappets, kind.arms.x * (0.5 + 0.5 * long), kind.arms.y)
            body.more = SIMD4(
                kind.tentacles * long, kind.speckles, kind.organs, max(now[index].pace, 0.3))
            body.haze = SIMD4(1 - exp(-max(z - 3.4, 0) * 0.075 * depth), kind.loops.x, kind.loops.y, 0)
            return body
        }
        var cast: [Body] = []
        for (index, jelly) in now.enumerated() where jelly.isThere * jelly.shown > 0.01 {
            var place = jelly.spot
            let seed = Self.dice(index, 13) * 6.28
            place.x += 0.035 * Self.wave(0.13, clock, seed)
            place.y += 0.035 * Self.wave(0.17, clock, 2 * seed)
            var one = body(index, at: place, radius: Self.kinds[index].radius, light: 1)
            one.haze.x = 1 - jelly.isThere * simd_smoothstep(0, 1, jelly.shown) * (1 - one.haze.x)
            let up = Jelly.up(jelly.lean.x.value, jelly.lean.z.value)
            let ahead = up * (jelly.lift - 0.2 * Self.kinds[index].radius)
            one.place += frame.across * ahead.x + frame.up * ahead.y + frame.along * ahead.z
            cast.append(one)
        }
        let shades = (0..<3).map { index -> SIMD4<Float> in
            guard let one = cast.first(where: { Int($0.life.x) == index }) else { return SIMD4(0, 0, 0, 0) }
            // One that comes or goes brings its shadow along.
            return one.place * SIMD4(1, 1, 1, min(4 * (1 - one.haze.x), 1))
        }
        (frame.shade0, frame.shade1, frame.shade2) = (shades[0], shades[1], shades[2])

        var far: [Body] = []
        // A wide window has more of them, and as many of the cast as anywhere else.
        for index in 0..<min(Int((4 + 12 * depth) * max(aspect / 1.6, 1)), Self.mostFar) {
            let whose = [3, 4, 5, 2, 1][index % 5]
            let size = 0.028 + 0.045 * Self.dice(index, 21)
            let rise = Double(0.010 + 0.008 * Self.dice(index, 22)) * clock + Double(Self.dice(index, 23))
            let way = Float(rise - rise.rounded(.down))
            let place = SIMD3(
                2.3 * Self.dice(index, 24 + Int(rise.rounded(.down)) % 97) - 1.15, 2.5 * way - 1.25, size)
            let fade = simd_smoothstep(0, 0.12, way) * simd_smoothstep(1, 0.88, way)
            let blue = 0.62 + 0.25 * Self.dice(index, 28)
            var one = body(whose, at: place, radius: 0.5, light: 0.75, blue: blue)
            one.life.y = 0.15 + 0.5 * Self.dice(index, 25)
            one.life.z = 6.28 * Self.dice(index, 26)
            one.haze.w = 0.8 * (Self.dice(index, 29) - 0.5)
            one.haze.x = 1 - fade * max(0.65 - 0.35 * depth * Self.dice(index, 27), 0.1)
            far.append(one)
        }
        let large = now.prefix(3).filter { $0.isThere > 0.5 }.map { $0.spot * SIMD3(1, 1, scale) }
        let small = [self.ebb, self.flood].compactMap(\.self).flatMap {
            bloom($0, isCalm: isCalm, aspect: aspect, large: large) {
                // With Depth at 0 they would be twice as large, and dozens that rise at once flash.
                body($0, at: $1, radius: $2, light: $3, depth: max(depth, 0.7), blue: 0.35)
            }
        }
        var close: [Body] = []
        if near.shown > 0, near.place.z > 0, depth > 0 {
            var one = body(1, at: near.place, radius: 0.9, light: 0.24)
            one.haze.x = 1 - simd_smoothstep(0, 1, near.shown) * min(depth, 1)
            close.append(one)
        }
        return Picture(
            frame: frame, far: far.sorted { $0.place.z > $1.place.z },
            bloom: small.sorted { $0.place.z > $1.place.z },
            cast: cast.sorted { $0.place.z > $1.place.z }, near: close,
            knots: now.map { $0.knot(at: clock) })
    }

    /// Where the light comes from, seen from below: how far to the side, and how far ahead of what is right above.
    private static let slant = SIMD2<Float>(0.10, 0.34)
    /// Seconds without a sound after which the song has been stopped. A break before a Drop is shorter.
    private static let pause: Float = 3

    static let mostInBloom = 60
    /// How long they stay, and how long the last ones take to go when there is another Drop before that.
    private static let stays: Float = 24
    private static let ebbing: Float = 0.5
    /// When they begin to part. By then the camera is on its way to the next view.
    private static let parting: Float = 2.5

    private static func size(_ index: Int) -> Float {
        let dice = dice(index, 341)
        return 0.024 + 0.060 * dice * dice * dice
    }

    /// Where the small ones go when they part: all over the picture, as if by chance, with a gap of one and a half of
    /// them between any two, and none of them where a larger one is.
    static func homes(
        _ sizes: [Float], seed: Int, aspect: Float, bells: [SIMD3<Float>]
    ) -> [SIMD2<Float>] {
        var taken = bells.map { (at: SIMD2($0.x * aspect, $0.y), room: 1.25 * $0.z, share: Float(2)) }
        return sizes.enumerated().map { index, size in
            var best = (at: SIMD2<Float>(0, 0), gap: -Float.infinity)
            for attempt in 0..<30 where best.gap < 0 {
                let salt = 500 + 61 * (seed % 64) + 4096 * attempt
                let at = SIMD2((2.2 * dice(index, salt) - 1.1) * aspect, 1.9 * dice(index, salt + 1) - 0.95)
                let gap = taken.map { simd_distance(at, $0.at) - $0.room - $0.share * size }.min() ?? 0
                if gap > best.gap { best = (at, gap) }
            }
            taken.append((best.at, 2.5 * size, 2.5))
            return SIMD2(best.at.x / aspect, best.at.y)
        }
    }

    /// What a Drop brings up from the deep: a bloom of small ones, each time in another shape. After a few seconds they
    /// part, stay for a while and then get lost in the distance.
    private func bloom(
        _ flood: Flood, isCalm: Bool, aspect: Float, large: [SIMD3<Float>],
        _ body: (Int, SIMD3<Float>, Float, Float) -> Body
    ) -> [Body] {
        guard flood.age < Self.stays else { return [] }
        // Up fast at first.
        let time = flood.age
        let rise = 1.45 * (1 - exp(-time / 0.8)) + 0.045 * time
        let left = flood.number == self.flood.number ? 1 : simd_smoothstep(Self.ebbing, 0, self.flood.age)
        // In a very wide window what goes around in a circle would be a stack of plates at either side.
        let round = min(1.6 / aspect, 1)
        return (0..<flood.count).compactMap { index in
            let (a, b) = (Self.dice(index, 41 + flood.number), Self.dice(index, 141 + flood.number))
            let c = Self.dice(index, 241)
            var place = SIMD3<Float>(0, 0, Self.size(index))
            switch flood.formation {
            case .fountain:
                // It spreads
                place.x = (a - 0.5) * (0.5 + 1.3 * rise * (0.4 + 0.6 * b))
                place.y = -1.25 - 1.1 * b + rise * (1.15 + 0.5 * c)
            case .flocks:
                // Two that come in from the sides
                let side: Float = index.isMultiple(of: 2) ? -1 : 1
                place.x = side * (1.35 + 0.5 * a - rise * (0.75 + 0.35 * b))
                place.y = -1.0 + 1.7 * b + 0.3 * (rise - 1)
            case .ring:
                // It turns
                let angle = 6.28 * (Float(index) / Float(flood.count) + 0.03 * time) + 0.3 * a
                place.x = round * (0.66 + 0.16 * b) * cos(angle)
                place.y = -2.1 + 1.55 * rise + (0.62 + 0.2 * b) * sin(angle)
            case .carpet:
                // All across
                place.x = 2.4 * a - 1.2
                place.y = -1.3 - 1.0 * b + rise * (0.75 + 1.0 * c)
            }
            if index < flood.homes.count {
                // One after the other goes its own way. With Reduce Motion they are there already.
                let parts = Self.parting + 1.2 * b
                let part = isCalm ? 1 : simd_smoothstep(parts, parts + 3.5, time)
                let home = flood.homes[index]
                place.x += (home.x - place.x) * part
                place.y += (home.y + (isCalm ? 0 : 0.008 * time) - place.y) * part
            }
            guard abs(place.y) < 1.4, abs(place.x) < 1.3 else { return nil }
            // The first ones leave early, or dozens of the same size would lie there like confetti.
            let leaves = 7 + 12 * Self.dice(index, 541)
            var shown =
                left * simd_smoothstep(0, isCalm ? 2 : 0.35, flood.age - 0.4 * b)
                * simd_smoothstep(leaves + 5, leaves, flood.age)
            // Whoever gets to one of the large ones goes by behind it, and not through its glass like a bubble.
            for bell in large {
                let away = SIMD2((place.x - bell.x) * aspect, place.y - bell.y)
                shown *= simd_smoothstep(0.85, 1.3, simd_length(away) / max(bell.z, 1e-3))
            }
            guard shown > 0 else { return nil }
            var one = body([3, 4, 5, 6, 7, 8][index % 6], place, 0.32, 1.15)
            one.life.y = 0.10 * a
            one.life.z = 6.28 * b
            one.haze.w = 0.9 * (Self.dice(index, 441 + flood.number) - 0.5)
            one.haze.x = 1 - shown * (1 - one.haze.x)
            return one
        }
    }
}

/// The colors of the water and of what lives in it, for whatever Palette is picked.
nonisolated struct MedusaDyes: Equatable {
    var top: SIMD3<Float>
    var middle: SIMD3<Float>
    var deep: SIMD3<Float>
    var sun: SIMD3<Float>
    /// What the water makes of every other color.
    var far: SIMD3<Float> { Self.lit(sun, most: 0.4) }
    private let isOwn: Bool
    private let own: [SIMD3<Float>]
    private let wave: PaletteWave
    /// Where the Palette is least like the water. The largest one lives there.
    private var home: Float = 0.8

    private static let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    init(isOwn: Bool, own: [SIMD3<Float>], palette: PaletteWave) {
        (self.isOwn, self.own, wave) = (isOwn, own, palette)
        if isOwn {
            top = [0.0045, 0.062, 0.120]
            middle = [0.0012, 0.0150, 0.0430]
            deep = [0.0003, 0.0018, 0.0085]
            sun = [0.16, 0.62, 0.80]
            return
        }
        // The darkest part of the Palette is the water. A sum over all of it, because the darkest place alone
        // would jump while one cover turns into the next.
        var (sum, weight) = (SIMD3<Float>(repeating: 0), Float(0))
        for step in 0..<16 {
            let color = simd_max(palette.color(Float(step) / 16), SIMD3(repeating: 0))
            let part = exp(-9 * simd_dot(color, Self.weights))
            sum += color * part
            weight += part
        }
        var water = sum / max(weight, 1e-6)
        water /= max(water.max(), 1e-3)
        // The large one gets what is least like that. White is far from any water, and it would be a bone in it, and a
        // place that is nearly black has a color only on paper. Both count for little.
        let scores = (0..<16).map { step in
            let color = simd_max(palette.color(Float(step) / 16), SIMD3(repeating: 0))
            let full = color / max(color.max(), 0.05)
            return simd_distance(full, water) * (0.2 + 0.8 * simd_smoothstep(0.30, 0.75, 1 - full.min()))
                * simd_smoothstep(0.05, 0.4, color.max())
        }
        let best = max(scores.max() ?? 0, 1e-3)
        var toward = SIMD2<Float>(repeating: 0)
        for (step, score) in scores.enumerated() {
            let turn = 2 * .pi * Float(step) / 16
            toward += exp(8 * score / best) * SIMD2(cos(turn), sin(turn))
        }
        home = atan2(toward.y, toward.x) / (2 * .pi)
        // By its strongest channel and by its light, or a blue would shine and a yellow would be a wall.
        water *= water
        let light = min(1, 0.45 / max(simd_dot(water, Self.weights), 1e-3))
        // Blue is dark to the eye. The same amount of a red or a gray is a wall and not a depth, so of those there is
        // only a tinge, and the shafts have the color.
        let blue = simd_smoothstep(0, 0.7, water.z - water.x)
        top = water * (0.060 + 0.065 * blue) * light
        middle = water * (0.013 + 0.030 * blue) * light
        deep = water * (0.0025 + 0.005 * blue) * light
        sun = simd_mix(water, SIMD3(repeating: 1), SIMD3(repeating: 0.22)) * 0.75 * light
    }

    /// Brought up to what its strongest channel can do, with a limit to how much light that may be.
    private static func lit(_ color: SIMD3<Float>, most: Float = 0.5) -> SIMD3<Float> {
        let color = simd_max(color, SIMD3(repeating: 0.004))
        let full = color / max(color.max(), 0.05)
        return full * min(1, most / max(simd_dot(full, weights), 1e-3))
    }

    private func color(_ t: Float) -> SIMD3<Float> {
        isOwn ? PaletteSwatch(palette: Palettes.own, own: own).rgb(t) : wave.color(home + 0.9 * (t - 0.8))
    }

    func core(_ hue: Float) -> SIMD3<Float> { Self.lit(color(hue)) }

    func glass(_ hue: Float) -> SIMD3<Float> {
        let ice: SIMD3<Float> =
            isOwn
            ? [0.30, 0.68, 1.0] : simd_mix(Self.lit(color(hue + 0.18)), [1, 1, 1], [0.25, 0.25, 0.25])
        return Self.lit(simd_mix(ice, color(hue), SIMD3(repeating: 0.26)), most: 0.6)
    }
}
