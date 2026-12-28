import Foundation
import simd

/// Which figure the plate rings in, how hard it is struck and how much sand is in the air: the part of
/// Cymatics that has a memory and isn't a grain of sand. Those are in Cymatics.metal.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
nonisolated struct SandPlate {
    /// What the shaders get to know of it. Mirrored by `CymaticsFrame` in Cymatics.metal. Half the height of
    /// the picture is 1.
    struct Frame: Equatable {
        /// How long the step takes, and its number.
        var step: Float = 1.0 / 60
        var tick: Float = 0
        /// How many grains were there in the step before. Whoever draws it knows.
        var known: Float = 0
        var grain: Float = SandPlate.grain
        /// From 0 to 1, how much larger the window needs them than they should be.
        var coarse: Float = 0
        /// How far the wave may go up and down where sand lies, and how much of that is new in this step.
        var width: Float = 0.15
        var swell: Float = 0
        /// The wave number of the figure.
        var fineness: Float = 12
        /// How fast the blow throws a grain up, how many it hits, how far to the side they go, and how much
        /// of the way to the next line.
        var kick: Float = 0
        var share: Float = 0.75
        var spread: Float = 0
        var reach: Float = 0
        /// How many of them fly to another place altogether.
        var stray: Float = 0
        /// The blow hits what is between these, seen from the middle, and pushes it outward.
        var shockFrom: Float = 0
        var shockTo: Float = SandPlate.everywhere
        var push: Float = 0
        /// 0 to 1 while a Build has the sand float, and how many times as wide the lines are by that.
        var lift: Float = 0
        var haze: Float = 1
        /// How often a second a grain of dust hops, how much treble there is, and how far from the middle of
        /// a heap the last hi-hat is.
        var hop: Float = 0
        var dust: Float = 0
        var sparkle: Float = 0
        /// How much the plate still rings from the last beat, how high on the wave the ring of light is by
        /// now, and how loud the bass is.
        var tremble: Float = 0
        var front: Float = 0
        var bass: Float = 0
        /// How much of the overtone there is in the wave.
        var overtone: Float = 0
        /// Where the swell is that a beat sends through the haze, seen from the middle, and how high it is.
        var swellAt: Float = 0
        var swellHeight: Float = 0
    }

    static let everywhere: Float = 100
    /// How large a grain is where the window lets it. The smaller they are, the more there have to be.
    private static let grain: Float = 0.0053

    private(set) var figure = SandFigure.all[3][0]
    private(set) var finer: Float = 1
    /// How many there have been, so whoever draws one knows when there is another.
    private(set) var figures = 0
    private(set) var frame = Frame()

    private var bars = 0
    private var pulses = 0
    private var sinceChange: Float = 0
    private var isOfTheDrop = false
    private var drops = 0
    private var sinceDrop = Float(SongMoment.farAway)
    /// A blow that runs from the middle to the corners: where it is, and what it does there.
    private var shock = SandPlate.everywhere
    private var ring = Frame()
    /// How long the song has been in a Build, in seconds, and how many folds the last figure of it had, as an
    /// index of `SandFigure.all`.
    private var building: Float = 0
    private var rung = -1
    private var tick = 0
    /// Seconds since the plate was struck, by a beat or without one, and since the last hi-hat.
    private var sinceBeat: Float = 100
    /// How high the last swell began, and how long ago.
    private var swell: Float = 0
    private var sinceSwell: Float = 100
    private var sinceBlow: Float = 100
    private var sinceHiHat: Float = 100

    /// The first two are for the next figure and go by seconds. What answers at once has the other three.
    private var bass: Float = 0.5
    private var middle: Float = 0.3
    private var rumble: Float = 0
    private var voice: Float = 0
    private var treble: Float = 0
    private var energy: Float = 0.5
    /// 1 while nothing plays.
    private var idle: Float = 0

    /// Where the lamps are, how bright the first one is, and how much of the second one each of three kinds
    /// of Section has.
    private var swing: Float = 2.4
    private var flash: Float = 0
    private var lamp: Float = 1.3
    private var hours: SIMD3<Float>?
    /// Those of the Palette, on their way to it if somebody chooses another one or the cover changes.
    private var colors: SandColors?

    var waves: [SIMD4<Float>] { figure.waves(finer: finer) }

    /// How many grains of this size there are in a picture. Spread out evenly they would cover half of it.
    func count(grains: Float, resolution: SIMD2<Float>) -> Int {
        let margin = CymaticsVisualizer.margin
        let area = 4 * resolution.x / max(resolution.y, 1) * margin * margin
        return min(
            Int(0.62 * grains * area / (.pi / 4 * frame.grain * frame.grain)), CymaticsVisualizer.capacity)
    }

    /// The bass and the energy say how many folds, and the middle how fine. The walk goes around that, or a
    /// steady song would have the same figure all the time.
    ///
    /// In a Build it is as if somebody turned up the pitch: every figure has more folds than the one before,
    /// and the Drop has the most.
    ///
    /// - Parameter build: How far a Build has come, or nil where there is none.
    private mutating func change(symmetry: Float, build: Float?) {
        figures += 1
        let last = SandFigure.all.count - 1
        let more = (symmetry - 1) * 5
        var index: Int
        if let build {
            rung = min(max(Int((build * Float(last) + more).rounded()), rung + 1, 0), last)
            index = rung
        } else {
            let walk = [0, 1, -1, 2, 0, -2, 1, -1]
            let asked = Int((bass * 6 + energy * 4 - 2 + more).rounded())
            index = abs(min(max(asked, 0), last) + walk[figures % walk.count])
            if index > last { index = 2 * last - index }
        }
        let choices = SandFigure.all[index]
        let next = choices[figures % choices.count]
        figure = next == figure ? choices[(figures + 1) % choices.count] : next
        finer = min(max(0.55 + 1.5 * middle, 0.6), 1.5)
        (bars, pulses, sinceChange, isOfTheDrop) = (0, 0, 0, false)
    }

    /// Goes on by a frame. Returns the steps that the sand has to take for it, of a sixtieth of a second at
    /// the most, or a grain would fly past its line. Without a Palette it takes its own colors.
    mutating func advance(
        _ u: VizUniforms, palette: PaletteWave? = nil, grains: Float = 1, shake: Float = 1,
        symmetry: Float = 1
    ) -> [Frame] {
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        func follow(_ value: inout Float, _ to: Float, up: Float, down: Float) {
            value += (to - value) * (1 - exp(-dt / (to > value ? up : down)))
        }
        // `Afterglow` has multiplied by a Sensitivity above 1 and leaves one below it to whoever reads the
        // bands.
        let heard = min(u.sensitivity, 1)
        follow(&bass, u.bass * heard, up: 1.2, down: 1.2)
        follow(&middle, u.mid * heard, up: 1.2, down: 1.2)
        follow(&voice, u.mid * heard, up: 0.12, down: 0.5)
        follow(&rumble, u.bass * heard, up: 0.12, down: 0.6)
        follow(&treble, u.treble * heard, up: 0.1, down: 0.7)
        follow(&energy, u.energy, up: 0.6, down: 1.2)
        let isPlaying = max(bass, middle, treble) > 0.02
        follow(&idle, isPlaying ? 0 : 1, up: 2, down: 1)

        let isHit = u.beatHit > 0.5, knowsTheBeat = u.clockConfidence > 0
        // With a map it can go back a little without another Drop.
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        (sinceDrop, sinceChange) = (u.sinceDrop, sinceChange + dt)
        (sinceBeat, sinceBlow, sinceHiHat) = (sinceBeat + dt, sinceBlow + dt, sinceHiHat + dt)
        sinceSwell += dt
        // Reduce Motion has already made a quarter of the beat. Half as fast is a quarter as high.
        var blow = isHit ? (isCalm ? 2 : 1) * u.beat : 0

        let bar = u.beatsPerBar * 60 / max(u.bpm, 1)
        // On a first play any stretch without bass counts as a Build, and `build` has only got to 0.4 or so
        // when the Drop comes. So how long it takes counts as well. A Song Map has none that is longer than
        // 16 bars. One that goes on after that is a quiet part, and the sand falls. When the music stops, the
        // clock still goes on for ten seconds.
        let saysBuild = isPlaying && u.build > 0.15 && u.sinceDrop > 8
        let isKnown = u.toDrop < Float(SongMoment.farAway)
        building = saysBuild ? building + dt : 0
        let isRising = saysBuild && (isKnown || building < 16 * bar)
        if !isRising { rung = -1 }
        let waited = isKnown ? 0 : 0.45 * (1 - exp(-building / 10))
        let build = isRising ? min(max((u.build + waited - 0.1) / 0.9, 0), 1) : 0
        follow(&frame.lift, build * build.squareRoot() * (isCalm ? 0.6 : 1), up: 0.4, down: 0.35)
        // Only on the way down. In a short frame the first step up is smaller than this.
        if build == 0 && frame.lift < 0.002 { frame.lift = 0 }

        // A short bar is over before one has seen the figure, so it stays for two of them, and with less
        // Speed for up to four. In a Build they come faster and faster.
        let least = 1.7 / max(u.speed, 0.01)
        let left = isKnown ? u.toDrop / max(u.beatsPerBar, 1) : 12 - building / bar
        let lasts =
            isOfTheDrop || isCalm
            ? 4 : isRising ? left > 8.5 ? 4 : left > 4.5 ? 2 : 1 : 2 * bar < least ? 4 : bar < least ? 2 : 1
        let patience = max(1.5 * Float(lasts) * bar, 5)
        // Where only the Hits lead, a bar is four of them: the Count takes a moment to get to the beat that a
        // Hit has called for, so it can't say which one of its bar that is.
        if isHit { pulses += 1 }
        let isBar = isHit && (knowsTheBeat ? u.beatInBar < 0.5 : pulses % 4 == 0)
        if isBar { bars += 1 }
        let isLate = isPlaying && sinceChange > patience + (isHit ? 0 : 2)
        let isNew = (isBar && bars >= lasts || isLate) && sinceChange > 1 && !isDrop
        if isNew && isLate { blow = max(blow, isCalm ? 0.3 : 0.6) }
        if isDrop {
            (figure, finer, figures) = (SandFigure.ofADrop[drops % SandFigure.ofADrop.count], 1, figures + 1)
            drops += 1
            (bars, pulses, sinceChange, isOfTheDrop) = (0, 0, 0, true)
            (flash, frame.lift, building) = (isCalm ? 0.25 : 1, 0, 0)
        }
        if isNew {
            change(symmetry: symmetry, build: isRising ? build : nil)
        }

        // At least 1.7 pixels on average, or a small window has nothing but noise.
        frame.grain = max(Self.grain, 3.4 / max(u.resolution.y, 1))
        // Each of those is a larger part of the picture, and if as many of them jumped, it would flash. That
        // goes on where a grain is as large as it should be: a window 640 pixels high is worse than one of
        // 480.
        let small = Self.grain / frame.grain
        let few = 0.25 + 0.75 * simd_smoothstep(480, 1000, u.resolution.y)
        frame.coarse = min(3 * (1 - small), 1)
        let force = shake * (isCalm ? 0.5 : 1)
        if isDrop {
            shock = 0
            (ring.kick, ring.share, ring.stray, ring.push) = (
                1.4 * force * small, 0.9 * few, 0.7 * small, 0.8 * force * small
            )
            (ring.spread, ring.reach) = (0.03, 0.5)
        } else if !knowsTheBeat && sinceBeat > 1 && sinceBlow > 0.45 && shock > 10
            && (u.trebleHit > 0.5 || sinceBlow > 0.75) && rumble + energy > 0.3
        {
            // Loud, and no Hits. Without anything the sand would lie still for as long as that lasts.
            (shock, sinceBlow) = (0, 0)
            (ring.kick, ring.share, ring.stray, ring.push) = (0.7 * rumble * force, 0.4 * few, 0.05, 0)
            (ring.spread, ring.reach) = (0.03, 0.2)
        }
        if blow > 0 || isDrop {
            (sinceBeat, sinceBlow) = (0, 0)
            frame.tremble = max(frame.tremble, isDrop ? (isCalm ? 0.25 : 1) : blow)
            // With three of these in a second the dunes flash. So a fast song has one for every other beat,
            // and the beats after a Drop have none.
            if isDrop || sinceSwell > 0.45 {
                (swell, sinceSwell) = (isDrop ? 0.11 * flash : 0.075 * frame.lift, 0)
            }
        }
        frame.tremble *= exp(-4.5 * dt)
        frame.front = 2.7 * exp(-5 * sinceBeat)
        frame.swellAt = 0.12 + 4 * sinceSwell
        frame.swellHeight = swell * exp(-2 * sinceSwell)
        if u.trebleHit > 0.5 && sinceHiHat > 0.17 { sinceHiHat = 0 }
        frame.sparkle = min(9 * sinceHiHat, 20)
        flash *= exp(-1.6 * dt)
        // The Drop brings more light, half of it at once and the rest while the sand gathers. With all of it
        // in one frame, macOS says in a dark Palette that it flashes.
        let bright = 0.95 + 0.8 * energy + 0.5 * flash
        if isDrop && !isCalm { lamp += 0.4 * (bright - lamp) }
        follow(&lamp, bright, up: isCalm ? 0.4 : 0.1, down: 0.05)
        swing = (swing + 0.03 * (1 + 2 * idle) * dt * u.speed).truncatingRemainder(dividingBy: 2 * .pi)
        var hour = SIMD3<Float>(repeating: 0)
        hour[((Int(u.section) % 3) + 3) % 3] = 1
        hours = hours.map { $0 + (hour - $0) * (1 - exp(-dt / 0.5)) } ?? hour
        let chosen = palette.map(SandColors.init) ?? .own
        // A cover turns into the next one slowly, but at some point on the way another color is the best one.
        colors = colors.map { $0.mixed(with: chosen, 1 - exp(-dt / 0.08)) } ?? chosen

        let before = frame.width * frame.haze
        frame.width =
            0.15 * (0.6 + 0.4 * grains) * (0.7 + 0.6 * energy) * (0.8 + 1.2 * min(voice, 0.7))
        frame.haze = 1 + 3 * frame.lift * (1 + frame.lift * frame.lift)
        frame.fineness = figure.fineness * finer
        frame.hop = 1.5 + 20 * treble + 25 * u.trebleBeat
        // A little treble is a lot, because it is never more than a third of what the bass is.
        (frame.dust, frame.bass) = (treble / (treble + 0.15), rumble)
        frame.overtone = 0.1 * min(voice, 0.7)

        let count = max(Int((dt * 60 - 0.01).rounded(.up)), 1)
        frame.step = dt / Float(count)
        frame.swell = max(1 - before / (frame.width * frame.haze), 0) / Float(count)
        let corner = simd_length(SIMD2(u.resolution.x / max(u.resolution.y, 1), 1)) * 1.1
        return (0..<count).map { index in
            tick = (tick + 1) % 1_048_576
            frame.tick = Float(tick)
            var step = frame
            if shock < corner {
                // From the middle to the corners in a little over 0.2 s, and half a second without a Drop.
                (step.kick, step.share, step.stray, step.push) = (
                    ring.kick, ring.share, ring.stray, ring.push
                )
                (step.spread, step.reach, step.shockFrom) = (ring.spread, ring.reach, shock)
                shock += (ring.push > 0 ? 4.5 : 2) * corner * frame.step
                step.shockTo = shock
                if shock >= corner { shock = Self.everywhere }
            }
            if index == 0 && blow > 0 && step.push == 0 {
                // There is no bass in a Build, and little energy, but the plate shakes the harder.
                let hard = max(blow * (0.65 + 0.35 * bass), 1.2 * frame.lift * (isCalm ? 0.5 : 1))
                step.kick = hard * shake * (isNew ? 1.25 : 0.95)
                // A new figure needs more of them than a beat, or its lines have gaps in a small window.
                // There all of those go far as well.
                let hit = isNew && !isRising ? few.squareRoot() : few
                (step.share, step.shockFrom, step.shockTo) = (0.75 * hit, 0, Self.everywhere)
                // Whatever doesn't fly high doesn't fly far.
                step.spread = (isNew ? 0.16 : 0.08) * min(step.kick, 0.7)
                (step.reach, step.stray) = isNew ? (0.5, 1 - 0.4 * few) : (0.2, 0.15)
            }
            return step
        }
    }

    /// The lamps for this frame, and the colors of what they shine on.
    var light: SandLight {
        SandLight(swing: swing, hours: hours ?? [1, 0, 0], lamp: lamp, colors: colors ?? .own)
    }
}

