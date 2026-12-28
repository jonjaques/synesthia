import Foundation
import simd

/// The part of Pulsar that has a memory: which moment of the music every line shows. The rest is in
/// Pulsar.metal, which makes a ridge of it anew in every frame.
///
/// The lines stand still, and the music runs back through them like paper through a chart recorder. It
/// doesn't run evenly. Every beat pulls it on by a few lines, and then it all but rests. So how long ago a line
/// was in front isn't its number over a speed, and this keeps a mark for every quarter of a line that
/// the paper has moved.
///
/// It takes the uniforms and the place in `frame.music`, and nothing else, so it goes by the clock that they
/// were made with.
nonisolated struct PulsarChart {
    /// One line of the picture. Mirrored by `PulsarLine` in Pulsar.metal.
    struct Line: Equatable {
        /// Where in the music it is, in beats that start over after `circle`. The fine structure of a ridge
        /// hangs on this, so that it travels with the sound.
        var row: Float = 0
        /// How many beats ago that was, and how many the line behind is further back.
        var ago: Float = 0
        var span: Float = 0
        /// How far out from the middle the sound reaches, 1 for all of it.
        var wide: Float = 1
        /// How much was going on in the song, 0 to 1. Its height and its light come from that.
        var loud: Float = 1
        /// How much of a Drop's ridge is here.
        var lift: Float = 0
        /// How much of it is in color, and in which accent: 0, 1 or 2.
        var accent: Float = 0
        var color: Float = 0
        /// How much of the second and the third arrangement of the spectrum it has. The rest is the first.
        var forms = SIMD2<Float16>(0, 0)
        /// Which part of the spectrum it shows, from and to, 0 to 1.
        var part = SIMD2<Float16>(0, 1)
        /// How silent it was, 0 to 1.
        var still: Float = 0
    }

    /// What the shaders get to know beside the lines. Mirrored by `PulsarFrame` in Pulsar.metal.
    struct Frame: Equatable {
        /// How far the light of the last four beats has come, 0 at the front and 1 at the last line, and
        /// how much is left of it.
        var waves = SIMD4<Float>(repeating: 0)
        var waveLight = SIMD4<Float>(repeating: 0)
        /// The color of the lines and the accents, see `PulsarColors`. The fourth number of the first one says
        /// how much thicker the lines in color are, and those of the others nothing.
        var paper = SIMD4(PulsarColors.own.paper, PulsarColors.own.bold)
        var accent0 = SIMD4(PulsarColors.own.accents[0], 1)
        var accent1 = SIMD4(PulsarColors.own.accents[1], 1)
        var accent2 = SIMD4(PulsarColors.own.accents[2], 1)
        /// How far the light of the last Drop has come, which stays on all lines that it has passed, and how much
        /// is left of it.
        var flood: Float = 0
        var floodLight: Float = 0
        /// Lines. The last one is only as bright as its part behind the point.
        var lines: Float = PulsarChart.lines
        /// Points along each of them, and how many pixels lie between two.
        var columns: Float = 640
        var step: Float = 3
        /// Half of a line's thickness in front, in pixels.
        var weight: Float = 1
        /// Where the front line lies, from -1 to 1, and how far up from there the others would go if they never
        /// ended.
        var front: Float = PulsarChart.front
        var spread: Float = PulsarChart.spread
        var zoom: Float = 1
        /// How far to either side the music reaches in front, and how high the ridges are.
        var reach: Float = 1
        var tall: Float = 1
        /// How bright the lines are.
        var light: Float = 1
        /// 0 to 1 while the light goes away before a Drop, from the last line to those in front.
        var dark: Float = 0
        /// Where in `frame.music.past` this moment is.
        var now: Float = 0

        mutating func paint(with colors: PulsarColors) {
            paper = SIMD4(colors.paper, colors.bold)
            accent0 = SIMD4(colors.accents[0], 1)
            accent1 = SIMD4(colors.accents[1], 1)
            accent2 = SIMD4(colors.accents[2], 1)
        }
    }

    static let lines: Float = 72
    /// No more than fit into 4 KB, which is what `setBytes` takes.
    static let mostLines = 90
    static let front: Float = -0.88
    static let spread: Float = 4.7
    /// Beats that are in the picture at Speed 1, as far as a beat of whole lines allows it.
    static let beats = 18.0
    /// The fine structure repeats after this many beats, and a Float knows every place in it.
    static let circle = 1024.0
    static let mostColumns = 1024
    /// The part of the spectrum that a song without any bass has something in, and one without treble.
    private static let withoutBass: Float = 0.12
    private static let withoutTreble: Float = 0.64

    private static let marksPerLine = 4

    /// What was so when the paper passed a mark.
    private struct Mark {
        /// `frame.music.beats` of that moment.
        var beats = 0.0
        var wide: Float = 1
        var loud: Float = 1
        var forms = SIMD3<Float>(1, 0, 0)
        var part = SIMD2<Float>(0, 1)
        var still: Float = 0
    }

    /// The first beat of a bar: where it is on the paper, in lines, how many of them are its own, and its
    /// accent.
    private struct First {
        var beats: Double
        var place: Double
        var lines: Double
        var color: Int
    }

    // How far the paper has run, in lines.
    private var place = 0.0
    /// What that is ahead of the Count, once it has caught up, and what it still lacks until then.
    private var offset = 0.0
    private var lag = 0.0
    /// The `pace` that `offset` was made for. Nil while the Hits lead.
    private var grid: Double?
    /// The Count of the last frame, and the beat that `strength` is from.
    private var counted = 0.0
    private var beat: Double?
    private var strength: Float = 0
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0

    /// A circle of them. `newest` is the number of the last one, counted in quarters of a line.
    private var marks: [Mark] = []
    private var newest = 0
    private var last = Mark()

    /// The beats whose light is on its way, and the first ones of a bar, which stay in color.
    private var waves: [(age: Float, strength: Float)] = []
    private var firsts: [First] = []
    private var drops: [(place: Double, age: Float)] = []
    private var sinceDrop = Float(SongMoment.farAway)

    /// The arrangement of this Section, nil before the first frame, and how many lines are in the picture.
    private var form: Int?
    private var count: Float = 0
    private var spreadNow = Spring(value: Self.spread)
    private var frontNow = Spring(value: Self.front)
    private var zoomNow = Spring(value: 1)
    private var dark: Float = 0

    /// Lines per beat, always a whole number, or the beats would be on other lines every time. What is kept of the
    /// music are 32 beats, so it can't go slower than that lasts.
    static func pace(speed: Double, lines: Float) -> Double {
        min(max((Double(lines) / beats * speed).rounded(), (Double(lines) / 31).rounded(.up)), 12)
    }

    /// How much of a beat's way is done at `phase`: most of it right after the beat.
    static func way(phase: Double, strength: Double) -> Double {
        let push = 1 - pow(1 - phase, 8)
        return phase + (push - phase) * 0.86 * min(1, 1.6 * strength)
    }

    /// The same where only the Hits lead, in beats and `time` seconds after one. Nobody knows when the next one
    /// comes, so all it gets is a push, and what that gained it has lost again after half a second.
    static func roll(_ time: Double, tempo: Double, strength: Double) -> Double {
        let push = 0.40 * (1 - exp(-8 * time)) - 0.505 * (1 - exp(-3 * time))
        return tempo * (time + min(1, 1.6 * strength) * push)
    }

    /// Lines for a canvas of this height, so that there is black between two of them in a small window as well.
    static func lines(wanted: Float, height: Float) -> Float {
        min(max(min(wanted, height / 12.5), 18), Float(mostLines))
    }

    /// The frame for these uniforms and its lines, the front one first. `beats` is that of `frame.music`, and
    /// `now` too.
    mutating func advance(_ u: VizUniforms, beats: Double, now: Float) -> (frame: Frame, lines: [Line]) {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.now = now

        // Where a Song Map is looked up again, its place can go back by some milliseconds.
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        for index in drops.indices { drops[index].age = min(drops[index].age + dt, 100) }
        if isDrop {
            let start = marks.isEmpty ? place : place(of: beats - Double(u.sinceDrop))
            drops = [(start, dt)] + drops.prefix(2)
        }
        // A first play seldom gets further than the end of the first of these, because the Drop is there by then.
        let build = simd_smoothstep(0.03, 0.5, u.build), late = simd_smoothstep(0.35, 1, u.build)

        // What this moment looks like, and will for as long as it is on the paper.
        let isNew = marks.isEmpty, isLoud = (drops.first?.age ?? 100) < 1.5
        var mark = last
        mark.beats = beats
        follow(&mark.still, u.level < 0.02 ? 1 : 0, up: isNew ? 0.001 : 1.2, down: 0.12, dt)
        follow(
            &mark.wide, isLoud ? 1.05 : (0.80 + 0.20 * u.energy) * (1 - 0.12 * build), up: 0.3, down: 1, dt)
        // A break has no hi-hats, and often no kick either. There was nothing where they would stand, which left
        // two towers with a hole between them or a lump on the left. So what there is gets all of the width.
        let (hasBass, hasTreble) = (
            simd_smoothstep(0.06, 0.20, u.bass), simd_smoothstep(0.015, 0.07, u.treble)
        )
        follow(&mark.part.x, Self.withoutBass * (1 - hasBass), up: isNew ? 0.001 : 1.2, down: 0.25, dt)
        let to = Self.withoutTreble + (1 - Self.withoutTreble) * hasTreble
        follow(&mark.part.y, to, up: 0.25, down: isNew ? 0.001 : 1.2, dt)
        // A Build has a quiet bass and is anything but quiet.
        let loud = max(simd_smoothstep(0.30, 0.85, u.energy), 0.8 * build)
        follow(&mark.loud, isLoud ? 1 : loud, up: isNew ? 0.001 : 0.12, down: 0.6, dt)
        let isNewForm = arrange(&mark, Int(u.section), isDrop: isDrop, dt)

        let wanted = Self.lines(wanted: max(u.p0, 1), height: u.resolution.y)
        // The canvas can get smaller at any moment, and what is on it shouldn't jump.
        count = isNew || abs(wanted - count) < 0.02 ? wanted : count + (wanted - count) * (1 - exp(-dt / 0.3))
        let pace = Self.pace(speed: Double(u.speed), lines: wanted)
        let before = place
        let isNewBeat = run(u, Double(dt), pace: pace, isCalm: isCalm)
        put(mark, from: before, pace: pace)

        color(u, beats: beats, pace: pace, isNew: isNew, isNewBeat: isNewBeat, isNewForm: isNewForm)
        for index in waves.indices { waves[index].age += dt }
        waves.removeAll { $0.age > 1.6 }
        if u.beatHit > 0.5 {
            waves = [(grid == nil ? 0 : u.beatPhase * 60 / u.bpm, u.beat)] + waves.prefix(3)
        }
        frame.lines = count
        for (index, wave) in waves.enumerated() {
            frame.waves[index] = (wave.age / 0.62).squareRoot()
            frame.waveLight[index] = wave.strength * exp(-3.2 * wave.age)
        }
        if let drop = drops.first {
            frame.flood = drop.age / 0.4
            // All of it at once would be a flash after the dark of a Build. And the more lines there are to a beat,
            // the more of them have the same mountains, so there is less of it.
            frame.floodLight = (1 - exp(-drop.age / 0.08)) * exp(-1.1 * drop.age) * min(1, 4 / Float(pace))
        }

        // The camera goes down through a Build and comes close, and with a map the last seconds are a skyline from
        // one side to the other.
        let bounces = (drops.first?.age ?? 100) < 5 && !isCalm
        let (sinks, nears) = isCalm ? (0, 0) : (build, late)
        let (pull, damping): (Float, Float) = bounces ? (6, 0.42) : (1.6, 1)
        if isDrop && !isCalm {
            // It is back up in this very frame, and only what is left of the way swings. When it flew there, the
            // ridge was too close for the picture, and hid the lines behind it at the moment when they light up.
            spreadNow = Spring(value: Self.spread * 0.82, velocity: 4)
            (frontNow, zoomNow) = (Spring(value: Self.front), Spring(value: 1.12))
        }
        spreadNow.go(
            to: Self.spread * (1 - 0.50 * sinks - 0.32 * nears), pace: pull, damping: damping, dt: dt)
        frontNow.go(
            to: Self.front + 0.14 * sinks + 0.14 * nears, pace: pull, damping: max(damping, 0.7), dt: dt)
        zoomNow.go(to: 1 + 0.20 * sinks + 0.55 * nears, pace: pull, damping: damping, dt: dt)
        frame.zoom = max(zoomNow.value, 0.7)
        // From further up the lines are further apart and the ridges lower. The last line stays in the picture.
        let tilt = u.p2, above = max(tilt - 1, 0)
        frame.spread = max(spreadNow.value, 0.6) * (min(tilt, 1) + 0.35 * above)
        frame.front = frontNow.value - 0.30 * min(tilt - 1, 0) - 0.12 * above
        // The skyline grows until the Drop.
        frame.tall = u.p1 * (1 - 0.6 * above) * (1 + 0.7 * max(frame.zoom - 1, 0))
        frame.light = Self.light(sensitivity: u.sensitivity, height: u.p1, tilt: tilt, pace: Float(pace))
        follow(&dark, build, up: 0.6, down: 0.10, dt)
        frame.dark = dark

        let (width, height) = (max(u.resolution.x, 1), max(u.resolution.y, 1))
        frame.columns = min((width / 2.5).rounded(.up), Float(Self.mostColumns))
        frame.step = width / frame.columns
        frame.weight = max(0.00098 * height, 0.56)
        frame.reach = Self.reach(aspect: width / height)
        return (frame, lines(count, beats: beats, pace: pace))
    }

    /// What the user's settings leave of the light. With a high Sensitivity most lines shine, and with a large
    /// Height they cover more. Both would flash. With a small Height they lie side by side, with a large Tilt
    /// nothing hides any of them, and at a high Speed a dozen of them show the same mountains. All of these would
    /// be bright stripes over much of the picture.
    static func light(sensitivity: Float, height: Float, tilt: Float, pace: Float) -> Float {
        func less(_ least: Float, _ x: Float, _ from: Float, _ to: Float) -> Float {
            1 - (1 - least) * simd_clamp((x - from) / (to - from), 0, 1)
        }
        return less(0.7, sensitivity, 1, 3) * less(0.7, height, 1, 2) * less(0.3, height, 1, 0.3)
            * less(0.7, tilt, 1, 1.3) * less(0.55, pace, 4, 10)
    }

    /// Half of the width that the music takes in front, in halves of the picture's height.
    static func reach(aspect: Float) -> Float { 0.90 * aspect }

    /// Moves the paper on. With the clock it goes by the Count, so that every beat comes to rest on a line.
    /// Where only the Hits lead, the Count waits for the next one, and the paper goes on without it. Says whether
    /// the Count has come to another beat.
    private mutating func run(_ u: VizUniforms, _ dt: Double, pace: Double, isCalm: Bool) -> Bool {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        // A beat keeps its strength for as long as it lasts. If that went away, the paper would be ahead of where it
        // should be, and stand still until the rest has caught up.
        let isNewBeat = count != beat
        if isNewBeat { (beat, strength) = (count, u.beatStrength) }

        guard u.clockConfidence > 0 else {
            grid = nil
            if u.beatHit > 0.5 { (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat)) }
            // In silence it is in no hurry.
            let tempo = Double(u.bpm) / 60 * pace * Double(1 - 0.6 * last.still)
            place += Self.roll(sinceKick + dt, tempo: tempo, strength: kick)
            place -= Self.roll(sinceKick, tempo: tempo, strength: kick)
            sinceKick += dt
            return isNewBeat
        }
        (sinceKick, kick) = (100, 0)
        let way = isCalm ? phase : Self.way(phase: phase, strength: Double(strength))
        let wanted = (count + way) * pace
        // The Count goes on while the window is hidden, and the paper doesn't.
        if grid != pace || !(0...1).contains(count + phase - counted) {
            // On to where the beats fall on lines, and never back.
            offset = (place - wanted).rounded(.up)
            lag = wanted + offset - place
            grid = pace
        }
        counted = count + phase
        lag *= exp(-dt / 0.4)
        place = max(wanted + offset - lag, place)
        return isNewBeat
    }

    /// Writes `mark` on the paper that has run out since `before`.
    private mutating func put(_ mark: Mark, from before: Double, pace: Double) {
        let (each, size) = (Double(Self.marksPerLine), Self.marksPerLine * (Self.mostLines + 2))
        let end = Int((place * each).rounded(.down))
        defer { last = mark }
        guard !marks.isEmpty, end - newest < size, place >= before else {
            // It has just come in. The music was there before, so it gets paper that has run evenly.
            marks = Array(repeating: mark, count: size)
            for number in (end - size + 1)...end {
                marks[Self.index(number, size)].beats = mark.beats - (place - Double(number) / each) / pace
            }
            newest = end
            return
        }
        guard end > newest else { return }
        for number in (newest + 1)...end {
            let share = min(max((Double(number) / each - before) / max(place - before, 1e-9), 0), 1)
            var one = mark
            one.beats = last.beats + (mark.beats - last.beats) * share
            marks[Self.index(number, size)] = one
        }
        newest = end
    }

    private static func index(_ number: Int, _ size: Int) -> Int { ((number % size) + size) % size }

    /// What was in front when the paper was at `place`.
    private func mark(at place: Double) -> Mark {
        let quarter = place * Double(Self.marksPerLine)
        let number = Int(quarter.rounded(.down))
        let one = marks[Self.index(min(number, newest), marks.count)]
        // Between the last mark and this moment.
        let next = number < newest ? marks[Self.index(number + 1, marks.count)] : last
        let whole = self.place * Double(Self.marksPerLine) - Double(newest)
        let share = Float(
            number < newest ? quarter - Double(number) : (quarter - Double(newest)) / max(whole, 1e-9))
        let t = min(max(share, 0), 1)
        return Mark(
            beats: one.beats + (next.beats - one.beats) * Double(t),
            wide: one.wide + (next.wide - one.wide) * t, loud: one.loud + (next.loud - one.loud) * t,
            forms: one.forms + (next.forms - one.forms) * t, part: one.part + (next.part - one.part) * t,
            still: one.still + (next.still - one.still) * t)
    }

    /// Where on the paper this moment is.
    private func place(of beats: Double) -> Double {
        var number = newest
        while number > newest - marks.count + 1, marks[Self.index(number, marks.count)].beats > beats {
            number -= 1
        }
        let one = marks[Self.index(number, marks.count)].beats
        let start = Double(number) / Double(Self.marksPerLine)
        let isLast = number == newest
        let next = isLast ? last.beats : marks[Self.index(number + 1, marks.count)].beats
        let way = isLast ? place - start : 1 / Double(Self.marksPerLine)
        return start + min(max((beats - one) / max(next - one, 1e-9), 0), 1) * way
    }

    private func lines(_ count: Float, beats: Double, pace: Double) -> [Line] {
        let marks = (0...Int(count.rounded(.up))).map { mark(at: place - Double($0)) }
        return zip(marks, marks.dropFirst()).enumerated().map { number, pair in
            let (mark, behind) = pair
            var line = Line()
            line.row = Float(mark.beats - Self.circle * (mark.beats / Self.circle).rounded(.down))
            line.ago = Float(max(beats - mark.beats, 0))
            line.span = Float(max(mark.beats - behind.beats, 0))
            (line.wide, line.loud) = (mark.wide, mark.loud)
            line.forms = SIMD2(Float16(mark.forms.y), Float16(mark.forms.z))
            line.part = SIMD2<Float16>(mark.part)
            line.still = mark.still
            // The bar that it is in.
            let at = place - Double(number)
            if let first = firsts.last(where: { $0.place < at }) ?? firsts.first {
                line.accent = Self.isOf(Float(at - first.place), Float(first.lines))
                line.color = Float(first.color)
            }
            for drop in drops {
                line.lift = max(line.lift, (1 - exp(-drop.age / 0.12)) * Self.ridge(Float(at - drop.place)))
            }
            return line
        }
    }

    /// Whether a line is one of the first `lines` after a beat, if the paper has run `since` of them since then.
    /// It rests with the beats between two lines, so these edges are where no line stays for long. One on an edge
    /// would be neither in color nor not.
    static func isOf(_ since: Float, _ lines: Float) -> Float {
        simd_smoothstep(0.02, 0.30, since) * (1 - simd_smoothstep(lines - 0.25, lines + 0.25, since))
    }

    /// The ridge of a Drop, `since` lines after it: steep on the side of what came before, and running out over
    /// eight lines on the other. In beats it would be two dozen of them side by side at Speed 3.
    static func ridge(_ since: Float) -> Float {
        simd_smoothstep(-0.6, 0.4, since) * exp(-max(since - 2.4, 0) / 2)
    }

    /// Turns to the arrangement of the Section that is playing, and says whether that is another one.
    private mutating func arrange(_ mark: inout Mark, _ section: Int, isDrop: Bool, _ dt: Float) -> Bool {
        let before = form, now = ((section % 3) + 3) % 3
        form = now
        var forms = SIMD3<Float>(repeating: 0)
        forms[now] = 1
        mark.forms += (forms - mark.forms) * (before == nil || isDrop ? 1 : 1 - exp(-dt / 0.25))
        return before != nil && before != now
    }

    /// Keeps the first beats of the bars, each with the accent of its Section. A bar has one accent, so the next
    /// Section gets its own with the next bar, and not by way of a mixture.
    private mutating func color(
        _ u: VizUniforms, beats: Double, pace: Double, isNew: Bool, isNewBeat: Bool, isNewForm: Bool
    ) {
        firsts.removeAll { beats - $0.beats > 40 }
        let color = form ?? 0, own = min(max(0.83 * pace, 1.3), 5)
        if isNew, last.still < 0.5 {
            firsts = Self.bars(before: beats, u).map { first in
                First(beats: first, place: place - (beats - first) * pace, lines: own, color: color)
            }
        }
        // A Section is known a little after it began, which was on the first beat of a bar.
        if isNewForm, let first = firsts.last, beats - first.beats < 0.6 {
            firsts[firsts.count - 1].color = color
        }

        let since = beats - (firsts.last?.beats ?? -100)
        var first: Double?
        if grid != nil {
            kicks = 0
            let start = beats - Double(u.beatPhase)
            if isNewBeat, u.beatInBar < 0.5, since - (beats - start) > 0.5 { first = start }
        } else {
            // Nobody knows where a bar begins. The fourth Hit has to do for that, but there are few of them in
            // the loudest part of a song and none at all in quiet music, and then the picture would turn gray. So
            // the next one does if a bar's time has gone by, and after half as much again nobody waits for a Hit.
            let isHit = u.beatHit > 0.5
            if isHit { kicks += 1 }
            let isLate = since > 6 && last.still < 0.5
            if isHit && (kicks >= 4 || since > 4.5) || isLate { (first, kicks) = (beats, 0) }
        }
        if let first { firsts.append(First(beats: first, place: place(of: first), lines: own, color: color)) }
    }

    /// Where the bars began that are on the paper already when somebody picks Pulsar, the oldest first. Without
    /// the clock nobody knows, and four beats are as good a guess as any.
    private static func bars(before beats: Double, _ u: VizUniforms) -> [Double] {
        let knows = u.clockConfidence > 0
        let newest = beats - (knows ? Double(u.beatPhase + u.beatInBar) : 1)
        let length = knows ? Double(max(u.beatsPerBar, 1)) : 4
        return stride(from: 0, to: 32, by: length).map { newest - $0 }.reversed()
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
