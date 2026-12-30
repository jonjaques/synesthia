import Foundation
import simd

/// The bath that Marbling's paint floats on: what has been dropped into it, which combs have been drawn
/// through, and what the music has do both.
///
/// It keeps a list of all that was done, from the oldest to the newest, and the shaders undo it for every
/// pixel. So nothing here moves paint. Whatever is under way goes by its age, which makes it the same at any
/// frame rate. Places are on the page: 0 is its middle, y goes up, and its shorter side is 2.
nonisolated struct MarblingBath {
    /// What a shader undoes. Mirrored by `MarblingOp` in Marbling.metal, where every kind says what is in it.
    struct Op: Equatable {
        /// A place or a direction, what changes while it is under way, and which kind it is.
        var a = SIMD4<Float>(repeating: 0)
        var b = SIMD4<Float>(repeating: 0)
        var c = SIMD4<Float>(repeating: 0)
        var d = SIMD4<Float>(repeating: 0)
    }

    /// The rest that the shaders get to know. Mirrored by `MarblingFrame` in Marbling.metal.
    struct Frame: Equatable {
        /// Half of the page.
        var page = SIMD2<Float>(1.6, 1)
        /// Half of what the sheet covers.
        var covers = SIMD2<Float>(1.9, 1.3)
        var count: Float = 0
        /// Where the ops begin that aren't in the sheet.
        var live: Float = 0
        /// How far the water has moved, and how much it does.
        var drift: Float = 0
        var sway: Float = 0
    }

    enum Kind: Float {
        case drop, flecks, comb, curls, whirl
    }

    /// The paints of a set, from the darkest to the lightest, and the paper. Four colors and no more: with
    /// seven of them the page was as loud everywhere, and no two of them could be told apart in Mono.
    enum Paint: Int {
        case paper, ink, deep, cool, warm, gold

        /// Whether one can lie on the other without getting lost in it.
        func stands(on ground: Paint) -> Bool {
            if self == ground { return false }
            let dark: Set<Paint> = [.ink, .deep, .cool]
            return !(dark.contains(self) && dark.contains(ground)) || abs(rawValue - ground.rawValue) > 1
        }
    }

    /// Sets of paints that can be in the bath at once. With the paper, which all of them share, that is as
    /// many paints as a texel of the sheet has numbers for.
    static let banks = 3
    static let paints = 5

    /// The number of a paint in the table that the shaders have.
    static func number(_ paint: Paint, _ bank: Int) -> Int {
        paint == .paper ? 0 : bank * paints + paint.rawValue
    }

    /// How a deed gets from where it begins to its end.
    enum Pace {
        /// Most of the way at once, and then slower and slower.
        case quick
        /// Paint on water: like that for six sevenths of its area, in this share of its time. The rest goes
        /// on for as long as it takes. Without that the page was a photograph between two beats.
        case spreading(Double)
        /// Slowly at both ends, for paint that falls while no beat is to be heard.
        case soft
        /// As fast at the end as at the beginning.
        case even
    }

    /// Something that was done, and how far it has come.
    struct Deed {
        fileprivate(set) var op: Op
        /// What `op.a.z` goes from and to: the area of a drop, the way of a comb, the angle of a whirl.
        fileprivate(set) var from: Float = 0
        fileprivate(set) var to: Float = 1
        fileprivate(set) var began: Double
        fileprivate(set) var takes: Double
        /// A comb goes on with every beat until it has left the picture.
        fileprivate(set) var isLast = true
        fileprivate(set) var pace = Pace.quick
        /// How much of the page it covers, and which part of the table its paint is in.
        fileprivate(set) var area: Float = 0
        fileprivate(set) var bank = 0
        /// Sheets since anybody has seen it, and whether the next one is made without it.
        fileprivate var unseen = 0
        fileprivate(set) var isForgotten = false

        var kind: Kind { Kind(rawValue: op.a.w)! }

        /// How much of its way it has gone, from 0 to 1.
        func gone(_ now: Double) -> Float {
            let way = min(max((now - began) / takes, 0), 1), left = 1 - way
            switch pace {
            case .quick: return Float(1 - left * left * left)
            case .spreading(let share):
                let quick = 1 - min(way / share, 1)
                return Float(1 - (6 * quick * quick * quick + left * left) / 7)
            case .soft: return Float(way * way * (3 - 2 * way))
            case .even: return Float(way)
            }
        }

        func isAtRest(_ now: Double) -> Bool { isLast && now >= began + takes }

        func seen(at now: Double) -> Op {
            var op = op
            let value = from + (to - from) * gone(now)
            // Areas grow, and not radii. Most of a disk whose radius grows evenly appears at the end.
            op.a.z = kind == .drop || kind == .flecks ? value.squareRoot() : value
            return op
        }
    }

    /// How a comb goes through the picture. Three or four of them make a pattern.
    enum Tool {
        /// Every other tine comes from the opposite side.
        case rake(isAcross: Bool, spacing: Float, pull: Float, reach: Float)
        case comb(isAcross: Bool, spacing: Float, pull: Float, reach: Float)
        /// A comb that sways from side to side on its way.
        case waves(isAcross: Bool, spacing: Float, pull: Float, reach: Float, sway: Float, length: Float)
        /// Two rows of tines that sway against each other.
        case peacock(isAcross: Bool, spacing: Float, pull: Float, reach: Float, sway: Float)
        case curls(isAcross: Bool, spacing: Float, turn: Float)
        /// Only stones, until the next one.
        case none

        /// Where the tines go through, for stones that are to be parted in the middle: whether to the right,
        /// and how far they lie apart.
        fileprivate var tines: (isAcross: Bool, apart: Float)? {
            switch self {
            case .rake(let isAcross, let spacing, _, _): (isAcross, spacing / 2)
            case .comb(let isAcross, let spacing, _, _): spacing > 0.4 ? (isAcross, spacing) : nil
            default: nil
            }
        }

        /// Pages of new paint that it takes before the next comb may come. Whatever is combed again and again
        /// without any new paint ends as threads far below a pixel.
        fileprivate var needs: Float {
            switch self {
            case .comb(_, let spacing, _, _): spacing > 0.4 ? 0.24 : 0.34
            case .none: 0.22
            default: 0.26
            }
        }
    }

    /// What a Drop does to all of the paint, for two bars.
    enum Stroke: Int, CaseIterable {
        /// One needle goes around the middle of the page.
        case whirl
        /// Two tines as wide as the page is high go through it from both sides.
        case feathers
        /// Two needles, or more in a wide window, that go around in turns.
        case whirls
        case waves
    }

    /// What the bath gets to know of a frame. `VizUniforms` belongs to the main actor, and the first sheet is
    /// marbled on another queue.
    struct Moment: Equatable {
        var resolution = SIMD2<Float>(1920, 1200)
        var dt: Float = 1.0 / 60
        var beat: Float = 0
        var isBeat = false
        var isHat = false
        /// Whether anybody knows the beat. Otherwise the Hits lead, and nobody knows where a bar begins.
        var hasClock = true
        var beatPhase: Float = 0
        var beatInBar = 0
        var beatsPerBar = 4
        var bar = 0
        var bpm: Float = 120
        var energy: Float = 0.7
        var build: Float = 0
        var sinceDrop = Float(SongMoment.farAway)
        var toDrop = Float(SongMoment.farAway)
        /// Where nobody knows the beat: the bass comes back.
        var isRise = false
        /// One of those has stood for the last Drop already.
        var hadRise = false
        var section = 0
        var speed: Float = 1
        var isCalm = false
        /// The options.
        var drops: Float = 1
        var comb: Float = 1
        /// With the user's Sensitivity in them.
        var bands = [Float](repeating: 0.5, count: 64)
        /// `beats` of the MusicTextures, which go on while the Count waits.
        var beats = 0.0
    }

    /// A pattern for each Section, comb by comb.
    static let recipes: [[Tool]] = [
        // Hearts: a tine through the middle of every stone
        [
            .comb(isAcross: false, spacing: 0.72, pull: 0.46, reach: 0.115),
            .none,
            .rake(isAcross: true, spacing: 1.0, pull: 0.36, reach: 0.12),
            .none,
        ],
        // Feathers
        [
            .rake(isAcross: true, spacing: 0.66, pull: 0.42, reach: 0.11),
            .rake(isAcross: false, spacing: 0.80, pull: 0.36, reach: 0.11),
            .none,
        ],
        // Waves
        [
            .waves(isAcross: true, spacing: 0.50, pull: 0.36, reach: 0.12, sway: 0.13, length: 1.5),
            .none,
            .waves(isAcross: false, spacing: 0.60, pull: 0.34, reach: 0.12, sway: 0.12, length: 1.3),
            .none,
        ],
        // Nonpareil: long arches that lie in one another
        [
            .rake(isAcross: true, spacing: 0.56, pull: 0.40, reach: 0.12),
            .comb(isAcross: false, spacing: 0.20, pull: 0.48, reach: 0.050),
            .none,
            .none,
        ],
        // Curls
        [
            .rake(isAcross: false, spacing: 0.70, pull: 0.36, reach: 0.12),
            .none,
            .curls(isAcross: true, spacing: 0.66, turn: 4.6),
            .none,
        ],
        // Peacock
        [
            .rake(isAcross: true, spacing: 0.62, pull: 0.38, reach: 0.12),
            .peacock(isAcross: false, spacing: 0.64, pull: 0.26, reach: 0.085, sway: 0.16),
            .none,
        ],
        // Stones, with one comb to begin with
        [
            .waves(isAcross: false, spacing: 0.80, pull: 0.40, reach: 0.17, sway: 0.18, length: 1.6),
            .none,
            .none,
            .none,
        ],
    ]

    /// With every sheet it looks at so many places on the page. What lay in none of them for so many sheets,
    /// and under so many pages of newer paint, is taken off the list. Going by the pages alone took large
    /// pieces of old paint out of the picture that were only left by chance.
    private static let looks = 120
    private static let mostUnseen = 8
    private static let hides: Float = 1.2
    /// So long is the list when a sheet begins, at the most. Usually it has some 200, and it gets there in
    /// quiet music, where less paint covers what is old. Flecks alone could fill it, and then the stones
    /// beneath them would be the ones that have to go.
    static let most = 440
    private static let mostFlecks = 96
    /// Seconds after which another pattern and other paints come by themselves, where a Section is longer
    /// than that.
    private static let mostSeconds = 50.0
    /// Where only the Hits lead, a kick every two seconds is a slow beat, and with more between them there is
    /// none.
    private static let longestPause: Float = 2.5
    /// Two changes can come close together. This much of the page may get another color where it lies.
    private static let mostRecolored: Float = 0.04
    /// A Build begins here, and is over below half of it.
    private static let isBuild: Float = 0.2

    // MARK: - State

    private(set) var deeds: [Deed] = []
    /// How many of them are in the sheet that is shown.
    private(set) var inSheet = 0
    /// How many are in the one that is being drawn, or nil.
    private(set) var inNext: Int?
    /// How many at the end of the list are tools that still go on. Whatever falls meanwhile lies beneath
    /// them. And which step of how many comes next.
    private var tools = 0
    private var combing = (step: 0, steps: 4)
    private(set) var now = 0.0
    private(set) var half = SIMD2<Float>(1.6, 1)
    /// Half of the page that has been painted on.
    private var painted = SIMD2<Float>(0, 0)
    private(set) var drift = 0.0
    /// The bass, slowly.
    private(set) var sway: Float = 0

    /// How loud each third of the spectrum is.
    private var loud = SIMD3<Float>(repeating: 0.5)
    private var isNew = true
    /// Which of the openings it began with.
    private let edition: Int
    /// Numbers for whatever is left to chance.
    private var event = 0
    /// Beats that were heard, and those that it has made by itself because there were none.
    private var heard = 0
    private var made = 0
    /// Seconds since anything has come of either, and when the last paint fell.
    private var sinceStrike: Float = 0
    private var fell = 0.0
    /// Seconds since the last beat that was heard, and between those before.
    private var sinceBeat = Float.infinity
    private var pauses: [Float] = []
    private var beatsBefore: Double?
    /// The beat in its bar, the next comb of the pattern, and how much paint has fallen since the last one,
    /// in pages.
    private var place = 0
    private var pass = 0
    private var fresh: Float = 0
    private var turned = 0.0
    private var recent: [SIMD2<Float>] = []
    private var stones = 0
    private var sinceFlecks: Float = 1

    private var section: Int?
    private var recipe = 0
    /// The number of the set of paints in each part of the table, and which part is in use.
    private(set) var sets = SIMD3<Int>(0, 0, 0)
    private(set) var bank = 0

    /// Builds so far, and whether this is one. The first one goes by the bar in which it comes, or everybody
    /// who begins with this visualizer would always see the same.
    private var builds = 0
    private var isPiling = false
    private var piled = 0
    /// Sections that have begun in the middle of one, each on another ground.
    private var grounds = 0
    /// Drops so far, how many beats of the last one's stroke there have been, and how many there will be.
    private var drops = 0
    private var stroke: (step: Int, steps: Int)?
    private var sinceDrop = Float(SongMoment.farAway)
    /// How many places have been looked at.
    private var look = 0

    /// Each opening has another first page, in other paints, and leaves other things to chance after it.
    init(opening: Int = 0) {
        edition = opening
        event = 1009 * opening
        recipe = opening
        sets = SIMD3(repeating: opening)
    }

    /// The list as it is now.
    var ops: [Op] { deeds.map { $0.seen(at: now) } }

    // MARK: - The music

    mutating func advance(_ u: Moment) {
        let dt = min(max(u.dt, 0), 0.1)
        now += Double(dt)
        drift += Double(dt * (0.25 + 0.45 * u.energy) * u.speed)
        listen(u.bands, dt)
        sway += (loud.x - sway) * (1 - exp(-dt / 2.5))
        sinceStrike += dt
        sinceFlecks += dt
        half = u.resolution / max(min(u.resolution.x, u.resolution.y), 1)
        if any(half .> painted * 1.12) { widen(u) }

        // The clock can hear a Drop once more that a Rise has stood for, however late. That brought other paints already.
        let isDropOfRise = u.hadRise && u.sinceDrop < sinceDrop - 0.5,
            isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop) && !u.hadRise || u.isRise
        sinceDrop = u.sinceDrop
        if section != u.section {
            if section != nil { turnPage(changes: !isDrop && !isDropOfRise) }
            section = u.section
        }
        if isPiling ? u.build < Self.isBuild / 2 : u.build > Self.isBuild {
            isPiling.toggle()
            if isPiling { (builds, piled) = (builds == 0 ? 1 + pick(u.bar, 12, of: 3) : builds + 1, 0) }
        }

        // Where nobody hears a beat it goes on by itself, softly.
        let crossed = beatsBefore.map { $0.rounded(.down) != u.beats.rounded(.down) } ?? false
        beatsBefore = u.beats
        let isOwn = !u.isBeat && crossed && sinceStrike > patience(u)
        sinceBeat += dt
        if u.isBeat {
            pauses = sinceBeat < Self.longestPause ? (pauses + [sinceBeat]).suffix(4) : []
            sinceBeat = 0
        }
        if isDrop {
            drop(u)
        } else if u.isBeat || isOwn {
            // A Drop is heard a moment after its beat, or it is on that beat.
            if let stroke, stroke.step == 1, sinceStrike < 0.2 { return }
            strike(u, isOwn: isOwn)
        }
        if u.isHat, sinceFlecks > 0.24, !u.isCalm { spatter(u) }
    }

    /// Seconds without a strike until it makes one itself. A beat that is only a little late must not find
    /// its paint gone: a kick every one and a half seconds got half of it, and the other half fell just
    /// before.
    private func patience(_ u: Moment) -> Float {
        if u.hasClock { return 90 / max(u.bpm, 1) }
        guard sinceBeat < Self.longestPause, let longest = pauses.max() else { return 0.95 }
        return max(1.5 * longest, 0.95)
    }

    private mutating func listen(_ bands: [Float], _ dt: Float) {
        for (index, range) in [2...12, 16...36, 42...62].enumerated() {
            let sum = range.reduce(Float(0)) { $0 + (bands.indices.contains($1) ? bands[$1] : 0) }
            let level = min(max(sum / Float(range.count), 0), 1)
            loud[index] += (level - loud[index]) * (1 - exp(-dt / (level > loud[index] ? 0.02 : 0.15)))
        }
    }

    /// A number in 0...1 for the thing with this number, of which there can be 4,096.
    private static func chance(_ thing: Int, _ which: Int) -> Float {
        FireworkShow.chance(thing &* 64, which)
    }

    private func pick(_ bar: Int, _ which: Int, of count: Int) -> Int {
        min(Int(Float(count) * Self.chance(bar + 1009 * edition, which)), count - 1)
    }

    /// Another pattern, from the next comb on, and other paints for whatever falls from now on.
    private mutating func turnPage(changes: Bool) {
        if isPiling { grounds += 1 }
        recipe += 1
        (pass, turned) = (0, now)
        if changes { change() }
    }

    /// Another set of paints, if there is room for one in the table. What lies there keeps its own: the new
    /// ones take the place of those that nearly all of is covered. If too much of them is left, everything
    /// stays as it is.
    private mutating func change() {
        // Four places in a hundred are too few to count among those of one sheet.
        var left = [Int](repeating: 0, count: Self.banks)
        let looks = 4 * Self.looks
        for deed in seen(looks) { left[deeds[deed].bank] += 1 }
        let next = (0..<Self.banks).filter { $0 != bank }.min { left[$0] < left[$1] }!
        guard Float(left[next]) < Self.mostRecolored * Float(looks) else { return }
        sets[next] = sets.max() + 1
        bank = next
    }

    private mutating func strike(_ u: Moment, isOwn: Bool) {
        event += 1
        if isOwn { made += 1 } else { heard += 1 }
        // Where only the Hits lead, the Count gets to its beat some frames after the Hit.
        let isCounted = u.hasClock && !isOwn, perBar = u.hasClock ? max(u.beatsPerBar, 1) : 4
        let before = place
        place = isCounted ? u.beatInBar % perBar : (place + 1) % perBar
        let beginsBar = place == 0 || place < before
        let late = isOwn ? 0 : min(u.beatPhase * 60 / max(u.bpm, 1), u.dt)
        let began = now - Double(late)
        sinceStrike = 0

        let strength = isOwn ? 0.25 + 0.75 * loud.x : 0.5 + 0.5 * min(u.beat, 1)
        // With Reduce Motion there is only paint on every other beat. Those that it makes itself are counted
        // on their own, or all that are heard could be the ones without.
        let falls = !u.isCalm || (isOwn ? made : heard) % 2 == 1
        // Each drop pushes everything there is. With more paint in a second than this, that would flash, and
        // the further the combs pull, the sooner.
        let perSecond = stroke == nil ? 0.27 / max(u.comb, 1).squareRoot() : 0.18
        let most = min(perSecond * Float(began - fell), 0.2) * (isOwn ? 0.8 : 1)
        // What it takes for itself leaves half for a beat that comes after all.
        if falls { fell = isOwn ? (fell + began) / 2 : began }
        if let stroke {
            // What a stroke drags along is full of stripes, and paint that pushes them about as well makes
            // them flash. It is also the new stones that one should look at.
            if falls, stroke.step > 2 { fall(u, 0.055, most: most, strength, isOwn: isOwn, began) }
            sweep(u, began)
        } else if isPiling {
            finish()
            // The last beat before a Drop that is known holds its breath.
            if falls, u.toDrop > 1.02 || u.toDrop < 0.5 { pile(u, strength, began) }
        } else {
            if now - turned > Self.mostSeconds { turnPage(changes: true) }
            if beginsBar, tools == 0 { comb(u, of: perBar, began) }
            if tools > 0 { pull(u, began) }
            if falls { fall(u, 0.13, most: most, strength, isOwn: isOwn, began) }
        }
    }

    // MARK: - Combs

    private func speed(_ u: Moment) -> Double { Double(min(max(u.speed, 0.4), 2)) }

    /// Moves the tools that are in the picture on by a beat. `rush` above 1 has the first steps go further.
    private mutating func pull(_ u: Moment, rush: Float = 1, _ began: Double) {
        let (step, steps) = combing
        let way = 1 - pow(1 - min(Float(step + 1) / Float(steps), 1), rush), isLast = step >= steps - 1
        for index in deeds.indices.suffix(tools) {
            var deed = deeds[index]
            deed.from = deed.from + (deed.to - deed.from) * deed.gone(began)
            // All of the page, and as far beyond it as the pull of a tine takes to get to its full strength.
            let end = deed.op.d.w, all = 2 * end + 1 / deed.op.b.w + 0.02
            deed.to = max(-end + all * way, deed.from)
            deed.began = began
            deed.pace = u.isCalm ? .even : .quick
            deed.takes = u.isCalm ? Double(60 / max(u.bpm, 1)) : 0.5 / speed(u)
            deed.isLast = isLast
            deeds[index] = deed
        }
        combing.step += 1
        if isLast { tools = 0 }
    }

    /// Lets go of a comb halfway.
    private mutating func finish() {
        for index in deeds.indices.suffix(tools) { deeds[index].isLast = true }
        tools = 0
    }

    /// The next comb of the pattern, if enough paint has fallen since the last one. It takes a bar.
    private mutating func comb(_ u: Moment, of steps: Int, _ began: Double) {
        let pattern = Self.recipes[recipe % Self.recipes.count], tool = pattern[pass % pattern.count]
        guard fresh >= tool.needs else { return }
        (fresh, pass) = (0, pass + 1)
        combing = (0, steps)
        take(tool, amount: u.comb * (0.6 + 0.4 * u.energy), began)
    }

    /// Lays a tool at the edge of the page. `front` is how far behind a tine its pull is all there. What a
    /// short one drags along goes past each place in a moment.
    private mutating func take(_ tool: Tool, amount: Float, front: Float = 0.8, _ began: Double) {
        // `c` is how much a comb sways, how fast, where in it, and how far to the side it lies.
        func put(
            _ isAcross: Bool, _ kind: Kind, _ spacing: Float, _ pull: Float, _ reach: Float,
            _ c: SIMD4<Float> = .zero, isRake: Bool = false
        ) {
            // To the right or down.
            let toward: SIMD2<Float> = isAcross ? [1, 0] : [0, -1]
            let end = isAcross ? half.x : half.y
            // What a tine still pulls at the next one. All of the pull is where it is itself.
            let between = kind == .comb ? exp(-spacing / reach) : 0
            // The shaders multiply hundreds of times by what they would otherwise divide by.
            let op = Op(
                a: SIMD4(toward.x, toward.y, 0, kind.rawValue),
                b: SIMD4(spacing, pull * amount / (1 + between), 1 / reach, 1 / front), c: c,
                d: SIMD4(isRake ? 1 : 0, between, 1 / spacing, end))
            var deed = Deed(op: op, began: began, takes: 0.5)
            (deed.from, deed.to, deed.isLast) = (-end, -end, false)
            deeds.append(deed)
            tools += 1
        }
        switch tool {
        case .rake(let isAcross, let spacing, let pull, let reach):
            put(isAcross, .comb, spacing, pull, reach, isRake: true)
        case .comb(let isAcross, let spacing, let pull, let reach):
            put(isAcross, .comb, spacing, pull, reach)
        case .waves(let isAcross, let spacing, let pull, let reach, let sway, let length):
            put(isAcross, .comb, spacing, pull, reach, SIMD4(sway, 2 * .pi / length, 0, 0))
        case .peacock(let isAcross, let spacing, let pull, let reach, let sway):
            for side: Float in [0, 1] {
                put(
                    isAcross, .comb, spacing, pull, reach,
                    SIMD4(sway, 2 * .pi / spacing, side * .pi, side * spacing / 2))
            }
        case .curls(let isAcross, let spacing, let turn):
            put(isAcross, .curls, spacing, turn, 1, SIMD4(1, 1, 0, 0))
        case .none: break
        }
    }

    // MARK: - Paint

    /// Lays a drop into the bath, beneath the tools that are still under way.
    private mutating func add(_ deed: Deed) {
        fresh += deed.area
        deeds.insert(deed, at: deeds.count - tools)
    }

    /// Where there is most room between the last drops, because the edges of two that open side by side run
    /// over the same places. If a comb with wide gaps is next, that is on the way of one of its tines, which
    /// makes a heart of a stone.
    private mutating func spot(_ which: Int, isStone: Bool = false) -> SIMD2<Float> {
        let pattern = Self.recipes[recipe % Self.recipes.count]
        let tines = isStone && stroke == nil ? pattern[pass % pattern.count].tines : nil
        var best = SIMD2<Float>(0, 0), most: Float = -1
        for attempt in 0..<20 {
            let a = Self.chance(event, 40 * which + 2 * attempt + 1)
            let b = Self.chance(event, 40 * which + 2 * attempt + 2)
            var at = (SIMD2(a, b) * 2 - 1) * half * 0.96
            if let tines {
                let side = tines.isAcross ? 1 : 0
                at[side] = (at[side] / tines.apart).rounded() * tines.apart
            }
            let room = recent.map { simd_distance($0, at) }.min() ?? 1
            if room > most { (best, most) = (at, room) }
        }
        recent.append(best)
        if recent.count > 9 { recent.removeFirst() }
        return best
    }

    /// The paint that a drop would lie on there, once all others have opened.
    private func ground(_ at: SIMD2<Float>) -> Paint {
        let number = Self.paint(at, deeds.dropLast(tools).map { $0.seen(at: .infinity) })
        return number == 0 ? .paper : Paint(rawValue: (number - 1) % Self.paints + 1)!
    }

    /// The number of the paint at a place, as the shaders find it, but without the flecks.
    static func paint(_ at: SIMD2<Float>, _ ops: [Op]) -> Int { landing(at, ops).paint }

    /// The same, and which op it is that has put it there.
    private static func landing(_ at: SIMD2<Float>, _ ops: [Op]) -> (paint: Int, index: Int?) {
        var p = at
        for index in ops.indices.reversed() {
            let op = ops[index]
            let d = p - SIMD2(op.a.x, op.a.y)
            switch Kind(rawValue: op.a.w)! {
            case .drop:
                let away = simd_length_squared(d), square = op.a.z * op.a.z
                guard away < square else {
                    p = SIMD2(op.a.x, op.a.y) + d * (1 - square / max(away, 1e-12)).squareRoot()
                    continue
                }
                let ring = (0..<4).firstIndex { away >= square * op.b[$0] * op.b[$0] } ?? 4
                return (Int(ring < 4 ? op.c[ring] : op.d.x), index)
            case .flecks: continue
            case .comb: p = combed(p, op)
            case .curls: p = curled(p, op)
            case .whirl: p = turned(p, SIMD2(op.a.x, op.a.y), op.b.x, op.a.z)
            }
        }
        return (0, nil)
    }

    /// `marblingPassed` and `marblingTines` in Marbling.metal.
    private static func passed(_ x: Float, _ op: Op) -> Float { simd_smoothstep(0, 1, x * op.b.w) }

    private static func tines(_ d: Float, _ op: Op) -> Float {
        let g = d * op.d.z, e = (g - (g + 0.5).rounded(.down)) * op.b.x
        let near = exp(-(e * e + 0.005 * 0.005).squareRoot() * op.b.z)
        return op.b.y * (near + op.d.y / near)
    }

    /// `marblingComb`, `marblingTurn` and `marblingCurls` in there, without what they do to a pixel.
    private static func combed(_ p: SIMD2<Float>, _ op: Op) -> SIMD2<Float> {
        let m = SIMD2(op.a.x, op.a.y), n = SIMD2(-m.y, m.x), along = simd_dot(p, m)
        var across = simd_dot(p, n) - op.c.w - op.c.x * sin(op.c.y * along + op.c.z)
        var was = along - tines(across, op) * passed(op.a.z - along, op)
        if op.d.x > 0.5 { was += tines(across + 0.5 * op.b.x, op) * passed(op.a.z + along, op) }
        across += op.c.x * sin(op.c.y * was + op.c.z) + op.c.w
        return m * was + n * across
    }

    private static func turned(
        _ p: SIMD2<Float>, _ middle: SIMD2<Float>, _ size: Float, _ angle: Float
    ) -> SIMD2<Float> {
        let d = p - middle, x = 1 - simd_length(d) / size
        guard x > 0 else { return p }
        let (c, s) = (cos(-angle * x * x), sin(-angle * x * x))
        return middle + SIMD2(c * d.x - s * d.y, s * d.x + c * d.y)
    }

    private static func curled(_ p: SIMD2<Float>, _ op: Op) -> SIMD2<Float> {
        let m = SIMD2(op.a.x, op.a.y), n = SIMD2(-m.y, m.x), cell = op.b.x
        let g = SIMD2(simd_dot(p, m), simd_dot(p, n) - op.c.w) * op.d.z
        let row = (g.x + 0.5).rounded(.down), off = simd_fract(0.5 * row)
        let middle = SIMD2(row, (g.y - off + 0.5).rounded(.down) + off) * cell
        let angle = op.b.y * passed(op.a.z - middle.x, op)
        return turned(
            p, m * middle.x + n * (middle.y + op.c.w), 0.5 * cell * op.c.x,
            op.c.y > 0.5 && off > 0.25 ? -angle : angle)
    }

    /// A drop and how it looks once it has opened: `rings` are how far from the middle each paint but the
    /// first begins.
    private func drop(
        _ at: SIMD2<Float>, _ area: Float, _ paints: [Paint], _ rings: SIMD4<Float>,
        _ opening: Opening
    ) -> Deed {
        let paints = (0..<5).map { Float(Self.number(paints[min($0, paints.count - 1)], bank)) }
        let op = Op(
            a: SIMD4(at.x, at.y, 0, Kind.drop.rawValue), b: rings,
            c: SIMD4(paints[0], paints[1], paints[2], paints[3]), d: SIMD4(paints[4], 0, 0, 0))
        var deed = Deed(op: op, began: opening.began, takes: opening.takes)
        deed.pace = opening.pace
        deed.to = area / .pi
        deed.area = area / (4 * half.x * half.y)
        deed.bank = bank
        return deed
    }

    /// When a drop falls, and how it opens.
    private struct Opening {
        var began: Double
        var takes: Double
        var pace: Pace
    }

    /// On a beat it opens at once. `slower` than that are the largest ones. Then it goes on for a beat, or
    /// for as long as the last pause between two Hits. Any longer costs: every pixel has to undo whatever
    /// moves.
    private func onBeat(_ u: Moment, _ began: Double, slower: Double = 1) -> Opening {
        let beat = Double(u.hasClock ? 60 / max(u.bpm, 1) : pauses.max() ?? 1)
        let quick = 0.45 * slower * (u.isCalm ? 2.6 : 1) / speed(u)
        // With Reduce Motion the next paint falls on the one after that.
        let takes = quick + beat * (u.isCalm ? 2 : 1)
        return Opening(began: began, takes: takes, pace: .spreading(quick / takes))
    }

    /// A line around a drop of this area, always as thin.
    private func line(_ area: Float, _ width: Float = 0.0085) -> Float {
        1 - min(width / max((area / .pi).squareRoot(), 0.01), 0.2)
    }

    /// One of the stones that a marbler would know, in paints that can be seen on what lies there: all of one
    /// paint, with a heart of paper or an eye in a ring of it, or paper itself, as ox gall makes them.
    private mutating func stone(
        _ at: SIMD2<Float>, _ area: Float, _ opening: Opening
    ) -> Deed {
        let number = stones
        stones += 1
        let ground = ground(at), rim = line(area)
        // Neighbors in time have other paints, and all of them come before any comes again. The fourth paint,
        // the strongest one, belongs to the small drops.
        let colors: [Paint] = [.deep, .gold, .cool], first = number + number / 3
        func color(_ from: Int, on ground: Paint) -> Paint {
            (0..<3).map { colors[(from + $0) % 3] }.first { $0.stands(on: ground) }!
        }
        let one = color(first, on: ground), other = color(first + 1 + number % 2, on: .paper)
        let edge: Paint = [.ink, .deep, .cool].contains(ground) && one != .gold ? .paper : .ink
        let kind = [0, 1, 3, 2, 0, 4, 1, 3, 5, 0, 2, 1][number % 12]
        if ground != .paper, kind == 3 || kind == 5 {
            return drop(
                at, area, kind == 3 ? [.ink, .paper] : [.ink, .paper, other],
                SIMD4(rim, kind == 3 ? 0 : 0.46, 0, 0), opening)
        }
        return switch kind {
        case 1: drop(at, area, [edge, one, .paper], SIMD4(rim, 0.58, 0, 0), opening)
        case 2: drop(at, area, [edge, one, .paper, other], SIMD4(rim, 0.66, 0.42, 0), opening)
        case 4: drop(at, area, [edge, one, color(first + 1, on: one)], SIMD4(rim, 0.55, 0, 0), opening)
        default: drop(at, area, [edge, one], SIMD4(rim, 0, 0, 0), opening)
        }
    }

    /// The paint of a beat, so much of the page for the usual Drop Size: large stones for the bass, and
    /// smaller ones for what lies above it, one of them in the heart of a stone.
    private mutating func fall(
        _ u: Moment, _ share: Float, most: Float, _ strength: Float, isOwn: Bool, _ began: Double
    ) {
        let page = 4 * half.x * half.y
        // A Drop Size above the usual one is for the stones. There is only so much paint for all of them.
        let bass = 0.25 + 1.15 * loud.x
        let middle = 0.42 * (0.1 + 1.4 * loud.y) / max(u.drops * u.drops, 1)
        let wants = share * u.drops * u.drops * strength * (0.45 + 0.55 * u.energy)
        let all = min(wants, most / (bass + middle)) * page
        // Where it is quiet there is one stone that is large enough to look at, and with nothing to hear at
        // all only one in a while. Specks would fill the list long before they have covered the page.
        let least = 0.022 * page * u.drops, isQuiet = all * bass < least
        if isOwn, isQuiet, made % 2 == 0 { return }
        func many(_ usual: Float, _ all: Float, _ least: Float) -> Int {
            max(min(Int((page / usual * min(u.drops, 1)).rounded()), Int((all / least).rounded())), 1)
        }
        // Where there is no beat it doesn't fall on one: it opens slowly, most of the way to the next one.
        let opening =
            isOwn
            ? Opening(began: began, takes: (isQuiet ? 2.4 : 1.2) / speed(u), pace: .soft)
            : onBeat(u, began)
        let stones = many(5, all * bass, least)
        var heart: SIMD2<Float>?
        for index in 0..<stones {
            let area = max(all * bass, least) / Float(stones) * (0.7 + 0.6 * Self.chance(event, index))
            let at = spot(index, isStone: true)
            let stone = stone(at, area, opening)
            add(stone)
            // One with three rings is full. More edges than that pass a place too often in a second.
            // And if every one had a heart the page would be full of eyes.
            if stone.op.b.z == 0, (isOwn ? made : heard) % 2 == 1 { heart = heart ?? at }
        }
        if isQuiet { return }
        let small = many(3, all * middle, 0.25 * least)
        for index in 0..<small {
            let area = all * middle / Float(small) * (0.6 + 0.8 * Self.chance(event, 30 + index))
            let at = index == 0 ? heart ?? spot(10) : spot(10 + index)
            // Always the same paint, which no stone has. So one sees at once what belongs to the middle.
            let edge: Paint = [.paper, .gold].contains(ground(at)) ? .ink : .paper
            add(drop(at, area, [edge, .warm], SIMD4(line(area), 0, 0, 0), opening))
        }
    }

    /// Rows of cells that a whisk has flecks in, and as many columns.
    static let whisk = 9

    /// Where the fleck in a cell of a whisk would lie, how large it gets and how likely it is there. The same
    /// as `marblingFleck` in Marbling.metal.
    static func fleck(_ cell: Int, _ op: Op) -> (at: SIMD2<Float>, radius: Float, chance: Float) {
        // `scramble` in Shared.h.
        let v = UInt32(cell) &+ 128 &* UInt32(op.d.z), s = v &* 747_796_405 &+ 2_891_336_453
        let w = ((s >> ((s >> 28) + 4)) ^ s) &* 277_803_737, number = (w >> 22) ^ w
        let dice = (0..<4).map { Float((number >> (8 * UInt32($0))) & 255) / 255 }
        let size = 0.34 * op.b.z * (0.25 + 0.75 * dice[3] * dice[3])
        let place = SIMD2(Float(cell % whisk), Float(cell / whisk)) - Float(whisk / 2)
        let m = (place + (SIMD2(dice[0], dice[1]) - 0.5) * (0.92 - 2 * size)) * op.b.x
        let along = SIMD2(op.c.x, op.c.y), up = SIMD2(-along.y, along.x)
        return (SIMD2(op.a.x, op.a.y) + along * m.x + up * m.y, size * op.b.x, dice[2])
    }

    /// Fine drops from a whisk, for the hi-hats. They only lie where they have room between two edges. On top
    /// of an outline they looked like pieces bitten out of it, because most of them have the color of what
    /// lies on one of its sides.
    private mutating func spatter(_ u: Moment) {
        sinceFlecks = 0
        event += 1
        let at = (SIMD2(Self.chance(event, 1), Self.chance(event, 2)) * 2 - 1) * half * 0.85
        let angle = 2 * Float.pi * Self.chance(event, 3)
        let number = Self.number(event % 3 == 0 ? .gold : .paper, bank)
        var op = Op(
            a: SIMD4(at.x, at.y, 0, Kind.flecks.rawValue),
            // How large a cell of them is, how far they go, and how large they are.
            b: SIMD4(0.115, 0.52, min((0.3 + 0.8 * loud.z) * u.drops.squareRoot(), 1), 0),
            c: SIMD4(cos(angle), sin(angle), 0, 0), d: SIMD4(Float(number), 0, Float(event % 4096), 0))
        // Which cells have one, 24 in each of these numbers, because so many bits of a Float are exact.
        var cells = SIMD4<Float>(repeating: 0)
        let ops = deeds.dropLast(tools).map { $0.seen(at: .infinity) }
        for cell in 0..<Self.whisk * Self.whisk {
            let (at, radius, chance) = Self.fleck(cell, op)
            // Most of them where the whisk was shaken, and fewer around.
            let near = max(1 - simd_distance_squared(at, SIMD2(op.a.x, op.a.y)) / (op.b.y * op.b.y), 0)
            guard chance <= 1.4 * near * near, hasRoom(at, radius + 0.009, for: number, ops) else { continue }
            cells[cell / 24] += Float(1 << (cell % 24))
        }
        guard cells != .zero else { return }
        (op.c.z, op.c.w, op.d.y, op.d.w) = (cells.x, cells.y, cells.z, cells.w)
        var deed = Deed(op: op, began: now, takes: 0.22 / speed(u))
        deed.bank = bank
        add(deed)
    }

    /// Whether all of a place this large has one paint, and another one than this.
    private func hasRoom(_ at: SIMD2<Float>, _ radius: Float, for paint: Int, _ ops: [Op]) -> Bool {
        let middle = Self.landing(at, ops)
        guard middle.paint != paint else { return false }
        return (0..<6).allSatisfy { step in
            let angle = Float(step) * .pi / 3
            return Self.landing(at + radius * SIMD2(cos(angle), sin(angle)), ops) == middle
        }
    }

    /// The window has got larger, and there is nothing yet where it wasn't before.
    private mutating func widen(_ u: Moment) {
        let isFirst = painted == .zero
        painted = simd_max(painted, half)
        if isFirst { return }
        event += 1
        for index in 0..<24 {
            let at = (SIMD2(Self.chance(event, 2 * index), Self.chance(event, 2 * index + 1)) * 2 - 1) * half
            guard ground(at) == .paper else { continue }
            var opening = onBeat(u, now)
            opening.began -= opening.takes
            add(stone(at, 0.2 + 0.2 * Self.chance(event, 50 + index), opening))
        }
    }

    // MARK: - Builds and Drops

    /// In a Build no comb comes any more. Paint falls into the same few places, ring in ring, and there is
    /// more of it with every beat.
    private mutating func pile(_ u: Moment, _ strength: Float, _ began: Double) {
        let page = 4 * half.x * half.y
        let wide = half.x >= half.y, long = max(half.x, half.y), short = min(half.x, half.y)
        // Another arrangement than the last time, and as often as it fits. Never one in the middle: that is a
        // target and no marbled paper. Between them and beside them the old paint is squeezed together.
        let fit = max(Int((long / 1.6).rounded()), 1)
        var places: [(at: SIMD2<Float>, share: Float)]
        switch builds % 3 {
        case 1:
            places = (0..<fit).flatMap { cell -> [(at: SIMD2<Float>, share: Float)] in
                let side: Float = cell % 2 == 0 ? 1 : -1
                return [(SIMD2(-0.36, 0.26 * side), 0.68), (SIMD2(0.66, -0.52 * side), 0.32)].map {
                    (SIMD2((Float(2 * cell + 1) + $0.0.x) / Float(fit) - 1, $0.0.y), $0.1)
                }
            }
        case 2:
            places = (0..<(2 * fit)).map {
                (SIMD2(Float(2 * $0 + 1) / Float(2 * fit) - 1, $0 % 2 == 0 ? 0.3 : -0.3), 0.5)
            }
        default:
            places = (0..<(2 * fit + 1)).map {
                (SIMD2(Float($0) / Float(fit) - 1, $0 % 2 == 0 ? 0.62 : -0.55) * 0.9, 0.4)
            }
        }
        let all =
            (0.035 + 0.08 * min(u.build, 1)) * page * u.drops * u.drops * strength * (0.5 + 0.6 * loud.x)
        // Fine lines on a ground, as the Japanese draw them with ink. Rings that are as wide as what lies
        // between them flash as soon as the Drop turns them. And every beat pushes every line to where the
        // next one was, so only one of the two kinds may be much lighter or darker than the ground. On paper
        // the dark one stands out twice as much as any does elsewhere, so it is that much thinner.
        //
        // Every other place has another ground, and one of the two is always paper. In a long Build they
        // cover most of the page, which used to be nearly black after one and nearly white after the next.
        let lines: [Paint: [Paint]] = [
            .cool: [.gold, .deep], .deep: [.gold, .cool], .paper: [.cool, .gold],
        ]
        let pair: [Paint] = [[.paper, .cool], [.cool, .paper], [.deep, .paper]][(builds + grounds) % 3]
        let shares = places.reduce(0) { $0 + $1.share }
        for (index, place) in places.enumerated() {
            let area = all * place.share / shares
            // Nobody's hand is as steady as that.
            let off = SIMD2(Self.chance(event, 90 + 2 * index), Self.chance(event, 91 + 2 * index)) - 0.5
            let along = place.at.x * long, across = place.at.y * short
            let middle = wide ? SIMD2(along, across) : SIMD2(across, along)
            let at = middle + off * 0.5 * (area / .pi).squareRoot()
            let ground = pair[index % 2], paint = lines[ground]![(piled + index) % 2]
            let rim = line(area, ground != .paper ? 0.013 : paint == .gold ? 0.007 : 0.005)
            add(drop(at, area, [paint, ground], SIMD4(rim, 0, 0, 0), onBeat(u, began)))
        }
        piled += 1
    }

    /// Everything at once: new paints, a lot of them, and one stroke through the whole picture that takes two
    /// bars.
    private mutating func drop(_ u: Moment) {
        finish()
        change()
        event += 1
        isPiling = false
        // Where the Hits lead it is less sure, and a smaller one.
        let steps = (u.hasClock ? max(u.beatsPerBar, 1) : 4) * (u.isRise ? 1 : 2)
        stroke = (0, steps)
        sinceStrike = 0
        // On a first play it is known a moment later.
        let late = u.isRise ? 0 : min(u.sinceDrop * 60 / max(u.bpm, 1), u.dt)
        let began = now - Double(late)
        fell = began
        let page = 4 * half.x * half.y, size = min(u.drops, 1)
        let stones = max(Int((page / 1.1).rounded()), 3)
        for index in 0..<stones {
            let area =
                (u.isRise ? 0.22 : 0.36) * page * size * size / Float(stones)
                * (0.5 + Self.chance(event, 60 + index))
            // All of them at once, and each squeezes what lies between it and the next.
            add(stone(spot(20 + index), area, onBeat(u, began, slower: 1.4)))
        }
        drops = drops == 0 ? 1 + pick(u.bar, 23, of: 4) : drops + 1
        sweep(u, began)
    }

    /// The next beat of the stroke.
    private mutating func sweep(_ u: Moment, _ began: Double) {
        guard let (step, steps) = stroke else { return }
        let kind = Stroke.allCases[(drops - 1) % Stroke.allCases.count]
        // Without combs a Drop is nothing but paint.
        let amount = (u.isCalm ? 0.4 : 1) * min(u.comb, 1)
        // The next four go the other way.
        let isBack = (drops - 1) / Stroke.allCases.count % 2 == 1
        switch kind {
        case .whirl, .whirls:
            // In a fast song as far in a second as in a slow one.
            let turned = amount * min(100 / max(u.bpm, 1), 1)
            let long = max(half.x, half.y), isWide = half.x >= half.y
            let count =
                kind == .whirl ? max(Int((long / 1.7).rounded()), 1) : max(Int((long / 0.8).rounded()), 2)
            let reach = (kind == .whirl ? 1.25 : 1.1) * simd_length(SIMD2(long / Float(count), 1))
            for index in 0..<count {
                let along = (Float(2 * index + 1) / Float(count) - 1) * long
                let turn: Float = (index % 2 == 0) == isBack ? 1 : -1
                let op = Op(
                    a: SIMD4(isWide ? along : 0, isWide ? 0 : along, 0, Kind.whirl.rawValue),
                    b: SIMD4(reach, 0, 0, 0))
                var deed = Deed(op: op, began: began, takes: (u.isCalm ? 1.1 : 0.6) / speed(u))
                deed.to = turn * turned * (kind == .whirl ? 0.44 : 0.62) * exp(-0.08 * Float(step))
                add(deed)
            }
        case .feathers, .waves:
            if step == 0 {
                // Feathers across and waves down, and the other way around.
                let isAcross = (kind == .feathers) != isBack
                combing = (0, steps)
                take(
                    kind == .feathers
                        ? .rake(isAcross: isAcross, spacing: 1.0, pull: 0.72 * amount, reach: 0.24)
                        : .waves(
                            isAcross: isAcross, spacing: 0.8, pull: 0.58 * amount, reach: 0.20, sway: 0.24,
                            length: 1.6),
                    amount: 1, front: 1.3, began)
            }
            pull(u, rush: 1.1, began)
        }
        if step + 1 < steps {
            stroke = (step + 1, steps)
        } else {
            // A new pattern begins with the next bar.
            (stroke, pass, fresh) = (nil, 0, max(fresh, 0.3))
        }
    }

    // MARK: - The sheet

    /// Whether another sheet is due, with everything on it that has come to rest since the last one.
    mutating func beginSheet() -> Bool {
        guard inNext == nil else { return false }
        let resting = deeds.prefix { $0.isAtRest(now) }.count
        guard resting > inSheet || isNew else { return false }
        isNew = false
        inNext = resting
        forget(resting)
        return true
    }

    /// What is on the sheet that is being drawn. Whatever has been forgotten stays on the list of all others
    /// for as long as the old sheet is there, because the picture asks both.
    var sheetOps: [Op] { deeds.prefix(inNext ?? 0).filter { !$0.isForgotten }.map { $0.seen(at: now) } }

    /// Gives up the sheet that is being drawn, and has the next one begin at once.
    mutating func abandonSheet() {
        (inNext, isNew) = (nil, true)
    }

    mutating func endSheet() {
        guard let inNext else { return }
        inSheet = inNext - deeds.prefix(inNext).count { $0.isForgotten }
        self.inNext = nil
        deeds.removeAll { $0.isForgotten }
    }

    /// Looks at so many other places than the last time, and says which deed is there.
    private mutating func seen(_ places: Int) -> [Int] {
        let ops = ops, from = look
        look += places
        return (from + 1...look).compactMap { number in
            // A little beyond the page as well, because combs pull that in.
            let at = (SIMD2(Self.halton(number, 2), Self.halton(number, 3)) * 2 - 1) * (half + 0.15)
            return Self.landing(at, ops).index
        }
    }

    /// Finds out what is hidden by newer paint, among those that the next sheet would have on it.
    private mutating func forget(_ resting: Int) {
        for index in deeds.indices { deeds[index].unseen += 1 }
        for index in seen(Self.looks) { deeds[index].unseen = 0 }
        var above: Float = 0, isOldest = [Bool](repeating: false, count: deeds.count)
        for index in deeds.indices.reversed() {
            above += deeds[index].area
            isOldest[index] = above > Self.hides
        }
        // Whatever has pushed or pulled something that can still be seen has to stay.
        for index in 0..<resting {
            guard isOldest[index] && deeds[index].unseen > Self.mostUnseen || deeds.count - index > Self.most
            else { break }
            deeds[index].isForgotten = true
        }
        // Flecks haven't, so any of them can go.
        var flecks = 0
        for index in (0..<resting).reversed() where deeds[index].kind == .flecks {
            flecks += 1
            if isOldest[index] || flecks > Self.mostFlecks { deeds[index].isForgotten = true }
        }
    }

    /// Places that fill a page evenly, however many of them there are (J. H. Halton, 1960).
    private static func halton(_ index: Int, _ base: Int) -> Float {
        var (rest, share, sum) = (index, Float(1), Float(0))
        while rest > 0 {
            share /= Float(base)
            sum += share * Float(rest % base)
            rest /= base
        }
        return sum
    }

    // MARK: - The first sheet

    /// Marbles for seven bars that nobody has heard, so that the first frame has a finished sheet.
    mutating func rehearse(_ resolution: SIMD2<Float>) {
        var u = Moment()
        u.resolution = resolution
        u.dt = 0.1
        for step in 0..<(28 * 5 + 5) {
            u.beats = Double(step) / 5
            u.isBeat = step % 5 == 0 && u.beats < 28
            u.beat = u.isBeat ? 1 : 0
            u.beatInBar = Int(u.beats) % 4
            u.isHat = step % 5 == 3
            advance(u)
        }
        (section, beatsBefore, turned) = (nil, nil, now)
    }
}
