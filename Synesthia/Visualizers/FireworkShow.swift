import Foundation
import simd

/// The crew of Fireworks: which shell goes up when, where, how large and of what kind, and what has become of it
/// since. All that burns, drifts and falls is worked out in Fireworks.metal, anew for every frame, from what is said
/// here about each shell.
///
/// **A shell is settled at its launch.** That is about a second before it opens, because it has to be up there on
/// the beat. The music goes on changing meanwhile, and a rocket that listened would jump about in the sky. So only
/// two things about it still move: how far it has come, and the beat that it opens on.
///
/// It takes the uniforms and nothing else, so it goes by the clock that they were made with.
///
/// Lengths are in heights of the picture. x is 0 in the middle, and y is 0 on the horizon.
nonisolated struct FireworkShow {
    /// What somebody has set in the options.
    struct Wishes: Equatable {
        var shells: Float = 1
        var smoke: Float = 1
        /// More than 0 is to the right.
        var wind: Float = 0.35
    }

    /// The number is what the shader goes by.
    enum Kind: Int, CaseIterable {
        /// A ball of colored stars that turn into another color. Large ones have a second ball inside.
        case peony
        /// The same with a long tail behind every star.
        case chrysanthemum
        /// A tilted ring, with a small ball in its middle.
        case ring
        /// Every star breaks into four that fly apart as a cross.
        case crossette
        /// Dim stars that end in hundreds of small bangs.
        case crackle
        /// Fourteen golden fronds.
        case palm
        /// Slow golden stars that hang down like branches and nearly reach the water.
        case willow
        /// No shell at all: stars that shoot up from the water at once. Whatever nobody saw coming gets one of these.
        case mine

        /// Nothing but charcoal, whatever the colors of the moment are.
        var isGolden: Bool { self == .palm || self == .willow }

        /// Seconds until the last star is out.
        var life: Float {
            switch self {
            case .peony: 2.2
            case .chrysanthemum: 2.4
            case .ring: 1.6
            case .crossette: 2.1
            case .crackle: 2.0
            case .palm: 2.5
            case .willow: 4.6
            case .mine: 1.15
            }
        }
    }

    /// What the music made of a shell when it left the ground.
    struct Order: Equatable {
        /// Which one it is. Everything random about it comes from this.
        var number: Int
        var kind: Kind
        /// Where it leaves the water, and where it opens.
        var from: SIMD2<Float>
        var apex: SIMD2<Float>
        /// How far its stars get.
        var size: Float
        var stars: Int
        /// The places of its two colors in the Palette.
        var first: Float
        var second: Float
        /// How much it crackles, 0 to 1.
        var crackle: Float
        var life: Float
    }

    struct Shell: Equatable {
        let order: Order
        /// The Count that it opens on. Nil where nobody knows the beat, and while it waits for a Drop.
        var beat: Double?
        /// The way up, 0 to 1, and how much of it goes by in a second.
        var rise: Float = 0
        var pace: Float
        /// Seconds since it got there.
        var waited: Float = 0
        /// It hangs from a parachute, for the Drop or for the beat that it gets if none comes.
        var isHeld = false
        /// How much of the flare burns that it is while it hangs there, 0 to 1. The shell opens out of that, and in the
        /// first frames its stars are still small and dim. When the flare went out at once, all that hung over the
        /// city was gone for one frame, right after the Pulse and on the Drop. Then it was a flash.
        var flare: Float = 0
        /// Seconds since it opened.
        var age: Float?
        /// Where that was.
        var place: SIMD2<Float> = .zero
        /// How much of its flash the beat allows it, 0 to 1.
        var light: Float = 1
        /// How hot its first moment is, 0 to 1. Out of the dark of a Build it swells instead.
        var burst: Float = 1
        /// How long that takes, in seconds of its `age`.
        var swelling: Float = 0.30
        /// How far it has come with that, 0 to 1.
        var swell: Float { simd_smoothstep(0, swelling, age ?? 0) }

        /// Where it is. A rocket is fast at first and all but stands at the top. If it has to wait there, it
        /// begins to fall.
        var at: SIMD2<Float> {
            if age != nil { return place }
            return risen - SIMD2(0, isHeld ? 0 : 0.05 * waited * waited)
        }

        /// The same without falling. The shader works this out as well, for the tail.
        var risen: SIMD2<Float> {
            let way = order.apex - order.from
            return order.from + SIMD2(way.x * rise, way.y * (1 - (1 - rise) * (1 - rise)))
        }

        /// When its last star is out, and a little later for the glitter that goes after that.
        var isOut: Bool { age.map { $0 > order.life * 1.12 + 0.3 } ?? false }
    }

    /// Smoke that a shell has left behind, or the thin column that its rocket did.
    struct Puff: Equatable {
        var at: SIMD2<Float>
        /// The foot of a column, and nil for the cloud of a shell.
        var foot: SIMD2<Float>?
        var size: Float
        var amount: Float
        var seed: Float
        var age: Float = 0
        /// 1, and on its way to 0 once there is too much smoke. See `mostPuffs`.
        var left: Float = 1

        /// How long it stays. A column is thin and is gone sooner.
        var life: Float { foot == nil ? 9 : 5 }
        /// How much of it can be seen, 0 to 1.
        var shows: Float {
            (1 - exp(-5 * age)) * exp(-0.20 * age) * max(1 - age / life, 0) * left
        }
    }

    /// Something bright enough to light the smoke, the houses and the water.
    struct Light: Equatable {
        var at: SIMD2<Float>
        var reach: Float
        var strength: Float
        /// As in the order of its shell, how far it has turned from one into the other, and how much of the white of
        /// the first moment is in it.
        var first: Float
        var second: Float
        var turned: Float
        var white: Float
    }

    /// What there is besides shells. Mirrored by `FireworksAir` in Fireworks.metal.
    struct Air: Equatable {
        /// Seconds of the show, in a circle of `circle`.
        var clock: Float = 0
        /// How far the haze has drifted, in the same circle.
        var drift: Float = 0
        /// Heights per second, at the top of the picture. More than 0 is to the right.
        var wind: Float = 0
        /// 0 to 1 while a Build takes the light away.
        var dark: Float = 0
        /// How loud it is, slowly.
        var glow: Float = 0
        /// How rough the water is, which is the bass.
        var chop: Float = 0
        /// The hi-hats at this moment.
        var hat: Float = 0
        /// Blue dusk, black night and violet haze, together 1.
        var dusk: Float = 1
        var night: Float = 0
        var haze: Float = 0
        /// Everything is this much smaller in a narrow window.
        var fit: Float = 1
        /// How many lights there are.
        var lights: Float = 0
        /// Where in `frame.music.past` this moment is, and how many beats a second has there.
        var now: Float = 0
        var beatsPerSecond: Float = 2
        /// How much smoke somebody wants.
        var smoke: Float = 1
    }

    /// How many shells there are in the sky at most, from the ground until they are out. No more are sent up, so none
    /// has to be taken away again. Mines aren't counted. They come on top of that, and are gone in a second.
    static let mostShells = 72
    /// More puffs than this, and the oldest fade within a second. It is what two shells on every beat leave behind in
    /// fast music.
    static let mostPuffs = 96
    /// How many shells light the smoke.
    static let mostLights = 16
    /// Everything that moves evenly starts over after so many seconds. All of it fits into this a whole number
    /// of times, so nobody sees it.
    static let circle = 1024.0
    /// How long a rocket takes to the top.
    static let lift = 1.1
    /// A rocket that has come this far may open if it must.
    static let least: Float = 0.42
    /// How long a rocket waits for a beat that doesn't come.
    static let patience: Float = 0.9
    /// How many wait for a Drop at most.
    static let mostHeld = 16
    /// How many a Hit opens at most.
    static let mostPerHit = 6
    /// Above this it is loud, and the sky may not stay empty where nobody hears a beat.
    static let loud: Float = 0.55

    private(set) var shells: [Shell] = []
    private(set) var puffs: [Puff] = []
    private(set) var air = Air()

    private var wishes = Wishes()
    private var launched = 0
    /// The next beat of the Count that has no rocket yet. Nil before the first frame and where nobody knows the beat.
    private var next: Double?
    private var hasBegun = false
    /// Where nobody knows the beat: what goes up next, and in how many seconds.
    private var turn = Cue()
    private var untilTurn: Float = 0
    private var clock = 0.0
    private var drift = 0.0
    private var sinceDrop = Float.infinity
    /// Seconds since something opened, and since a Pulse.
    private var sinceOpening: Float = 100
    private var sincePulse: Float = 100
    private var bass: Float = 0
    private var middle: Float = 0
    private var treble: Float = 0
    private var energy: Float = 0
    /// What a shell that opens now gets.
    private var swelling: Float = 0.30
    /// Which of the `formations` the next Drop has.
    private var formation = 0

    // MARK: - Once per frame

    /// Takes the show on to the next frame. `now` is that of `frame.music`.
    mutating func advance(_ u: VizUniforms, _ wishes: Wishes = Wishes(), now: Float = 0) {
        self.wishes = wishes
        let dt = min(max(u.dt, 0), 0.1)
        let step = dt * Self.pace(u)
        // A third of a second at a high Speed as well, or a Drop is close to a flash there.
        swelling = 0.30 * max(Self.pace(u), 1)
        listen(u, dt)
        guard hasBegun else {
            begin(u)
            breathe(u, dt, step, now: now, isFirst: true)
            return
        }
        let isDrop = SongMoment.isDrop(u.sinceDrop, after: sinceDrop)
        sinceDrop = u.sinceDrop
        sinceOpening += dt
        let silence = sincePulse + dt
        sincePulse = u.beatHit > 0.5 ? 0 : silence

        handOver(u)
        move(u, dt, step)
        if isDrop { drop(u) }
        if u.clockConfidence > 0 {
            open(u)
            launch(u)
        } else {
            openByEar(u, dt, after: silence)
            launchByEar(u, dt)
        }
        hold(u)
        breathe(u, dt, step, now: now)
    }

    private static func isCalm(_ u: VizUniforms) -> Bool { u.reduceMotion > 0.5 }

    /// How fast stars fly and burn. At three times the Speed nothing would be left to see of one after half a second,
    /// so it gets only some of that. With Reduce Motion everything takes its time.
    static func pace(_ u: VizUniforms) -> Float {
        min(max(pow(max(u.speed, 0.05), 0.6), 0.45), 1.7) * (isCalm(u) ? 0.7 : 1)
    }

    /// Two thirds of the way in `up` or `down` seconds.
    private static func follow(
        _ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float
    ) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }

    /// The show by ear is made for the Energy where nobody listens. While somebody does, a loud song has about half of that
    /// until the drums are heard.
    private static func energy(_ u: VizUniforms) -> Float {
        u.listens > 0.5 && u.clockConfidence == 0 ? min(2 * u.energy, 1) : u.energy
    }

    /// The bands, slowly enough for a shell to be made of them. Sensitivity lifts what is quiet.
    private mutating func listen(_ u: VizUniforms, _ dt: Float) {
        func heard(_ value: Float) -> Float {
            let value = min(max(value, 0), 1)
            return u.sensitivity <= 1 ? value * u.sensitivity : 1 - pow(1 - value, u.sensitivity)
        }
        Self.follow(&bass, simd_smoothstep(0.18, 0.72, heard(u.bass)), up: 0.08, down: 0.7, dt)
        Self.follow(&middle, simd_smoothstep(0.03, 0.38, heard(u.mid)), up: 0.12, down: 0.8, dt)
        Self.follow(&treble, simd_smoothstep(0.02, 0.30, heard(u.treble)), up: 0.05, down: 0.7, dt)
        Self.follow(&energy, max(Self.energy(u), 0.7 * u.level), up: 0.25, down: 1.2, dt)
        Self.follow(&air.hat, heard(u.trebleBeat), up: 0.01, down: 0.09, dt)
    }

    // MARK: - What is up there

    private mutating func move(_ u: VizUniforms, _ dt: Float, _ step: Float) {
        for index in shells.indices {
            if let age = shells[index].age {
                shells[index].age = age + step
                shells[index].flare *= exp(-14 * min(step, dt))
                continue
            }
            var shell = shells[index]
            if shell.isHeld {
                shell.pace = 0.62 * max(1.04 - shell.rise, 0) * Self.pace(u)
            } else {
                // As fast as it takes to be there on its beat. When the clock changes its mind about that, this is
                // all that changes. It gets slower toward the end, so it doesn't stop with a jerk.
                let left = shell.beat.map { max(Self.seconds(to: $0, u), 0.12) }
                let wanted = left.map { (1 - shell.rise) / $0 } ?? Self.pace(u) / Float(Self.lift)
                shell.pace += (wanted - shell.pace) * (1 - exp(-dt / 0.09))
            }
            shell.rise = min(shell.rise + shell.pace * dt, 1)
            if shell.isHeld {
                shell.flare = simd_smoothstep(0.80, 1, shell.rise)
            } else if shell.rise > 0.97 {
                shell.waited += dt
            }
            shells[index] = shell
        }
        shells.removeAll(where: \.isOut)

        for index in puffs.indices {
            puffs[index].age += step
            // Higher up there is more wind.
            let drift = Self.wind(wishes.wind, at: puffs[index].at.y) * step
            puffs[index].at.x += drift
            puffs[index].at.y += 0.004 * step
            puffs[index].foot?.x += 0.4 * drift
            if index < puffs.count - Self.mostPuffs { puffs[index].left -= dt }
        }
        puffs.removeAll { $0.age > $0.life || $0.left <= 0 }
    }

    /// Heights per second.
    static func wind(_ option: Float, at height: Float) -> Float { option * (0.02 + 0.13 * max(height, 0)) }

    /// Until a beat of the Count, or below 0 if that has gone by.
    private static func seconds(to beat: Double, _ u: VizUniforms) -> Float {
        Float((beat - Double(u.beats)) * 60 / Double(u.bpm))
    }

    /// Somebody has found the beat, or lost it, and there are rockets in the air.
    private mutating func handOver(_ u: VizUniforms) {
        let (isLed, now) = (u.clockConfidence > 0, Double(u.beats).rounded(.down))
        guard isLed != (next != nil) else { return }
        next = isLed ? now + 1 : nil
        // It is found with a beat, unless that one's Pulse was left out, and whatever is up opens on it.
        let first = u.beatHit > 0.5 ? now : now + 1
        // Those that hang there go by `hold`, which finds that they have no beat.
        for index in shells.indices where shells[index].age == nil {
            let isUp = shells[index].rise > Self.least
            shells[index].beat = isLed && !shells[index].isHeld ? first + (isUp ? 0 : 1) : nil
        }
    }

    // MARK: - What opens

    /// Opens what is due on this beat. Nothing opens between two beats, unless there are none.
    private mutating func open(_ u: VizUniforms) {
        guard u.beatHit > 0.5 else {
            // The Pulse of its beat can be left out, if that came too soon after a Hit. Then a shell waits for the
            // next one, but not for long.
            guard sinceOpening > 0.34 else { return }
            let due = shells.compactMap { $0.age == nil ? $0.beat : nil }.min()
            guard let due, -Self.seconds(to: due, u) > Self.patience else { return }
            for index in shells.indices where shells[index].age == nil && shells[index].beat == due {
                // It opens softly, because nothing says how often that comes.
                open(index, age: 0, light: 0.45)
            }
            return
        }
        let beat = Double(u.beats).rounded(.down)
        let age = u.beatPhase * 60 / u.bpm * Self.pace(u)
        var opened = 0
        for index in shells.indices where shells[index].age == nil {
            guard let due = shells[index].beat, due <= beat else { continue }
            if shells[index].rise < Self.least {
                shells[index].beat = beat + 1
            } else {
                open(index, age: age, light: Self.light(u))
                opened += 1
            }
        }
        // Whoever learns of a Drop when it comes has sent no rockets for the next two beats.
        if opened == 0, u.sinceDrop > 0.5, u.sinceDrop < 4, !Self.isCalm(u) { mines(u, age: age) }
    }

    /// The same where only the Hits lead. Rockets come up one after the other there, and a Hit opens all that are up.
    /// So the longer none came, the more it opens.
    ///
    /// Nobody hears every kick in a loud mix, and the Hits were rarest where most goes on. After a Drop the sky was
    /// emptier than in the break before it. So while it is loud, small groups open softly by themselves, at the tempo
    /// of the last Hits that were less than a second apart. That is a guess, and not where the beats are.
    private mutating func openByEar(_ u: VizUniforms, _ dt: Float, after silence: Float) {
        let isCalm = Self.isCalm(u)
        let ready = shells.indices.filter { shells[$0].age == nil && shells[$0].rise > Self.least }
            .sorted { (shells[$0].waited, shells[$0].rise) > (shells[$1].waited, shells[$1].rise) }
        if u.beatHit > 0.5 {
            for index in ready.prefix(isCalm ? 1 : Self.mostPerHit) {
                open(index, age: 0, light: Self.light(u))
            }
            // One that nobody saw coming.
            if !isCalm, energy > 0.3, ready.isEmpty || silence > 1.25 { mines(u, age: 0) }
            return
        }
        guard sinceOpening > 0.34 else { return }
        if energy > Self.loud, !isCalm {
            // Where kicks are more than 0.7 s apart, one in between.
            let period = 60 / u.bpm > 0.7 ? 30 / u.bpm : 60 / u.bpm
            let beats = (sincePulse - 0.06) / period, before = beats - dt / period
            guard beats > 1, beats.rounded(.down) > before.rounded(.down) else { return }
            for index in ready.prefix(Self.mostPerHit) where shells[index].rise > 0.75 {
                open(index, age: 0, light: 0.6)
            }
        } else {
            let wait = u.beatStrength > 0 ? Self.patience : u.trebleHit > 0.5 ? 0 : 0.15
            for index in ready.prefix(2) where shells[index].waited > wait {
                open(index, age: 0, light: 0.45)
            }
        }
    }

    /// Sixteen white hot ones at once out of a dark sky would be a flash, for macOS's detector as well. Without a Song
    /// Map a Build takes away as little as three quarters of the light, and a quarter of the heat was too much then.
    private var burst: Float { 1 - simd_smoothstep(0, 0.6, air.dark) }

    /// How much of its flash a shell gets on a beat.
    private static func light(_ u: VizUniforms) -> Float { 0.1 + 0.9 * max(u.beat, u.beatStrength) }

    private mutating func open(_ index: Int, age: Float, light: Float) {
        var shell = shells[index]
        shell.place = shell.at
        let hasHung = shell.isHeld
        (shell.age, shell.light, shell.isHeld) = (age, light, false)
        (shell.burst, shell.swelling) = (burst, swelling)
        shells[index] = shell
        sinceOpening = 0
        // Whatever has hung there for a while came up through smoke that is wide and torn by now.
        smoke(shell, trail: hasHung ? 1.6 : 0)
    }

    /// `trail` is how old the column of its rocket was when it opened.
    private mutating func smoke(_ shell: Shell, trail: Float = 0) {
        let order = shell.order
        let amount: Float =
            switch order.kind {
            case .willow: 0.75
            case .palm: 0.85
            case .mine: 0.35
            case .ring: 0.6
            default: 1
            }
        let (at, seed) = (shell.place, Float(order.number % 4096))
        var age = shell.age ?? 0
        if order.kind == .mine { age += 0.2 }
        puffs.append(
            Puff(
                at: order.kind == .mine ? at + SIMD2(0, 0.35 * order.size) : at, size: order.size,
                amount: amount, seed: seed, age: age))
        if order.kind != .mine {
            puffs.append(
                Puff(at: at, foot: order.from, size: 0.007, amount: 0.8, seed: seed, age: age + trail))
        }
    }

    /// The Drop opens everything that waits for it, and fires a row of mines across the water. Nobody may have known
    /// of it until a moment ago, so all of it is as old as the Drop is.
    private mutating func drop(_ u: VizUniforms) {
        let (now, isCalm) = (Double(u.beats).rounded(.down), Self.isCalm(u))
        let age = max(u.sinceDrop, 0) * 60 / u.bpm * Self.pace(u)
        for index in shells.indices where shells[index].age == nil {
            let isDue = shells[index].isHeld || (shells[index].beat ?? now) <= now
            if isDue, shells[index].rise > 0.6 {
                open(index, age: age, light: isCalm ? 0.4 : 1)
            } else if shells[index].isHeld {
                // It has only just left, and goes on with the next beat.
                (shells[index].isHeld, shells[index].beat) = (false, now + 1)
            }
        }
        guard !isCalm else { return }
        for place in stride(from: -0.8, through: 0.8, by: 0.32) as StrideThrough<Float> {
            mine(u, x: place, age: age, light: 0.5)
        }
        // While it was a Build the next beats got none.
        guard let next, next > now else { return }
        for beat in stride(from: now + 1, to: next, by: 1) where !shells.contains(where: { $0.beat == beat })
        {
            send(for: beat, u)
        }
    }

    // MARK: - What goes up

    /// Which turn it is in the program.
    private struct Cue {
        var beat = 0
        var inBar = 0
        var bar = 0
        /// Which one of how many that go up together.
        var index = 0
        var total = 2
    }

    /// Rockets for the beats to come.
    private mutating func launch(_ u: VizUniforms) {
        guard var beat = next else { return }
        // After a time in which nobody looked, many beats have gone by.
        beat = max(beat, Double(u.beats).rounded(.down) + 1)
        while Self.seconds(to: beat, u) <= Float(Self.lift) / Self.pace(u) {
            send(for: beat, u)
            beat += 1
        }
        next = beat
    }

    private mutating func send(for beat: Double, _ u: VizUniforms) {
        // One that can't make it stays on the ground.
        let left = Self.seconds(to: beat, u)
        if left >= 0.4 / Self.pace(u) { fire(for: beat, u, pace: 1 / left) }
    }

    private mutating func fire(for beat: Double, _ u: VizUniforms, pace: Float) {
        let perBar = max(Int(u.beatsPerBar), 1)
        // In beats since the bar of this moment began.
        let place = Int(u.beatInBar) + Int(beat - Double(u.beats).rounded(.down))
        let bars = Int((Double(place) / Double(perBar)).rounded(.down))
        var cue = Cue(beat: Int(beat), inBar: place - bars * perBar, bar: Int(u.bar) + bars)
        cue.total = number(cue, perBar: perBar, beat: beat, u)
        for index in 0..<max(min(cue.total, Self.mostShells - shells.count), 0) {
            cue.index = index
            shells.append(Shell(order: order(cue, u), beat: beat, pace: pace))
        }
    }

    /// How many go up for a beat. As many on every beat, or nobody could tap along.
    private func number(_ cue: Cue, perBar: Int, beat: Double, _ u: VizUniforms) -> Int {
        let isFirst = cue.inBar == 0
        let ahead = Float(beat) - u.beats
        // A Song Map says when the next Drop is, and then the beats after it have theirs in time. The last one can be
        // less than 32 beats ago as well.
        let sinceNext = u.toDrop < 32 ? ahead - u.toDrop : -.infinity
        if Self.isCalm(u) {
            // What hangs there opens on the Drop, and that is the one of this bar.
            return isFirst && !(abs(sinceNext) < 0.5 && shells.contains(where: \.isHeld)) ? 1 : 0
        }
        let after = Float(0.5)..<32
        if Self.isBuild(u), !after.contains(sinceNext) { return isFirst ? 1 : 0 }
        let isAfterDrop = after.contains(sinceNext) || after.contains(u.sinceDrop + ahead)
        // When little goes on, every other beat has one, and in a bar of three the first.
        if energy < 0.3 { return perBar.isMultiple(of: 2) ? 1 - cue.inBar % 2 : isFirst ? 1 : 0 }
        // A wide window has more sky to fill.
        let wanted = (isAfterDrop ? 3 : 2) * wishes.shells * Self.wide(u)
        // At a low Speed everything stays up there for longer, and in fast music there are more beats.
        let most = (Self.mostPerSecond(u) * 60 / u.bpm).rounded(.down)
        return min(max(Int(min(wanted.rounded(), most)), 1), 6)
    }

    /// Without a Song Map a Drop comes when `build` is at about a half, and that goes on fading for a while.
    private static func isBuild(_ u: VizUniforms) -> Bool { u.build > 0.03 && u.sinceDrop > 4 }

    /// So many that there are `mostShells` of them. From the ground until its last star is out, one takes 4.3 seconds.
    private static func mostPerSecond(_ u: VizUniforms) -> Float { Float(mostShells) * pace(u) / 4.3 }

    private static func wide(_ u: VizUniforms) -> Float {
        max(u.resolution.x / max(u.resolution.y, 1) / 1.9, 1)
    }

    /// Where nobody knows the beat, one goes up after the other, and the more goes on, the sooner the next.
    private mutating func launchByEar(_ u: VizUniforms, _ dt: Float) {
        untilTurn -= dt
        // A Hit opens six of them. As long as that many wait up there, no more are sent.
        guard untilTurn <= 0, shells.count < Self.mostShells,
            shells.count(where: { $0.age == nil && $0.waited > 0 }) < Self.mostPerHit
        else { return }
        untilTurn = (0.7 + 0.6 * Self.chance(launched, 40)) / rate(u)
        shells.append(Shell(order: order(turn, u), pace: Self.pace(u) / Float(Self.lift)))
        takeTurns(u)
    }

    private mutating func takeTurns(_ u: VizUniforms) {
        turn.index += 1
        guard turn.index >= turn.total else { return }
        turn.beat += 1
        (turn.inBar, turn.bar) = (turn.beat % 4, turn.beat / 4)
        (turn.index, turn.total) = (0, Self.isCalm(u) ? 1 : energy > Self.loud || Self.wide(u) > 1.4 ? 3 : 2)
    }

    /// Shells a second where nobody knows the beat.
    private func rate(_ u: VizUniforms) -> Float {
        if Self.isCalm(u) { return 0.5 }
        guard energy > 0.3 else { return 1 }
        let wanted = 2.2 + 6.3 * simd_smoothstep(0.45, 1.0, energy)
        return min(wanted * wishes.shells * Self.wide(u), Self.mostPerSecond(u))
    }

    /// During a Build more and more rockets climb up and stay there, side by side over the city. If the Drop
    /// doesn't come, they open on the next beats, two on each.
    private mutating func hold(_ u: VizUniforms) {
        let held = shells.indices.filter { shells[$0].isHeld && shells[$0].beat == nil }
        guard u.clockConfidence > 0 else {
            // The music has stopped, or it is something else now. No Drop will come, and nobody knows a beat for them.
            guard sinceOpening > 0.6 else { return }
            for index in held.prefix(2) { open(index, age: 0, light: 0.45) }
            return
        }
        guard u.build > 0.03 else {
            for (place, index) in held.enumerated() {
                shells[index].beat = Double(u.beats).rounded(.down) + 1 + Double(place / 2)
            }
            return
        }
        let wanted = Self.isCalm(u) ? 1 : min(Int(2 + 24 * u.build), Self.mostHeld)
        guard Self.isBuild(u), held.count < wanted, shells.count + 2 <= Self.mostShells, u.beatHit > 0.5
        else { return }
        // Another one than last time, because this is the moment that people remember.
        if held.isEmpty { formation += 1 }
        for place in held.count..<min(held.count + 2, wanted) {
            var order = order(Cue(beat: place, inBar: 1, total: 3), u)
            let formation = Self.pick(formation, of: Self.formations)
            // From the middle to the sides and back, so that it is whole at any time.
            let x = 2 * Self.spread(place) - 1, isLarge = place == 0
            let y = formation.height(x, place) + 0.05 * (Self.chance(order.number, 3) - 0.5)
            order.apex = SIMD2((isLarge ? formation.middle : x) * Self.reach(u), y)
            order.from = SIMD2(formation.foot(order.apex.x, place), 0)
            order.kind =
                isLarge
                ? formation.large : [.chrysanthemum, .peony, .crackle, .willow, .crossette][place % 5]
            order.size = (isLarge ? 0.42 : (0.17 + 0.07 * bass) * formation.share(x, place)) * air.fit
            order.stars = Self.stars(order.kind, order.size, middle)
            // Next to one another they have different ones.
            (order.first, order.second) =
                order.kind.isGolden ? (0, 0.125) : Self.pick(place, of: act(u).colors)
            order.life = order.kind.life * (isLarge ? 1.15 : 1)
            shells.append(Shell(order: order, pace: 0.6, isHeld: true))
        }
    }

    /// How rockets hang in the sky before a Drop. There are as many in each, with about as much light. `x` and `middle`
    /// are from -1 to 1. An even `place` belongs to one half of the crew and an odd one to the other.
    private struct Formation: Sendable {
        typealias Shape = @Sendable (_ x: Float, _ place: Int) -> Float
        /// The large one that is there first, and where. That is halfway between the places of two others.
        let large: Kind
        let middle: Float
        let height: Shape
        /// Where on the water one took off, in heights, if it hangs there.
        var foot: Shape = { x, _ in 0.55 * x }
        /// How large it is, next to the others.
        var share: Shape = { _, _ in 1 }
    }

    private static let formations = [
        // Two fans from the sides that cross.
        Formation(
            large: .chrysanthemum, middle: 0.0625,
            height: { x, place in 0.44 + (place % 2 == 0 ? 0.13 : -0.13) * x },
            foot: { x, place in 0.25 * x + (place % 2 == 0 ? -0.34 : 0.34) }),
        // An arch.
        Formation(large: .willow, middle: 0, height: { x, _ in 0.53 - 0.20 * x * x }),
        // A flight of stairs, up to the largest.
        Formation(
            large: .palm, middle: 0.5625, height: { x, _ in 0.41 + 0.13 * x }, foot: { x, _ in x - 0.12 },
            share: { x, _ in 1 + 0.35 * x }),
        // A valley, open in the middle.
        Formation(
            large: .willow, middle: -0.4375, height: { x, _ in 0.32 + 0.22 * abs(x).squareRoot() },
            foot: { x, _ in 0.30 * x }, share: { x, _ in 0.75 + 0.5 * abs(x) }),
    ]

    // MARK: - Of what kind

    /// What half of a Section is played with. Its lists go from little middle to a lot.
    private struct Act {
        let large: [[Kind]]
        let small: [[Kind]]
        /// Pairs of colors, as places in the Palette.
        let colors: [(Float, Float)]
        var hasRings = false
    }

    /// Two for each hour of the night.
    private static let acts = [
        // Red, gold and blue, as everybody knows it.
        Act(
            large: [[.willow, .peony], [.peony, .willow], [.chrysanthemum, .palm, .peony]],
            small: [
                [.palm, .peony], [.peony, .chrysanthemum, .crackle, .palm],
                [.chrysanthemum, .crossette, .peony, .palm, .crackle],
            ],
            colors: [(0.25, 0), (0, 0.25), (0.625, 0)], hasRings: true),
        // Green and gold.
        Act(
            large: [[.willow], [.palm, .peony], [.crossette, .chrysanthemum]],
            small: [
                [.peony, .palm], [.crackle, .peony, .chrysanthemum],
                [.crossette, .chrysanthemum, .crackle, .peony],
            ],
            colors: [(0.875, 0), (0, 0.875), (0.75, 0.625)]),
        // Charcoal, and blue against it.
        Act(
            large: [[.willow], [.willow, .chrysanthemum], [.chrysanthemum, .willow]],
            small: [[.palm, .crackle], [.crackle, .palm, .peony], [.crackle, .chrysanthemum, .peony]],
            colors: [(0, 0.125), (0.625, 0.75), (0.125, 0.25)]),
        // Pink and violet.
        Act(
            large: [[.willow, .peony], [.peony, .willow], [.peony, .chrysanthemum]],
            small: [
                [.palm, .peony], [.peony, .crossette, .chrysanthemum],
                [.crossette, .peony, .crackle, .chrysanthemum],
            ],
            colors: [(0.375, 0.5), (0.5, 0.375), (0, 0.375)], hasRings: true),
        // Violet, aqua and gold.
        Act(
            large: [[.willow, .peony], [.peony, .willow], [.crossette, .chrysanthemum]],
            small: [
                [.palm, .peony], [.crossette, .peony, .chrysanthemum],
                [.crossette, .crackle, .chrysanthemum, .palm, .peony],
            ],
            colors: [(0.5, 0.75), (0.75, 0.5), (0, 0.5)], hasRings: true),
        // Embers.
        Act(
            large: [[.willow], [.palm, .willow], [.chrysanthemum, .palm]],
            small: [
                [.palm, .crackle], [.palm, .crackle, .peony], [.crackle, .crossette, .chrysanthemum, .peony],
            ],
            colors: [(0.25, 0.125), (0.5, 0), (0.125, 0.5)]),
    ]

    /// Without a Song Map a Section is half a minute, and the same colors for that long are too many. So another act
    /// begins in the middle of it, in the same hour.
    private func act(_ u: VizUniforms) -> Act {
        Self.pick(2 * Int(u.section) + (u.sectionPhase < 0.5 ? 0 : 1), of: Self.acts)
    }

    /// The two colors that go with everything else at the moment, as places in the Palette.
    func colors(_ u: VizUniforms) -> (Float, Float) { act(u).colors[0] }

    /// Where the first shell of a beat opens, from -1 to 1 and in heights. One is far from the next, and seven of
    /// them fit into no bar, so a picture comes back after seven bars at the earliest.
    private static let places: [(Float, Float)] = [
        (-0.64, 0.41), (0.46, 0.47), (-0.24, 0.50), (0.84, 0.37), (-0.88, 0.46), (0.18, 0.37), (0.68, 0.50),
    ]
    /// The same for the large one on the first of a bar.
    private static let middles: [(Float, Float)] = [
        (-0.20, 0.45), (0.28, 0.43), (-0.38, 0.44), (0.08, 0.46), (0.40, 0.44),
    ]

    /// Settles everything about a shell. Bass says how large, the middle of what kind, and treble how much it
    /// crackles.
    private mutating func order(_ cue: Cue, _ u: VizUniforms) -> Order {
        launched += 1
        let number = launched
        func chance(_ salt: Int) -> Float { Self.chance(number, salt) }
        let act = act(u)
        let isLarge = cue.index == 0 && cue.inBar == 0

        let much = min(Int(3 * middle), 2)
        let kinds = (isLarge ? act.large : act.small)[much]
        var kind = Self.pick(isLarge ? cue.bar : cue.beat + cue.bar + 2 * cue.index, of: kinds)
        if isLarge, energy < 0.3 { kind = .willow }
        // A ring is a thin line. Two of them that cross are a tangle, so there is one in every other bar.
        if act.hasRings, much > 0, cue.index == 0, cue.inBar == 2, cue.bar.isMultiple(of: 2) { kind = .ring }

        // The first is a voice and the second an answer: smaller, on the other side, and lower if that was high. Two
        // that were alike to either side of the middle looked like a pair of eyes.
        var (x, y) = isLarge ? Self.pick(cue.bar, of: Self.middles) : Self.pick(cue.beat, of: Self.places)
        var share: Float = 1.18
        if cue.total > 2 {
            // Side by side over the whole width, and somewhere else than those of the last beats.
            let slot = (cue.index + (isLarge ? cue.total / 2 : cue.beat)) % cue.total
            x = 2 * (Float(slot) + Self.spread(cue.beat & 7)) / Float(cue.total) - 1
            if !isLarge { y = 0.33 + 0.20 * chance(9) }
            share = [1.15, 0.72, 0.95, 0.66, 1.0, 0.78][cue.index % 6]
        } else if cue.index == 1 {
            x += (x > 0 ? -1 : 1) * (0.62 + 0.46 * chance(7))
            y = y > 0.44 ? 0.30 + 0.07 * chance(9) : 0.46 + 0.07 * chance(9)
            share = 0.74
        }
        let reach = Self.reach(u)
        let apex = SIMD2(x * reach + 0.06 * (chance(1) - 0.5), y + 0.04 * (chance(2) - 0.5))

        // Bass is what one feels in the stomach. When little goes on there are few shells, and each has the sky to
        // itself.
        let loud = 0.62 + 0.48 * bass + 0.24 * (1 - simd_smoothstep(0.15, 0.4, energy))
        var size = (isLarge ? 0.285 : 0.190 * share) * loud * (0.95 + 0.10 * chance(4)) * air.fit
        // Without a clock nobody knows of a Drop, and then it is by how loud it is.
        if u.sinceDrop < 32 || u.clockConfidence == 0 && energy > Self.loud { size *= 1.10 }
        if Self.isCalm(u) { size *= 1.25 }
        // With more of them each is smaller, or there would be no sky left.
        size *= min(pow(1.4 / max(wishes.shells, 0.5), 0.35), 1.1)

        // Willows and palms are nothing but charcoal, which burns golden.
        let colors =
            kind.isGolden
            ? (0, 0.125) : Self.pick(cue.bar + cue.inBar % 2 + cue.index, of: act.colors)
        return Order(
            number: number, kind: kind, from: SIMD2(0.62 * apex.x + 0.02 * (chance(5) - 0.5), 0), apex: apex,
            size: size, stars: Self.stars(kind, size, middle), first: colors.0, second: colors.1,
            crackle: treble, life: kind.life * (0.92 + 0.16 * chance(6)) * (isLarge ? 1.08 : 1))
    }

    /// The more goes on in the middle, the denser it is.
    static func stars(_ kind: Kind, _ size: Float, _ middle: Float) -> Int {
        let dense = (0.65 + 0.35 * middle) * min(max(size / 0.22, 0.6), 1.5)
        return switch kind {
        case .peony: Int(330 * dense)
        case .chrysanthemum: Int(230 * dense)
        case .ring: Int(150 * dense)
        case .crossette: 4 * Int(24 * dense)
        case .crackle: Int(200 * dense)
        case .palm: 14 * Int(8 * dense)
        case .willow: Int(180 * dense)
        case .mine: Int(70 * dense)
        }
    }

    /// How far to either side of the middle shells open.
    private static func reach(_ u: VizUniforms) -> Float {
        0.43 * u.resolution.x / max(u.resolution.y, 1)
    }

    /// Two of them, somewhere else each time.
    private mutating func mines(_ u: VizUniforms, age: Float) {
        let x = 0.25 + 0.5 * Self.chance(launched, 41)
        mine(u, x: x, age: age, light: 0.5 * Self.light(u))
        mine(u, x: x - 1, age: age, light: 0.5 * Self.light(u))
    }

    /// Straight up from the water, and there at once. `x` is from -1 to 1.
    private mutating func mine(_ u: VizUniforms, x: Float, age: Float, light: Float) {
        launched += 1
        let at = SIMD2(x * Self.reach(u), 0)
        let size = 0.30 * (0.7 + 0.4 * bass) * air.fit * (0.85 + 0.30 * Self.chance(launched, 42))
        let order = Order(
            number: launched, kind: .mine, from: at, apex: at, size: size,
            stars: Self.stars(.mine, 0.2, middle), first: Self.pick(launched, of: act(u).colors).0, second: 0,
            crackle: treble, life: Kind.mine.life)
        let shell = Shell(
            order: order, rise: 1, pace: 0, age: age, place: at, light: light, burst: burst,
            swelling: swelling)
        shells.append(shell)
        sinceOpening = 0
        smoke(shell)
    }

    // MARK: - The first frame

    /// Whoever comes in finds a show that is under way: shells that have just opened, smoke of the ones before, and
    /// rockets for the next beats.
    private mutating func begin(_ u: VizUniforms) {
        hasBegun = true
        air.fit = Self.fit(u)
        // So that it isn't always the same one that somebody sees first.
        formation = Int(u.section)
        (bass, middle, energy) = (max(bass, 0.4), max(middle, 0.35), max(energy, Self.energy(u), 0.35))
        (sinceDrop, sinceOpening) = (u.sinceDrop, 0)
        let (pace, lift) = (Self.pace(u), Float(Self.lift))
        if u.clockConfidence > 0 {
            let first = Double(u.beats).rounded(.down)
            for back in (0..<14).reversed() {
                let beat = first - Double(back)
                fire(for: beat, u, pace: 0)
                openEarlier(-Self.seconds(to: beat, u) * pace)
            }
            next = first + 1
            while let beat = next, Self.seconds(to: beat, u) <= lift / pace {
                fire(for: beat, u, pace: pace / lift)
                let rise = max(1 - Self.seconds(to: beat, u) * pace / lift, 0)
                for index in shells.indices where shells[index].beat == beat { shells[index].rise = rise }
                next = beat + 1
            }
        } else {
            let gap = 1 / rate(u)
            for index in 0..<Int((7 + lift / pace) / gap) {
                shells.append(Shell(order: order(turn, u), pace: pace / lift))
                takeTurns(u)
                // Seconds since it was at the top, or below 0 if it is still on its way.
                let since = 7 - Float(index) * gap
                if since < 0 {
                    shells[shells.count - 1].rise = max(1 + since * pace / lift, 0)
                } else {
                    // Two at a time, twice a second, as if there had been Hits.
                    openEarlier(((2 * since).rounded(.down) + 0.3) / 2 * pace)
                }
            }
        }
        // Nobody has seen any of it yet, so the oldest can go at once.
        puffs.removeFirst(max(puffs.count - Self.mostPuffs, 0))
        for index in puffs.indices {
            puffs[index].at.x += Self.wind(wishes.wind, at: puffs[index].at.y) * puffs[index].age
        }
    }

    /// All that is up there has opened so long ago.
    private mutating func openEarlier(_ age: Float) {
        for index in shells.indices where shells[index].age == nil {
            shells[index].rise = 1
            open(index, age: age, light: 0.6)
        }
        shells.removeAll(where: \.isOut)
    }

    // MARK: - The air

    private static func fit(_ u: VizUniforms) -> Float {
        min(0.32 + 0.45 * u.resolution.x / max(u.resolution.y, 1), 1)
    }

    private mutating func breathe(
        _ u: VizUniforms, _ dt: Float, _ step: Float, now: Float, isFirst: Bool = false
    ) {
        clock = (clock + Double(step)).truncatingRemainder(dividingBy: Self.circle)
        drift += Double(step * (0.25 + wishes.wind))
        drift -= Self.circle * (drift / Self.circle).rounded(.down)
        (air.clock, air.drift, air.wind) = (Float(clock), Float(drift), wishes.wind)
        air.now = now
        air.beatsPerSecond = u.bpm / 60
        air.fit = Self.fit(u)
        air.smoke = wishes.smoke
        air.glow = energy
        Self.follow(&air.chop, bass, up: 0.15, down: 0.8, dt)
        Self.follow(&air.dark, simd_smoothstep(0.03, 0.5, u.build), up: 0.5, down: 0.15, dt)

        let hour = ((Int(u.section) % 3) + 3) % 3
        var hours = SIMD3(air.dusk, air.night, air.haze)
        var wanted = SIMD3<Float>(repeating: 0)
        wanted[hour] = 1
        hours += (wanted - hours) * (isFirst ? 1 : 1 - exp(-dt / 1.2))
        (air.dusk, air.night, air.haze) = (hours.x, hours.y, hours.z)
        air.lights = Float(lights.count)
    }

    /// The brightest few. A shell flashes as it opens, and its stars go on giving light until they are out.
    var lights: [Light] {
        let all = shells.compactMap { shell -> Light? in
            guard let age = shell.age else { return nil }
            let order = shell.order
            let left = max(1 - age / order.life, 0)
            // It takes three frames to get bright, and most of the light stays for as long as the stars burn. When
            // all of it came at once and went again, a small window was close to flashing after a Drop. Out of the
            // dark of a Build it swells with the stars.
            let swells = simd_mix(shell.swell, 1, shell.burst)
            let flash = 0.5 * exp(-9 * age) * (1 - exp(-28 * (age + 0.005))) * shell.light * swells
            let burns = 0.36 * left * left * (1 - exp(-12 * age)) * swells
            let size = order.size / 0.24
            return Light(
                at: shell.place + SIMD2(0, order.kind == .mine ? 0.3 * order.size : -0.02 * age),
                reach: order.size * (0.55 + 0.6 * (1 - exp(-3 * age))),
                strength: (flash + burns) * min(size * size, 2) * (order.kind == .mine ? 0.45 : 1),
                first: order.first, second: order.second,
                turned: simd_smoothstep(0.36, 0.60, age / order.life), white: exp(-7 * age))
        }
        let brightest = all.sorted { $0.strength > $1.strength }
        guard brightest.count > Self.mostLights else { return brightest }
        // As much as the first one that is left out has. So one that has to go is dark by then. When the list was only
        // cut off, the smoke around a burning shell went dark in a single frame.
        let least = brightest[Self.mostLights].strength
        return brightest.prefix(Self.mostLights).map { light in
            var light = light
            light.strength -= least
            return light
        }
    }

    /// One after the other, and around again. Beats before the first one have numbers below 0.
    private static func pick<Element>(_ index: Int, of list: [Element]) -> Element {
        list[((index % list.count) + list.count) % list.count]
    }

    // MARK: - Chance

    /// A number from 0 to 1 that belongs to a shell. The same as `scatter` in Shared.h.
    static func chance(_ number: Int, _ salt: Int) -> Float {
        let v = UInt32(truncatingIfNeeded: number &* 64 &+ salt)
        let s = v &* 747_796_405 &+ 2_891_336_453
        let w = ((s >> ((s >> 28) + 4)) ^ s) &* 277_803_737
        return Float((w >> 22) ^ w) / 4_294_967_296
    }

    /// Places from 0 to 1 that stay apart from one another: a half, a quarter, three quarters, an eighth …
    /// (J. van der Corput, 1935).
    static func spread(_ index: Int) -> Float {
        var (rest, share, sum) = (index + 1, Float(0.5), Float(0))
        while rest > 0 {
            if rest % 2 == 1 { sum += share }
            rest /= 2
            share /= 2
        }
        return sum
    }
}
