import Foundation
import simd

/// The magnet under the pool, the lamps around it and the camera: the part of Ferrofluid that has a
/// memory.
///
/// It takes the uniforms and the bands of a frame and nothing else, so it goes by the clock that they
/// were made with.
nonisolated struct FerroPool {
    /// What the shaders get to know of it. Mirrored by `FerroFrame` in Ferrofluid.metal.
    struct Frame: Equatable {
        /// Seconds since each of the last four beats sent out a wave, and how strong it was.
        var waveAge = SIMD4<Float>(repeating: 100)
        var waveStrength = SIMD4<Float>(repeating: 0)
        /// The light of the five lamps around the pool and of the one above it, and sine and cosine of
        /// where each stands. With that of the one above comes, in `z`, how much its ends have of the two
        /// colors.
        var lampColor = Lamps()
        var lampPlace = Lamps()
        /// Half the width of a lamp, its lower and its upper end, and how thick the rim is of one that is
        /// a frame.
        var lampShape = SIMD4<Float>(0.5, 0, 4.2, 100)
        var lampRound: Float = 0.1
        /// How much of its light a lamp loses toward its upper end, and how much the air around it glows.
        var lampFade: Float = 1
        var lampGlow: Float = 0.04
        /// How bright the wall behind the camera is.
        var wall: Float = 0.12
        /// Half of the pool, as far as there are spikes.
        var wide: Float = 3.5
        var deep: Float = 2
        /// How far apart the spikes are in the middle and far out, and how soon the one turns into the other.
        var near: Float = FerroPool.near
        var far: Float = 0.36
        var reach: Float = 1.5
        /// How far the spikes have gone around the middle, and how far they lean away from it.
        var turn: Float = 0
        var lean: Float = 0.35
        /// The camera, and its focal length for half the height of the picture.
        var eyeHeight: Float = 2
        var eyeBack: Float = 3.7
        var lookHeight: Float = 0.2
        var lens: Float = 1.9
        /// 0 to 1 while a Build draws the liquid to the middle, how high it stands there, in which
        /// figure, which is one spike, three of them or one with six around it, and how high a crown
        /// grows around that at the end.
        var drawn: Float = 0
        var tower: Float = 0
        var crown: Float = 0
        var figure: Float = 0
        /// Seconds since the last Drop, what is left of its wave, and where that came from.
        var dropAge: Float = 100
        var dropStrength: Float = 0
        var dropX: Float = 0
        var dropY: Float = 0
        /// How much the music lifts the liquid, how much that sways, and how much it breathes where
        /// nothing plays.
        var lift: Float = 1
        var swell: Float = 0.05
        var idle: Float = 0
        /// How high the liquid stands under the spikes, and how high the waves are where there are none.
        var mound: Float = 0.1
        var waves: Float = 0.02
        /// How far the waves of the pool and the colors of the film have gone.
        var drift: Float = 0
        var film: Float = 0
        var filmStrength: Float = 0.15
        /// How bright the lamps and their long mirror images are behind the last spikes.
        var behind: Float = 0.7
        /// How far from the middle the lamps stand.
        var room: Float = 7
        /// How much of a mirror image the spikes have in the pool.
        var mirrors: Float = 0
        /// The light in the wave of a Drop.
        var shine: Float = 0
        /// How high the waves are that run through the spikes when there is no beat to go by.
        var lonely: Float = 0

        /// Rings of the lattice until there are no more spikes on any side, and one that the last of them
        /// reach into.
        var rings: Float {
            let r = 1.12 * max(wide, deep)
            return r / far - (1 / far - 1 / near) * reach * (1 - exp(-r / reach)) + 1
        }
    }

    struct Lamps: Equatable {
        var a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>()
        var d = SIMD4<Float>(), e = SIMD4<Float>(), top = SIMD4<Float>()
    }

    /// Where the camera is.
    struct Shot: Equatable {
        var height, back, look, lens: Float
        /// What makes up for how much of the lamps it sees.
        var light: Float
    }

    static let shots = [
        Shot(height: 2.0, back: 3.7, look: 0.2, lens: 1.9, light: 0.98),
        Shot(height: 2.75, back: 3.35, look: 0.05, lens: 1.9, light: 1.1),
        Shot(height: 1.25, back: 3.7, look: 0.4, lens: 2.1, light: 0.93),
    ]

    /// Where it goes in a Build, whatever the shot was.
    static let low = Shot(height: 1.3, back: 3.9, look: 0.72, lens: 2.0, light: 1)

    /// What the lamps are: panels, tubes or frames.
    struct Look: Equatable {
        var shape: SIMD4<Float>
        var round, fade, glow, light: Float
    }

    static let looks = [
        Look(shape: [0.55, -0.1, 5.5, 3], round: 0.1, fade: 1, glow: 0.04, light: 1.03),
        Look(shape: [0.12, -0.1, 6.0, 3], round: 0.1, fade: 1, glow: 0.07, light: 1.45),
        Look(shape: [1.15, 0.35, 2.65, 0.17], round: 1.15, fade: 0, glow: 0.05, light: 1.18),
    ]

    /// Two lights and a paler third, for every Section another set.
    static let own: [[SIMD3<Float>]] = [
        [[0.03, 0.62, 1.00], [1.00, 0.30, 0.10], [0.80, 0.92, 1.00]],
        [[1.00, 0.10, 0.42], [0.22, 0.26, 1.00], [1.00, 0.80, 0.86]],
        [[0.02, 0.88, 0.62], [0.42, 0.24, 1.00], [0.88, 1.00, 0.94]],
        [[0.50, 0.14, 1.00], [1.00, 0.44, 0.22], [0.95, 0.86, 1.00]],
    ]

    /// How far apart the spikes in the middle are.
    static let near: Float = 0.8

    /// What the spikes stand up to: up at once, down slowly.
    private(set) var bands = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// The last four beats. They have ages of their own rather than the Count's phase, so a wave runs on
    /// to the rim when the Count stops.
    private var waves: [(age: Float, strength: Float)] = []
    private var kicks = 0
    private var sinceKick: Float = 0
    /// Until the first frame, on which everything is at once where the song has it.
    private var isFresh = true

    // How far everything has gone that travels. In Doubles, because it goes on for hours.
    private var turn = 0.0
    /// Begins where the picture is about as bright as it is on average, or it would change right after it
    /// came in.
    private var lamps = 0.8
    private var drift = 0.0
    private var film = 0.0

    private var drawn = Spring(value: 0)
    private var tower = Spring(value: 0)
    private var figure = 0
    private var drops = 0
    private var sinceDrop = Float(SongMoment.farAway)
    private var dropAge: Float = 100
    /// How strong it was: 1 for a Drop, less where only the bass came back.
    private var dropForce: Float = 1
    /// Which shot, lamps and colors are on. It goes on with the Sections, or with what is taken for one.
    private var scene = 0
    private var section = 0
    private var sinceScene: Float = 0

    private var lift: Float = 0.5
    private var loud: Float = 0
    private var bass: Float = 0
    private var usualBass: Float = 0
    private var sinceBass: Float = 0
    private var voice: Float = 0
    /// How far the spikes have drawn back to an island in the middle, because little is going on.
    private var quiet: Float = 0
    private var lonely: Float = 0

    private var height = Spring(value: 2)
    private var back = Spring(value: 3.7)
    private var look = Spring(value: 0.2)
    private var lens = Spring(value: 1.9)
    private var light: Float = 1
    private var colors = Self.own[0]
    /// The scene that the lamps were last lit for.
    private var shown = 0

    /// Takes the pool on by one frame. `palette` is that of `u`, which only the main actor can make.
    mutating func advance(_ u: VizUniforms, _ spectrum: [Float], palette: PaletteWave) -> Frame {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        listen(u, spectrum, dt)

        // What the beats have pushed since the last frame. A push runs out within a third of a second,
        // and the frames of one add up to the same at any frame rate.
        var push: Float = 0
        for index in waves.indices {
            let before = waves[index].age
            waves[index].age += dt
            push += waves[index].strength * (exp(-9 * before) - exp(-9 * waves[index].age))
        }
        sinceKick += dt
        if u.beatHit > 0.5 {
            sinceKick = 0
            let knows = u.clockConfidence > 0
            // The beat was somewhere between this frame and the one before it, and `beat` has been
            // falling since.
            let age = knows ? min(u.beatPhase * 60 / max(u.bpm, 1), 0.1) : 0
            let isFirst = knows ? u.beatInBar < 0.5 : kicks % 4 == 0
            kicks += 1
            let strength = u.beat * exp(7 * age) * (isFirst ? 1.15 : 0.95)
            waves = [(age, strength)] + waves.prefix(3)
            push += strength * (1 - exp(-9 * age))
        }
        for (index, wave) in waves.enumerated() {
            frame.waveAge[index] = wave.age
            frame.waveStrength[index] = wave.strength
        }
        // By the Hits the densest part of a mix can have none for half a minute. The bands lead there, and
        // nothing stands still.
        let isLonely = u.clockConfidence > 0 ? 0 : simd_smoothstep(1, 2.5, sinceKick) * u.energy
        follow(&lonely, isLonely, up: 0.5, down: 0.5, dt)
        frame.lonely = 0.55 * lonely
        // Around a Drop they nearly hold still. The camera takes them through the picture then, and with a
        // push on top more of it flashes.
        let sweep = 0.3 + 0.7 * simd_smoothstep(0.3, 1.5, dropAge)
        lamps += Double((0.025 * dt + 0.09 * lonely * dt + 0.13 * push * sweep) * u.speed)
        turn += Double((0.012 * dt + 0.02 * push) * u.speed)
        film += Double((0.02 * dt + 0.03 * push) * u.speed)
        drift += Double(dt * u.speed)
        frame.turn = Float(turn.truncatingRemainder(dividingBy: 2 * .pi))
        frame.film = Float(film.truncatingRemainder(dividingBy: 1))
        // Every sine of it in the shaders has a tenth in front.
        frame.drift = Float(drift.truncatingRemainder(dividingBy: 20 * .pi))

        let falls = song(u, dt, into: &frame)
        camera(u, dt, push: push, falls: falls, into: &frame)
        studio(u, dt, palette, into: &frame)
        isFresh = false
        return frame
    }

    private mutating func listen(_ u: VizUniforms, _ spectrum: [Float], _ dt: Float) {
        let gain = max(u.sensitivity, 0)
        func heard(_ value: Float) -> Float {
            let value = min(max(value, 0), 1)
            return gain <= 1 ? value * gain : 1 - pow(1 - value, gain)
        }
        for index in bands.indices where spectrum.indices.contains(index) {
            follow(&bands[index], heard(spectrum[index]), up: 0.03, down: 0.28, dt)
        }
        follow(&bass, bands.prefix(12).reduce(0, +) / 12, up: 0.05, down: 0.3, dt)
        follow(&loud, min(4 * heard(u.level), 1), up: 0.4, down: 1.5, dt)
        follow(&lift, 0.5 + 0.75 * u.energy, up: 0.4, down: 1.2, dt)
        follow(&voice, u.vocal, up: 1.5, down: 1.5, dt)

        // A quiet part is an island of spikes in open water. The Energy takes some seconds to say so, and the
        // bass one hears at once.
        follow(&usualBass, u.bass, up: 6, down: 6, dt)
        sinceBass = u.bass > 0.5 * usualBass ? 0 : sinceBass + dt
        let calm = max(1 - simd_smoothstep(0.35, 0.72, u.energy), 0.8 * simd_smoothstep(0.8, 1.6, sinceBass))
        follow(&quiet, loud * calm, up: 0.9, down: dropAge < 2 ? 0.15 : 1.5, dt)
    }

    /// Goes on to the next shot. The Hits make a Section every 30 seconds, whatever the music does. So
    /// there it is the bass coming back that counts, and only a song that never does that goes by those.
    private mutating func go(to next: Int, knows: Bool, isRise: Bool, isDropOfRise: Bool, _ dt: Float) {
        sinceScene += dt
        if isFresh {
            scene = next
        } else if isDropOfRise {
            // The Rise has brought the shot of this Section already.
        } else if isRise || next != section && (knows || sinceScene > 45) {
            scene = max(scene + (isRise ? 1 : next - section), 0)
            sinceScene = 0
        }
        section = next
    }

    /// Builds, Drops, and how high the liquid stands. Says whether this is the frame of a Drop.
    private mutating func song(_ u: VizUniforms, _ dt: Float, into frame: inout Frame) -> Bool {
        let (isDrop, isDropOfRise) = (u.isDrop(after: sinceDrop), u.isDropOfRise(after: sinceDrop))
        sinceDrop = u.sinceDrop
        // Where only the Hits lead nobody knows of a Drop, but one can hear the bass come back.
        let isRise = u.riseHit > 0.5 && !isDrop && !isFresh
        dropAge = isDrop ? u.sinceDrop * 60 / max(u.bpm, 1) : isRise ? 0 : min(dropAge + dt, 100)
        if isDrop || isRise { dropForce = isDrop ? 1 : 0.7 }
        if isFresh { drops = max(Int(u.section), 0) } else if isDrop || isRise { drops += 1 }
        go(
            to: max(Int(u.section), 0), knows: u.clockConfidence > 0, isRise: isRise,
            isDropOfRise: isDropOfRise && u.isSinceRise(sinceScene), dt)

        // Without a Song Map a Drop comes when `build` is at about a half, so all of it has to be there
        // by then.
        let build = simd_smoothstep(0.03, 0.5, u.build)
        if build > 0, drawn.value < 0.02 || isFresh { figure = drops % 3 }
        let hasFallen = dropAge < 3
        let step = isFresh ? 100 : dt
        drawn.go(to: build, pace: hasFallen ? 12 : 2.5, dt: step)
        // It would go on toward 0 forever.
        if build == 0, drawn.value < 0.01 { drawn = Spring(value: 0) }
        tower.go(to: build, pace: hasFallen ? 11 : 2.5, damping: hasFallen ? 0.35 : 0.8, dt: step)
        // Every beat of it stretches what stands there.
        let beat = waves.first.map { $0.strength * exp(-5 * $0.age) } ?? 0
        frame.drawn = min(max(drawn.value, 0), 1)
        let closing = simd_smoothstep(0.5, 1, u.build) * frame.drawn
        // The camera only makes room for it where it moves.
        let room: Float = u.reduceMotion > 0.5 ? 0.85 : 1
        frame.tower = tower.value * (0.84 + 0.12 * beat + 0.1 * closing) * room
        frame.crown = closing * (0.6 + 0.4 * beat)
        frame.figure = Float(figure)
        frame.near = Self.near + 0.35 * frame.drawn

        frame.dropAge = dropAge
        frame.dropStrength = dropForce * exp(-1.4 * dropAge)
        // All of it at once, out of a dark Build, is a flash to macOS.
        let comes = simd_smoothstep(0, 0.3, dropAge)
        frame.shine = 1.15 * comes * dropForce * exp(-0.9 * dropAge) / max(u.p2, 1)
        // The first comes from the middle, the others from one side or the other.
        let from: [SIMD2<Float>] = [[0, 0], [-0.75, 0.1], [0.7, -0.25]]
        (frame.dropX, frame.dropY) = (from[(drops + 2) % 3].x, from[(drops + 2) % 3].y)

        let stays = 1 - frame.drawn
        frame.lift = lift
        frame.swell = 0.05 * loud * stays
        frame.idle = (1 - loud) * stays
        // Only on a pool that is flat there is room for a mirror image. Before that the spikes in front of
        // it cut it to pieces.
        frame.mirrors = simd_smoothstep(0.7, 0.88, frame.drawn)
        frame.mound = 0.06 + 0.45 * bass * stays + 0.36 * frame.drawn
        frame.waves = u.p1 * (0.026 - 0.008 * loud) * (1 + 0.6 * (frame.drawn + closing) + 0.5 * quiet)
        frame.filmStrength = min(u.p3 * u.p3 * (0.13 + 0.07 * voice), 0.7)
        return isDrop && !isFresh || isRise
    }

    /// Every Section has another shot.
    private mutating func camera(
        _ u: VizUniforms, _ dt: Float, push: Float, falls: Bool, into frame: inout Frame
    ) {
        let isCalm = u.reduceMotion > 0.5
        let isQuick = dropAge < 2
        let shot = Self.shots[isCalm ? 0 : scene % 3]
        let build = isCalm ? 0 : frame.drawn
        func to(_ usual: Float, _ low: Float) -> Float { usual + (low - usual) * build }
        // It glides with the beats, or the glide would drown them.
        let step = isFresh ? 100 : isQuick || build > 0 ? dt : 0.35 * dt + 0.5 * push
        let pace: Float = isQuick ? 3 : 2.2
        if falls, !isCalm { back.velocity += 2 }
        height.go(to: to(shot.height, Self.low.height), pace: pace, damping: 0.9, dt: step)
        let near: Float = isCalm ? 0 : 0.45 * quiet
        back.go(to: to(shot.back - near, Self.low.back), pace: pace, damping: 0.6, dt: step)
        look.go(to: to(shot.look, Self.low.look), pace: pace, dt: step)
        lens.go(to: to(shot.lens, Self.low.lens), pace: pace, dt: step)
        (frame.eyeHeight, frame.eyeBack) = (max(height.value, 0.6), max(back.value, 1.5))
        (frame.lookHeight, frame.lens) = (look.value, max(lens.value, 1))
    }

    /// Every Section has other lamps and other colors, and how far the pool goes is up to the window.
    private mutating func studio(
        _ u: VizUniforms, _ dt: Float, _ palette: PaletteWave, into frame: inout Frame
    ) {
        // Nine Sections until a shot has the same lamps again, and 36 until those have the same colors.
        let kind = Self.looks[(scene + scene / 3) % 3]
        (frame.lampShape, frame.lampRound) = (kind.shape, kind.round)
        (frame.lampFade, frame.lampGlow) = (kind.fade, kind.glow)

        // They change in one step, as lights on a stage do. A fade went through gray, on the very beat that
        // counts, and a tube on its way to a ring was a wide white pill and flashed.
        let isCut = isFresh || scene != shown
        shown = scene
        let isOwn = Int(u.palette + 0.5) == Palettes.own
        let wanted = isOwn ? Self.own[scene % Self.own.count] : Self.colors(palette, section: scene)
        // The colors of a Palette or a cover that somebody changes fade, but the last cover has to be gone
        // within a second.
        let fade = isCut ? 1 : 1 - exp(-dt / 0.15)
        for index in colors.indices { colors[index] += (wanted[index] - colors[index]) * fade }
        // A blue lamp is darker than a yellow one, and no Section may be brighter than another.
        let seen = simd_dot(wanted[0] + wanted[1], SIMD3(0.1063, 0.3576, 0.0361))
        let shot = Self.shots[u.reduceMotion > 0.5 ? 0 : scene % 3]
        light += (shot.light * kind.light * pow(0.48 / max(seen, 0.1), 0.55) - light) * fade
        let dim = u.p2 * light * (1 - 0.25 * frame.drawn)
        let angle = Float(lamps.truncatingRemainder(dividingBy: 2 * .pi))
        func lamp(_ number: Float, _ color: Int, _ strength: Float) -> (SIMD4<Float>, SIMD4<Float>) {
            let angle = angle + number * 2 * .pi / 5
            return (SIMD4(colors[color] * 18 * strength * dim, 0), SIMD4(sin(angle), cos(angle), 0, 0))
        }
        let flare = 1 + 0.25 * u.beat
        (frame.lampColor.a, frame.lampPlace.a) = lamp(0, 0, flare)
        (frame.lampColor.b, frame.lampPlace.b) = lamp(1, 1, flare)
        (frame.lampColor.c, frame.lampPlace.c) = lamp(2, 2, 0.75)
        (frame.lampColor.d, frame.lampPlace.d) = lamp(3, 0, flare)
        (frame.lampColor.e, frame.lampPlace.e) = lamp(4, 1, flare)
        // The one above is as bright as at 1 at the most, because its image covers half of the near pool.
        let above = (1 - frame.drawn) * (1 - 0.8 * quiet) / max(u.p2, 1)
        frame.lampColor.top = SIMD4(colors[2] * 2.4 * (1 - 0.5 * quiet) * dim * above, 0)
        frame.lampPlace.top = SIMD4(sin(0.3), cos(0.3), above, 0)
        // On a Drop the camera sweeps them through the picture. They are dimmer then, and come up behind the
        // wave, for a while brighter than they were. When they began brighter than that or came up sooner,
        // macOS took it for flashes in a very wide window.
        let swept = 0.4 / max(u.p2, 1)
        let flares = 0.7 + 0.2 * dropForce * exp(-0.5 * dropAge) / max(u.p2, 1)
        frame.behind = swept + (flares - swept) * simd_smoothstep(0.3, 2, dropAge)
        // It is the key light: a steep spike mirrors what is level with it.
        frame.wall = 0.34 - 0.10 * frame.drawn

        // As far as one sees at the distance of the middle. A square window has as many rings, closer
        // together. The more pool, the fewer spikes there are in it.
        let size = 1 + (u.p1 < 1 ? 0.25 : 0.42) * (1 - u.p1)
        frame.wide = 2.1 * max(u.resolution.x / max(u.resolution.y, 1), 0.9) * size
        frame.deep *= size
        // In a very wide window the lamps stand farther away, or there would be spikes behind them.
        frame.room = max(7, 1.15 * frame.wide)
        let island = 1 - 0.38 * quiet * (1 - frame.drawn)
        frame.wide *= island
        frame.deep *= island
    }

    /// The three lights for a Section, each as strong as its strongest channel can be and none a glare.
    static func colors(_ wave: PaletteWave, section: Int) -> [SIMD3<Float>] {
        let start = Float(section % 4) * 0.25
        func pure(_ t: Float) -> SIMD3<Float> {
            let color = simd_max(wave.color(t), SIMD3(repeating: 0.01))
            let full = color / color.max()
            let light = simd_dot(full, SIMD3(0.2126, 0.7152, 0.0722))
            return full * min(1, 0.62 / light)
        }
        let first = pure(start)
        return [first, pure(start + 0.45), simd_mix(first, SIMD3(repeating: 0.9), SIMD3(repeating: 0.7))]
    }

    /// On the first frame it is there at once.
    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (isFresh ? 1 : 1 - exp(-dt / (target > value ? up : down)))
    }
}
