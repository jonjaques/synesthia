import Foundation
import simd

/// The desk that runs the show: which way every laser points, what it draws and how bright it is, and everything else
/// of Laser Show that has a memory. The rest is in LaserShow.metal, which works out every pixel anew.
///
/// A real show laser is one beam and two small mirrors that turn it, one sideways and one up and down. So a head here
/// has an aim and a figure that it scans around it, a line or a circle. The beams are places on that figure, and a
/// sheet of light is all of it.
///
/// It takes the uniforms, the bands, the Palette and what `frame.music` says about the time, and reads no clock.
nonisolated struct LaserDesk {
    /// One laser, as the shaders get to know it. Mirrored by `LaserHead` in LaserShow.metal.
    struct Head: Equatable {
        /// Where it hangs or stands, in meters. The camera is at 0, and z runs toward the stage.
        var place = SIMD3<Float>(repeating: 0)
        var aim = SIMD3<Float>(0, 0, -1)
        /// The way that it scans a line, at right angles to `aim`.
        var across = SIMD3<Float>(1, 0, 0)
        var color = SIMD3<Float>(repeating: 0)
        /// The light that its beams and its sheet leave in the fog. It is large, so it follows them within a quarter of a
        /// second. A room that turns from blue to red in a single frame is a flash, also to macOS's detector.
        var air = SIMD3<Float>(repeating: 0)
        /// Half of the angle between the ends of its line, or that between a circle and its middle.
        var spread: Float = 0
        /// 0 for a line and 1 for a circle.
        var round: Float = 0
        /// How far every other beam is off the line.
        var wave: Float = 0
        /// How far the beams have moved along the figure, 1 for all of it.
        var turn: Float = 0
        var beams: Float = 0
        var beamLight: Float = 0
        var sheetLight: Float = 0
        /// The parts of the spectrum that its first and its last beam follow.
        var low: Float = 0
        var high: Float = 0
        /// How far its beams have come since it was switched on, in meters.
        var reach: Float = 0
        /// 1 for the ones above the stage.
        var isUpper: Float = 0
        /// Tells it from the others.
        var number: Float = 0
        /// How much light there is around it and in its sheet, by its part of the spectrum. It is slower than the
        /// beams, because it is large.
        var glow: Float = 1
    }

    /// What all of them share. Mirrored by `LaserFrame` in LaserShow.metal.
    struct Frame: Equatable {
        /// The two colors of this Section.
        var first = SIMD3<Float>(repeating: 0)
        var second = SIMD3<Float>(repeating: 0)
        /// The same two for the faint light in all of the room, which takes a moment to get there.
        var airFirst = SIMD3<Float>(repeating: 0)
        var airSecond = SIMD3<Float>(repeating: 0)
        /// Where the fog has drifted to, in turns of its texture, for its large and its small eddies.
        var drift = SIMD3<Float>(repeating: 0)
        var driftFine = SIMD3<Float>(repeating: 0)
        /// Half the width of the stage and of the room, and the LEDs of the wall.
        var stage: Float = 0
        var room: Float = 0
        var ledsAcross: Float = 0
        var ledsUp: Float = 0
        /// The camera.
        var lens: Float = LaserDesk.lens
        var horizon: Float = LaserDesk.horizon
        var height: Float = LaserDesk.height
        var aside: Float = 0
        /// Where the light that a beat has sent along the beams is, in meters from the lasers, and how much of it.
        var shot: Float = 0
        var shotLight: Float = 0
        /// How much light the fog throws about: the middle, slowly, and less of it with little going on.
        var haze: Float = 0
        /// Which clip runs on the wall, how bright it is, and how far a Build has closed it.
        var clip: Float = 0
        var wall: Float = 0
        var closed: Float = 0
        /// Seconds since the beat, and how much the crowd makes of it.
        var beatAge: Float = 100
        var groove: Float = 0
        /// Beats that never stand still, for whatever sways or sets out on one. Each begins at a whole number.
        var sway: Float = 0
        /// How many arms are up, and how much of the crowd jumps.
        var hype: Float = 0
        var jump: Float = 0
        /// Seconds since the jets of fog went off, how strong they were, and which of them did.
        var blast: Float = 100
        var blastLight: Float = 0
        var blastNumber: Float = 0
        var now: Float = 0
        /// All the light there is: it goes away for the last beat before a Drop.
        var light: Float = 1
        /// Who sits on somebody's shoulders, another few in every Section, and how far up they are.
        var riders: Float = 0
        var riding: Float = 1
        /// 1 when there has been nothing to hear for a while.
        var idle: Float = 0
    }

    static let lens: Float = 1.5
    static let horizon: Float = -0.58
    static let height: Float = 2.02
    /// How far the camera goes to either side.
    static let swing: Float = 0.34
    // The same as the constants of these names in LaserShow.metal. A test compares them.
    static let wallAt: Float = 9.2
    static let wallTall: Float = 4
    static let beamsEach = 16
    /// Those and the two edges of its sheet.
    static let stripsEach = 18
    static let beamTurns = 64
    static let sheetTurns = 48

    /// What a head is told to do. All angles are in radians.
    struct Pose: Equatable {
        /// 0 is toward the crowd and positive to the right.
        var yaw: Float = 0
        /// Above the horizontal.
        var lift: Float = 0
        /// Of the line it scans: 0 lies flat.
        var roll: Float = 0
        /// How far the aim is off to one side along that line.
        var lean: Float = 0
        var spread: Float = 0
        var round: Float = 0
        var wave: Float = 0
        var turn: Float = 0
        /// Of its beams, how many are on, 0 to 1. Nothing goes from one number to another through those in between,
        /// so this isn't mixed (see `State.beams`). And how bright those and the sheet between them are.
        var beams: Float = 1
        var beamLight: Float = 1
        var sheetLight: Float = 0

        /// Toward a point.
        mutating func look(from place: SIMD3<Float>, at point: SIMD3<Float>) {
            let way = simd_normalize(point - place)
            yaw = atan2(way.x, -way.z)
            lift = asin(way.y)
        }

        func mixed(with other: Pose, _ share: Float) -> Pose {
            func mix(_ path: KeyPath<Pose, Float>) -> Float {
                self[keyPath: path] + (other[keyPath: path] - self[keyPath: path]) * share
            }
            return Pose(
                yaw: mix(\.yaw), lift: mix(\.lift), roll: mix(\.roll), lean: mix(\.lean),
                spread: mix(\.spread), round: mix(\.round), wave: mix(\.wave), turn: mix(\.turn),
                beams: other.beams, beamLight: mix(\.beamLight), sheetLight: mix(\.sheetLight))
        }

        /// The aim and the way of the line, both of length 1 and at right angles.
        var axes: (aim: SIMD3<Float>, across: SIMD3<Float>) {
            let ahead = SIMD3(sin(yaw) * cos(lift), sin(lift), -cos(yaw) * cos(lift))
            let right = SIMD3(cos(yaw), 0, sin(yaw))
            let up = simd_cross(ahead, right) * -1
            let line = cos(roll) * right + sin(roll) * up
            return (cos(lean) * ahead + sin(lean) * line, cos(lean) * line - sin(lean) * ahead)
        }
    }

    enum Cue: Int, CaseIterable {
        /// Fans from above and from below that cross.
        case lattice
        /// Sheets of light over the heads of the crowd.
        case sky
        /// A cone that the camera is inside of.
        case tunnel
        /// All of them meet in one point.
        case point
        /// Sheets that stand upright, one next to the other.
        case blades
        /// Fans toward the crowd, every other beam higher.
        case zigzag
        /// Beams that stand like the bars of a cage.
        case cage
    }

    private typealias Pair = (first: SIMD3<Float>, second: SIMD3<Float>)

    private struct State {
        var pose = Pose()
        var target = Pose()
        /// How many beams it has, and whether they have the first of the two colors. Neither can glide: halfway between
        /// four beams and seven nothing is where it belongs. So they change with a cut, or in the dark.
        var beams: Float = 1
        var isFirst = true
        var shows: Float = 1
        /// The color that it shows. With a cut or out of the dark it has the Section's at once. Everything else that
        /// changes that, such as another cover, it follows.
        var color: SIMD3<Float>?
        /// It goes out where it is and comes back with the rest of the new cue, which is how a Drop looks with Reduce
        /// Motion.
        var leaves = false
        /// `Head.air`, before the lights go out for a Drop.
        var air: SIMD3<Float>?
    }

    private var states: [State] = []
    /// The two colors that are showing, and those of the faint light in the room.
    private var colors: Pair?
    private var air: Pair?
    private var cue = Cue.lattice
    private var bar: Float?
    /// The Section that the show is in. It is the song's as of the last cut.
    private var section: Float?
    /// The Section that those on somebody's shoulders belong to, and how far up they are. People can't cut, so they get
    /// down first.
    private var riders: (section: Float, height: Float)?
    private var step = 0
    /// Beats, for what a Build does on each of them.
    private var hops = 0
    private var direction: Float = 1
    private var reach: Float = 100
    /// How large the show is, by how much is going on.
    private var level: Float = 0.5
    private var sinceCut: Float = 100
    private var sinceStep: Float = 100
    private var sinceBeat: Float = 100
    private var strength: Float = 0
    private var bands = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    private var middle: Float = 0
    private var haze: Float = 0
    /// `level` as what is large follows it: 0 in a quiet part and 1 in a loud one.
    private var loud: Float = 0.5
    /// Of those above, and of those below.
    private var glow = SIMD2<Float>(repeating: 0)
    private var hype: Float = 0.2
    private var groove: Float = 0
    private var jump: Float = 0
    /// 1 when there has been nothing to hear for a while. The rig stands there with its lights on.
    private var idle: Float = 0
    private var sway: Float = 0
    /// How far `frame.music.beats` is from the beat, because it began to count whenever the canvas came up: what `sway`
    /// makes up for, and what it was on the last beat.
    private var (offBeat, wantedOff) = (0.0, 0.0)
    private var beats: Double?
    private var light: Float = 1
    private var closed: Float = 0
    private var drift = SIMD3<Double>(0.3, 0.1, 0.7)
    private var driftFine = SIMD3<Double>(0.1, 0.6, 0.2)
    private var sinceDrop = Float(SongMoment.farAway)
    private var rise = Rise()
    /// Beats since the last Drop, or since what `Rise` takes for one.
    private var sinceBlast = Float(SongMoment.farAway)
    /// How many there were. It begins somewhere else each time, or the first Drop after the visualizer comes on would
    /// always look the same.
    private var blasts = 0
    private var blast: Float = 100
    private var blastLight: Float = 0
    /// What is on the wall, and how much of it one sees while it changes without a cut.
    private var clip = 0
    private var clipShows: Float = 1
    /// The size of the picture as of the last cut. The Render Scale can change twice a second when the GPU is busy, and
    /// every fan and the grid of the LEDs would change with it.
    private var size = SIMD2<Float>(repeating: 0)
    private var sinceSize: Float = 0

    /// The bands as the beams and the wall follow them. Like an `Afterglow`, but a beam is thin and may be quicker.
    /// When there is nothing to hear, a slow wave goes through them. `laserPast` has the same for what is over.
    var heard: [Float] {
        guard idle > 0.001 else { return bands }
        return bands.indices.map { index in
            let wave = 0.5 + 0.5 * sin(Float(index) * .pi / 16 - sway * .pi / 8)
            return max(bands[index], idle * (0.10 + 0.40 * wave))
        }
    }

    // MARK: - The rig

    /// How many hang above the stage and how many stand on it.
    static func count(aspect: Float) -> (upper: Int, lower: Int) {
        aspect < 1.25 ? (3, 2) : aspect < 2.3 ? (5, 4) : (7, 6)
    }

    /// How many jets of fog there are at the edge of the stage. Six in a square are so close that they are one white wall.
    static func jets(aspect: Float) -> Int { aspect < 1.25 ? 4 : aspect < 2.3 ? 6 : 8 }

    /// Half the width of the stage. It is as wide as the window wants it.
    static func stage(aspect: Float) -> Float { 5.8 * min(max(aspect / 1.6, 0.66), 2.2) }

    /// Where head `index` of `count` is from the middle, -1 to 1.
    static func side(_ index: Int, of count: Int) -> Float {
        count < 2 ? 0 : 2 * Float(index) / Float(count - 1) - 1
    }

    static func place(isUpper: Bool, side: Float, stage: Float) -> SIMD3<Float> {
        isUpper
            ? SIMD3(side * 0.93 * stage, 6.30, 7.9)
            : SIMD3(side * 0.97 * stage, 2.25, 6.6)
    }

    // MARK: - The cues

    /// What head does in a cue at a step of it. `walk` is how far the steps have gone, about -1.5 to 1.5.
    static func pose(
        _ cue: Cue, isUpper: Bool, side: Float, index: Int, place: SIMD3<Float>, stage: Float, walk: Float,
        step: Int
    ) -> Pose {
        var pose = Pose()
        let odd: Float = index.isMultiple(of: 2) ? 1 : -1
        let flip: Float = step.isMultiple(of: 2) ? 1 : -1
        switch cue {
        case .lattice:
            pose.lift = isUpper ? -1.12 : 1.22
            pose.lean = isUpper ? 0.30 * side + 0.17 * walk : -0.42 * side - 0.17 * walk
            pose.spread = isUpper ? 0.50 : 0.46
        case .sky:
            if isUpper {
                // Two or three beams each, far apart, or there would be nothing to see it by.
                pose.yaw = 0.30 * side
                pose.lift = -0.75
                pose.lean = 0.12 * walk * odd
                pose.spread = 0.30
                pose.beams = 0.3
                pose.beamLight = 0.8
            } else {
                // Just above the camera, so one looks along the lower side of it.
                pose.yaw = 0.24 * side
                pose.lift = 0.115 + 0.018 * walk
                pose.roll = -0.10 * side + 0.045 * flip
                pose.spread = 0.70
                pose.beams = 0.4
                pose.beamLight = 0.7
                pose.sheetLight = 1
            }
        case .tunnel:
            if isUpper && side == 0 {
                pose.look(from: place, at: SIMD3(0, 3.1, 0))
                pose.round = 1
                pose.spread = 0.40
                pose.turn = Float(step) / 24
                pose.sheetLight = 1
                pose.beamLight = 0.9
            } else {
                pose.lift = isUpper ? -0.35 : 1.0
                pose.yaw = isUpper ? 0.5 * side : 0
                pose.lean = isUpper ? 0 : 0.62 * side + 0.12 * walk * (side < 0 ? -1 : 1)
                pose.roll = isUpper ? 0.5 * .pi + 0.2 * walk * (side < 0 ? -1 : 1) : 0
                pose.spread = 0.20
                pose.beams = 0.6
                pose.beamLight = 0.8
            }
        case .point:
            let turn = Float(step) * 0.25 * 2 * .pi
            let point = SIMD3(sin(turn) * 0.42 * stage, 4.5 + 0.9 * cos(turn), 4.4)
            pose.look(from: place, at: point)
            pose.spread = isUpper ? 0.10 : 0.07
            pose.beams = 0.55
            pose.beamLight = 1.1
        case .blades:
            if isUpper {
                pose.yaw = 0.30 * side + 0.09 * walk
                pose.lift = -0.42
                pose.roll = 0.5 * .pi + 0.42 * side
                pose.spread = 0.50
                pose.beams = 0.45
                pose.beamLight = 0.8
                // One right above the camera would be seen from its edge.
                pose.sheetLight = side == 0 ? 0 : 0.85
            } else {
                pose.lift = 1.15
                pose.lean = 0.55 * side - 0.12 * walk
                pose.spread = 0.16
                pose.beams = 0.5
            }
        case .zigzag:
            if isUpper {
                pose.yaw = 0.32 * side
                pose.lift = -0.34
                pose.spread = 0.78
                pose.wave = 0.15 * flip * odd
                pose.beamLight = 0.95
            } else {
                pose.lift = 1.3
                pose.lean = 0.30 * walk * odd
                pose.spread = 0.30
                pose.beams = 0.6
            }
        case .cage:
            pose.lift = isUpper ? -1.38 : 1.40
            pose.lean = 0.13 * walk * (isUpper ? 1 : -1) * odd
            pose.spread = isUpper ? 0.20 : 0.26
            pose.beams = 0.7
        }
        return pose
    }

    /// Where a head goes while a Build closes. They come together in another way each time, and hop on every beat, less
    /// far the closer the Drop is.
    static func closing(
        _ number: Int, isUpper: Bool, side: Float, place: SIMD3<Float>, stage: Float, hop: Int, closed: Float
    ) -> Pose {
        var pose = Pose()
        let far = 1 - 0.55 * closed
        let turn = Float(hop % 4) * 0.5 * .pi
        switch number % 3 {
        case 0:
            // All of them cross in one place, which goes around in a square.
            let point = SIMD3(0.40 * stage * far * cos(turn + 0.6), 4.9 + 1.2 * far * sin(turn + 0.6), 5.2)
            pose.look(from: place, at: point)
        case 1:
            // Columns that lean over, those from above against those from below.
            pose.lift = isUpper ? -1.45 : 1.45
            pose.lean = (hop.isMultiple(of: 2) ? 0.42 : -0.42) * far * (isUpper ? 1 : -1)
        default:
            // Over the heads, from one side to the other.
            let way: Float = hop.isMultiple(of: 2) ? 1 : -1
            pose.look(
                from: place, at: SIMD3(way * 0.34 * stage * far, 4.3 + 0.5 * far * sin(turn + 0.8), 0.9))
        }
        pose.spread = 0.025
        pose.beamLight = 0.9
        return pose
    }

    /// Four cues, one after another, for as long as a Section lasts. The number of lists has no divisor in common with
    /// that of the colors or of the clips, so it takes 60 Sections until all three come together again.
    static func cues(section: Int, isLoud: Bool) -> [Cue] {
        let quiet: [[Cue]] = [
            [.point, .sky, .cage, .sky], [.cage, .point, .sky, .lattice], [.sky, .cage, .point, .cage],
        ]
        let loud: [[Cue]] = [
            [.lattice, .sky, .zigzag, .blades], [.tunnel, .zigzag, .lattice, .point],
            [.blades, .cage, .tunnel, .sky],
        ]
        let list = isLoud ? loud : quiet
        return list[((section % list.count) + list.count) % list.count]
    }

    /// What a Drop opens with, another one than the last.
    static func opening(_ blast: Int) -> Cue { [.sky, .tunnel, .zigzag, .lattice, .blades][blast % 5] }

    static let clips = 4

    // MARK: - Colors

    /// The two colors of a Section, for beams. Each is brought to about the same light: a green has four times as much
    /// as a violet that looks as strong.
    static func colors(section: Int, _ u: VizUniforms, _ palette: PaletteWave) -> (SIMD3<Float>, SIMD3<Float>)
    {
        let number = ((section % 5) + 5) % 5
        // No two that are opposite: where their light meets in the fog, those are gray.
        let own: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0.04, 0.70, 1.00), SIMD3(1.00, 0.07, 0.68)),
            (SIMD3(0.10, 1.00, 0.26), SIMD3(0.05, 0.42, 1.00)),
            (SIMD3(1.00, 0.32, 0.03), SIMD3(1.00, 0.06, 0.48)),
            (SIMD3(0.46, 0.14, 1.00), SIMD3(0.05, 1.00, 0.72)),
            (SIMD3(0.55, 0.82, 1.00), SIMD3(0.30, 0.16, 1.00)),
        ]
        guard Int(u.palette + 0.5) != Palettes.own else {
            return (even(own[number].0), even(own[number].1))
        }
        let at = 0.07 + 0.41 * Float(number), first = palette.color(at)
        // As far away in the Palette as it can be without being the opposite.
        var (second, least) = (first, Float.infinity)
        for step in [Float(0.34), 0.28, 0.22, 0.16, 0.10, -0.10, -0.16, -0.22, -0.28, 0.42, -0.42, 0.50] {
            let color = palette.color(at + step), apart = hueApart(first, color)
            if (55...115).contains(apart) { return (even(first), even(color)) }
            // Too close is not as bad as too far.
            let off = apart < 85 ? 85 - apart : 2 * (apart - 85)
            if off < least { (second, least) = (color, off) }
        }
        return (even(first), even(second))
    }

    /// How far apart two colors are on the wheel, in degrees. Where one of them is gray, it is what fits best.
    static func hueApart(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        func onWheel(_ c: SIMD3<Float>) -> SIMD2<Float> {
            SIMD2(c.x - 0.5 * (c.y + c.z), 0.5 * Float(3).squareRoot() * (c.y - c.z))
        }
        let (p, q) = (onWheel(a), onWheel(b))
        let size = simd_length(p) * simd_length(q)
        guard size > 1e-4 else { return 85 }
        return acos(min(max(simd_dot(p, q) / size, -1), 1)) * 180 / .pi
    }

    static let luminance = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    private static func even(_ color: SIMD3<Float>) -> SIMD3<Float> {
        var c = simd_max(color, SIMD3(repeating: 0))
        // The light of a laser is purer than what is printed on a cover.
        c -= 0.5 * c.min()
        c /= max(c.max(), 0.05)
        let light = simd_dot(c, luminance)
        c *= min(max((0.34 / max(light, 0.02)).squareRoot(), 0.62), 1.3)
        // A deep blue has so little light that one can't see it as a beam, however strong it is. Some white helps.
        let (now, least) = (simd_dot(c, luminance), Float(0.20))
        return now < least ? c + (least - now) : c
    }

    // MARK: - A frame

    /// `heard` are the 64 bands, and `now` and `beats` those of `frame.music`. Those go on between two Hits, which the
    /// Count doesn't, so what sways and what travels goes by them.
    mutating func advance(
        _ u: VizUniforms, _ heard: [Float], _ palette: PaletteWave, now: Float, beats: Double
    ) -> (frame: Frame, heads: [Head]) {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        frame.now = now
        frame.stage = Self.stage(aspect: aspect)
        frame.room = frame.stage + 3.6

        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        // Where only the Hits lead nobody knows of a Drop, but one hears the bass come back.
        let isRise = rise.comes(u, dt) && u.clockConfidence == 0 && !isDrop
        sinceBlast = isDrop || isRise ? 0 : min(sinceBlast + dt * u.bpm / 60, Float(SongMoment.farAway))
        if states.isEmpty { blasts = max(Int(u.bar) + 3 * Int(u.section), 0) }
        if isDrop || isRise {
            (blast, blastLight) = (0, isCalm ? 0.6 : isDrop ? 1 : 0.75)
            blasts += 1
        }

        listen(u, heard, dt)
        (sinceBeat, sinceStep) = (sinceBeat + dt, sinceStep + dt)
        (sinceCut, sinceSize) = (sinceCut + dt, sinceSize + dt)
        if u.beatHit > 0.5 { (sinceBeat, strength, hops) = (0, u.beat, hops + 1) }
        // A Build closes a notch on every beat, and lets go by itself if it comes to nothing. On a first play it gets
        // to a half at the most, and by then most of it has happened.
        let wanted = 0.8 * simd_smoothstep(0.05, 0.50, u.build) + 0.2 * simd_smoothstep(0.50, 1, u.build)
        // `build` takes a moment to go down after a Drop, and a beat in that moment must not close it again.
        if u.beatHit > 0.5 && blast > 0.5 || wanted < closed {
            closed += (wanted - closed) * (wanted < closed ? 1 - exp(-dt / 0.1) : 1)
        }
        // What was left of the wall. It comes back from there.
        let open = 1 - closed
        if isDrop { closed = 0 }

        let isCut = run(u, dt, aspect: aspect, isBlast: isDrop || isRise, isCalm: isCalm)
        if isDrop { clipShows = min(clipShows, open) }

        // The fog drifts, and every beat pushes it.
        let push = Double(dt) * Double(u.speed) * (0.35 + 0.35 * Double(u.energy) + 2.6 * Double(u.beat))
        drift = Self.wrapped(drift + SIMD3(0.018, 0.006, -0.030) * push)
        driftFine = Self.wrapped(driftFine + SIMD3(0.040, -0.052, -0.055) * push)
        frame.drift = SIMD3<Float>(drift)
        frame.driftFine = SIMD3<Float>(driftFine)

        // For the last beat before a Drop that is known, the lights are out.
        let isHeld = u.toDrop < 1 && u.build > 0.3
        // The beams are back in the first frame of the Drop, and the light around them comes up from where it was.
        if isDrop { for index in states.indices { states[index].air? *= light } }
        light += ((isHeld ? 0.10 : 1) - light) * (1 - exp(-dt / (isDrop ? 0.001 : isHeld ? 0.05 : 0.03)))
        frame.light = light

        paint(u, palette, &frame, dt, atOnce: isCut || isDrop || isRise)
        frame.shot = sinceBeat * 46 * (0.75 + 0.25 * min(u.speed, 1.6))
        // There are fewer places for it to go in narrow bundles, so it can stay. After a cut the beams that shoot out are
        // the beat, and it comes up behind them. With both at once, and more lasers than before, that was a flash.
        frame.shotLight = strength * (1 - 0.45 * closed) * min(sinceCut / 0.1, 1)
        frame.closed = closed
        // On a Drop the beams are there at once, and the light in the air comes up after them. All of it in the first
        // frames after a dark Build is a flash, also to macOS's detector: it said 20 of 100 in Violet with a high
        // Sensitivity.
        let opens = blast < 1.5
        follow(&loud, max(simd_smoothstep(0.42, 0.66, level), 0.8 * idle), up: 0.22, down: 0.6, dt)
        follow(&haze, (0.42 + 0.80 * middle) * (0.50 + 0.50 * loud), up: opens ? 0.30 : 0.02, down: 0.05, dt)
        frame.haze = haze
        frame.wall = (0.45 + 0.55 * loud) * clipShows
        frame.clip = Float(clip)
        let tall = Self.wallTall * Self.lens / Self.wallAt * size.y * 0.5
        frame.ledsUp = min(max((tall / 6.5).rounded(), 12), 56)
        frame.ledsAcross = 2 * (frame.ledsUp * frame.stage / Self.wallTall).rounded()

        crowd(u, dt, &frame, isCalm: isCalm)
        blast = min(blast + dt, 100)
        (frame.blast, frame.blastLight, frame.blastNumber) = (blast, blastLight, Float(blasts % 3))

        sway = Float(onTheBeat(beats, u, dt).truncatingRemainder(dividingBy: 4096))
        (frame.sway, frame.idle) = (sway, idle)
        // The camera goes from one side to the other in eight bars, too slowly to be noticed.
        if !isCalm { frame.aside = Self.swing * Float(sin(beats * .pi / 32)) }
        let slowly = 1 - exp(-dt / 0.25)
        var both = air ?? (frame.first, frame.second)
        both.first += (frame.first - both.first) * slowly
        both.second += (frame.second - both.second) * slowly
        air = both
        (frame.airFirst, frame.airSecond) = both
        var heads = heads(u, frame, aspect: aspect)
        for index in heads.indices {
            let wanted = heads[index].color * (heads[index].beamLight + 0.8 * heads[index].sheetLight)
            let air = states[index].air ?? wanted
            let next = air + (wanted - air) * slowly
            states[index].air = next
            heads[index].air = next * light
            heads[index].beamLight *= light
            heads[index].sheetLight *= light
        }
        return (frame, heads)
    }

    /// `beats` without what it is off, so that it is a whole number on every beat.
    private mutating func onTheBeat(_ beats: Double, _ u: VizUniforms, _ dt: Float) -> Double {
        // Between two Hits the Count waits for the next one, so there only the Hits themselves count.
        let isKnown = u.clockConfidence > 0
        let off = isKnown || u.beatHit > 0.5 ? beats - (isKnown ? Double(u.beatPhase) : 0) : nil
        defer { self.beats = beats }
        guard let last = self.beats else {
            // The first frame has nothing to glide from.
            offBeat = off.map { $0 - $0.rounded(.up) } ?? 0
            wantedOff = off ?? 0
            return beats - offBeat
        }
        wantedOff = off ?? wantedOff
        let step = wantedOff - offBeat
        // The nearer way around, and at half the pace of the music at the most, or things on the wall would go
        // backward.
        let (glide, most) = ((step - step.rounded()) * (1 - exp(-Double(dt) / 0.4)), 0.5 * (beats - last))
        offBeat += min(max(glide, -most), most)
        return beats - offBeat
    }

    /// The parts of the spectrum that the ones above and the ones below follow. The FFT has few bins in the bass, so
    /// the bands up to 240 Hz end at 0.14.
    static let treble: ClosedRange<Float> = 0.66...0.97
    static let bass: ClosedRange<Float> = 0...0.13

    private func mean(_ part: ClosedRange<Float>) -> Float {
        let range = Int(part.lowerBound * 63)...Int(part.upperBound * 63)
        return bands[range].reduce(0, +) / Float(range.count)
    }

    private mutating func listen(_ u: VizUniforms, _ heard: [Float], _ dt: Float) {
        let gain = u.sensitivity
        func lifted(_ value: Float) -> Float {
            let v = min(max(value, 0), 1)
            return gain <= 1 ? v * gain : 1 - pow(1 - v, gain)
        }
        for index in bands.indices where heard.indices.contains(index) {
            follow(&bands[index], lifted(heard[index]), up: 0.02, down: 0.22, dt)
        }
        follow(&idle, u.level < 0.02 ? 1 : 0, up: 1.2, down: 0.15, dt)
        follow(&middle, lifted(u.mid), up: 0.06, down: 0.5, dt)
        follow(&glow.x, mean(Self.treble), up: 0.05, down: 0.35, dt)
        follow(&glow.y, mean(Self.bass), up: 0.05, down: 0.35, dt)
    }

    /// Moves the lasers: on a beat by a step, on a bar line to the next cue. Returns whether it cut to that.
    private mutating func run(
        _ u: VizUniforms, _ dt: Float, aspect: Float, isBlast: Bool, isCalm: Bool
    ) -> Bool {
        let count = Self.count(aspect: aspect)
        let all = count.upper + count.lower
        let isNew = states.count != all
        if isNew { states = Array(repeating: State(), count: all) }

        let isBeat = u.beatHit > 0.5
        // Nobody knows when the next beat comes, or there is none. The show goes on, only slowly.
        let isAlone = sinceBeat > 1.1 && sinceStep > (u.level > 0.1 ? 1.3 : 2.8) && !isCalm
        let goesOn = isBeat || isAlone || isNew || isBlast
        // A Rise can come just before a bar line, and what it opened with stays for the bar after that.
        if blast < 1 && !isBlast && !isCalm { bar = u.bar }
        let isTurn = isNew || isBlast || goesOn && (isCalm ? section != u.section : bar != u.bar)
        // All at once, or gliding there.
        let isCut = isNew || isTurn && (isBeat || isBlast) && !isCalm
        // The energy of a Drop comes a moment after it, and dips once more before it stays.
        let energy = sinceBlast < 16 ? max(u.energy, 0.9) : u.energy
        // With Reduce Motion a Drop is a dissolve in two halves: every other laser is in its new place in the first
        // frame and fades in there, and the rest go out first. So it never gets dark in between.
        let isDissolve = isBlast && isCalm && !isNew
        if isTurn {
            if isCut { sinceCut = 0 }
            (bar, section, step) = (u.bar, u.section, 0)
            direction = -direction
            if !isCalm || isNew || isDissolve { level = energy }
            choose(u, isBlast: isBlast)
        } else if goesOn && !isCalm {
            step += 1
        }
        if goesOn { sinceStep = 0 }
        // Also without a Drop it can get loud a moment after the bar line. With Reduce Motion nothing else would ever
        // tell it.
        if isCalm {
            follow(&level, energy, up: 1.5, down: 3, dt)
        } else if sinceCut < 0.15 {
            level = max(level, energy)
        }
        if isTurn || sinceSize > 8 { (size, sinceSize) = (u.resolution, 0) }

        let stage = Self.stage(aspect: aspect)
        let bigger = 0.55 + 0.65 * min(max(level, 0), 1)
        let walk = (Float(step % 4) - 1.5) * direction * bigger * min(max(u.speed, 0.3), 1.3)
        // A small window has room for fewer.
        let room = min(max(min(size.x, size.y) / 1000, 0.6), 1)
        let share = (0.62 + 0.38 * min(max(level * 1.6, 0), 1)) * u.p0 * room
        // In a Build they come on one after another.
        let many = max(level, 0.28 + 0.55 * closed, idle)
        for index in states.indices {
            let isUpper = index < count.upper
            let number = isUpper ? index : index - count.upper
            let side = Self.side(number, of: isUpper ? count.upper : count.lower)
            let place = Self.place(isUpper: isUpper, side: side, stage: stage)
            var target = Self.pose(
                cue, isUpper: isUpper, side: side, index: number, place: place, stage: stage, walk: walk,
                step: step)
            let close = Self.closing(
                blasts, isUpper: isUpper, side: side, place: place, stage: stage, hop: isCalm ? 0 : hops,
                closed: closed)
            let beams = target.beams + (1 - target.beams) * 0.5 * closed
            target = target.mixed(with: close, closed)
            // With little going on, only some of them are on.
            let isOn = many > 0.60 || (isUpper ? abs(side) < 0.6 || many > 0.48 : abs(side) > 0.5)
            if !isOn { (target.beamLight, target.sheetLight) = (0, 0) }
            states[index].target = target
            if isDissolve { states[index].leaves = true }
            // In the dark it can go anywhere at once.
            let isBack =
                isDissolve && index.isMultiple(of: 2) || states[index].leaves && states[index].shows == 0
            if isBack { (states[index].leaves, states[index].shows, states[index].color) = (false, 0, nil) }
            if isCut || isBack { states[index].pose = target }
            if isCut { (states[index].leaves, states[index].color) = (false, nil) }

            // Not at every small change of the level.
            let most: Float = isUpper ? (target.round > 0.5 ? 14 : 9) : 7
            let now = min(max(most * beams * share, 1), Float(Self.beamsEach))
            let isFirst = cue.rawValue.isMultiple(of: 2) ? isUpper : number.isMultiple(of: 2)
            let fits = states[index].isFirst == isFirst && abs(states[index].beams - now) < 0.8
            if isCut || isBack || sinceCut < 0.15 || !fits && states[index].shows == 0 {
                if states[index].isFirst != isFirst { states[index].color = nil }
                (states[index].beams, states[index].isFirst) = (now.rounded(), isFirst)
            }
            let isLeaving = states[index].leaves
            Self.fade(
                &states[index].shows, isIn: isCut || isBack || fits && !isLeaving, dt,
                within: isLeaving ? 0.15 : blast < 1 && isCalm ? 0.3 : 0.4)
            if isCut { states[index].shows = 1 }
        }
        if isCut { reach = 0 }
        reach = min(reach + dt * 90, 100)
        // On the beat it jumps, and otherwise it glides.
        let pace: Float = isCalm ? 1.2 : sinceBeat < 1.1 ? 0.026 : u.level > 0.1 ? 0.35 : 1.1
        let nearer = 1 - exp(-dt / pace)
        for index in states.indices where !states[index].leaves {
            states[index].pose = states[index].pose.mixed(with: states[index].target, nearer)
        }

        let next = Self.clip(section: Int(section ?? 0))
        if isDissolve && clip != next { clipShows = 0 }
        if isCut || clipShows == 0 { clip = next }
        Self.fade(&clipShows, isIn: clip == next, dt)
        if isCut { clipShows = 1 }
        return isCut
    }

    /// The next cue. A Drop has one of its own, and no two in a row are the same.
    private mutating func choose(_ u: VizUniforms, isBlast: Bool) {
        let last = cue
        guard !isBlast else {
            cue = Self.opening(blasts)
            if cue == last { cue = Self.opening(blasts + 1) }
            return
        }
        let cues = Self.cues(section: Int(u.section), isLoud: level > 0.5)
        let index = ((Int(u.bar) % 4) + 4) % 4
        cue = cues[index] == last ? cues[(index + 1) % 4] : cues[index]
    }

    /// Four clips and five pairs of colors, so another pair every time.
    static func clip(section: Int) -> Int { ((section % clips) + clips) % clips }

    /// To 1 or to 0 in so many seconds.
    private static func fade(_ shows: inout Float, isIn: Bool, _ dt: Float, within seconds: Float = 0.4) {
        shows = isIn ? min(shows + dt / seconds, 1) : max(shows - dt / seconds, 0)
    }

    /// The colors of this Section, and who is up on somebody's shoulders in it.
    private mutating func paint(
        _ u: VizUniforms, _ palette: PaletteWave, _ frame: inout Frame, _ dt: Float, atOnce: Bool
    ) {
        let section = section ?? 0
        let wanted: Pair = Self.colors(section: Int(section), u, palette)
        // While one cover turns into another, the second color can go from one end of the Palette to the other between two
        // frames. What the cover does slowly by itself is not held up.
        func near(_ color: SIMD3<Float>?, _ wanted: SIMD3<Float>) -> SIMD3<Float> {
            guard let color else { return wanted }
            let (way, most) = (wanted - color, 4 * dt)
            return simd_length(way) <= most ? wanted : color + simd_normalize(way) * most
        }
        let last = atOnce ? nil : colors
        let both = (near(last?.first, wanted.first), near(last?.second, wanted.second))
        colors = both
        (frame.first, frame.second) = both
        for index in states.indices {
            states[index].color = near(
                states[index].color, states[index].isFirst ? wanted.first : wanted.second)
        }

        let up = section.truncatingRemainder(dividingBy: 1024)
        var now = riders ?? (up, 1)
        Self.fade(&now.height, isIn: now.section == up, dt)
        if now.height == 0 { now.section = up }
        riders = now
        (frame.riders, frame.riding) = (now.section, simd_smoothstep(0, 1, now.height))
    }

    private mutating func crowd(_ u: VizUniforms, _ dt: Float, _ frame: inout Frame, isCalm: Bool) {
        let after = exp(-sinceBlast / 18)
        let wanted = min(0.10 + 0.38 * u.energy + 0.55 * closed + 0.55 * after, 1)
        follow(&hype, wanted, up: 0.25, down: 1.5, dt)
        follow(&groove, max(u.drum, 0.85 * u.energy), up: 0.5, down: 1, dt)
        frame.beatAge = sinceBeat
        frame.groove = strength * (0.35 + 0.65 * groove)
        frame.hype = hype
        // How many jump is up to the beat, on which everybody stands on the floor.
        if u.beatHit > 0.5 { jump = min(after * 1.1 + 0.25 * max(u.energy - 0.6, 0), 1) * strength }
        frame.jump = isCalm ? 0 : jump
    }

    /// All of them, before the lights go out for a Drop and without the light in the fog.
    private func heads(_ u: VizUniforms, _ frame: Frame, aspect: Float) -> [Head] {
        let count = Self.count(aspect: aspect)
        return states.enumerated().map { index, state in
            let isUpper = index < count.upper
            let number = isUpper ? index : index - count.upper
            let side = Self.side(number, of: isUpper ? count.upper : count.lower)
            let pose = state.pose
            var head = Head()
            head.place = Self.place(isUpper: isUpper, side: side, stage: frame.stage)
            (head.aim, head.across) = pose.axes
            head.color = state.color ?? frame.first
            head.spread = max(pose.spread, 0.002)
            (head.round, head.wave, head.turn, head.beams) = (pose.round, pose.wave, pose.turn, state.beams)
            let light = (0.60 + 0.40 * loud) * (1 + 1.8 * idle) * state.shows
            head.beamLight = pose.beamLight * light
            head.sheetLight = pose.sheetLight * light * (1 - closed)
            let part = isUpper ? Self.treble : Self.bass
            (head.low, head.high) = (part.lowerBound, part.upperBound)
            head.glow = min(0.30 + 0.5 * idle + (isUpper ? 2.0 * glow.x : 1.2 * glow.y), 1.6)
            head.reach = reach
            head.isUpper = isUpper ? 1 : 0
            head.number = Float(index)
            return head
        }
    }

    private static func wrapped(_ v: SIMD3<Double>) -> SIMD3<Double> { v - v.rounded(.down) }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