/// What Cymatics takes from a Palette: one color for the sand, and three for the second lamp, one for each
/// kind of Section.
nonisolated struct SandColors: Equatable {
    /// The grains are between the first three. The last is what the first lamp has of it.
    var dark, warm, pale, sand: SIMD3<Float>
    var lamps: [SIMD3<Float>]

    static let white = SIMD3<Float>(1, 0.93, 0.84)
    private static let luminance = SIMD3<Float>(0.21, 0.72, 0.07)

    static let own = SandColors(
        dark: [0.5, 0.235, 0.075], warm: [0.9, 0.52, 0.21], pale: [1, 0.86, 0.63], sand: [1, 0.72, 0.4],
        lamps: [[0.1, 0.36, 1], [0.5, 0.16, 1], [1, 0.16, 0.42]])

    init(_ palette: PaletteWave) {
        let full = Self.strong(palette.color(0))
        // Hardly brighter than the usual sand, or a line of it flashes when it jumps.
        sand = full * min(0.68 / simd_dot(full, Self.luminance), 1)
        dark = sand * 0.42
        warm = simd_mix(sand, Self.white, SIMD3(repeating: 0.22)) * 0.85
        pale = simd_mix(sand, Self.white, SIMD3(repeating: 0.65))
        lamps = Self.lamps(of: palette, beside: full)
    }

    private init(
        dark: SIMD3<Float>, warm: SIMD3<Float>, pale: SIMD3<Float>, sand: SIMD3<Float>, lamps: [SIMD3<Float>]
    ) {
        (self.dark, self.warm, self.pale, self.sand, self.lamps) = (dark, warm, pale, sand, lamps)
    }

    func mixed(with other: SandColors, _ t: Float) -> SandColors {
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { simd_mix(a, b, SIMD3(repeating: t)) }
        return SandColors(
            dark: mix(dark, other.dark), warm: mix(warm, other.warm), pale: mix(pale, other.pale),
            sand: mix(sand, other.sand), lamps: zip(lamps, other.lamps).map(mix))
    }

    /// At its brightest, because some Palettes have nearly black ones, and some go below 0.
    private static func strong(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let color = simd_max(color, SIMD3(repeating: 0))
        return color / max(color.max(), 0.1)
    }

    /// Which way it is from gray, and how far, up to 1.
    static func hue(_ color: SIMD3<Float>) -> SIMD2<Float> {
        SIMD2(color.x - (color.y + color.z) / 2, 0.866 * (color.y - color.z)) / max(color.max(), 0.05)
    }

    /// Three colors as far from the sand and from each other as the Palette has them. Taken from places that
    /// are the same in all Palettes, there were gray ones among them, and olive ones on salmon.
    private static func lamps(of palette: PaletteWave, beside sand: SIMD3<Float>) -> [SIMD3<Float>] {
        func way(_ color: SIMD3<Float>) -> SIMD2<Float> {
            let hue = hue(color)
            return hue / max(simd_length(hue), 0.05)
        }
        // Where a Palette is nearly black it can have any hue, so those places count for less.
        let choices = (0..<24).map { index in
            let color = palette.color(Float(index) / 24)
            return (color: strong(color), light: simd_smoothstep(0.02, 0.15, color.max()))
        }
        var taken = [way(sand)], lamps: [SIMD3<Float>] = []
        for _ in 0..<3 {
            func rating(_ choice: (color: SIMD3<Float>, light: Float)) -> Float {
                let apart = taken.map { simd_distance($0, way(choice.color)) }.min()!
                let liked: Float = isYellow(choice.color) ? 0.3 : isGreen(choice.color) ? 0.6 : 1
                return simd_length(hue(choice.color)) * apart * choice.light * liked
            }
            let next = choices.max { rating($0) < rating($1) }!.color
            taken.append(way(next))
            lamps.append(even(vivid(next)))
        }
        return lamps
    }

    /// From amber to a clean green.
    private static func isYellow(_ color: SIMD3<Float>) -> Bool {
        color.z < 0.6 * min(color.x, color.y) && color.y > 0.55 * color.x && color.x > 0.25 * color.y
    }

    /// Beside most sands it is too much, but it is a color.
    private static func isGreen(_ color: SIMD3<Float>) -> Bool { color.y > max(color.x, color.z) * 1.6 }

    /// Nothing but its hue, unless it is a gray.
    static func vivid(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let (least, most) = (color.min(), color.max())
        var pure = 0.08 + 0.92 * (color - least) / max(most - least, 0.01)
        // A dark yellow is olive, so it is amber or a green.
        if isYellow(pure) { pure = pure.x > pure.y ? [1, 0.5, 0.08] : [0.1, 1, 0.3] }
        return simd_mix(color, pure, SIMD3(repeating: simd_smoothstep(0.04, 0.2, most - least)))
    }

    /// Yellow and white would light up all of the plate, and blue doesn't.
    static func even(_ color: SIMD3<Float>) -> SIMD3<Float> {
        color * min(0.75 / (0.35 + simd_dot(color, luminance)), 1)
    }
}

