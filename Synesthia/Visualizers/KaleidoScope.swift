import Foundation
import simd

/// What is in the kaleidoscope: which figures are drawn and where, how far the picture grows in this frame,
/// how it is folded and which colors it has. All of Kaleido that has a memory, but for the picture itself.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
nonisolated struct KaleidoScope {
    /// A line that goes around the middle in waves. Mirrored by `KaleidoFigure` in Kaleido.metal.
    struct Figure: Equatable {
        /// The logarithm of how far from the middle it is, and how far it swings.
        var radius: Float = 0
        var swing: Float = 0
        /// How many waves it has in half a fold, and where they are.
        var waves: Float = 1
        var phase: Float = 0
        /// Finer ones on top of those: how large they are for the others, and how many.
        var ripple: Float = 0
        var ripples: Float = 2
        /// How much light the line leaves behind in a sixtieth of a second, and how much the picture gets
        /// that goes across it.
        var line: Float = 0
        var fill: Float = 0
    }

    /// Mirrored by `KaleidoFrame` in Kaleido.metal.
    struct Frame: Equatable {
        /// How far the picture grows in this frame, as a logarithm. Less than 0 if it falls inward.
        var growth: Float = 0
        /// The same in beats, whichever way it goes, for what bends the picture on its way.
        var way: Float = 0
        /// Which step the picture was on a frame ago and is on now. Every whole one begins another ring of
        /// petals.
        var stepBefore: Float = 0
        var stepNow: Float = 0
        /// How much of the light of a frame ago is left.
        var fade: Float = 1
        /// The same on top of that for what is so far out that only a wide window shows it.
        var farFade: Float = 1
        /// Sixtieths of a second since then.
        var ticks: Float = 0
        /// Where nothing may move, the picture dissolves into the one that is this much larger, and this is
        /// how much of it does so in this frame.
        var leap: Float = 0
        var dissolve: Float = 0
        /// 1 to begin with a black picture.
        var isFresh: Float = 0
        /// Two angles that decide where it bends.
        var bendA: Float = 0
        var bendB: Float = 0
        /// The folds, and those that are still there outside of `front`.
        var folds: Float = 8
        var foldsBefore: Float = 8
        var front: Float = 100
        var frontLight: Float = 0
        /// How much of the picture has the new folds and colors, where there is no front.
        var blend: Float = 1
        var turn: Float = 0
        /// The light in the middle.
        var heart: Float = 0
        /// How bright the spokes are, where the light of the last beat is on its way out along them, as a
        /// logarithm, and how strong that is.
        var spokes: Float = 0
        var shot: Float = 0
        var shotLight: Float = 0
        /// How bright a petal is at its end, if it is 1 at its beginning.
        var petalEnd: Float = 0
    }

    /// What the user has set, all of it as it is by default.
    struct Options: Equatable {
        /// 0 is for the song to choose.
        var folds: Float = 0
        var zoom: Float = 1
        var trails: Float = 1
        var spokes: Float = 1

        /// What can be chosen under Folds, in the order of the menu.
        static let folds: [Float] = [0, 4, 5, 6, 8, 10, 12, 16]
    }

    /// What a Section looks like.
    struct Look: Equatable {
        var folds: Float
        /// Which of the five colors comes first, see `KaleidoColors`.
        var color: Int
        /// The waves of the figures of the bass, the middle and the treble, and of the one on the outside.
        var waves: SIMD4<Float>
        var ripple: SIMD4<Float>
        /// Some fill more of the picture than others, and this makes up for it. Without it the same song was
        /// up to a tenth brighter when it came again with other looks.
        var light: Float

        private static let all: [(folds: Float, waves: SIMD4<Float>, ripple: SIMD4<Float>, light: Float)] = [
            (8, [1, 2, 3, 2], [0, 0, 0, 0], 1.00),
            (6, [1, 3, 2, 1], [0.35, 0, 0.3, 0], 1.065),
            (10, [1, 1, 2, 2], [0, 0.4, 0, 0.3], 0.94),
            (5, [2, 1, 3, 1], [0.25, 0.3, 0, 0.2], 1.00),
            (12, [1, 1, 1, 1], [0.2, 0, 0.5, 0], 0.945),
            (7, [1, 2, 4, 1], [0, 0.35, 0, 0], 1.04),
        ]

        /// Six of them in five sets of colors, so it takes thirty Sections until one comes back.
        init(section: Int) {
            let number = max(section, 0)
            (folds, waves, ripple, light) = Self.all[number % Self.all.count]
            color = number * 2 % 5
        }
    }

    /// How much larger everything gets with a beat, as a logarithm.
    static let step = 0.30
    /// With more than this the picture flashes in a fast song, because too much of it goes past with every
    /// beat.
    static let longestStep = 0.55
    /// Steps that a Drop throws the picture outward, all at once. It is more where the figures are drawn
    /// together, or what comes out of them doesn't get to the edges.
    static let burst = 3.5
    /// The same where no Build has drawn them together: a song whose bass begins only then, or where the music
    /// comes back and only the Hits lead.
    static let smallBurst = 2.0
    /// How much of that has happened after so many seconds, 0 to 1. It takes a moment to get going. When the
    /// first frame was the one that went farthest, a Drop with a Song Map was a flash of one frame.
    static func thrown(after time: Double, pace: Double = usualPace) -> Double {
        1 - (1 + time / pace) * exp(-time / pace)
    }
    static let usualPace = 0.03
    /// What `pace` is there. The figures are still far apart then and leave more light on the way. At the pace
    /// of other Drops the canvas was twice as bright three frames later, which is a flash in Mono with little
    /// Sensitivity.
    static let risePace = 0.05
    /// Seconds in which one Look turns into the next with Reduce Motion.
    static let blendTime: Float = 1.8
    /// The picture falls inward from the second beat after a Drop on, for four bars.
    static func isFalling(_ u: VizUniforms) -> Bool {
        u.sinceDrop >= 1 && u.sinceDrop < 1 + 4 * u.beatsPerBar
    }

    private(set) var figures: [Figure] = []
    /// Those of the frame before.
    private(set) var before: [Figure] = []

    private var beat: Double?
    private var phase = 0.0
    private var strength = 0.0
    private var sinceKick = 100.0
    private var kick = 0.0

    /// Beats as far as the picture is concerned, and the way it has turned.
    private var way = 0.0
    private var turn = 0.0
    /// Rings of petals so far. A new one begins at every whole number.
    private var steps = 0.0
    /// Where in this step its ring began, which is at 0 unless a burst came in the middle of it.
    private var ringFrom = 0.0
    /// Whether those are in step with the beats of a clock.
    private var isInStep = false
    /// How far the last Drop or Rise throws the picture, in steps, and the seconds since then.
    private var thrown = 0.0
    private var sinceThrow = 100.0
    private var throwPace = KaleidoScope.usualPace
    private var burstLight: Float = 0

    private var section: Float?
    private var look = Look(section: 0)
    /// Looks that a Rise has brought on top of the Sections, and the seconds since the last new one.
    private var extra = 0
    private var waves = SIMD4<Float>(repeating: 1)
    private var ripple = SIMD4<Float>(repeating: 0)
    private var light: Float = 1
    private var foldsBefore: Float = 8
    var color: Int { look.color }
    private(set) var colorBefore = 0
    private var sinceFront = 100.0
    /// Seconds that the front takes to the corners.
    private var frontTime = 0.8
    /// Less than 1 for one that slows down on its way out. With 0.5 it was through the middle of the canvas in
    /// three frames, and other colors all over it that soon are a flash with four folds.
    private var frontPower = Self.usualFront
    private static let usualFront: Float = 0.8
    /// Seconds that the front of a new Look takes when the bass comes back, and only the Hits lead. The burst comes in
    /// the same moment and out of a quiet part. With the 0.16 of a Drop all of that was a flash to macOS in Mono.
    private static let riseFront = 0.3
    private var sinceDrop: Float?

    private var bass: Float = 0
    private var middle: Float = 0
    private var treble: Float = 0
    /// How fast the picture has been going lately, as a share of a step with every beat.
    private var progress: Float = 1
    /// 1 where the music is quiet and nobody can tell a Build from anything else, because only the Hits lead.
    private var quiet: Float = 0
    /// 1 where there is nothing to hear at all.
    private var silence: Float = 1
    /// How strong the last beat was, and how many seconds ago.
    private var power: Float = 0
    private var sinceBeat: Float = 100
    /// How far the figures have drawn together for a Drop.
    private var tight = Spring(value: 0)
    /// How much more light the outside gets for it.
    private var glow: Float = 0
    /// 1 while the treble is drawn on the outside, which it is as long as the picture falls inward. On the
    /// inside its light would be gone before anybody sees it.
    private var outside: Float = 0

    // MARK: How far

    /// How much of a beat's way the picture has grown by now: most of it at once, and then hardly any more.
    static func way(phase: Double, strength: Double) -> Double {
        let leap = 1 - pow(1 - phase, 5)
        // Where no beat is to be shown, it breathes instead.
        let breath = phase + 0.8 * sin(2 * .pi * phase) / (2 * .pi)
        let share = min(1, 1.6 * strength)
        return breath + (phase + (leap - phase) * 0.86 - breath) * share
    }

    /// The same where only the Hits lead, in beats and `time` seconds after one. Nobody knows when the next
    /// one comes. So each of them brings a leap of its own, and the picture goes on slowly without them. The
    /// loudest part of a song can have none for half a minute, so after a second it goes on faster by itself.
    static func roll(_ time: Double, pace: Double, strength: Double) -> Double {
        let late = max(time - 1, 0)
        return pace * (0.4 * time + 0.35 * late * late / (late + 1)) + 0.65 * strength
            * (1 - exp(-time / 0.085))
    }

    /// Beats that the picture goes on in this frame.
    private mutating func move(_ u: VizUniforms, _ dt: Double) -> Double {
        let (beat, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        defer { (self.beat, self.phase) = (beat, phase) }
        let pace = Double(u.bpm) / 60
        guard u.clockConfidence > 0 else {
            isInStep = false
            if u.beatHit > 0.5 {
                // In a roll they come so fast that the petals going past would flash, so each brings less.
                (sinceKick, kick) = (0, Double(u.beat) * min(sinceKick / 0.5, 1))
                // A Hit begins a ring, unless the last one has only just begun.
                if steps - steps.rounded(.down) > 0.3 { steps = steps.rounded(.up) }
            }
            defer { sinceKick += dt }
            return Self.roll(sinceKick + dt, pace: pace, strength: kick)
                - Self.roll(sinceKick, pace: pace, strength: kick)
        }
        (sinceKick, kick) = (100, 0)
        // A beat keeps its strength for as long as it takes.
        let was = Self.way(phase: self.phase, strength: strength)
        let passed = beat - (self.beat ?? beat)
        if passed != 0 || self.beat == nil { strength = Double(u.beatStrength) }
        let now = Self.way(phase: phase, strength: strength)
        // Beats that nobody has seen, after a pause for example, are not made up for.
        let isFollowing = self.beat != nil && passed >= 0 && passed < 3
        let gone = isFollowing ? max(passed + now - was, 0) : pace * dt
        // From here on every beat is a whole step, so the rings begin on beats.
        if !isInStep || !isFollowing { steps = now - gone }
        isInStep = true
        return gone
    }

    // MARK: A frame

    mutating func advance(
        _ u: VizUniforms, _ options: Options = Options(), colors: [SIMD3<Float>] = KaleidoColors.own
    ) -> Frame {
        let dt = min(max(u.dt, 0), 1)
        let isCalm = u.reduceMotion > 0.5
        let onlyHits = u.clockConfidence <= 0
        // A map can find out that the last one was a little later than it seemed. That isn't another one.
        let isDrop = u.isDrop(after: sinceDrop ?? 0), isDropOfRise = u.isDropOfRise(after: sinceDrop ?? 0)
        sinceDrop = u.sinceDrop
        // Without a clock the bass that comes back has to do for one. It never comes with one.
        let isRise = u.riseHit > 0.5
        hear(u, dt)

        var frame = Frame()
        turnOver(
            u, options, isDrop: isDrop, isRise: isRise, isDropOfRise: isDropOfRise, isCalm: isCalm, dt, &frame
        )

        if isDrop || isRise {
            let burst = max(Self.burst, Double(0.55 + 0.5 * tight.value) / Self.step)
            // After four bars of a Build they are only half drawn together. When that got the whole throw, macOS's
            // detector had it at 44 of 100.
            let hadBuild = isDrop ? Double(simd_smoothstep(0.4, 0.8, tight.value)) : 0
            thrown = simd_mix(Self.smallBurst, burst, hadBuild)
            throwPace = simd_mix(Self.risePace, Self.usualPace, hadBuild)
            (burstLight, sinceThrow) = (isDrop ? 1 : 0.6, 0)
        }
        let surge = light(ofBurst: u, isCalm: isCalm)

        // A Build draws everything together, and before a Drop that is known the last two beats pull it all
        // the way into the middle. Where nobody listens there are no Builds, and what is quiet does some of the same.
        // Silence is no quiet music, and has to be worth looking at as well.
        let audible = simd_smoothstep(0.02, 0.1, u.level)
        let hush = (1 - simd_smoothstep(0.25, 0.85, u.energy)) * audible
        follow(&silence, 1 - audible, up: 3, down: 0.5, dt)
        // Where somebody does, a song has about half of its Energy until the drums are heard, and every song began in
        // the dark for that.
        let small = u.listens > 0.5 ? 0 : hush
        follow(&quiet, small, up: 1.5, down: 0.4, dt)
        if figures.isEmpty { quiet = small }
        let build = max(simd_smoothstep(0.04, 0.55, u.build), 0.6 * quiet)
        if figures.isEmpty { tight.value = build }
        let inhale = isCalm ? 0 : simd_smoothstep(2, 0.3, u.toDrop) * build
        // What a Build has drawn into the middle is missing outside, and there more light makes up for it.
        // The last breath before a Drop is a dark one, though. With Reduce Motion no burst comes in its
        // place, so there it goes slowly.
        follow(&glow, build * (1 - 0.7 * inhale), up: 0.02, down: isCalm ? 1.2 : 0.02, dt)
        let isReleased = u.sinceDrop < 4 && !isCalm
        if isDrop || isRise, !isCalm { tight.velocity -= isDrop ? 6 : 3 }
        tight.go(
            to: build + 0.5 * inhale, pace: isReleased ? 14 : 3 + 6 * inhale, damping: isReleased ? 0.5 : 1,
            dt: dt)
        let willFall = u.sinceDrop < 1 + 4 * u.beatsPerBar && !isCalm
        follow(&outside, willFall ? 1 : 0, up: 0.08, down: 1.5, dt)

        // Whoever comes on later begins with another picture.
        if beat == nil { (way, turn) = (Double(u.beats), Double(u.beats) * 0.045) }
        let gone = move(u, Double(dt))
        let place = steps - steps.rounded(.down)
        // On a first play a Drop is known a tenth of a second after its beat, and a Rise comes later still.
        // By then the ring of that beat is halfway to its dark end, so what the burst throws out begins
        // another.
        if isDrop || isRise { ringFrom = min(place, 0.9) }
        func inRing(_ step: Double) -> Float { Float((step - ringFrom) / (1 - ringFrom)) }
        (frame.stepBefore, frame.stepNow) = (inRing(place), inRing(place + gone))
        steps += gone
        if place + gone >= 1 { ringFrom = 0 }
        // The more goes past with a beat, the more of the picture flashes. So above 1 Speed counts for half,
        // and only a quarter of it is in how far the picture grows.
        let pace = Double(u.speed < 1 ? max(u.speed, 0.05) : 0.5 + 0.5 * u.speed)
        let step = min(
            Self.step * (pace < 1 ? pace : 0.5 + 0.5 * pace) * Double(options.zoom), Self.longestStep)
        // Every ring goes nearly dark before the next one begins. Long steps have one of them on half of the
        // canvas, so there its end is brighter, or half of the canvas flashes. Without a clock nobody knows
        // how long a ring takes, and the loudest part of a song can have the fewest Hits. And after a Drop
        // all of them stay bright.
        let end = onlyHits ? 0.2 * (1 - quiet) : 0.05 + 0.6 * Float(max(step / Self.step - 1, 0))
        frame.petalEnd = max(end, 0.4 * surge)
        // Which way, and how much of it. It nearly stops in a Build.
        let growing =
            Double((1 - 0.85 * build) * (1 - inhale) - 1.5 * inhale) * (Self.isFalling(u) ? -1 : 1)
        let throwing =
            isCalm
            ? 0
            : thrown
                * (Self.thrown(after: sinceThrow + Double(dt), pace: throwPace)
                    - Self.thrown(after: sinceThrow, pace: throwPace))
        sinceThrow += Double(dt)
        way += gone * pace
        turn += gone * pace * 0.045
        // The breath before a Drop is no deeper with more Speed or Zoom. With both it goes one way and then the
        // other through half of the canvas, and that is one flash more.
        let breath = step + (min(step, Self.step) - step) * Double(inhale)
        frame.growth = Float(gone * growing * breath + throwing * Self.step)
        frame.way = Float(gone * abs(growing) + 0.4 * throwing)
        if isCalm {
            (frame.growth, frame.way) = (0, 0)
            (frame.leap, frame.dissolve) = (Float(step), 1 - exp(-1.5 * Float(gone)))
        }
        frame.ticks = dt * 60
        // With a clock the light fades by the way that the picture has gone, and hardly by the time. It goes
        // most of the way in the first tenth of a second of a beat, and when the light faded for the rest of
        // it, all of the canvas got a third darker between two beats. Between two Hits it goes on slower than
        // with a clock, and its light would be gone before it gets anywhere.
        let usual = Double(u.bpm) / 60 * Double(dt)
        let share = usual > 0 ? Float(gone / usual) : 1
        follow(&progress, onlyHits ? 0.3 + 0.7 * min(share, 1) : 1, up: 0.7, down: 0.7, dt)
        let fading = onlyHits || isCalm ? simd_mix(progress, 1, quiet) : simd_mix(1, share, 0.9)
        frame.fade = fade(u, options, build: build, ticks: frame.ticks * fading, thrown: Float(throwing))
        // At the sides of a wide window there is nothing but the figure on the edge. Three times as large and
        // as bright as before it was a flash.
        frame.farFade = exp(-0.4 * Float(throwing))
        frame.bendA = Self.circle(way * 0.7)
        frame.bendB = Self.circle(way * 0.43)
        frame.turn = Self.circle(turn)

        // What dims the picture has to dim the beat in it as well, or the beats of a Build are flashes.
        frame.heart = u.beat * (1 - build)
        frame.spokes = options.spokes
        let out = onlyHits ? min(sinceBeat * u.bpm / 60, 1) : u.beatPhase
        frame.shot = -3.2 + 4.2 * (1 - (1 - out) * (1 - out))
        frame.shotLight =
            isCalm ? 0 : (1 - 0.7 * build) * power * (1 - out) * (0.4 + 0.8 * treble * min(u.sensitivity, 1))
        sinceBeat += dt

        // On its way from one Look to another a figure passes through every shape in between.
        let change = 1 - exp(-1.2 * Float(gone))
        waves += (look.waves - waves) * change
        ripple += (look.ripple - ripple) * change
        light += (look.light - light) * change
        // Large steps, long Trails and more Sensitivity have more light in them, so each ring gets less. In a
        // Build there are no steps to speak of, and a Drop has thrown out what was there before.
        let longer = max(options.trails - 1, 0) * (1 - max(build, 0.7 * surge))
        let less =
            simd_mix(powf(Float(min(Self.step / step, 1)), 1.25), 1, build)
            * (1 - 0.55 * longer) * (1 - 0.13 * max(u.sensitivity - 1, 0))
        // What a figure leaves during a frame has faded a little by its end. That is nothing at 60 a second,
        // and a fifth in the beats before the first frame.
        let kept = frame.fade < 0.999 ? (1 - frame.fade) / -log(frame.fade) : 1
        before = figures
        let middle = simd_mix(1, KaleidoColors.buildShare(colors, first: look.color), glow)
        figures = drawn(u, less, middle: middle, surge: surge).map { figure in
            var figure = figure
            (figure.line, figure.fill) = (figure.line * kept, figure.fill * kept)
            return figure
        }
        if before.isEmpty { before = figures }
        return frame
    }

    /// How much more light the figures have after a Drop, 0 to 1.
    private func light(ofBurst u: VizUniforms, isCalm: Bool) -> Float {
        let (time, beats) = (Float(sinceThrow), Float(sinceThrow) * u.bpm / 60)
        let most = burstLight
        if isCalm { return most * simd_smoothstep(0, 1.2, time) * (1 - simd_smoothstep(4, 12, beats)) }
        return most * simd_smoothstep(0, 0.04, time) * (1 - simd_smoothstep(1, 6, beats))
    }

    /// How much of the light is left after a frame.
    private func fade(
        _ u: VizUniforms, _ options: Options, build: Float, ticks: Float, thrown: Float
    ) -> Float {
        let shorter = max(1 - options.trails, 0)
        let longer = max(options.trails - 1, 0)
        // In a Build it lasts as long as with the usual Trails. The figures stand still there. With little of
        // them they would fade to nearly black after every beat, and a Drop on top of that is one flash too
        // many for macOS's detector. With long ones they would be brighter than the Drop.
        let lasting = 1 - 0.016 * exp2((0.3 * shorter - longer) * (1 - build))
        // A Drop throws all the thin rings of a Build past the same places within a few frames, which
        // flashes. So they fade on their way out, and the more of them there are, the more.
        let crowd = 1 + longer + 0.5 * max(u.sensitivity - 1, 0)
        return powf(lasting, ticks) * exp(-0.1 * crowd * thrown)
    }

    private mutating func hear(_ u: VizUniforms, _ dt: Float) {
        func heard(_ value: Float) -> Float { min(max(value, 0), 1) }
        // The figures swing back slowly, or they would leave a second line in what they have just left one
        // in.
        follow(&bass, heard(1.25 * u.bass), up: 0.15, down: 2, dt)
        follow(&middle, heard(1.5 * u.mid), up: 0.06, down: 1.2, dt)
        follow(&treble, heard(2.2 * u.treble), up: 0.05, down: 0.8, dt)
        if u.beatHit > 0.5 { (power, sinceBeat) = (u.beatStrength, 0) }
        if u.beatStrength == 0 { follow(&power, 0, up: 1, down: 1, dt) }
    }

    /// Another Section folds the picture another way and in other colors, from the middle outward.
    private mutating func turnOver(
        _ u: VizUniforms, _ options: Options, isDrop: Bool, isRise: Bool, isDropOfRise: Bool, isCalm: Bool,
        _ dt: Float, _ frame: inout Frame
    ) {
        if isRise {
            // The first Hit after a break without any begins a Section, and this comes a moment later. Two
            // looks one after the other would be too much here as well.
            if sinceFront >= 12 { extra += 1 }
        } else if let section, section != u.section,
            u.clockConfidence <= 0 && sinceFront < 12 || isDropOfRise && u.isSinceRise(Float(sinceFront))
        {
            // By the Hits a Section is half a minute, wherever that ends. One just after a Rise would be too
            // much, and so would that of the same Drop, when the clock hears it once more.
            extra -= Int(u.section - section)
        }
        let next = Look(section: Int(u.section) + extra)
        if section == nil {
            (foldsBefore, colorBefore) = (next.folds, next.color)
            (waves, ripple, light) = (next.waves, next.ripple, next.light)
        } else if next != look {
            (foldsBefore, colorBefore, sinceFront) = (look.folds, look.color, 0)
            (frontTime, frontPower) =
                isDrop ? (0.16, 1) : isRise ? (Self.riseFront, 1) : (0.8, Self.usualFront)
        }
        (section, look) = (u.section, next)
        sinceFront += Double(dt)
        let isChosen = options.folds > 0
        (frame.folds, frame.foldsBefore) =
            isChosen ? (options.folds, options.folds) : (look.folds, foldsBefore)
        if isCalm {
            // A front that runs through the picture is the last thing to have here.
            frame.blend = simd_smoothstep(0, Self.blendTime, Float(sinceFront))
            return
        }
        guard sinceFront < 2 * frontTime else { return }
        let part = Float(sinceFront / frontTime)
        frame.front = 4 * powf(part, frontPower) + 0.02
        frame.frontLight = 0.35 * exp(-2 * part)
    }

    /// `less` is for how much the picture gets, and `share` for how much of its light the middle keeps.
    private func drawn(_ u: VizUniforms, _ less: Float, middle share: Float, surge: Float) -> [Figure] {
        // More Sensitivity lifts what is quiet and leaves what is loud where it is. Less of it is less
        // movement and not less light. When it was both, a Build was so dark that the Drop after it was a
        // flash.
        let more = max(u.sensitivity, 1)
        let heard = 1 - SIMD3(powf(1 - bass, more), powf(1 - middle, more), powf(1 - treble, more))
        let swung = heard * min(u.sensitivity, 1)
        // A Drop has light whatever the music does, and so does silence. With Reduce Motion no ring brings
        // any, so each line has more of it.
        let shown = simd_max(heard, .init(repeating: max(0.7 * surge, 0.6 * silence)))
        let lift = u.reduceMotion > 0.5 ? 1.25 + 0.15 * surge : 1 + 0.1 * surge
        let loud =
            lift * light * (1 - 0.35 * quiet) * (SIMD3(0.65, 0.65, 0.44) + SIMD3(0.6, 0.6, 0.95) * shown)
        let middle = loud.y * share
        // While it falls inward the picture is full to the edge, and that much light all at once is a flash.
        let bright = max(power * (1 - simd_clamp(tight.value, 0, 1)), surge)
        let fill = (0.56 + 0.30 * bright) * less * (1 - 0.25 * outside)
        let line: Float = 0.075
        let tight = tight.value
        let corner = Self.corner(u)
        // Every figure turns its waves at a pace of its own, or the same picture would come back after half a
        // minute.
        func turned(_ perBeat: Double) -> Float { Self.circle(way * perBeat) }
        // The treble is in the lace on the edges as well. And that comes and goes, for Sections that take
        // long.
        let lace = SIMD4(sin(turned(0.061)), sin(turned(0.043)), sin(turned(0.052)), sin(turned(0.037)))
        let (a, b) = (waves, ripple + 0.14 * lace + swung.z * SIMD4(0.04, 0.16, 0, 0.04))
        // What is old gets more light far out, see `kaleidoLight`, and this is new. And while a Drop throws
        // the picture outward nothing has to come in from there: in a wide window it lit up both sides for a
        // moment.
        let falling = 0.5 * outside * simd_smoothstep(0.15, 0.5, Float(sinceThrow))
        let around = max(falling, 0.9 * glow * share) * powf(min(1.9 / corner, 1), 0.35)
        return [
            // The bass
            Figure(
                radius: log(0.60) - 0.9 * tight, swing: (0.18 + 0.26 * swung.x) * (1 - 0.5 * tight),
                waves: a.x, phase: turned(0.21), ripple: b.x, ripples: 3 * a.x, line: line * loud.x,
                fill: fill * loud.x),
            // The middle
            Figure(
                radius: log(0.27) - 0.5 * tight, swing: 0.12 + 0.28 * swung.y, waves: a.y,
                phase: turned(-0.157), ripple: b.y, ripples: 3 * a.y, line: line * middle,
                fill: fill * middle),
            // The treble
            Figure(
                radius: simd_mix(log(0.125), log(0.95), outside) - 0.2 * tight,
                swing: 0.10 + (0.16 + 0.14 * outside) * swung.z,
                waves: a.z, phase: turned(0.26), ripple: b.z, ripples: 2 * a.z,
                line: line * loud.z * (1 - 0.4 * outside),
                fill: 0.8 * fill * loud.z * (1 - 0.5 * outside)),
            // What the corners are made of
            Figure(
                radius: log(1.35) - 1.1 * tight, swing: 0.18 + 0.28 * swung.y, waves: a.w,
                phase: turned(0.097), ripple: b.w, ripples: 2 * a.w,
                line: 0.05 * (0.25 + heard.y + 0.8 * glow) * share,
                fill: 0.5 * fill * middle),
            // The bass once more, on the edge of the canvas however wide that is. What falls inward has to
            // come from somewhere, and in a Build a wide window would have nothing at its sides.
            Figure(
                radius: log(max(corner, 1.5)) + 0.1 - 0.5 * tight, swing: 0.2 + 0.25 * swung.x,
                waves: a.x + 1, phase: turned(-0.12), ripple: b.x, ripples: 2 * a.x + 2,
                line: line * loud.x * around, fill: fill * loud.x * around),
            // Around the heart
            Figure(radius: log(0.05), swing: 0.25, waves: 1, line: 0.03, fill: 0.4 * fill),
        ]
    }

    /// How far away the corners are, in half heights. The app never has a canvas without a size. One that is
    /// still wider shows the picture smaller, see `kKaleidoMost` in Kaleido.metal.
    private static func corner(_ u: VizUniforms) -> Float {
        min(simd_length(SIMD2(u.resolution.x / max(u.resolution.y, 1), 1)), 3.7)
    }

    /// An angle that a Float knows exactly however long the music has played.
    private static func circle(_ angle: Double) -> Float {
        Float(angle.truncatingRemainder(dividingBy: 2 * .pi))
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
