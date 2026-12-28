import Foundation
import simd

/// The hand that paints Ink: where the five brushes are, what they are dipped in, what falls from them, and what all
/// of that does to the water.
///
/// It takes the uniforms and the bands of a frame and gives back steps of a sixtieth of a second, none or several,
/// so the water runs alike at any frame rate. Places are on the page: 0 is its middle, y goes down, and its shorter
/// side is 1.
nonisolated struct InkHand {
    /// What moves the water in a step. Mirrored by `InkPush` in Ink.metal.
    struct Push: Equatable {
        var at = SIMD2<Float>(repeating: 0)
        /// How fast the water should be there, and how much of the way it gets to that in a step.
        var toward = SIMD2<Float>(repeating: 0)
        var radius: Float = 0.1
        var grip: Float = 0
        var spin: Float = 0
        /// How much water comes up there, in areas per second.
        var gush: Float = 0
    }

    /// What falls onto the paper in a step. Mirrored by `InkMark` in Ink.metal.
    struct Mark: Equatable {
        var from = SIMD2<Float>(repeating: 0)
        var to = SIMD2<Float>(repeating: 0)
        var radius: Float = 0.01
        /// How wide the edge of a blot is.
        var soft: Float = 0.0012
        var ink: Float = 1
        var water: Float = 0
        /// What it takes away of red, green and blue.
        var pigment = SIMD4<Float>(repeating: 0)
        /// 0 is a brush and 1 a blot.
        var kind: Float = 0
        /// How far the brush has come, for its hairs.
        var along: Float = 0
        var seed: Float = 0
        /// How much of it settles at once.
        var dry: Float = 0
    }

    /// The rest of what the shaders get to know. Mirrored by `InkStep` in Ink.metal.
    struct Step: Equatable {
        var page = SIMD2<Float>(1.6, 1)
        /// How far the water goes, in seconds.
        var flow: Float = 0
        var swirl: Float = 1
        var pushes: Float = 0
        /// How much of its speed the water keeps.
        var glides: Float = 1
        var spread: Float = 0
        var sinks: Float = 0
        var dries: Float = 1
        var fades: Float = 0
        /// The time since this step, in steps. The picture goes on by that much.
        var ahead: Float = 0
        var number: Float = 0
    }

    /// What a brush is dipped in. The Palette isn't in it, so a page can be painted again in the colors of another one.
    struct Pot: Equatable {
        /// Which of the sets of pigments, counted on and on.
        var set: Int
        /// The brush, or 5 for a blot.
        var role: Int
        /// On a Drop every brush has a color from another part of the wheel.
        var isFlung: Bool
    }

    struct Turn {
        var step: Step
        var pushes: [Push]
        fileprivate(set) var marks: [Mark]
        /// One for each mark.
        fileprivate(set) var pots: [Pot]

        /// The marks in the colors of a Palette.
        func marks(in paints: Paints) -> [Mark] {
            zip(marks, pots).map { mark, pot in
                var mark = mark
                mark.pigment = SIMD4(paints.pigment(in: pot), 0)
                return mark
            }
        }
    }

    static let brushes = 5
    static let stepLength: Float = 1.0 / 60
    /// Metal takes 4 KB at once, which is 64 marks.
    static let mostMarks = 64

    /// The part of the spectrum that each brush hears, from the lowest to the highest.
    static let hears: [ClosedRange<Int>] = [2...12, 13...21, 24...33, 33...42, 46...62]
    private static let widths: [Float] = [0.056, 0.039, 0.030, 0.022, 0.070]
    private static let loops: [Double] = [0.25, 0.15, 0.12, 0.10, 0.21]
    private static let paces: [Double] = [2.0, 2.3, 2.6, 2.9, 2.2]
    /// How hard each stirs the water.
    private static let stirs: [Float] = [1, 0.8, 0.65, 0.5, 0.7]

    /// The time since the last step, in steps.
    private(set) var ahead: Float = 0
    /// The Pulse of the last frame.
    private var pulse: Float?
    private var sincePulse: Float = 0
    /// How far the bands lead because no Pulse has come for a while, from 0 to 1.
    private var bandsLead: Float = 0
    /// How long it has been silent, from 0 to 1 within a few seconds.
    private var rest: Float = 0
    private var number = 0
    /// How far each brush has come on its way. It grows for as long as the app runs, so it can't be a Float.
    private var way: [Double]
    /// Half of the page of the last step.
    private var half: SIMD2<Double>?
    /// Where each brush touched the paper last, and nil while it doesn't.
    private var at = [SIMD2<Float>?](repeating: nil, count: brushes)
    private var along = [Float](repeating: 0, count: brushes)
    /// Which way each went in the last step.
    private var headings = [SIMD2<Float>](repeating: SIMD2(0, 0), count: brushes)
    private var loud = [Float](repeating: 0, count: brushes)
    private var gesture: SIMD4<Float>?
    /// How far the brushes have come together before a Drop.
    private var gathered: Float = 0
    private var beat = 0
    private var drops = 0
    /// Two bars get one set of pigments.
    private var set = 0
    private var pairOfBars: Int?
    private var sinceSet: Float = 0
    private var blots: [Blot] = []
    private var spray: [(mark: Mark, pot: Pot)] = []
    private var sprays = 0
    private var burst: Burst?
    private var sinceDrop = Float(SongMoment.farAway)

    /// `way` is how far the brushes have come already, for a test that has no day to wait.
    init(way: Double = 11) {
        self.way = [Double](repeating: way, count: Self.brushes)
    }

    private struct Blot {
        var at: SIMD2<Float>
        var radius: Float
        var ink: Float
        /// How much more water it brings than it covers.
        var gush: Float
        var pot: Pot
        var seed: Float
        var spin: Float
        var age: Float = 0
        private var area: Float = 0

        init(
            at: SIMD2<Float>, radius: Float, ink: Float, gush: Float, pot: Pot, seed: Float, spin: Float
        ) {
            (self.at, self.radius, self.ink, self.gush) = (at, radius, ink, gush)
            (self.pot, self.seed, self.spin) = (pot, seed, spin)
        }

        /// What comes down in a step, and how much water comes up under it.
        mutating func spread(_ dt: Float) -> (Mark, gush: Float) {
            // It falls into its own water, which carries it outward, so most of it comes down in the middle.
            let share = exp(-18 * age) - exp(-18 * (age + dt))
            age += dt
            let size = radius * sqrt(1 - exp(-18 * age)), before = area
            area = size * size * .pi
            let mark = Mark(
                from: at, to: at, radius: size, soft: 0.1 * size + 0.0012, ink: 1.5 * ink * share,
                water: 1.4 * share, kind: 1, seed: seed)
            return (mark, gush * (area - before) / dt)
        }
    }

    /// The five brushes let go of the middle, on a Drop, and each throws three strokes to the edge of the page.
    private struct Burst {
        static let length: Float = 0.8
        var age: Float = 0
        var from: SIMD2<Float>
        /// Which way the first one sets out, and how far all of them bend and to which side.
        var turn: Float
        var bend: Float
        var number: Int

        /// How much of its way a stroke has behind it. Fast at first, as from the wrist.
        static func gone(_ age: Float) -> Float { 1 - exp(-5.5 * age) }

        /// Which way a stroke sets out. `side` is 0 for the long one of a brush and -1 and 1 for those beside it. The
        /// five aren't equally far apart, or a flower would be a wheel.
        func way(_ brush: Int, _ side: Int) -> Float {
            let apart = 1.2566 * Float(brush) + 0.3 * (InkHand.chance(number, 60 + brush) - 0.5)
            return turn + apart + Float(side) * 0.42
        }

        /// Where it is then. All of them bend the same way, like the petals of a flower.
        func place(_ brush: Int, _ side: Int, _ gone: Float, _ page: SIMD2<Float>) -> SIMD2<Float> {
            let angle = way(brush, side) + bend * gone
            // On a wide page more of them go to the sides.
            let toward = simd_normalize(SIMD2(cos(angle) * page.x, sin(angle) * page.y))
            // A page without corners, or a stroke that bends past one would have a kink.
            let part = simd_abs(toward) / (0.45 * page)
            let edge = pow(pow(part.x, 4) + pow(part.y, 4), -0.25)
            let far = side == 0 ? 1.04 : 0.5 + 0.3 * InkHand.chance(number, 100 + 3 * brush + side)
            // Not from the very middle, where five colors would make a black one.
            return from * (1 - gone) + toward * edge * far * (0.10 + 0.90 * gone)
        }
    }

    /// Where a brush is after so much of its way, by one of the four gestures. `half` is half of the page.
    static func place(_ brush: Int, _ way: Double, _ gesture: Int, _ half: SIMD2<Double>) -> SIMD2<Double> {
        let i = Double(brush)
        func round(_ angle: Double, _ size: Double) -> SIMD2<Double> { SIMD2(cos(angle), sin(angle)) * size }
        let back = brush.isMultiple(of: 2) ? 1.0 : -1.0
        let size = min(max((half.x / 0.8).squareRoot(), 0.8), 1.25)
        // Never the same loop twice.
        let loop = loops[brush] * size * (0.75 + 0.35 * sin(way * 0.37 + i * 1.9))
        switch gesture {
        case 0:
            // Loops that wander over the page, and the small brushes around the large one. They are ovals that lean
            // further with every turn, and drawn by a hand that isn't steady. Round ones lay on each other as if
            // a pair of compasses had drawn them.
            let focus = SIMD2(sin(way * 0.10 + 2.4), sin(way * 0.157 + 0.6)) * SIMD2(0.52, 0.36) * half
            let around =
                brush == 0 ? SIMD2(0, 0) : round(i * 1.57 + way * 0.07 * back, 1) * half * SIMD2(0.42, 0.40)
            let turn = back * way * paces[brush] + i, lean = way * 0.31 + i
            let oval =
                round(lean, 1.15 * loop) * cos(turn) + round(lean + .pi / 2, 0.60 * loop) * sin(turn)
                + round(0.43 * turn + 2 * i, 0.34 * loop)
            return focus * (brush == 0 ? 1 : -0.5) + around + oval
        case 1:
            // Long waves from side to side.
            let sweep = SIMD2(sin(way * 0.55 + i * 1.3) * 0.76, sin(way * 0.13 + i * 1.2) * 0.62) * half
            return sweep + SIMD2(0, sin(way * 1.7 + i) * (0.13 - 0.02 * i))
        case 2:
            // Petals, out from the middle and back.
            let petal = sin(way * 0.9 + i * 0.7) * (brush == 0 ? 0.74 : 0.62)
            return round(way * 0.36 + i * 1.25, 1) * petal * half + round(way * 2.1 + i, 0.05)
        default:
            // Wide eights.
            let place = way * 0.52 + i * 1.257
            return SIMD2(sin(place) * 0.72, sin(2 * place) * 0.58) * half
                + round(back * way * paces[brush], 0.25 * loop)
        }
    }

    /// The steps that lie between the last frame and this one.
    mutating func advance(_ u: VizUniforms, _ bands: [Float]) -> [Turn] {
        var u = u
        // `FrameComposer` leaves a quarter of the Pulse with Reduce Motion. Here it is half, and with it everything
        // that goes by it: the push of the water, the brushes and the blots.
        if u.reduceMotion > 0.5 { u.beat *= 2 }
        let dt = min(max(u.dt, 0), 0.1)
        let page = u.resolution / max(min(u.resolution.x, u.resolution.y), 1)

        turnPage(page)
        let quieter = loud
        listen(bands, u, dt)
        let louder = loud
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        if u.trebleHit > 0.5 { spatter(u) }

        // The first frame has one in any case.
        ahead = pulse == nil ? 1 : ahead + dt / Self.stepLength
        let count = Int(ahead + 1e-3)
        ahead = max(ahead - Float(count), 0)
        // At 30 frames per second there are two steps in one, and a beat may have come between them.
        let isBeat = u.beatHit > 0.5 || isDrop
        let late = isBeat ? Int(min(u.beatPhase * 60 / max(u.bpm, 1) / Self.stepLength, 100)) : 0
        let first = max(count - 1 - late, 0)
        let before = pulse ?? u.beat
        pulse = u.beat
        if isBeat, count == 0 { strike(u, page, isDrop: isDrop) }
        return (0..<count).map { index in
            var now = u
            let part = Float(index + 1) / Float(count)
            loud = zip(quieter, louder).map { $0 + ($1 - $0) * part }
            if isBeat, index == first { strike(u, page, isDrop: isDrop) }
            if isBeat, index < first { now.beat = before }
            if !isBeat { now.beat = before + (u.beat - before) * part }
            return turn(now, page, Self.stepLength)
        }
    }

    /// Steps for a page that looks as if somebody had been painting for five seconds. They are three times as long as
    /// the others, or the first frame would take as long to draw as twenty.
    mutating func rehearse(_ u: VizUniforms) -> [Turn] {
        let page = u.resolution / max(min(u.resolution.x, u.resolution.y), 1)
        let dt = 3 * Self.stepLength
        // Another page each time.
        way = way.map { $0 + Double(u.time).truncatingRemainder(dividingBy: 600) * 0.37 }
        turnPage(page)
        beat = Int(u.time) % 600
        var past = u
        (past.energy, past.level, past.build, past.toDrop) = (0.6, 0.5, 0, Float(SongMoment.farAway))
        return (0..<100).map { index in
            let time = Float(index) * dt
            let beats = time * 2
            past.beat = 0.8 * exp(-(beats - beats.rounded(.down)) * 3.4)
            past.beatHit = beats - beats.rounded(.down) < 0.099 ? 1 : 0
            past.bar = u.bar - ((100 - Float(index)) * dt / 2).rounded(.up)
            past.beatInBar = beats.rounded(.down).truncatingRemainder(dividingBy: 4)
            listen((0..<64).map { 0.42 + 0.22 * sin(time * 1.7 + Float($0) * 0.12) }, past, dt)
            if past.beatHit > 0.5 { strike(past, page, isDrop: false) }
            if index % 9 == 4 { spatter(past) }
            return turn(past, page, dt)
        }
    }

    /// A page of another shape has its loops elsewhere. The brushes are put down there, or a single step would draw a
    /// bar from the old place to the new one.
    private mutating func turnPage(_ page: SIMD2<Float>) {
        let half = SIMD2<Double>(page) / 2
        if let before = self.half, before != half {
            for brush in 0..<Self.brushes where at[brush] != nil { at[brush] = home(brush, half) }
        }
        self.half = half
    }

    private mutating func listen(_ bands: [Float], _ u: VizUniforms, _ dt: Float) {
        for brush in 0..<Self.brushes {
            let range = Self.hears[brush]
            let sum = range.reduce(Float(0)) { $0 + (bands.indices.contains($1) ? bands[$1] : 0) }
            let level = Self.heard(sum / Float(range.count), u.sensitivity)
            loud[brush] += (level - loud[brush]) * (1 - exp(-dt / (level > loud[brush] ? 0.03 : 0.14)))
        }
        // Where only the Hits lead there are loud parts in which none comes for a quarter of a minute.
        sincePulse = u.beatHit > 0.5 ? 0 : sincePulse + dt
        let isLeft = simd_smoothstep(0.8, 1.8, sincePulse)
        bandsLead += (isLeft - bandsLead) * (1 - exp(-dt / (isLeft > bandsLead ? 0.5 : 0.25)))
        let quiet = 1 - simd_smoothstep(0.02, 0.06, u.level)
        rest += (quiet - rest) * (1 - exp(-dt / (quiet > rest ? 1.2 : 0.3)))

        let pair = Int((u.bar / 2).rounded(.down))
        if pairOfBars == nil { (set, pairOfBars) = (pair, pair) }
        sinceSet += dt
        // In silence the Count may stand still or go on, and a set lasts for a line or two.
        let isNext = rest < 0.5 ? pair != pairOfBars : sinceSet > 14
        if isNext { (set, sinceSet) = (set + 1, 0) }
        pairOfBars = pair

        // In silence it is the long waves.
        var wanted = SIMD4<Float>(repeating: 0)
        wanted[rest > 0.5 ? 1 : ((Int(u.section) % 4) + 4) % 4] = 1
        let before = gesture ?? wanted
        gesture = before + (wanted - before) * (1 - exp(-dt / 1.2))
        // Without a Song Map a Drop comes when `build` is at about a half.
        let gathers = simd_smoothstep(0.06, 0.62, u.build)
        gathered += (gathers - gathered) * (1 - exp(-dt / (gathers > gathered ? 0.5 : 0.15)))
    }

    private static func heard(_ band: Float, _ gain: Float) -> Float {
        let v = min(max(band, 0), 1)
        return gain <= 1 ? v * gain : 1 - pow(1 - v, gain)
    }

    /// A number in 0...1 for the thing with this number.
    private static func chance(_ thing: Int, _ which: Int) -> Float {
        var x =
            UInt32(truncatingIfNeeded: thing) &* 747_796_405 &+ UInt32(truncatingIfNeeded: which)
            &* 2_891_336_453
        x = ((x >> ((x >> 28) + 4)) ^ x) &* 277_803_737
        return Float((x >> 22) ^ x) / Float(UInt32.max)
    }

    /// A beat: a blot falls next to the large brush, and a few flecks around it.
    private mutating func strike(_ u: VizUniforms, _ page: SIMD2<Float>, isDrop: Bool) {
        if isDrop {
            drops += 1
            burst = Burst(
                from: (at[0] ?? SIMD2(0, 0)) * 0.5, turn: Self.chance(beat, 9) * 1.2566,
                bend: (drops.isMultiple(of: 2) ? 1 : -1) * (0.6 + 0.4 * Self.chance(beat, 8)), number: beat)
            lift()
        }
        beat += 1
        let isFirst = u.beatInBar < 0.5
        let strength = sqrt(min(max(u.beat, 0.1), 1))
        let radius =
            (isDrop ? 0.13 : isFirst ? 0.080 : 0.048) * (0.6 + 0.4 * u.energy) * strength
            * (0.7 + 0.4 * simd_smoothstep(0.12, 0.65, loud[0]))
        let away = Float(beat % 1000) * 2.4
        let near = (at[0] ?? SIMD2(0, 0)) + SIMD2(cos(away), sin(away)) * (0.20 + 0.16 * Self.chance(beat, 1))
        let edge = page / 2 - 0.10
        let place = isDrop ? burst?.from ?? SIMD2(0, 0) : simd_clamp(near, -edge, edge)
        let color = pot(5)
        // On a Drop it is clear water, and the pigment flies off with the brushes. More of it blows the roots of the
        // strokes and whatever the gathered brushes have left there into one smooth gradient.
        blots.append(
            Blot(
                at: place, radius: radius, ink: isDrop ? 0 : 1.5, gush: isDrop ? 0.8 : 1.5, pot: color,
                seed: Float(beat % 997) * 7.31, spin: (beat.isMultiple(of: 2) ? 1 : -1) * strength * strength)
        )
        for dot in 0..<(isDrop ? 45 : isFirst ? 8 : 4) {
            let chance = Self.chance(beat, 3 * dot + 11), size = Self.chance(beat, 3 * dot + 12)
            if isDrop, let burst {
                let arm = burst.way(dot % 5, 0) + (Self.chance(beat, 3 * dot + 10) - 0.5) * 1.3
                let far = 0.16 + 0.75 * chance * page.y
                splash(place, arm, far, 0.002 + 0.011 * pow(size, 3), pot(dot % 5))
            } else {
                let angle = 6.283 * Self.chance(beat, 3 * dot + 10)
                let far = radius * (1.15 + 1.3 * pow(chance, 1.6))
                splash(place, angle, far, max(radius * (0.03 + 0.12 * pow(size, 2.5)), 0.0018), color)
            }
        }
    }

    /// A hi-hat: the brush for the treble is flicked.
    private mutating func spatter(_ u: VizUniforms) {
        guard let place = at[4] else { return }
        sprays += 1
        let toward = Self.chance(sprays, 0) * 6.283
        let color = pot(4)
        for dot in 0..<(5 + Int(17 * loud[4])) {
            let angle = toward + (Self.chance(sprays, 3 * dot + 1) - 0.5) * 1.5
            let far = 0.03 + 0.42 * pow(Self.chance(sprays, 3 * dot + 2), 1.4)
            let size = 0.0022 + 0.0155 * pow(Self.chance(sprays, 3 * dot + 3), 5)
            splash(place, angle, far, size * (0.5 + 0.8 * loud[4]), color)
        }
    }

    /// A fleck, longer the way it flew.
    private mutating func splash(
        _ from: SIMD2<Float>, _ angle: Float, _ far: Float, _ radius: Float, _ pot: Pot
    ) {
        let toward = SIMD2(cos(angle), sin(angle)), at = from + toward * far
        let length = radius * 4 * pow(Self.chance(spray.count, sprays + beat), 6)
        let mark = Mark(
            from: at - toward * length, to: at, radius: radius, ink: 1.1, kind: 1,
            seed: Float(spray.count) * 3.1,
            dry: 1)
        spray.append((mark, pot))
    }

    private mutating func turn(_ u: VizUniforms, _ page: SIMD2<Float>, _ dt: Float) -> Turn {
        var pushes: [Push] = []
        var marks: [Mark] = []
        var pots: [Pot] = []
        // With a map it is known when the Drop comes, and just before it everything holds its breath.
        let hush = simd_smoothstep(0, 1.5, u.toDrop)
        // Flow and Speed together have an end. With more the page flashes, and is a few huge slabs.
        let runs = min(u.p0 * sqrt(u.speed), 1.4)

        if let age = burst?.age {
            burst?.age += dt
            if age > Burst.length {
                burst = nil
                // They come back through the air.
                lift()
            }
        }
        for brush in 0..<Self.brushes {
            let strokes = burst.map { fling(brush, $0, page, dt) } ?? stroke(brush, u, page, dt, hush)
            guard let first = strokes.first, let last = strokes.last else { continue }
            marks += strokes
            pots += strokes.map { _ in pot(brush) }
            var water = Push(at: last.to, radius: 0.07, grip: 0.4)
            if burst == nil {
                // It goes where the brush goes, and as fast as the Pulse says. When it went as fast as the brush, a
                // slow song hardly stirred it, and a beat was five small spots on a page that stood still.
                let way = last.to - first.from, drive = min(drive(brush, u), 1)
                let length = max(simd_length(way), 1e-6), heading = way / length
                let bend = simd_length(heading - headings[brush]) / length
                headings[brush] = heading
                let fast = 0.2 + 2.7 * Self.stirs[brush] * drive
                // In a tight loop it would make a whirl that turns so fast that whatever is in it flashes. To hold
                // whirls back in the shader instead gave every stain an edge like a saw.
                water.toward = heading * min(fast, 1.8 / max(bend * runs, 1e-3))
                water.radius += 0.06 * drive
            } else {
                // Along the long one of its three strokes, which is the last. From one stroke to the next it washed
                // all of them off to the side.
                let parts = Float(strokes.count / 3)
                water.toward =
                    (last.to - last.from) * parts / dt * (u.reduceMotion > 0.5 ? 0.04 : 0.08)
            }
            pushes.append(water)
        }
        if burst == nil { pushes = Self.shared(pushes) }
        for index in blots.indices {
            let (mark, gush) = blots[index].spread(dt)
            marks.append(mark)
            pots.append(blots[index].pot)
            let spin = blots[index].spin * 0.10 * exp(-blots[index].age * 14)
            pushes.append(Push(at: mark.to, radius: 0.10, spin: spin, gush: gush))
        }
        blots.removeAll { $0.age > 0.4 }
        // Whatever doesn't fit falls a step later.
        let falls = min(spray.count, max(Self.mostMarks - marks.count, 0))
        marks += spray.prefix(falls).map(\.mark)
        pots += spray.prefix(falls).map(\.pot)
        spray.removeFirst(falls)
        for index in marks.indices { marks[index].ink *= u.p1 }

        // Where no beat pushes the water, whatever is loudest does.
        let loudest = (0..<Self.brushes).map { drive($0, u) }.max() ?? 0

        // The whole sheet turns, in three wide eddies. They are what the beat shows in all over the page: every Pulse
        // makes the water run up to ten times as far for a moment. A wide eddy may do that. A narrow whirl would flash.
        // They are calmer before a Drop and under its flower, or its petals fray. And with more Flow they don't turn
        // any further, because everything else does.
        let calm = burst == nil ? gathered : 1
        for eddy in 0..<3 {
            let a = Double(number) / 60 * 0.07 + Double(eddy) * 2.1
            let place = SIMD2<Float>(Float(cos(a) * 0.55), Float(sin(a * 1.3) * 0.45)) * page / 2
            let spin = (eddy == 1 ? -1 : 1) * (1 - 0.4 * calm) * dt * (0.3 + 2 * loudest) / max(runs, 1)
            pushes.append(Push(at: place, radius: 0.34, spin: spin))
        }

        number += 1
        var step = Step()
        step.page = page
        step.flow = dt * (0.25 + 2.2 * loudest) * hush * runs
        step.swirl = u.p3
        step.pushes = Float(pushes.count)
        step.glides = exp(-dt * 0.3)
        step.spread = min(15 * dt, 0.25)
        step.sinks = 0.36 * dt
        step.dries = exp(-dt * 0.6)
        // The page fills up during a Build and clears in its last beats. When the music stops, the painting stays.
        step.fades =
            dt * (0.24 + 1.1 * gathered * (1 - simd_smoothstep(0.5, 3.5, u.toDrop))) * (1 - 0.86 * rest)
        // Without a map nobody knows when they are the last. So the Drop washes off what is still there.
        if let burst { step.fades += dt * 5 * exp(-burst.age / 0.3) }
        step.number = Float(number % 4096)
        return Turn(step: step, pushes: pushes, marks: marks, pots: pots)
    }

    /// Brushes that are close together push the same water, so each gets its share of the push.
    ///
    /// Two or three that went the same way side by side made one wide jet, which carried whatever lay there a fifth of
    /// the page along on a beat, and back on the next. When that is folded into thin stripes the same places turn
    /// dark and light again and again, so the page flashed. One brush alone doesn't do that, however fast it is.
    /// None counts for more than the one whose share it is, or a slow one next to a fast one would hardly push at all.
    static func shared(_ pushes: [Push]) -> [Push] {
        pushes.map { push in
            let own = simd_length(push.toward)
            guard own > 0 else { return push }
            let all = pushes.reduce(Float(0)) { sum, other in
                let apart = simd_distance(push.at, other.at) / 0.35
                return sum + exp(-apart * apart) * min(simd_length(other.toward), own)
            }
            var push = push
            push.toward *= own / all
            return push
        }
    }

    /// How loud it is for a brush. The lowest bands are never quite silent, and the highest never loud.
    private func heard(_ brush: Int) -> Float {
        brush == 0 ? simd_smoothstep(0.12, 0.65, loud[0]) : pow(loud[brush], brush == 4 ? 0.5 : 0.7)
    }

    /// How hard something makes a brush go: the Pulse, or its own band where no Pulse has come for a while. Otherwise
    /// the loudest part of a song would be the palest one.
    private func drive(_ brush: Int, _ u: VizUniforms) -> Float {
        max(u.beat, 0.42 * bandsLead * u.energy * heard(brush))
    }

    /// How hard a brush presses in silence. Two of them draw long lines that swell and thin out, and now and then the
    /// large one lays a pale wash over them.
    private func idles(_ brush: Int) -> Float {
        let breath = Float(sin(way[brush] * 0.9 + Double(brush) * 2))
        return switch brush {
        case 0: 0.5 * simd_smoothstep(0.55, 0.95, Float(sin(way[0] * 0.42)))
        case 1, 3: 0.55 + 0.35 * breath
        default: 0
        }
    }

    /// What a brush leaves on its way. On every beat it goes faster, presses harder and has more on it, and every
    /// other beat is its own. The large one takes them all.
    private mutating func stroke(
        _ brush: Int, _ u: VizUniforms, _ page: SIMD2<Float>, _ dt: Float, _ hush: Float
    ) -> [Mark] {
        let isIts = brush == 0 || (beat + brush) % 2 == 0
        let idle = rest * idles(brush), drive = drive(brush, u)
        let level = max(heard(brush) * (0.5 + 0.5 * u.energy), idle)
        let press = 0.35 + max((isIts ? 0.65 : 0.3) * min(1.6 * drive, 1), 0.4 * idle)
        let strength = level * (0.4 + 0.6 * press)
        // Without beats a stroke has no accents, so the paint on the brush runs low now and then instead.
        let low = bandsLead * (0.5 + 0.5 * Float(sin(way[brush] * 1.7 + Double(brush))))
        var mark = Mark(
            radius: Self.widths[brush] * (0.25 + 0.75 * level) * press,
            ink: 1.7 * strength * (1 + 0.4 * gathered) * (1 - 0.65 * low), water: 0.5 * min(strength * 2, 1),
            seed: Float(brush) * 13.7, dry: brush == 4 ? 0.8 : 0)

        // In a Build more than twice as fast, also at the highest Speed. Any faster and the brushes themselves flash.
        let pace = min((1 + 1.2 * gathered) * sqrt(u.speed), 2.2)
        let goes = (0.30 + (isIts ? 2.6 : 1.3) * drive) * pace * hush
        // The steps of the rehearsal are too long for a round corner.
        let parts = max(Int((dt / Self.stepLength).rounded()), 1)
        return (0..<parts).compactMap { _ in
            way[brush] += Double(dt * u.bpm / 60 * goes) / Double(parts)
            let now = home(brush, SIMD2<Double>(page) / 2)
            (mark.from, mark.to) = (at[brush] ?? now, now)
            at[brush] = now
            let length = simd_length(mark.to - mark.from)
            guard length > 1e-6 else { return nil }
            mark.along = along[brush] / 0.04
            along[brush] = (along[brush] + length).truncatingRemainder(dividingBy: 40)
            return mark
        }
    }

    /// Takes the brushes off the paper. Wherever they touch it next, a new stroke begins.
    private mutating func lift() {
        at = [SIMD2<Float>?](repeating: nil, count: Self.brushes)
    }

    private func home(_ brush: Int, _ half: SIMD2<Double>) -> SIMD2<Float> {
        var place = SIMD2<Double>(repeating: 0)
        for index in 0..<4 where (gesture?[index] ?? 0) > 0.001 {
            place += Self.place(brush, way[brush], index, half) * Double(gesture![index])
        }
        return SIMD2<Float>(place) * (1 - 0.5 * gathered)
    }

    /// What a brush throws in a step. A stroke swells and thins out, and at its end the brush is nearly dry. The
    /// long one comes last.
    private func fling(_ brush: Int, _ burst: Burst, _ page: SIMD2<Float>, _ dt: Float) -> [Mark] {
        // It widens within a few steps, so the first ones are cut into three.
        let parts = burst.age < 0.2 ? 3 : 1
        return [-1, 1, 0].flatMap { side in
            (0..<parts).compactMap { part in
                let gone = [0, 1].map { Burst.gone(burst.age - dt * (1 - Float(part + $0) / Float(parts))) }
                guard gone[1] < 0.985 else { return nil }
                let belly = pow(sin(.pi * pow(gone[1], 0.36)), 1.3)
                let places = gone.map { burst.place(brush, side, $0, page) }
                return Mark(
                    from: places[0], to: places[1],
                    radius: 0.003 + (side == 0 ? 0.080 : 0.038) * (0.35 + 0.65 * heard(brush)) * belly,
                    ink: 1.7 * (1 - 0.6 * simd_smoothstep(0.6, 0.98, gone[1])), water: 0.5,
                    along: simd_length(places[0]) / 0.04,
                    seed: Float(brush) * 13.7 + Float(side) * 5.3,
                    dry: 0.15 * simd_smoothstep(0.4, 0.95, gone[1]))
            }
        }
    }

    private func pot(_ role: Int) -> Pot {
        Pot(set: set, role: role, isFlung: burst != nil && role < Self.brushes)
    }
}