/// Two lamps, and the colors of what they shine on. Mirrored by `CymaticsLight` in Cymatics.metal, so four
/// floats each, and the last one isn't used.
nonisolated struct SandLight: Equatable {
    /// Which way they are. The first is a warm white and the second, low on the other side, has a color.
    var key: SIMD4<Float>
    var rim: SIMD4<Float>
    var keyColor: SIMD4<Float>
    var rimColor: SIMD4<Float>
    var dark: SIMD4<Float>
    var warm: SIMD4<Float>
    var pale: SIMD4<Float>
    /// The dust, and the plate itself, where the wave is above 0 and where it is below.
    var dustAbove: SIMD4<Float>
    var dustBelow: SIMD4<Float>
    var plateAbove: SIMD4<Float>
    var plateBelow: SIMD4<Float>

    init(swing: Float, hours: SIMD3<Float>, lamp: Float, colors: SandColors) {
        func way(_ turn: Float, _ rise: Float) -> SIMD4<Float> {
            SIMD4(simd_normalize(SIMD3(cos(turn), sin(turn), rise)), 0)
        }
        func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
            simd_mix(a, b, SIMD3(repeating: t))
        }
        let lamps = colors.lamps
        let hour = lamps[0] * hours.x + lamps[1] * hours.y + lamps[2] * hours.z
        let next = lamps[1] * hours.x + lamps[2] * hours.y + lamps[0] * hours.z
        // Halfway between two colors is often a gray.
        let below = SandColors.even(SandColors.vivid(mix(hour, next, 0.3)))
        key = way(swing, 0.62)
        rim = way(swing + 2.6, 0.4)
        keyColor = SIMD4(mix(SandColors.white, colors.sand, 0.15) * lamp, 0)
        rimColor = SIMD4(hour * 0.75, 0)
        (dark, warm, pale) = (SIMD4(colors.dark, 0), SIMD4(colors.warm, 0), SIMD4(colors.pale, 0))
        // The dust is the plate's own color, only lighter, so there are no more than two colors at a time.
        dustAbove = SIMD4(mix(hour, SandColors.white, 0.35), 0)
        dustBelow = SIMD4(mix(below, SandColors.white, 0.35), 0)
        (plateAbove, plateBelow) = (SIMD4(hour, 0), SIMD4(below, 0))
    }
}
