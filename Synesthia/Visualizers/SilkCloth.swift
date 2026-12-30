import Foundation
import simd

/// One way to fold the cloth: the four numbers of a Clifford attractor
/// (https://paulbourke.net/fractals/clifford/).
///
/// The attractor is what is left after thousands of rounds, a cloud of points and never enough of them. After
/// four, a smooth sheet is still a smooth sheet, folded over and over, and that is the picture.
nonisolated struct SilkFigure: Equatable {
    /// a, b, c and d. In all of `SilkCloth.figures` a and c are positive and b is negative. Where a or b goes
    /// through 0 the cloth collapses into a line, so a figure whose a and b have the same sign can't be on a
    /// way with one of these. All others are these in a mirror: (a, b, -c, -d), (-a, -b, -c, d) and
    /// (-a, -b, c, -d) look like (a, b, c, d).
    let knobs: SIMD4<Float>
    /// How much more light it needs than others with as much cloth, measured in three passages. Without it one
    /// was half as bright as the next.
    let light: Float
    /// Of the box around it, how far it reaches from there, and how to turn it so that its long side lies
    /// across.
    private(set) var middle = SIMD3<Float>(repeating: 0)
    private(set) var reach = SIMD3<Float>(repeating: 1)
    private(set) var angle: Float = 0

    /// Half the side of the sheet before it is folded.
    static let sheet: Float = 1.5
    static let mostFolds: Float = 4

    init(_ a: Float, _ b: Float, _ c: Float, _ d: Float, light: Float = 1) {
        knobs = SIMD4(a, b, c, d)
        self.light = light
        let side = 48
        let points = (0..<(side * side)).map { i in
            let uv = SIMD2(Float(i % side), Float(i / side)) / Float(side - 1)
            return Self.place(uv, knobs, folds: Self.mostFolds)
        }
        let flat = points.map { SIMD2($0.x, $0.y) }
        angle = -SilkCloth.axis(flat).angle
        let (turn, back) = (SilkCloth.Turn(angle), SilkCloth.Turn(-angle))
        var (low, high) = (SIMD3<Float>(repeating: .infinity), SIMD3<Float>(repeating: -.infinity))
        for p in points {
            let q = SIMD3(turn(SIMD2(p.x, p.y)), p.z)
            (low, high) = (simd_min(low, q), simd_max(high, q))
        }
        let center = (low + high) / 2
        reach = (high - low) / 2
        middle = SIMD3(back(SIMD2(center.x, center.y)), center.z)
    }

    /// Where a point of the sheet gets to. The third number isn't Clifford's. It only gives the folds some
    /// depth.
    static func place(_ uv: SIMD2<Float>, _ knobs: SIMD4<Float>, folds: Float) -> SIMD3<Float> {
        var p = SIMD3((uv * 2 - 1) * sheet, 0)
        var left = folds
        while left > 0 {
            let x = sin(knobs.x * p.y) + knobs.z * cos(knobs.x * p.x)
            let y = sin(knobs.y * p.x) + knobs.w * cos(knobs.y * p.y)
            let folded = SIMD3(x, y, 0.2 * p.z + 0.8 * sin(1.4 * p.x) * cos(1.1 * y))
            p += (folded - p) * min(left, 1)
            left -= 1
        }
        return p
    }

    /// What makes it about as large as a picture of this shape.
    func size(aspect: Float) -> Float {
        min(0.92 / reach.y, 0.88 * min(aspect, 1.9) / max(reach.x, 0.7 * reach.z))
    }
}