/// The colors to paint with, as what they absorb.
nonisolated extension InkHand {
    struct Paints: Equatable {
        let isOwn: Bool
        let palette: PaletteWave

        // Of red, green and blue. Close to what C. Curtis et al. measured on paper, and a little purer.
        private static let blue = SIMD3<Float>(2.30, 0.95, 0.20)
        private static let indigo = SIMD3<Float>(2.00, 1.35, 0.60)
        private static let turquoise = SIMD3<Float>(2.00, 0.35, 0.40)
        private static let viridian = SIMD3<Float>(1.80, 0.42, 0.95)
        private static let sap = SIMD3<Float>(1.15, 0.45, 2.00)
        private static let gold = SIMD3<Float>(0.08, 0.55, 2.40)
        private static let vermilion = SIMD3<Float>(0.10, 1.25, 1.90)
        private static let rose = SIMD3<Float>(0.18, 1.85, 0.80)
        private static let violet = SIMD3<Float>(1.10, 1.85, 0.30)
        /// For the five brushes and the blots. Each set is next to the one before on the color wheel, because what is
        /// still on the page mixes with it, and only the brush for the treble has a color from the other side.
        private static let sets = [
            [blue, turquoise, indigo, violet, vermilion, turquoise],
            [violet, blue, rose, indigo, gold, rose],
            [rose, violet, vermilion, rose, indigo, vermilion],
            [vermilion, gold, rose, gold, violet, gold],
            [gold, vermilion, sap, gold, violet, sap],
            [sap, turquoise, viridian, gold, rose, turquoise],
            [turquoise, viridian, blue, indigo, vermilion, blue],
        ]

        func pigment(in pot: Pot) -> SIMD3<Float> {
            // Never below 0, also for the bars that were rehearsed before the first one.
            let set = pot.set + 70 * Self.sets.count
            if isOwn {
                // Five of the seven, and nowhere two of them side by side that make black where they meet.
                return pot.isFlung
                    ? Self.sets[(set + [0, 1, 3, 4, 6][pot.role]) % Self.sets.count][0]
                    : Self.sets[set % Self.sets.count][pot.role]
            }
            let offset = pot.isFlung ? Float(pot.role) * 0.2 : [0, 0.06, -0.05, 0.10, 0.5, 0.08][pot.role]
            return Self.pigment(of: palette.color(Float(set % 100) * 0.13 + offset))
        }

        /// The pigment that makes this color on white paper. However dark or pale the color is, there is enough of
        /// it to be seen. And each takes something away of everything, as real ones do: a pure green that lets all of
        /// the green through is the color of a screen.
        static func pigment(of color: SIMD3<Float>) -> SIMD3<Float> {
            let color = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1))
            let top = max(color.max(), 0.02)
            let ratio = simd_max(color / top, SIMD3(repeating: 0.02))
            var k = -2.2 * SIMD3(log(ratio.x), log(ratio.y), log(ratio.z))
            let strongest = k.max()
            let gray = 1 - simd_smoothstep(0, 0.6, strongest)
            k = k * min(1.8 / max(strongest, 0.4), 5) + max(0.32, 0.10 + 0.9 * (1 - top)) + 0.7 * gray
            // The eye is quickest to see that of a green.
            k.y += 0.22 * max(min(k.x, k.z) - k.y, 0)
            return k
        }
    }
}
