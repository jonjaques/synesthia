import Foundation
import simd

/// Where the curtains hang, how they fold, what the beats send along them and where one stands: the part of Aurora
/// that has a memory. The rest is in Aurora.metal.
///
/// The curtains are lines on a map of the sky as seen from above, in units of the height of their lower edges. On
/// that map a curtain a little ahead is at 1, one over the mountains at 2, and one overhead near 0.
nonisolated struct AuroraNight {
    // MARK: What the shaders get to know

    /// Mirrored by `AuroraCurtain` in Aurora.metal.
    struct Curtain: Equatable {
        /// The line: how far away it is, how much it runs away to the right, and how it is bent.
        var away: Float = 1
        var tilt: Float = 0
        var bow: Float = 0
        var light: Float = 1
        var wide: Float = 0.006
        /// How much of it is rays, and how high those reach.
        var rays: Float = 1
        var tall: Float = 1
        var seed: Float = 0
        /// Seconds by which a beat is here later than on the first one.
        var lag: Float = 0
        /// How pink its lower edge is.
        var rim: Float = 0.5
        /// How much its rays have run into one another, while it is on its way.
        var blur: Float = 0
        /// How far the two largest folds push it.
        var loose: Float = 1
    }

    /// Mirrored by `AuroraFold`.
    struct Fold: Equatable {
        var along = SIMD2<Float>(1, 0)
        var scale: Float = 1
        var amount: Float = 0
        /// How far it has wandered: whole ones in a circle, and the rest.
        var cell: Float = 0
        var rest: Float = 0
        var seed: Float = 0
        var room: Float = 0
    }

    /// Mirrored by `AuroraFront`.
    struct Front: Equatable {
        var age: Float = 100
        var light: Float = 0
        var way: Float = 1
        var from: Float = 0
    }

    /// Mirrored by `AuroraTree`.
    struct Tree: Equatable {
        var foot = SIMD2<Float>(0, 0)
        var high: Float = 0.3
        var which: Float = 0
        var flip: Float = 1
        var room: Float = 0
    }

    /// Mirrored by `AuroraFrame`.
    struct Frame {
        var rim = SIMD4<Float>(repeating: 0)
        var low = SIMD4<Float>(repeating: 0)
        var middle = SIMD4<Float>(repeating: 0)
        var high = SIMD4<Float>(repeating: 0)
        var folds = (Fold(), Fold(), Fold(), Fold(), Fold(), Fold())
        var fronts = (Front(), Front(), Front(), Front())
        /// Where in the picture all rays meet, and how wide the camera looks.
        var magnet = SIMD2<Float>(0, 1.4)
        var lens: Float = 2.1
        var stretch: Float = 1
        var horizon: Float = 0.27
        /// 0 to 1 while one land gives way to the next, in the thick of the mist.
        var turning: Float = 0
        var now: Float = 0
        /// How high the rays get.
        var reach: Float = 1
        var bundles: Float = 0
        var bundlesCell: Float = 0
        var fine: Float = 0
        var fineCell: Float = 0
        var bass: Float = 0
        var stars: Float = 1
        /// How far the waves on the water have come, in seconds, on a circle of `tide`.
        var ripple: Float = 0
        /// How much of the newest sky the water takes in this frame, and the snow.
        var soften: Float = 1
        var milky = SIMD4<Float>(0, 0.7, 0.6, 0)
        var milkyNext = SIMD4<Float>(0, 0.7, 0.6, 0)
        var bank = SIMD4<Float>(repeating: 0)
        /// On the way to another place: how far out of the picture the snow in the corners is, how much mist there is, how
        /// much of the way is behind us, and how much of the next sky is there.
        var aside: Float = 0
        var mist: Float = 0
        var veer: Float = 0
        var skies: Float = 0
        var ice = SIMD2<Float>(0, 0)
        var lightSoften: Float = 1
        var landWide: Float = 3.2
        var patches: Float = 0
        var patchesCell: Float = 0
        /// How strong the light of a Drop is, and how far it has come from the middle.
        var flare: Float = 0
        var flared: Float = 0
        /// How high the canvas is.
        var pixels: Float = 1200
        var room: (Float, Float, Float) = (0, 0, 0)
    }

    /// What a land is made of. Mirrored by `AuroraPlace` in AuroraLand.metal.
    struct Land {
        /// Of its picture, in heights of the canvas, and where the horizon is in it.
        var size = SIMD2<Float>(3.2, 0.265)
        var horizon: Float = 0.03
        var seed: Float = 3
        /// How much one sees at once, and in km how far away the mountains are, how high they get, and the shore.
        var zoom: Float = 0.95
        var away: Float = 11
        var high: Float = 0.5
        var shore: Float = 2.6
        /// To the right, away, high and wide, in km.
        var peaks = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    }

    // MARK: Places and arrangements

    struct Place {
        var land: Land
        var horizon: Float
        var magnet: Float
        /// Where the middle of the Milky Way is, and how it lies.
        var milky: SIMD3<Float>
        var ice: Float = 0
        var bank: SIMD4<Float>
        /// Which side, how far in from the edge, how high, and which one of the five.
        var trees: [(side: Float, inset: Float, high: Float, which: Int)]
    }

    static let places: [Place] = [
        Place(
            land: Land(
                seed: 3, zoom: 0.95, away: 11, high: 0.5, shore: 2.6,
                peaks: (
                    [-3.4, 10, 1.25, 2.6], [5.5, 12, 1.15, 2.8], [-10, 12, 0.9, 2.5], [11, 9, 0.7, 2.0]
                )),
            horizon: 0.27, magnet: 0.12, milky: [0.35, 0.72, 1.05], bank: [0.10, 0.62, 0.045, 0.40],
            trees: [
                (-1, 0.34, 0.20, 3), (-1, 0.22, 0.31, 1), (-1, 0.03, 0.40, 0), (-1, 0.13, 0.50, 2),
                (1, 0.16, 0.17, 4), (1, 0.05, 0.27, 1),
            ]),
        Place(
            land: Land(
                seed: 8, zoom: 0.95, away: 11, high: 0.6, shore: 2.6,
                peaks: ([3.0, 10, 1.3, 2.8], [-6.0, 12, 1.1, 3.0], [-11, 12, 0.9, 2.5], [10, 9, 0.8, 2.2])),
            horizon: 0.22, magnet: -0.18, milky: [-0.35, 0.65, -0.85], ice: 1,
            bank: [0.035, 0.35, 0.11, 0.60],
            trees: [
                (1, 0.36, 0.17, 0), (1, 0.25, 0.27, 4), (1, 0.02, 0.36, 3), (1, 0.12, 0.47, 1),
                (-1, 0.07, 0.22, 2),
            ]),
        Place(
            land: Land(
                seed: 14, zoom: 1.1, away: 13, high: 0.7, shore: 3.4,
                peaks: ([0.5, 12, 1.5, 2.6], [-8.0, 13, 1.2, 3.0], [9, 13, 1.1, 2.8], [14, 11, 0.8, 2.2])),
            horizon: 0.31, magnet: 0.0, milky: [0.1, 0.8, 0.2], bank: [0.06, 0.40, 0.06, 0.42],
            trees: [
                (-1, 0.16, 0.26, 4), (-1, 0.05, 0.38, 2), (1, 0.18, 0.22, 3), (1, 0.05, 0.42, 0),
            ]),
        Place(
            land: Land(
                seed: 21, zoom: 0.8, away: 9, high: 0.45, shore: 2.2,
                peaks: ([-6.0, 9, 1.2, 2.2], [6.5, 11, 0.9, 3.0], [1, 14, 0.8, 3.0], [-12, 11, 0.8, 2.2])),
            horizon: 0.24, magnet: 0.22, milky: [-0.2, 0.75, 1.35], ice: 0.6, bank: [0.12, 0.75, 0.0, 0.3],
            trees: [
                (-1, 0.45, 0.15, 0), (-1, 0.33, 0.24, 3), (-1, 0.20, 0.36, 1), (-1, 0.04, 0.48, 4),
                (-1, 0.11, 0.30, 2),
            ]),
    ]

    /// How they hang in one Section and in the next. The first of each is the one to look at, and one Section is
    /// about as bright as the next.
    static let arrangements: [[Curtain]] = [
        [
            Curtain(away: 0.82, tilt: -0.32, bow: 0.05, light: 1.30, wide: 0.003, rim: 0.8),
            Curtain(away: 1.50, tilt: 0.10, bow: 0.12, light: 1.0, wide: 0.0045),
            Curtain(
                away: 2.4, tilt: -0.05, bow: 0.15, light: 0.55, wide: 0.02, rays: 0.7),
            Curtain(away: 0.36, tilt: 0.28, bow: 0.02, light: 0.36, wide: 0.012),
            Curtain(away: 1.28, tilt: -0.22, bow: 0.10, light: 0.45, wide: 0.003),
            Curtain(away: 3.4, tilt: 0.05, bow: 0.20, light: 0.40, wide: 0.04, rays: 0.5),
            Curtain(away: 0.12, tilt: -0.15, bow: 0.0, light: 0.25, wide: 0.02),
            Curtain(away: 2.0, tilt: 0.18, bow: 0.10, light: 0.35, wide: 0.012),
        ],
        [
            Curtain(away: 1.05, tilt: 0.45, bow: 0.10, light: 1.17, wide: 0.003, rim: 0.8),
            Curtain(away: 1.9, tilt: -0.12, bow: 0.12, light: 0.65, wide: 0.012),
            Curtain(away: 0.62, tilt: 0.30, bow: 0.0, light: 0.59, wide: 0.0045),
            Curtain(away: 2.9, tilt: 0.0, bow: 0.20, light: 0.65, wide: 0.03, rays: 0.6),
            Curtain(away: 1.42, tilt: 0.30, bow: 0.10, light: 0.59, wide: 0.003),
            Curtain(away: 0.25, tilt: 0.10, bow: 0.0, light: 0.33, wide: 0.018),
            Curtain(away: 2.3, tilt: 0.10, bow: 0.15, light: 0.45, wide: 0.014),
            Curtain(away: 4.0, tilt: 0.0, bow: 0.20, light: 0.45, wide: 0.05, rays: 0.4),
        ],
        [
            Curtain(away: 1.20, tilt: 0.0, bow: -0.28, light: 1.20, wide: 0.003, rim: 0.8),
            Curtain(away: 1.50, tilt: 0.05, bow: -0.10, light: 0.66, wide: 0.003),
            Curtain(away: 2.3, tilt: 0.0, bow: 0.10, light: 0.66, wide: 0.02, rays: 0.7),
            Curtain(away: 0.75, tilt: -0.10, bow: -0.20, light: 0.48, wide: 0.0045),
            Curtain(away: 3.2, tilt: 0.0, bow: 0.20, light: 0.54, wide: 0.04, rays: 0.5),
            Curtain(away: 1.85, tilt: -0.10, bow: 0.05, light: 0.42, wide: 0.0045),
            Curtain(away: 0.35, tilt: 0.15, bow: -0.10, light: 0.30, wide: 0.020),
            Curtain(away: 2.7, tilt: 0.10, bow: 0.10, light: 0.36, wide: 0.016),
        ],
        [
            Curtain(away: 0.85, tilt: 0.62, bow: 0.16, light: 0.87, wide: 0.003, rim: 0.8),
            Curtain(away: 1.15, tilt: -0.62, bow: 0.16, light: 0.53, wide: 0.004),
            Curtain(away: 2.1, tilt: 0.0, bow: 0.15, light: 0.58, wide: 0.018, rays: 0.7),
            Curtain(away: 0.40, tilt: 0.40, bow: 0.05, light: 0.37, wide: 0.014),
            Curtain(away: 3.0, tilt: 0.0, bow: 0.20, light: 0.48, wide: 0.04, rays: 0.5),
            Curtain(away: 1.60, tilt: 0.25, bow: 0.10, light: 0.37, wide: 0.0045),
            Curtain(away: 0.05, tilt: 0.25, bow: 0.0, light: 0.23, wide: 0.020),
            Curtain(away: 2.5, tilt: -0.15, bow: 0.10, light: 0.32, wide: 0.016),
        ],
    ]

    /// The one quiet arc that they draw together into before a Drop.
    static func arc(_ index: Int) -> Curtain {
        let i = Float(index)
        return Curtain(
            away: 1.12 + 0.05 * i, tilt: 0.02, bow: 0.47, light: index == 0 ? 1.35 : index < 3 ? 0.5 / i : 0,
            wide: 0.004 + 0.003 * i, rays: 0.25, tall: 0.42, rim: 0.10)
    }

    /// What a Drop makes of them: they run over the whole sky, and right overhead.
    static let storms: [[Curtain]] = [
        [
            Curtain(
                away: 0.42, tilt: 0.45, bow: 0.05, light: 0.72, wide: 0.003, tall: 1.2, rim: 1.4),
            Curtain(
                away: -0.22, tilt: -0.55, bow: 0.10, light: 0.55, wide: 0.0045, tall: 1.2,
                rim: 1.3),
            Curtain(
                away: 1.10, tilt: -0.25, bow: 0.15, light: 0.55, wide: 0.003, tall: 1.2,
                rim: 1.3),
            Curtain(
                away: 0.10, tilt: 0.90, bow: 0.0, light: 0.42, wide: 0.005, tall: 1.2,
                rim: 1.1),
            Curtain(away: 1.9, tilt: 0.15, bow: 0.15, light: 0.42, wide: 0.005, rim: 1.2),
            Curtain(
                away: -0.75, tilt: 0.20, bow: -0.10, light: 0.36, wide: 0.006, rim: 1.2),
            Curtain(
                away: 0.72, tilt: 0.05, bow: 0.10, light: 0.32, wide: 0.0045, rim: 1.2),
            Curtain(away: 3.0, tilt: 0.0, bow: 0.20, light: 0.4, wide: 0.04, rays: 0.5),
        ],
        [
            Curtain(
                away: 0.50, tilt: -0.15, bow: 0.10, light: 0.72, wide: 0.003, tall: 1.2, rim: 1.4),
            Curtain(
                away: 0.05, tilt: 1.05, bow: -0.15, light: 0.55, wide: 0.0045, tall: 1.2,
                rim: 1.3),
            Curtain(
                away: 1.30, tilt: 0.40, bow: 0.10, light: 0.55, wide: 0.003, tall: 1.2,
                rim: 1.3),
            Curtain(
                away: -0.45, tilt: -0.35, bow: 0.05, light: 0.42, wide: 0.005, tall: 1.2,
                rim: 1.4),
            Curtain(
                away: 0.90, tilt: -0.10, bow: 0.10, light: 0.36, wide: 0.0045, rim: 1.2),
            Curtain(
                away: 2.2, tilt: -0.10, bow: 0.15, light: 0.40, wide: 0.006, rim: 1.2),
            Curtain(
                away: -0.95, tilt: 0.0, bow: -0.15, light: 0.4, wide: 0.006, rim: 1.2),
            Curtain(away: 3.2, tilt: 0.0, bow: 0.20, light: 0.4, wide: 0.04, rays: 0.5),
        ],
    ]

    /// Where the odometers start over, and the waves on the water. The noise of both closes there.
    static let circle = 4096.0
    static let tide = 5120.0
    /// Seconds from one place to the next.
    static let turnLength: Float = 3.6

    // MARK: What it remembers

    /// The ones that hang in the sky now, and the trees of this frame.
    private(set) var curtains: [Curtain] = []
    private(set) var trees: [Tree] = []
    /// The place that one sees, and the one that comes next.
    private(set) var place = 0
    private(set) var next = 1
    /// How much of the way to it is behind us, and whether a storm has sent us back.
    private var turn: Float?
    private var turnsBack = false
    /// A Section has begun, and its place waits for a storm to pass.
    private var isDue = false

    private var section: Int?
    private var arrangement = 0
    private var springs: [[Spring]] = []
    private var magnet = (x: Spring(value: 0.12), y: Spring(value: 1.4), lens: Spring(value: 2.1))
    private var horizon = Spring(value: 0.27)

    private var spot: Double?
    private var strength: Float = 0
    private var beat: Double?
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0
    private var drifts = [100.0, 200.0, 300.0, 400.0, 500.0, 600.0]
    private var bundles = 100.0
    private var patches = 100.0
    private var fine = 100.0
    private var ripple = 0.0
    private var fronts: [Front] = []
    /// How bright the light of a Drop gets, whatever that of its beat was.
    private var burst: Float = 0

    private var sinceDrop = Float(SongMoment.farAway)
    private var storm: Float = 0
    /// The same, for what would jump if it went with it at once.
    private var opened: Float = 0
    /// How much of the light of a Drop is on the curtains.
    private var flare: Float = 0
    /// How much of a storm the last one was, in seconds since then, and which of them.
    private var force: Float = 0
    private var sinceStorm: Float = 1000
    private(set) var kind = 0
    /// Which way they run in it.
    private var side: Float { kind & 2 == 0 ? 1 : -1 }
    private var gathered: Float = 0
    private var bass: Float = 0
    private var energy: Float?
    private var isFirst = true

    // MARK: A frame

    mutating func advance(_ u: VizUniforms, palette: PaletteWave, now: Float = 0) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.now = now

        // The first storm of a song that is under way isn't always the same one either.
        if isFirst { kind = Int(u.beatCount) / 4 }
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        let isRise = u.riseHit > 0.5 && !isDrop
        if isDrop || isRise {
            (sinceStorm, force) = (0, isDrop ? 1 : 0.6)
            kind += 1
        }
        sinceStorm = min(sinceStorm + dt, 1000)
        // Two bars at full strength, and gone within the next sixteen.
        let beats = sinceStorm * u.bpm / 60
        storm = force * (beats < 8 ? 1 : exp(-(beats - 8) / 28))
        opened = follow(opened, storm, up: 0.9, down: 0.9, dt)
        // Most of it is gone by the time the curtains are at their fastest, or they flash.
        flare = follow(flare, sinceStorm < 0.7 ? force : 0, up: 0.13, down: 1.6, dt)
        (frame.flare, frame.flared) = (flare, 0.3 + 4 * sinceStorm)

        energy = follow(energy ?? u.energy, u.energy, up: 1.0, down: 2.5, dt)
        let energy = energy ?? 0
        gathered = follow(
            gathered, simd_smoothstep(0.02, 0.75, u.build), up: 0.35, down: sinceStorm < 3 ? 0.5 : 0.9, dt)
        bass = follow(bass, Self.heard(u.bass, u), up: 0.06, down: 0.5, dt)
        frame.bass = bass
        frame.pixels = u.resolution.y

        turn(u, dt, isStorm: isDrop || isRise, &frame)

        let gone = spin(u, Double(dt), isCalm: isCalm)
        // Three times as fast, edges would go over the same place so often that it flashes. A storm is fast by itself.
        let hurry = exp(-sinceStorm / 4)
        let speed = Double(u.speed > 1 ? simd_mix(pow(u.speed, 0.7), 1, hurry) : u.speed)
        let seconds = Double(dt) * speed * (isCalm ? 0.4 : 1)
        let loose = energy * (1 - gathered)
        // Most of the way is made on the beats.
        let paces = [0.030, 0.030, 0.060, 0.055, 0.13, 0.15]
        let wild = 1 + 0.7 * Double(force * hurry)
        for (index, pace) in paces.enumerated() {
            // The two largest move whole curtains, and with more than their own speed they flash.
            let fast = index < 2 ? min(speed, 1) : speed * wild
            drifts[index] += pace * fast * (gone * 1.1 + Double(dt) * (isCalm ? 0.2 : 0.5))
        }
        let bundled = 0.11 * gone * speed + 0.08 * seconds
        bundles += bundled
        patches += 0.13 * bundled
        fine += 0.6 * gone * speed + 0.5 * seconds
        ripple += seconds
        (frame.bundlesCell, frame.bundles) = Self.odometer(bundles)
        (frame.patchesCell, frame.patches) = Self.odometer(patches)
        (frame.fineCell, frame.fine) = Self.odometer(fine)
        frame.ripple = Float(ripple.truncatingRemainder(dividingBy: Self.tide))

        // The two largest folds sway with the bass.
        let sway = isCalm ? 0.5 : 0.62 + 0.62 * bass
        let fold = (0.35 + 0.65 * loose + 0.45 * opened) * (1 - 0.93 * gathered)
        func made(_ index: Int, _ angle: Float, _ scale: Float, _ amount: Float) -> Fold {
            let (cell, rest) = Self.odometer(drifts[index])
            return Fold(
                along: SIMD2(cos(angle), sin(angle)), scale: scale, amount: amount * fold, cell: cell,
                rest: rest, seed: Float(index + 1))
        }
        frame.folds = (
            made(0, 0.0, 0.9, 0.55 * sway), made(1, 1.57, 1.9, 0.42 * sway), made(2, 0.35, 3.0, 0.19),
            made(3, 1.9, 4.6, 0.15), made(4, -0.3, 9.0, 0.050), made(5, 1.3, 15.0, 0.026)
        )

        send(u, dt, isCalm: isCalm, isDrop: isDrop, isRise: isRise)
        withUnsafeMutableBytes(of: &frame.fronts) { bytes in
            let all = bytes.bindMemory(to: Front.self)
            for (index, front) in fronts.enumerated() { all[index] = front }
        }

        hang(u, dt, energy: energy, isCalm: isCalm)

        let aspect = u.resolution.x / max(u.resolution.y, 1), wide = 0.5 * aspect
        let here = Self.places[(turn ?? 0) > 0.35 ? next : place]
        // It turns with the arc and not ahead of it, or the arc would go down behind the mountains.
        let over = (isCalm ? 0.35 * storm : storm) * (1 - gathered)
        let quick: Float = sinceStorm < 3 && !isCalm ? 2.4 : 0.5
        if isFirst {
            (magnet.x.value, horizon.value) = (here.magnet, here.horizon)
        }
        magnet.x.go(to: simd_mix(here.magnet, 0.08 * side, over), pace: quick, dt: dt)
        magnet.y.go(to: simd_mix(1.42 - 0.14 * loose, 0.84, over), pace: quick, dt: dt)
        magnet.lens.go(to: simd_mix(2.1, 1.36, over), pace: quick, dt: dt)
        horizon.go(to: here.horizon, pace: 3, dt: dt)
        frame.magnet = SIMD2(magnet.x.value, magnet.y.value)
        frame.lens = magnet.lens.value
        frame.horizon = horizon.value
        frame.stretch = min(1, frame.lens * 0.65 / max(wide, 0.1))
        frame.landWide = max(3.2, 2 * wide)
        // `AuroraVisualizer.Opt` has them in these slots.
        frame.reach = 0.54 * pow(max(u.p1, 0.02) / 0.28, 0.8) * (0.80 + 0.35 * energy)
        frame.stars = u.p2 * (1 + 0.5 * gathered) * (1 - 0.4 * opened)
        frame.soften = isFirst ? 1 : 1 - exp(-dt / 0.11)
        frame.lightSoften = isFirst ? 1 : 1 - exp(-dt / 0.06)
        plant(wide: wide, frame: &frame)
        paint(Int(u.palette + 0.5), palette, &frame)
        isFirst = false
        return frame
    }

    /// Another Section is another place. A storm belongs to the sky, so a Section that begins with one waits until most of
    /// it has passed, and then for the first beat of a bar. On a first play a Drop is heard a moment after its Section
    /// has begun, and a Rise a second after it. Then the mist draws back again as long as one still sees the old place, and
    /// if not, it lifts sooner.
    private mutating func turn(_ u: VizUniforms, _ dt: Float, isStorm: Bool, _ frame: inout Frame) {
        let number = Int(u.section)
        if section == nil {
            section = number
            place = Self.wrapped(number, Self.places.count)
            next = Self.wrapped(place + 1, Self.places.count)
            arrangement = place
        }
        let isNew = number != section
        if isNew {
            (section, isDue) = (number, true)
            arrangement = Self.wrapped(arrangement + 1, Self.arrangements.count)
        }
        let isBar = u.beatHit > 0.5 && (u.clockConfidence == 0 || u.beatInBar == 0)
        if turn == nil, isDue, isNew || isBar, storm < 0.3, gathered < 0.3, u.toDrop > 10 {
            (turn, isDue) = (0, false)
        }
        guard var t = turn else { return }
        if isStorm, t < 0.4 { turnsBack = true }
        t += dt / Self.turnLength * (turnsBack ? -2 : sinceStorm < 4 ? 2 : 1)
        if t >= 1 {
            place = next
            next = Self.wrapped(place + 1, Self.places.count)
        }
        guard t > 0, t < 1 else {
            if turnsBack { (turnsBack, isDue) = (false, true) }
            turn = nil
            return
        }
        turn = t
        frame.veer = t
        frame.turning = simd_smoothstep(0.44, 0.56, t)
        frame.mist = simd_smoothstep(0, 0.44, t) * (1 - simd_smoothstep(0.56, 1, t))
        frame.skies = simd_smoothstep(0.15, 0.85, t)
    }

    /// Lets every curtain go to where it belongs, slowly, or within two seconds in a storm. Any faster, and edges and
    /// rays go over the same place so often that it flashes, whatever the light does.
    private mutating func hang(_ u: VizUniforms, _ dt: Float, energy: Float, isCalm: Bool) {
        let paths: [WritableKeyPath<Curtain, Float>] = [
            \.away, \.tilt, \.bow, \.light, \.wide, \.rays, \.tall, \.rim,
        ]
        let count = u.p0
        // Halfway between their usual places and those of a storm all of them would hang in a heap.
        let over = isCalm ? 0.6 * storm : min(1.45 * storm, 1)
        var stormy = Self.storms[Self.wrapped(kind, Self.storms.count)]
        for index in stormy.indices { stormy[index].tilt *= side }
        let lively = simd_smoothstep(0.35, 0.95, energy)
        let many = 1.1 + (count - 1) * (0.63 * lively + 0.43 * storm)
        var hung: [Curtain] = []
        for index in 0..<Self.arrangements[0].count {
            var curtain = Self.arrangements[arrangement][index]
            // Whatever becomes of it, it stays this one.
            (curtain.seed, curtain.lag) = (Float(index + 1), 0.005 * Float(index))
            // As far as the others, the brightest one hung to one side for a minute, and the rest of the sky was empty.
            curtain.loose = index == 0 ? 0.65 : 1
            // In a quiet part there are two.
            let there = simd_smoothstep(Float(index) - 0.6, Float(index) + 0.6, many)
            curtain.light *= there * (0.55 + 0.45 * lively)
            curtain.tall *= 0.70 + 0.50 * lively
            for path in paths {
                curtain[keyPath: path] = simd_mix(curtain[keyPath: path], stormy[index][keyPath: path], over)
                curtain[keyPath: path] = simd_mix(
                    curtain[keyPath: path], Self.arc(index)[keyPath: path], gathered)
            }
            curtain.light *= min(max(count - Float(index), 0), 1)
            if springs.count <= index { springs.append(paths.map { Spring(value: curtain[keyPath: $0]) }) }
            let quick = sinceStorm < 4 && !isCalm
            let pace: Float = quick ? 2.05 - 0.13 * Float(index) : gathered > 0.02 ? 2.2 : 0.8
            for (slot, path) in paths.enumerated() {
                // It gets its light when it is nearly there. One that sweeps over the others at full strength flashes.
                let late: Float = quick && path == \.light ? 0.5 : 1
                springs[index][slot].go(
                    to: curtain[keyPath: path], pace: pace * late, damping: 1, dt: dt)
                curtain[keyPath: path] = springs[index][slot].value
            }
            curtain.blur =
                quick ? 0.9 * exp(-pow(sinceStorm / 1.8, 2)) * simd_smoothstep(0.05, 0.5, sinceStorm) : 0
            curtain.light = max(curtain.light, 0)
            hung.append(curtain)
        }
        curtains = hung
    }

    /// Turns the folds, and says how many beats that was at Speed 1.
    private mutating func spin(_ u: VizUniforms, _ dt: Double, isCalm: Bool) -> Double {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        if count != beat { (beat, strength) = (count, u.beatStrength) }
        if u.clockConfidence > 0 {
            let here = count + (isCalm ? phase : NightRide.way(phase: phase, strength: Double(strength)))
            // No further than a beat, because the Count can jump.
            let gone = min(max(here - (spot ?? here), 0), 1)
            spot = here
            return gone
        }
        spot = nil
        if u.beatHit > 0.5 { (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat)) }
        let pace = Double(u.bpm) / 60
        let gone =
            NightRide.roll(sinceKick + dt, pace: pace, strength: kick)
            - NightRide.roll(sinceKick, pace: pace, strength: kick)
        sinceKick += dt
        return gone
    }

    /// Sends light along the curtains on every Pulse, or on every other one with Reduce Motion.
    private mutating func send(_ u: VizUniforms, _ dt: Float, isCalm: Bool, isDrop: Bool, isRise: Bool) {
        for index in fronts.indices { fronts[index].age += dt }
        if !fronts.isEmpty, sinceStorm < 0.3 {
            fronts[0].light = follow(fronts[0].light, burst, up: 0.05, down: 1, dt)
        }
        if isDrop || isRise {
            // It breaks out where the light of its own beat is on its way, which has begun a moment ago if nobody
            // knew of the Drop, or else in the middle of the arc.
            if fronts.isEmpty || fronts[0].age > 0.2 {
                fronts.insert(Front(age: 0, light: 0, way: 0, from: 0), at: 0)
                fronts = Array(fronts.prefix(4))
            }
            burst = isDrop ? 1 : 0.7
            return
        }
        guard u.beatHit > 0.5 else { return }
        let (inBar, perBar) =
            u.clockConfidence > 0 ? (Int(u.beatInBar), Int(u.beatsPerBar)) : (kicks % 4, 4)
        kicks += 1
        guard !isCalm || NightRide.isLitInCalm(inBar, of: perBar) else { return }
        // Every Hit is a strong one, also in a quiet part. The clock's beats are weaker there by themselves. In a roll
        // the light of one is still on its way when the next sets out from the other end, and where they meet it flashes.
        let few = simd_mix(0.5, 1, simd_smoothstep(0.30, 0.45, fronts.first?.age ?? 1))
        let loud: Float = u.clockConfidence > 0 ? 1 : (0.35 + 0.65 * u.energy) * few
        let still: Float = (1 - 0.85 * gathered) * (1 - 0.8 * exp(-pow(sinceStorm / 1.3, 2)))
        let light: Float = loud * (1 - exp(-1.6 * u.beat)) * (inBar == 0 ? 1.15 : 1) * still
        // From one end to the other and back, and on the first of a bar from the middle to both.
        let way: Float = inBar == 0 ? 0 : inBar.isMultiple(of: 2) ? -1 : 1
        fronts.insert(Front(age: 0, light: light, way: way, from: way * -0.75), at: 0)
        fronts = Array(fronts.prefix(4))
    }

    /// The snow in the corners and the firs on it, as far in from the edges in any window.
    private mutating func plant(wide: Float, frame: inout Frame) {
        let (here, then) = (Self.places[place], Self.places[next])
        (frame.milky, frame.milkyNext) = (
            SIMD4(here.milky, Float(place)), SIMD4(then.milky, Float(next))
        )
        frame.ice = SIMD2(here.ice, then.ice)
        let small = min(1, 0.35 + 0.65 * wide / 0.8)
        // They leave to both sides, and those of the next place come in the same way.
        let t = turn ?? 0, isGone = t > 0.48
        let scene = isGone ? then : here
        frame.aside = 0.9 * small * pow(min(isGone ? (1 - t) / 0.46 : t / 0.46, 1), 2)
        frame.bank = scene.bank * SIMD4(repeating: small)
        trees = scene.trees.enumerated().map { index, tree in
            let x = tree.side * (wide - tree.inset * small + frame.aside)
            let (high, across) = tree.side < 0 ? (scene.bank.x, scene.bank.y) : (scene.bank.z, scene.bank.w)
            let t = min(max(1 - tree.inset / max(across, 0.01), 0), 1)
            let top = high * small * t * t * (3 - 2 * t)
            return Tree(
                foot: SIMD2(x, top - 0.030 * small), high: tree.high * small,
                which: Float(tree.which), flip: index.isMultiple(of: 2) ? 1 : -1)
        }
    }

    // MARK: Colors

    /// Light by height, from the lower edge up.
    private func paint(_ palette: Int, _ wave: PaletteWave, _ frame: inout Frame) {
        if palette == Palettes.own {
            frame.rim = SIMD4(1.05, 0.07, 0.42, 0)
            frame.low = SIMD4(0.17, 1.00, 0.15, 0)
            frame.middle = SIMD4(0.02, 0.76, 0.36, 0)
            frame.high = SIMD4(0.60, 0.035, 0.22, 0)
            return
        }
        // Where in each of them the rim, the lower edge, the rays and their ends are.
        let places: [[Float]] = [
            [0.95, 0.46, 0.36, 0.18], [0.16, 0.93, 0.02, 0.17], [0.03, 0.91, 0.80, 0.63],
            [0.38, 0.47, 0.53, 0.62], [0, 0, 0, 0],
        ]
        let at = places.indices.contains(palette) ? places[palette] : [0.75, 0.0, 0.25, 0.5]
        let bright: [Float] = [0.34, 0.75, 0.55, 0.16]
        let colors = zip(at, bright).map { SIMD4(Self.light(wave.color($0), $1), 0) }
        (frame.rim, frame.low, frame.middle, frame.high) = (colors[0], colors[1], colors[2], colors[3])
    }

    /// A color of a Palette as light that is so bright. A dark one is lifted as far as it goes without turning gray.
    static func light(_ color: SIMD3<Float>, _ bright: Float) -> SIMD3<Float> {
        let c = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1))
        let light = c * c + SIMD3(repeating: 0.004)
        let y = simd_dot(light, SIMD3(0.2126, 0.7152, 0.0722))
        let scaled = light * (bright / y)
        // Blue has little brightness of its own, and there would be far too much of it.
        return scaled * min(1, 1.5 / simd_reduce_max(scaled))
    }

    // MARK: Small ones

    private static func odometer(_ value: Double) -> (Float, Float) {
        let circled = value.truncatingRemainder(dividingBy: circle)
        return (Float(circled.rounded(.down)), Float(circled - circled.rounded(.down)))
    }

    private static func wrapped(_ index: Int, _ count: Int) -> Int { ((index % count) + count) % count }

    /// A value with the user's Sensitivity, as `auroraHeard` has it: above 1 that lifts what is quiet, and a quarter
    /// as much as elsewhere, or the folds and the rays flash at 3.
    static func heard(_ value: Float, _ u: VizUniforms) -> Float {
        let value = min(max(value, 0), 1)
        let gain = u.sensitivity > 1 ? 0.75 + 0.25 * u.sensitivity : u.sensitivity
        return gain <= 1 ? value * gain : 1 - pow(1 - value, gain)
    }

    private func follow(_ value: Float, _ target: Float, up: Float, down: Float, _ dt: Float) -> Float {
        value + (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }
}