/// How the cloth is folded, where it is on its way around itself, what a beat did to it and where the camera
/// is: the part of Silk that has a memory. The rest is in Silk.metal.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
nonisolated struct SilkCloth {
    /// What the shaders get to know of it. Mirrored by `SilkFrame` in Silk.metal.
    struct Frame {
        var knobs = SIMD4<Float>(repeating: 0)
        /// The middle of the figure, and in `w` what makes it as large as the picture.
        var middle = SIMD4<Float>(0, 0, 0, 1)
        /// The curve in which a rope lies, a sine along it: how high, how many radians for a unit of length, and
        /// where it begins. And how far the last beat lifts it on its way along the rope. The one before pushes
        /// it down.
        var bow = SIMD4<Float>(repeating: 0)
        /// The last two beats: how far along the threads their light is, or along the rope, and what is left of
        /// it.
        var wave = SIMD2<Float>(repeating: -10)
        var waveLight = SIMD2<Float>(repeating: 0)
        /// How often it is folded, with a last fold that can be half done.
        var folds: Float = SilkFigure.mostFolds
        var angle: Float = 0
        /// Around its upright axis, and toward the camera.
        var turn: Float = 0
        var tilt: Float = 0
        /// Wrung out before a Drop: how long and how thin it is for its size, and by what angle it is twisted
        /// from one place to one a unit further.
        var stretch: Float = 1
        var thin: Float = 1
        var twist: Float = 0
        /// Of the camera.
        var roll: Float = 0
        var pan = SIMD2<Float>(repeating: 0)
        var zoom: Float = 1
        /// How loud it is, slowly enough for all of the cloth.
        var glow: Float = 0
        /// Where in `frame.music.past` this moment is.
        var past: Float = 0
        /// How far the lights in the threads have got. It goes back to 0 at 64, where each of them is where
        /// it began.
        var flow: Float = 0
        /// How much of the light that the cloth leaves behind is seen, and how much of the one far behind it.
        var linger: Float = 0
        var haze: Float = 0
        /// Where in the Palette the sheet begins.
        var hue: Float = 0
        /// How much of a rope it is, from 0 to 1, and half the length of that. In a cloth the colors and the
        /// beats go along the threads, and in a rope from one end to the other.
        var rope: Float = 0
        var length: Float = 1
        /// The bass of the last second and a half on its way along the threads, one every `knotTime`.
        var bass = [20 of Float](repeating: 0)
    }

    /// For quiet music and for loud. The first have much air between the folds, and the second fill the
    /// picture.
    ///
    /// Any of them can turn into any other, and no number says of two figures whether the cloth stays folded
    /// between them. It can be one flat sheet halfway, which looks like a barrel. `SilkClothTests` goes all
    /// of the ways and measures, so a new figure has to get on with the others.
    static let quiet = [
        SilkFigure(1.16, -1.60, 1.21, -0.88, light: 0.85), SilkFigure(1.57, -1.87, 0.32, -0.82, light: 1.1),
        SilkFigure(1.21, -1.93, 1.21, 0.56, light: 0.85), SilkFigure(1.52, -1.54, 0.86, -0.49, light: 0.95),
        SilkFigure(1.99, -1.37, 0.28, -1.44, light: 1.1), SilkFigure(1.19, -2.04, 0.40, -0.82, light: 1.5),
        SilkFigure(1.33, -1.49, 0.57, -1.38), SilkFigure(1.17, -1.79, 0.68, -0.96, light: 1.15),
    ]
    static let full = [
        SilkFigure(1.92, -1.12, 0.90, -1.24, light: 0.85), SilkFigure(1.60, -1.42, 1.21, -0.78, light: 0.85),
        SilkFigure(1.19, -2.02, 0.98, -0.62, light: 1.1), SilkFigure(1.32, -1.56, 0.99, -1.32, light: 0.85),
        SilkFigure(1.84, -1.68, 0.98, -0.04, light: 1.2), SilkFigure(1.54, -1.98, 0.66, -0.56, light: 0.95),
        SilkFigure(1.52, -1.84, 1.05, -0.38, light: 0.95),
    ]
    static let figures = quiet + full
    /// The `glow` from which on it is a loud one's turn.
    static let loud: Float = 0.52

    /// Bars and seconds from one change to the next, and seconds after which there is one without any beat.
    static let bars = 4
    static let least = 7.0
    static let most = 24.0
    /// Beats that a figure is seen at rest before a new Section can change it.
    static let rest = 4.0
    /// Beats that it takes to become the next one, whatever Speed is set to, and seconds if a Drop comes
    /// before that.
    static let handover = 7.0
    static let dropHandover = 0.8

    /// How a Build wrings the cloth.
    struct Wringing: Equatable {
        /// The angle at which the rope lies in a picture of 16 to 10.
        let lean: Float
        /// By what angle it is twisted from one place to one a unit further.
        let twist: Float
        /// How far it is from a straight line, and with which part of a sine: an S, an arch, or hanging.
        let bow: Float
        let part: Float
    }
    /// Every Build takes the next one, or nobody could tell one from another.
    static let wringings = [
        Wringing(lean: 0.30, twist: 3.0, bow: 0.13, part: 0),
        Wringing(lean: -0.42, twist: -2.4, bow: 0.12, part: 1.6),
        Wringing(lean: 0.52, twist: -3.4, bow: 0.10, part: -1.6),
        Wringing(lean: -0.20, twist: 2.6, bow: 0.17, part: -1.2),
        Wringing(lean: 0.20, twist: 3.4, bow: 0.15, part: 1.9),
        Wringing(lean: -0.50, twist: -3.0, bow: 0.14, part: 3.1),
    ]
    /// How a Drop throws the cloth at the camera.
    private struct Burst {
        /// Seconds that the last folds take, the camera, and the way to where the cloth is closest.
        let folds: Float
        let camera: Float
        let closest: Float
        /// How much more light there is.
        let light: Float

        func mixed(with other: Burst, _ part: Float) -> Burst {
            Burst(
                folds: simd_mix(folds, other.folds, part), camera: simd_mix(camera, other.camera, part),
                closest: simd_mix(closest, other.closest, part), light: simd_mix(light, other.light, part))
        }
    }
    private static let fromRope = Burst(folds: 1, camera: 0.1, closest: 0.5, light: 0.2)
    /// By the Hits there is no rope. An open cloth fills the picture already, and if it were thrown as fast, its
    /// edges would cross the same places so often that they flash.
    private static let fromCloth = Burst(folds: 1.5, camera: 0.5, closest: 1.5, light: 0)
    /// The same on a first play, for a Drop that no Build came before. After four bars of one there isn't much of a rope
    /// yet either, and the more there is, the more it is `fromRope`. When it was all of that from a third of a rope on,
    /// up to 70% of a field flashed with much Spin.
    private static let withoutBuild = Burst(folds: 2, camera: 1, closest: 2, light: 0)
    /// How much tighter a beat makes it, and what all beats of a Build come to at the most.
    static let notch: Float = 0.12
    static let tightest: Float = 1.6

    static let knotTime = 0.075
    /// How far the camera is from the middle of the cloth. Silk.metal has it too.
    static let away: Float = 4.2

    // What travels. All of it counts beats and goes on between two Hits, where the Count waits.
    private var flow = 0.0
    private var sincePulse = 100.0
    private var push = 0.0
    private var angle = 0.35

    private var waves: [(age: Double, strength: Float)] = []
    private var pulls = 0
    private var tug = (Spring(value: 0), Spring(value: 0))
    private var drawn = Spring(value: 0)
    /// Which of the `wringings` it is, and whether that one still has the cloth.
    private(set) var wringing = 0
    private var isHeld = false
    /// The beats that have tightened it, and by how much it is tighter.
    private var notches: Float = 0
    private var tight = Spring(value: 0)
    private var sinceBurst = 100.0
    private var burst = Self.fromRope
    private var sinceDrop = Float(SongMoment.farAway)

    /// Which figure it is, the one that it becomes, and how many quiet and loud ones there have been.
    private(set) var figure = 0
    private(set) var next: (figure: Int, done: Double)?
    private var turns: (quiet: Int, full: Int)?
    private var wantsNext = false
    /// Whether the figure of the Drop is there, or on its way, and whether it has to hurry.
    private var (isReady, isHurried) = (false, false)
    private var sinceChange = 0.0
    private var rested = 100.0
    private var barsSince = 0
    private var bar: Float?
    private var section: Float?
    /// Beats since the Section began, if anybody saw it.
    private var intoSection: Double?

    private var glow: Float = 0
    private var hue: Float = 0
    private var folds: Float = 3
    private var bass: Float = 0
    /// Of the last 100 sixtieths of a second, the newest first, and the time since that one.
    private var bassPast = [Float](repeating: 0, count: 100)
    private var bassRest = 0.0

    /// How much of its light is right for the cloth as it lies there. In many layers it would be twice as
    /// bright as where it is one flat sheet, which it can be on its way from one figure to another.
    private(set) var exposure: Float = 1

    private var roll: Float = 0
    private var camera: (pan: SIMD2<Float>, zoom: Float)?

    /// `threads`, `afterglow` and `spin` are the Options, and `now` is where in `frame.music.past` this moment is.
    mutating func advance(
        _ u: VizUniforms, threads: Float = 1, afterglow: Float = 1, spin: Float = 1, now: Float = 0
    ) -> Frame {
        let dt = Double(min(max(u.dt, 0), 0.1)), step = Float(dt)
        let isCalm = u.reduceMotion > 0.5
        // Where nobody listens for a Drop, the bass that comes back is all there is.
        let isRise = u.riseHit > 0.5
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop) || isRise
        sinceDrop = u.sinceDrop
        // A First Play knows of a Build at about 0.4, and gets no further than 0.56. A Song Map gets to 1.
        let build = 0.75 * simd_smoothstep(0.04, 0.5, u.build) + 0.25 * simd_smoothstep(0.5, 1, u.build)
        // Not `level`. That is so even after the automatic gain that a quiet part would look like a loud one.
        let loudness = u.energy
        if turns == nil {
            // Whoever picks it again gets to see another one first.
            let start = Int(min(abs(u.beats), 1e6))
            (turns, wringing) = ((start, start / 2), start % Self.wringings.count)
            (glow, hue, drawn.value) = (loudness, Self.hue(of: u.section), isCalm ? 0.5 * build : build)
            folds = Self.folds(for: glow)
            figure = pick(glow > Self.loud)
        }

        if build > 0.1, !isHeld {
            (wringing, isHeld) = ((wringing + 1) % Self.wringings.count, true)
        } else if build == 0, drawn.value < 0.1 {
            isHeld = false
        }
        let gone = travel(u, dt, threads: threads, spin: spin, isCalm: isCalm)
        if isDrop || build == 0 { notches = 0 }
        // Reduce Motion takes a Drop for what it also is, a new Section.
        sinceBurst = isDrop && !isCalm ? 0 : sinceBurst + dt
        if isDrop {
            let rope = simd_smoothstep(0.35, 0.5, drawn.value)
            burst = isRise ? Self.fromCloth : Self.withoutBuild.mixed(with: Self.fromRope, rope)
        }
        if isRise, !isCalm { glow = max(glow, 0.8) }
        change(u, dt, gone, build: build, isBurst: isDrop && !isCalm, isCalm: isCalm)

        let isOpening = sinceBurst < 3
        // Off at once, and then slower. Faster, or with more of a twist to undo, the edges of the cloth cross
        // the same places so often that they flash.
        if sinceBurst == 0 { drawn.velocity = -2.8 * drawn.value }
        drawn.go(
            to: isCalm ? 0.5 * build : build, pace: isOpening ? 4 : 3, damping: isOpening ? 0.85 : 1, dt: step
        )
        // Every beat makes it a little tighter, and the last four before a Drop that a map knows of pull at it.
        let strain = isCalm ? 0 : build * pow(simd_clamp(1 - u.toDrop / 4, 0, 1), 2)
        tight.go(
            to: Self.tightest * (1 - exp(-Self.notch * notches / Self.tightest)) + strain,
            pace: isOpening ? 12 : 16, damping: isOpening ? 1 : 0.6, dt: step)
        Self.follow(&glow, loudness, up: 0.35, down: 1.2, step)
        Self.follow(&hue, Self.hue(of: u.section), up: 0.8, down: 0.8, step)
        // It has all of its folds when it is wrung, so a Drop has nothing to do but to let go.
        let all = isOpening ? 1 : min(1.5 * build, 1)
        Self.follow(
            &folds, simd_mix(Self.folds(for: glow), SilkFigure.mostFolds, all), up: burst.folds, down: 3, step
        )
        let swell = Self.heard(u.bass, u.sensitivity) * (isCalm ? 0.4 : 1)
        bassRest += dt
        while bassRest >= 1.0 / 60 {
            bassRest -= 1.0 / 60
            Self.follow(&bass, swell, up: 0.08, down: 0.28, 1.0 / 60)
            bassPast.removeLast()
            bassPast.insert(bass, at: 0)
        }

        // A beat pulls the cloth out of shape, each one in another direction, and it swings back. The rest of
        // the time it drifts, so little that a beat is what one sees.
        let pull =
            tug.0.value * SIMD4(0.10, -0.08, 0.12, 0.10) + tug.1.value * SIMD4(-0.07, 0.10, -0.10, 0.13)
        let drift = SIMD4<Float>(
            Float(sin(flow * 0.21)), Float(sin(flow * 0.17 + 1)), Float(sin(flow * 0.13 + 2)),
            Float(sin(flow * 0.19 + 3)))
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        let from = Self.figures[figure], to = Self.figures[next?.figure ?? figure]
        let done = simd_smoothstep(0, 1, Float(next?.done ?? 0))
        var frame = Frame()
        frame.knobs = simd_mix(from.knobs, to.knobs, SIMD4(repeating: done)) + 0.05 * drift + pull
        frame.middle = simd_mix(
            SIMD4(from.middle, from.size(aspect: aspect)), SIMD4(to.middle, to.size(aspect: aspect)),
            SIMD4(repeating: done))
        frame.angle = simd_mix(from.angle, to.angle, done)
        frame.folds = folds
        // It hurries past the side from which there is the least to see.
        frame.turn = Float((angle - 0.32 * sin(2 * angle)).remainder(dividingBy: 2 * .pi))
        frame.tilt = 0.25 + 0.12 * Float(sin(flow * 0.05))
        let wrung = drawn.value, way = Self.wringings[wringing]
        // A very wide window gets a longer cloth, or it would be half empty, and a rope with as many turns.
        let long = 1 + 1.1 * Self.wide(aspect)
        frame.stretch = long * (1 + 0.1 * wrung + 0.1 * strain)
        frame.thin = max(1 - 0.86 * wrung - 0.04 * strain, 0.08)
        frame.twist = (way.twist * wrung + (way.twist < 0 ? -1 : 1) * tight.value) / long
        frame.rope = simd_smoothstep(0.3, 0.8, wrung)
        frame.bow = SIMD4(way.bow * frame.rope, 2 / long, way.part, isCalm ? 0 : frame.rope * lift(u.bpm))
        for (i, wave) in waves.enumerated() {
            frame.wave[i] = Float(1.25 * (1 - exp(-wave.age / 0.28))) - 0.1
            // Along a rope one sees it get to the end.
            frame.waveLight[i] =
                (0.65 + 1.6 * frame.rope) * wave.strength
                * Float(exp(-wave.age / (0.22 + 0.13 * Double(frame.rope))))
        }
        frame.glow = glow
        frame.hue = hue - 0.06 + 0.22 * glow
        frame.past = now
        frame.flow = Float(flow.truncatingRemainder(dividingBy: 64))
        // The trail feeds on itself, and at twice this it would never fade.
        frame.linger = 0.5 * min(afterglow, 1.55)
        frame.haze = 0.08 * (1 - 0.65 * min(max(wrung, 0), 1))
        for i in 0..<20 {
            let ago = Double(i) * Self.knotTime * 60 + 1 - bassRest * 60
            let at = min(Int(ago), 98)
            frame.bass[i] = simd_mix(bassPast[at], bassPast[at + 1], Float(ago - Double(at)))
        }
        look(at: &frame, light: simd_mix(from.light, to.light, done), aspect: aspect, step)
        return frame
    }

    // MARK: - What a beat does

    /// How far a beat lifts a rope, up and down by turns.
    private func lift(_ bpm: Float) -> Float { (pulls % 2 == 0 ? 0.03 : -0.03) * Self.ease(bpm) }

    /// How much of that is right for a tempo. At 174 beats a minute a rope would cross the same places so often
    /// that they flash.
    private static func ease(_ bpm: Float) -> Float { min(1, pow(120 / max(bpm, 60), 2)) }

    /// How fast everything travels. The upper half of the slider does half of what it says: with all of it, the
    /// edges and the lights in the threads cross the same places so often that they flash.
    static func pace(_ speed: Float) -> Float { speed <= 1 ? max(speed, 0.01) : 1 + 0.5 * (speed - 1) }

    /// Takes the beat of this frame, if it has one, and returns how many beats go by in it.
    private mutating func travel(
        _ u: VizUniforms, _ dt: Double, threads: Float, spin: Float, isCalm: Bool
    ) -> Double {
        let pace = Double(max(u.bpm, 30)) / 60
        var gone = 0.0
        if u.beatHit > 0.5 {
            // A frame comes up to one after the beat that it has. What happened before it and after it are
            // two things, or it would be less of a beat the fewer frames there are.
            let late = u.clockConfidence > 0 ? Double(u.beatPhase) / pace : 0
            gone = pass(max(dt - late, 0), pace)
            hit(min(u.beat * Float(exp(7 * late)), 1), u, threads: threads, isCalm: isCalm)
            gone += pass(min(late, dt), pace)
        } else {
            gone = pass(dt, pace)
        }
        let speed = Double(Self.pace(u.speed))
        flow += gone * speed
        angle += gone * pow(speed, 0.7) * 0.075 * Double(spin)
        // While it is wrung, its long side goes across the picture.
        let across = (angle / .pi).rounded() * .pi
        angle += (across - angle) * (1 - exp(-1.5 * dt * Double(max(drawn.value, 0))))
        return gone
    }

    private mutating func hit(_ beat: Float, _ u: VizUniforms, threads: Float, isCalm: Bool) {
        sincePulse = 0
        push = isCalm ? 0 : Double(min(1, 1.4 * beat))
        waves = [(0, beat)] + waves.prefix(1)
        pulls += 1
        if !isCalm {
            if isHeld { notches += Self.ease(u.bpm) }
            // As hard as the drums play, or not all that hard where nobody hears them. Less with the
            // brighter threads of the upper half of that slider, and hardly while a Drop opens the cloth. Edges
            // that swing as well would cross the same places so often that they flash.
            let drums = u.clockConfidence > 0 ? 0.55 + 0.45 * u.drum : 0.65
            let calmer = 1 - 0.5 * simd_clamp(threads - 1, 0, 1)
            let pull = 14 * beat * drums * calmer * simd_smoothstep(0.6, 2, Float(sinceBurst))
            let direction = Float(pulls) * 2.4
            tug.0.velocity += pull * cos(direction)
            tug.1.velocity += pull * sin(direction)
        }
    }

    /// Lets some time go by without a beat, and returns how many beats that is.
    private mutating func pass(_ dt: Double, _ pace: Double) -> Double {
        /// How far it gets in `time` seconds after a push: quickly at first, then slower than the song, and
        /// like the song again where no beat has come for a while. Sooner than that, one would see less of
        /// kicks that come unevenly.
        func way(_ time: Double) -> Double {
            pace * (time + push * (0.34 * (1 - exp(-time / 0.1)) - 0.68 * min(time, 1.5)))
        }
        let gone = way(sincePulse + dt) - way(sincePulse)
        sincePulse += dt
        for i in waves.indices { waves[i].age += dt }
        tug.0.go(to: 0, pace: 13, damping: 0.65, dt: Float(dt))
        tug.1.go(to: 0, pace: 13, damping: 0.65, dt: Float(dt))
        return gone
    }

    // MARK: - Another figure

    static func folds(for glow: Float) -> Float { simd_mix(2, 4, simd_smoothstep(0.35, 0.7, glow)) }

    private mutating func pick(_ isLoud: Bool) -> Int {
        if isLoud {
            turns!.full += 1
            return Self.quiet.count + turns!.full % Self.full.count
        }
        turns!.quiet += 1
        return turns!.quiet % Self.quiet.count
    }

    /// Whether the next Section is so close that it would come in the middle of a change, or right after it. It
    /// brings one of its own.
    private func isSectionClose(_ phase: Float) -> Bool {
        // On a First Play that is a guess, and the Section can go on for much longer.
        guard barsSince < 2 * Self.bars else { return false }
        guard let intoSection, phase > 0 else { return phase > 0.8 }
        return intoSection * Double((1 - phase) / phase) < Self.handover + Self.rest
    }

    /// Every four bars, with a new Section, in a Build and with a Drop. With Reduce Motion only once in a
    /// Section.
    private mutating func change(
        _ u: VizUniforms, _ dt: Double, _ gone: Double, build: Float, isBurst: Bool, isCalm: Bool
    ) {
        sinceChange += dt
        rested += gone
        if let bar, bar != u.bar { barsSince += 1 }
        bar = u.bar
        if let into = intoSection { intoSection = into + dt * Double(max(u.bpm, 30)) / 60 }
        if let section, section != u.section {
            intoSection = 0
            // The one that a Drop begins has its figure already, and one that comes in the middle of a change
            // takes that for its own.
            if sinceBurst > 3, next == nil { wantsNext = true }
        }
        section = u.section
        // Asked anew in every frame. What is right in the middle of a bar can be too close to the next Section
        // when the bar is over.
        let isTime =
            !isCalm
            && (barsSince >= Self.bars && sinceChange > Self.least && !isSectionClose(u.sectionPhase)
                || sinceChange > Self.most)
        if isBurst {
            // The next one is there already, or nearly. Without a Build, or after a short one, it takes its time, or it
            // would flash.
            let isNear = isReady && drawn.value > 0.42
            (wantsNext, isHurried, isReady) = (!isReady && next == nil, isNear, false)
            (sinceChange, barsSince) = (0, 0)
        } else if build < 0.05 {
            isReady = false
        }
        // In the frame of a Drop there is still some of the Build left.
        let isBuild = build > 0.3 && !isCalm && sinceBurst > 3
        // At the beginning of a bar. By the Hits nobody knows where that is, and any of them will do.
        let isBeat =
            u.clockConfidence > 0
            ? u.beatInBar < 0.5 && u.beatPhase < 0.3 : u.beatHit > 0.5 || sincePulse > 1.5
        let isFree = sinceBurst < 1 || build < 0.03 && rested > Self.rest && isBeat
        if next == nil, isBuild ? !isReady : (wantsNext || isTime) && isFree {
            next = (pick(isBuild || sinceBurst < 1 || glow > Self.loud), 0)
            (wantsNext, isHurried, isReady) = (false, false, isBuild)
            (sinceChange, barsSince) = (0, 0)
        }
        guard let now = next else { return }
        let done = now.done + max(gone / Self.handover, isHurried ? dt / Self.dropHandover : 0)
        next = done < 1 ? (now.figure, done) : nil
        if done >= 1 { (figure, rested) = (now.figure, 0) }
    }

    /// Every Section begins at another place of the Palette, and never far from the one before.
    static func hue(of section: Float) -> Float {
        0.34 * ((0.618 * section + 0.5).truncatingRemainder(dividingBy: 1) - 0.5)
    }

    /// `heard` in Shared.h: Sensitivity lifts what is quiet and leaves what is loud where it is.
    static func heard(_ band: Float, _ sensitivity: Float) -> Float {
        let gain = min(sensitivity, 3), v = simd_clamp(band, 0, 1)
        return gain <= 1 ? v * gain : 1 - pow(1 - v, gain)
    }

    // MARK: - The camera

    /// A turn by an angle, which a few hundred points share.
    struct Turn {
        let (c, s): (Float, Float)
        init(_ angle: Float) { (c, s) = (cos(angle), sin(angle)) }
        func callAsFunction(_ p: SIMD2<Float>) -> SIMD2<Float> {
            SIMD2(c * p.x - s * p.y, s * p.x + c * p.y)
        }
    }

    /// Goes after the cloth so that it fills the picture and its long side lies across, whatever the figure and
    /// the window. Slowly, or it would take out what a beat does. When it is loud the camera is closer and
    /// there is more light, and a Drop throws the cloth out of the picture and all of its light with it.
    private mutating func look(at frame: inout Frame, light own: Float, aspect: Float, _ dt: Float) {
        let isFirst = camera == nil
        let loud = simd_smoothstep(0.35, 0.8, glow), passed = Float(sinceBurst)
        // In a very wide window the folds may run off at the top and the bottom.
        let wide = Self.wide(aspect), tall = 1 + 0.5 * wide

        let points = Self.outline(frame), axis = Self.axis(points)
        let lean = Self.wringings[wringing].lean
        let level =
            (lean < 0 ? -1 : 1) * simd_mix(1.2, abs(lean), simd_smoothstep(0.55, 1.6, aspect))
            * (1 - 0.6 * wide)
        let off = (level - axis.angle - roll).remainder(dividingBy: .pi)
        roll += off * (isFirst ? 1 : axis.long * (1 - exp(-dt * (sinceBurst < 1 ? 3 : 0.8))))
        roll = roll.remainder(dividingBy: 2 * .pi)
        frame.roll = roll
        frame.length = max(points.reduce(0) { max($0, abs($1.x)) }, 0.3)

        let turn = Turn(roll)
        var (low, high) = (SIMD2<Float>(repeating: .infinity), SIMD2<Float>(repeating: -.infinity))
        for p in points {
            let q = turn(p)
            (low, high) = (simd_min(low, q), simd_max(high, q))
        }
        let half = simd_max((high - low) / 2, SIMD2(repeating: 0.05))
        let near = simd_mix(simd_mix(0.72, 0.92, loud), 0.92, frame.rope)
        let target = (pan: (high + low) / 2, zoom: min(near * tall / half.y, near * aspect / half.x, 2.2))
        var now = camera ?? target
        let time = simd_mix(burst.camera, next == nil ? 0.9 : 0.5, simd_smoothstep(0.4, 3, passed))
        now.pan += (target.pan - now.pan) * (1 - exp(-dt / time))
        Self.follow(&now.zoom, target.zoom, up: time, down: 0.4 * time, dt)
        camera = now
        // The cloth can be faster than that, and still not leave the picture by more than this.
        let most = simd_max(simd_abs(high - now.pan), simd_abs(low - now.pan)) / SIMD2(aspect, tall)
        let zoom = min(now.zoom, Self.edge(loud) / simd_reduce_max(most))
        (frame.pan, frame.zoom) = (
            now.pan, zoom * (1 + 0.35 * simd_smoothstep(0, burst.closest, passed) * exp(-passed / 2.5))
        )

        // Wrung out it is a rope, small and right in the middle, and that may glow. With more light in a Drop, or
        // with a camera that gets closer sooner, macOS's detector sees a flash in it at a low Sensitivity.
        let surface = Self.surface(points) * zoom * zoom * max(1.6 / aspect, 1)
        let light =
            own * Self.exposure(of: surface) * simd_mix(0.6, 1.2, loud)
            * (1 + 0.5 * simd_clamp(drawn.value, 0, 1)) * (1 + burst.light * exp(-passed / 1.5))
        exposure += (light - exposure) * (isFirst ? 1 : 1 - exp(-dt / (passed < 0.5 ? 0.06 : 0.25)))
    }

    /// From 0 in a window of 16 to 9 to 1 in one of 32 to 9.
    static func wide(_ aspect: Float) -> Float { simd_smoothstep(1.7, 3.2, aspect) }

    /// How far the cloth may reach, where 1 is the edge of the picture.
    static func edge(_ loud: Float) -> Float { simd_mix(0.92, 1.06, loud) }

    private static let side = 11

    /// Where some points of the cloth are in the picture, before it is rolled and without the bass.
    static func outline(_ frame: Frame) -> [SIMD2<Float>] {
        let turns = (Turn(frame.angle), Turn(frame.turn), Turn(frame.tilt))
        return (0..<(side * side)).map { i in
            let p = place(SIMD2(Float(i % side), Float(i / side)) / Float(side - 1), frame, turns)
            return SIMD2(p.x, p.y) * away / (away + p.z)
        }
    }

    /// How much cloth there is to see between these points, with every layer that lies over another. A picture
    /// of 16 to 10 has a surface of 6.4.
    private static func surface(_ points: [SIMD2<Float>]) -> Float {
        points.indices.reduce(0) { sum, i in
            guard i % side + 1 < side, i + side < points.count else { return sum }
            let (a, b) = (points[i + 1] - points[i], points[i + side] - points[i])
            return sum + abs(a.x * b.y - a.y * b.x)
        }
    }

    /// What makes the picture about as bright with little cloth in it as with much, tried out with all
    /// figures.
    static func exposure(of surface: Float) -> Float {
        simd_clamp(pow(max(surface, 0.01) / 6, -0.45), 0.55, 1.8)
    }

    /// `silkPlace` in Silk.metal, without the bass, what a beat does to a rope, and the roll.
    static func place(_ uv: SIMD2<Float>, _ frame: Frame, _ turns: (Turn, Turn, Turn)) -> SIMD3<Float> {
        var p = SilkFigure.place(uv, frame.knobs, folds: frame.folds)
        p = (p - SIMD3(frame.middle.x, frame.middle.y, frame.middle.z)) * frame.middle.w
        (p.x, p.y) = parts(turns.0(SIMD2(p.x, p.y)))
        (p.x, p.z) = parts(turns.1(SIMD2(p.x, p.z)))
        (p.y, p.z) = parts(turns.2(SIMD2(p.y, p.z)))
        p *= SIMD3(frame.stretch, frame.thin, frame.thin)
        (p.y, p.z) = parts(Turn(frame.twist * p.x)(SIMD2(p.y, p.z)))
        p.y += frame.bow.x * sin(frame.bow.y * p.x + frame.bow.z)
        return p
    }

    private static func parts(_ p: SIMD2<Float>) -> (Float, Float) { (p.x, p.y) }

    /// The angle at which the long side of a cloud of points lies, and from 0 to 1 how much of a long side it
    /// has.
    static func axis(_ points: [SIMD2<Float>]) -> (angle: Float, long: Float) {
        let mean = points.reduce(SIMD2(repeating: 0), +) / Float(points.count)
        var (difference, both, sum) = (Float(0), Float(0), Float(1e-6))
        for p in points {
            let q = p - mean
            difference += q.x * q.x - q.y * q.y
            both += 2 * q.x * q.y
            sum += simd_length_squared(q)
        }
        return (0.5 * atan2(both, difference), simd_length(SIMD2(difference, both)) / sum)
    }

    private static func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
