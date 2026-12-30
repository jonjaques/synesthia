import Foundation
import simd

/// What stands on the tube of Lissajous: three beams, each with a closed figure, how large and how bright
/// they are, and what the phosphor still remembers. The part that has a memory. Lissajous.metal draws it.
///
/// It takes the uniforms and what `Intervals` has heard, and asks no clock, so it goes by the one that they
/// were made with.
nonisolated struct Oscilloscope {
    /// A figure is a sum of so many waves, each going around once more than the one before. So whatever they
    /// are, it closes, and on the way from one figure to another too.
    static let waves = 6
    /// Bass, middle and treble.
    static let beams = 3
    /// How fast the ring of a Drop grows, in half heights of the picture a second.
    static let burstSpeed: Float = 2.2
    /// How long the light of a Drop takes to come up that no rings were closed for, in seconds.
    private static let surprise: Float = 0.15
    /// How long after its beat a figure changes, in seconds. On the beat itself nobody can hear yet which
    /// notes it brings, see the window in `Intervals`. Much later one would see that it is late.
    static let hearing: Float = 0.03
    /// How long a beam takes from one figure to another with Reduce Motion, in seconds.
    static let crossing: Float = 0.9

    private static let longAgo = Float(SongMoment.farAway)
    private static let ring = Intervals.Ratio(low: 1, high: 1)

    /// What the shaders get to know beside the waves. Mirrored by `ScopeFrame` in Lissajous.metal. The fours
    /// are the three beams and a ring, which runs in before a Drop and out after it.
    struct Frame: Equatable {
        /// How far up and down they reach, in half heights of the picture.
        var size = SIMD4<Float>(repeating: 0)
        /// How much wider than high they are.
        var stretch = SIMD4<Float>(repeating: 1)
        /// How far each is from the middle, while it has a mirrored twin on the other side.
        var apart = SIMD4<Float>(repeating: 0)
        var light = SIMD4<Float>(repeating: 0)
        /// How wide the spot is that they draw with.
        var spot = SIMD4<Float>(repeating: 0.004)
        /// How far the sound itself shakes them, for samples between -1 and 1 and as a part of their size.
        var tremor = SIMD4<Float>(repeating: 0)
        /// Which samples do that: the way around begins so many before the newest one and takes so many.
        var start = SIMD4<Float>(repeating: 1024)
        var span = SIMD4<Float>(repeating: 1024)
        /// How far apart those are that are compared with each other, which leaves out what is slower.
        var fine = SIMD4<Float>(repeating: 1)
        /// Green, amber or blue: 0, 1 or 2. Which it was before, and how far it has got from that one.
        var tube: Float = 0
        var was: Float = 0
        var over: Float = 1
        /// How much of its light the phosphor keeps in this frame, and how much it takes of the beams': as much
        /// as it loses, so that it is as bright at any frame rate.
        var keeps: Float = 0
        var takes: Float = 1
        /// How much there is of the mirrored twins.
        var twin: Float = 0
        /// How bright the glass is, all over.
        var glow: Float = 0
        /// How far the beams are closed to rings.
        var dark: Float = 0
        /// How large a pixel is of what is being drawn into, in half heights.
        var pixel: Float = 0.002
        /// How much light the ring of a Drop hits the rim with.
        var struck: Float = 0
    }

    /// Everything that is drawn at one time.
    struct Picture: Equatable {
        var frame = Frame()
        /// The waves of the three beams, one after the other: how much of a cosine and of a sine there is from
        /// side to side, and the same up and down.
        var figures = [SIMD4<Float>](repeating: .zero, count: beams * waves)

        /// One beam as it is in another picture.
        mutating func take(_ beam: Int, from other: Picture) {
            for field in [
                \Frame.size, \.stretch, \.apart, \.light, \.spot, \.tremor, \.start, \.span, \.fine,
            ] {
                frame[keyPath: field][beam] = other.frame[keyPath: field][beam]
            }
            let waves = beam * Oscilloscope.waves..<(beam + 1) * Oscilloscope.waves
            figures.replaceSubrange(waves, with: other.figures[waves])
        }
    }

    private(set) var now = Picture()
    /// Where the beams have come from since the last frame, or where they are if they have jumped. The phosphor glows
    /// everywhere in between.
    private(set) var before = Picture()
    /// With Reduce Motion the figures that some of them have left, while those go out.
    private(set) var leaving: Picture?

    /// What the three of them are drawing: the notes, ovals that close to rings, or in silence a fifth.
    private enum Act { case silence, notes, rings }

    private var act = Act.silence
    private var ratios = [Intervals.Ratio](repeating: .init(low: 2, high: 3), count: beams)
    /// Where the two notes of each are, between left and right.
    private var places = [SIMD2<Float>](repeating: .zero, count: beams)
    /// The stronger of the two, in hertz.
    private var tones = [Float](repeating: 0, count: beams)
    /// How far each has turned, in turns. The phase between its two notes, which makes a figure look like
    /// wire that turns in space.
    private var turns: [Double] = [0.07, 0.11, 0.2]
    /// Which of them have another figure than a frame ago.
    private var jumped = [Bool](repeating: true, count: beams)

    /// How much there is of each third, as their sizes follow it, and slower, as their light does.
    private var bands = SIMD3<Float>(repeating: 0)
    private var glows = SIMD3<Float>(repeating: 0)
    /// The loudest third there has been, as an amplitude. It forgets within a minute.
    private var loudest: Float = 0
    /// How much is going on, and nil before the first frame.
    private var mood: Float?
    private var quiet: Float = 1
    private var swell = Spring(value: 0)
    private var twin = Spring(value: 0)
    /// Which of the two arrangements the twins of the last Drop had, nil before the first.
    private var arrangement: Int?
    /// The Section that is showing, nil before the first, how many times the bass has come back, and whether the last
    /// burst was for that.
    private var section: Float?
    private var comebacks = 0
    private var isFromComeback = false

    /// In a Build how far the figures are closed, how many beats they have been, and how tight the rings are.
    private var circle: Float = 0
    private var wound: Float = 0
    private var tension: Float = 0

    /// Since the figures have changed, in seconds, and how long it takes until they do.
    private var sinceJump: Float = 100
    private var untilJump: Float?
    private var sinceDrop = Self.longAgo
    /// Whether somebody knew of the next Drop a frame ago.
    private var wasAnnounced = false
    /// Whether there was a Drop that the picture hasn't had yet, and since it had one, in beats and in
    /// seconds.
    private var isDropping = false
    /// Whether the last one came without a Build that had closed the figures to rings. The bass that comes back
    /// where nobody listens always does, and so does one that a song hadn't had until then.
    private var isUnexpected = false
    private var sinceBurst = Self.longAgo
    private var ringing: Float = 100
    private var comeback = Comeback()

    /// With Reduce Motion: how far each beam has got from its last figure to this one, how bright it was when it left
    /// that one, and whose turn it is.
    private var arrived = SIMD3<Float>(repeating: 1)
    private var left = SIMD4<Float>(repeating: 0)
    private var nextToLeave = 0

    /// The figure of two notes, as waves: the lower one moves it from side to side and the higher one up and
    /// down. A note that comes from one side only pulls it that way.
    static func figure(
        _ ratio: Intervals.Ratio, turn: Double, places: SIMD2<Float> = .zero
    ) -> [SIMD4<Float>] {
        var waves = [SIMD4<Float>](repeating: .zero, count: Self.waves)
        let phase = Float(2 * .pi * turn.truncatingRemainder(dividingBy: 1))
        // From 0, which is all sideways, to a quarter turn.
        let angles = simd_clamp(
            SIMD2(-0.85, 0.85) + 0.8 * places, SIMD2(repeating: -0.85), SIMD2(repeating: 0.85))
        let (low, high) = (0.25 * Float.pi * (1 + angles.x), 0.25 * Float.pi * (1 + angles.y))
        // As large as the size says, whichever way the two pull it.
        let reach = 1 / max(cos(low) + cos(high), sin(low) + sin(high))
        guard ratio != ring else {
            // Two notes that are the same would be a line half of the time. So this is a ring that leans over, and
            // which way it does goes around.
            let (a, b) = (0.81 + 0.19 * cos(phase), 0.19 * sin(phase))
            let (wide, high) = (reach * (cos(low) + cos(high)), reach * (sin(low) + sin(high)))
            waves[0] = SIMD4(wide * a, wide * b, high * b, high * (1.62 - a))
            return waves
        }
        waves[ratio.low - 1] +=
            reach
            * SIMD4(
                cos(low) * cos(phase), -cos(low) * sin(phase), sin(low) * sin(phase), sin(low) * cos(phase))
        waves[ratio.high - 1] += reach * SIMD4(cos(high), 0, 0, sin(high))
        return waves
    }

    /// Moves on to the frame for these uniforms. `slow` are the same after an `Afterglow`, for whatever is large.
    /// `afterglow` is how long the phosphor glows, 1 as it was meant to, and `crest` is that of `Intervals`.
    mutating func advance(
        _ u: VizUniforms, slow: VizUniforms, pairs: [Intervals.Pair], rate: Double, afterglow: Float = 1,
        crest: (Float) -> Float = { _ in 1024 }
    ) {
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let period = 60 / u.bpm
        before = now
        jumped = [Bool](repeating: mood == nil, count: Self.beams)

        listen(slow, pairs, dt: dt)
        sinceJump += dt
        ringing = min(ringing + dt, 100)
        sinceBurst = min(sinceBurst + dt / period, Self.longAgo)
        untilJump = untilJump.map { $0 - dt }
        look(for: u, pairs, period: period, dt: dt)

        let next = act(for: u)
        // The first sound and the last one don't wait for a beat.
        if next != act, next == .silence || act == .silence { change(within: 0) }
        let isOpen = (untilJump ?? 1) < 1e-3
        if isOpen { (untilJump, sinceJump) = (nil, 0) }
        if isCalm {
            cross(to: next, pairs, u, isOpen: isOpen, dt: dt)
        } else {
            (arrived, leaving) = (.one, nil)
            if isOpen { change(to: next, pairs, u) }
        }

        // How loud the song is, for all of it. By the Hits that is the only thing that tells one part of it from
        // another. After a Drop it is loud, whatever the last seconds were, and all of it grows along with the
        // ring. When it was as large and as bright as that in a single frame, macOS's detector took it for flashing.
        let going = max(u.energy, 1 - sinceBurst / 16)
        let slowly: Float = isCalm ? 1.5 : ringing < 1.5 ? 0.25 : 2
        let mood = self.mood.map { $0 + (going - $0) * Self.near(slowly, dt) } ?? going
        self.mood = mood
        let full = simd_smoothstep(0.4, 0.9, mood)

        wind(u, period: period, dt: dt)
        turn(u, full: full, isOpen: isOpen, dt: dt)
        size(u, full: full, period: period, dt: dt)
        light(u, full: full, period: period, dt: dt)
        shake(pairs, rate: rate, crest: crest)
        if isCalm { now.frame.tremor *= 0.2 }

        // To a third in half a beat, and with Reduce Motion in more than one.
        let lasts = period * 0.5 * afterglow * (isCalm ? 2.5 : 1)
        now.frame.keeps = pow(1.0 / 3, dt / max(lasts, 0.02))
        // And somewhat more where it glows for longer, or all that it still remembers would be too faint to see.
        now.frame.takes = (1 - now.frame.keeps) * afterglow.squareRoot()
        leaving?.frame.takes = now.frame.takes
        for beam in 0..<Self.beams where jumped[beam] { before.take(beam, from: now) }
        // The ring that runs in begins anew at the rim, and the one of a Drop in the middle.
        if abs(now.frame.size.w - before.frame.size.w) > 0.3 { before.frame.size.w = now.frame.size.w }
    }

    /// How much of the way something goes in a frame that is two thirds there after so many seconds.
    private static func near(_ seconds: Float, _ dt: Float) -> Float { 1 - exp(-dt / seconds) }

    // MARK: - What there is to hear

    private mutating func listen(_ slow: VizUniforms, _ pairs: [Intervals.Pair], dt: Float) {
        // As much of each as of the others, in most music.
        let evenly = SIMD3<Float>(1, 1.25, 1.6)
        let heard = simd_clamp(
            SIMD3(slow.bass, slow.mid, slow.treble) * evenly * slow.sensitivity, .zero, .one)
        bands += (heard - bands) * Self.near(0.2, dt)
        // A cymbal between the beats would make its beam flash twice as often as they come.
        glows += (heard - glows) * Self.near(0.8, dt)
        let nothing = 1 - simd_smoothstep(0.03, 0.14, slow.level)
        quiet += (nothing - quiet) * Self.near(nothing > quiet ? 1.2 : 0.15, dt)
        let now = pairs.map(\.loudness).max() ?? 0
        loudest += (now - loudest) * Self.near(now > loudest ? 0.1 : 30, dt)
    }

    /// How much light each beam has from what is heard of its third. All of it from 0.35 on, which most music gets to
    /// with each of them. More makes a beam larger and no brighter, or the treble would flicker with every cymbal.
    private var heard: SIMD3<Float> { simd_smoothstep(.zero, SIMD3(repeating: 0.35), glows) }

    /// Whether anything has happened that the figures change with.
    private mutating func look(
        for u: VizUniforms, _ pairs: [Intervals.Pair], period: Float, dt: Float
    ) {
        if u.sinceDrop < sinceDrop - 0.5, sinceBurst <= max(u.sinceDrop, 0.5) + 0.5 {
            // The clock has found the beat after a `Comeback` and hears the same Drop, however late. Its Section has the
            // tube already that this one would bring.
            if isFromComeback, let now = section {
                (comebacks, section) = (comebacks - Int(u.section - now), u.section)
            }
        } else if SongMoment.isDrop(u.sinceDrop, after: sinceDrop) {
            (isDropping, isUnexpected, isFromComeback) = (true, circle < 0.5, false)
            // On a first play it is known a moment after its beat, and then its notes are known too.
            change(within: wasAnnounced ? Self.hearing - u.sinceDrop * period : 0)
        }
        (sinceDrop, wasAnnounced) = (u.sinceDrop, u.toDrop < Self.longAgo)
        // While there is no beat to go by nobody hears one, and the bass that comes back has to do.
        let isBack = comeback.hears(
            pairs[0].loudness, atLeast: 0.3 * loudest, isPlaying: quiet < 0.5, dt: dt)
        if isBack, u.clockConfidence == 0, sinceBurst > 32 {
            (isDropping, isUnexpected, isFromComeback, comebacks) = (true, true, true, comebacks + 1)
            change(within: 0)
        }
        // Mostly on a beat too, and with a new song when that begins.
        if let section, section != u.section { change(within: Self.hearing) }

        if u.beatHit > 0.5, goes(with: u, period: period) { change(within: Self.hearing) }
        // Where there is no beat.
        if u.beatStrength == 0, sinceJump > 1 { change(within: 0) }
    }

    /// The figures change with every so many beats. Three times in a second is too much to look at, and flashes.
    private static func step(_ u: VizUniforms, period: Float) -> Int {
        let bar = max(Int(u.beatsPerBar), 1)
        return period > 0.42 ? 1 : bar % 2 == 0 ? 2 : bar
    }

    /// Whether the figures change with this beat. Hits can come too fast as well, and there it goes by the time. With a
    /// clock it goes by the tempo, or at 150 BPM a frame more or less would decide which beats are left out.
    private func goes(with u: VizUniforms, period: Float) -> Bool {
        guard u.clockConfidence > 0 else { return sinceJump > 0.4 }
        return Int(u.beatInBar) % Self.step(u, period: period) == 0 || sinceJump > 0.9
    }

    /// They change in so many seconds, or sooner if something else has said so.
    private mutating func change(within seconds: Float) {
        untilJump = min(untilJump ?? .infinity, max(seconds, 0))
    }

    private func act(for u: VizUniforms) -> Act {
        if quiet > (act == .silence ? 0.5 : 0.7) { return .silence }
        // With the Drop that is known the Build is over.
        if isDropping || sinceBurst < 4 { return .notes }
        return u.build > (act == .rings ? 0.02 : 0.05) ? .rings : .notes
    }

    // MARK: - What changes

    /// All of them at once.
    private mutating func change(to next: Act, _ pairs: [Intervals.Pair], _ u: VizUniforms) {
        act = next
        for beam in 0..<Self.beams { take(pairs[beam], for: beam) }
        // Another Section is another tube, and at once. Halfway from amber to blue there is only gray.
        section = u.section
        guard isDropping else { return }
        (isDropping, sinceBurst, circle) = (false, 0, 0)
        jumped = [Bool](repeating: true, count: Self.beams)
        // Every other one looks different, and not every song begins with the same.
        arrangement = arrangement.map { 1 - $0 } ?? Int(u.beats.rounded()) / 16 % 2
        if u.reduceMotion > 0.5 {
            twin = Spring(value: 1)
        } else {
            // The twin is there at once and only swings a little. When the two came out of one, they passed so
            // many places on their way that everything in the middle flashed.
            (twin, ringing) = (Spring(value: 0.94, velocity: 1.5), 0)
        }
    }

    private mutating func take(_ pair: Intervals.Pair, for beam: Int) {
        let before = (ratios[beam], places[beam])
        defer { if before != (ratios[beam], places[beam]) { jumped[beam] = true } }
        switch act {
        case .silence: (ratios[beam], places[beam]) = (.init(low: 2, high: 3), .zero)
        // Ovals, because any other figure halfway to a ring is one with dents in it.
        case .rings: ratios[beam] = Self.ring
        case .notes:
            let (weak, strong) = (
                min(pair.low.strength, pair.high.strength), max(pair.low.strength, pair.high.strength)
            )
            // It stays what it was where there is no note at all.
            guard strong > 0 else { return }
            // The treble is so small that a net in it is a ball of wool, and in the noise of a cymbal two bins next to
            // each other are the strongest, which would be one nearly every time.
            var among = beam == 2 || (mood ?? 1) < 0.5 ? Intervals.Ratio.open : Intervals.Ratio.all
            // A ring and its twin beside each other are a pair of eyes.
            if beam > 0, twin.value > 0.5 { among.removeAll { $0 == Self.ring } }
            // Never the same twice, or nobody would see that it has changed. What a chord that lasts comes closest to
            // takes turns with the second closest, and the ring of a note by itself with an octave or a fifth.
            if weak < 0.02 * strong { among = among.filter { $0.high <= 3 && $0.high - $0.low < 2 } }
            ratios[beam] = .init(
                pair.high.strength > 0 ? pair.high.frequency / pair.low.frequency : 1, among: among,
                after: ratios[beam])
            places[beam] = SIMD2(pair.low.place, pair.high.place)
        }
        tones[beam] = pair.low.strength > pair.high.strength ? pair.low.frequency : pair.high.frequency
    }

    /// With Reduce Motion nothing jumps and no line sweeps over the glass. What a beam has drawn goes out where it is
    /// while the next figure comes up. One after the other they do that, or all of them for something new.
    private mutating func cross(
        to next: Act, _ pairs: [Intervals.Pair], _ u: VizUniforms, isOpen: Bool, dt: Float
    ) {
        arrived = simd_min(arrived + dt / Self.crossing, .one)
        if arrived.min() == 1 { leaving = nil }
        let isOver = twin.value > 0 && sinceBurst > 20
        let isNew = isDropping ? isOpen : isOver || next != act || section != u.section
        if isNew, isDropping || leaving == nil {
            // The first frame has nothing to go from.
            if mood != nil { leave(Array(0..<Self.beams)) }
            if isOver { twin = Spring(value: 0) }
            change(to: next, pairs, u)
            // Nobody sees any of it yet, so it is at once what it would get to.
            (mood, circle) = (nil, closed(u))
        } else if !isNew, isOpen, act == .notes, leaving == nil {
            leave([nextToLeave])
            take(pairs[nextToLeave], for: nextToLeave)
            nextToLeave = (nextToLeave + 1) % Self.beams
        }
    }

    private mutating func leave(_ beams: [Int]) {
        var old = Picture()
        (old.frame.tube, old.frame.twin) = (now.frame.tube, now.frame.twin)
        for beam in beams {
            old.take(beam, from: now)
            (arrived[beam], jumped[beam]) = (0, true)
        }
        (leaving, left, now.frame.was) = (old, old.frame.light, now.frame.tube)
    }

    /// How far a Build has closed the figures. All the way at 0.3, because without a map it stays between that
    /// and a half until the Drop.
    private func closed(_ u: VizUniforms) -> Float {
        act == .rings ? simd_smoothstep(0.03, 0.3, u.build) : 0
    }

    /// The rings of a Build draw together. With a Song Map `build` says how far. Without one it says nothing
    /// more once they are closed, and nobody knows how long it will take. So there they are wound up a little with every
    /// beat, less and less, which lasts for half a minute.
    private mutating func wind(_ u: VizUniforms, period: Float, dt: Float) {
        // Until its beat a Drop is still a Build. `build` falls on the beat, and the picture a moment later.
        guard !isDropping else { return }
        let isCalm = u.reduceMotion > 0.5
        circle += (closed(u) - circle) * Self.near(closed(u) < circle ? 0.15 : isCalm ? 0.8 : 0.3, dt)
        if act != .rings {
            wound = 0
        } else if circle > 0.5 {
            wound += isCalm ? dt / period : u.beatHit > 0.5 ? 1 : 0
        }
        var tight = simd_smoothstep(0.4, 1, u.build)
        if u.toDrop >= Self.longAgo { tight = max(tight, 1 - exp(-wound / 14)) }
        tension += ((act == .rings ? tight : 0) - tension) * Self.near(isCalm ? 1 : 0.07, dt)
    }

    /// The figures of this frame. Between two changes they only turn a little.
    private mutating func turn(_ u: VizUniforms, full: Float, isOpen: Bool, dt: Float) {
        let isCalm = u.reduceMotion > 0.5
        // Rings alone would stand still for as long as the Build takes. They lean over with each beat, further
        // the tighter they are, and are round again before the next.
        let lean = isCalm || isDropping ? 0 : min(0.7 * u.beat, 1) * simd_mix(0.35, 0.55, tension)
        let round = circle * (1 - lean)
        let pace = SIMD3<Float>(0.045, 0.06, 0.09) * (isCalm ? 0.5 : 1) * simd_mix(0.6, 1, full)
        let push: Float = isOpen && !isCalm ? 0.07 * u.beatStrength : 0
        for beam in 0..<Self.beams {
            // It looks the same again after a turn divided by the larger number, so the finer ones turn
            // slower. Three times as fast is too fast for either.
            turns[beam] += Double(
                (pace[beam] * dt + push) * pow(u.speed, 0.6) * 3 / Float(ratios[beam].high))
            // It is there at once. While figures went over into each other, even within a tenth of a second,
            // their lines passed the same places several times, and that flashes. What stood there before glows
            // on in the phosphor, so it doesn't look like a cut.
            var waves = Self.figure(ratios[beam], turn: turns[beam], places: places[beam])
                .map { $0 * (1 - round) }
            waves[0] += round * SIMD4(1, 0, 0, 1)
            now.figures.replaceSubrange(beam * Self.waves..<(beam + 1) * Self.waves, with: waves)
        }
    }

    // MARK: - What it looks like

    private mutating func size(_ u: VizUniforms, full: Float, period: Float, dt: Float) {
        let isCalm = u.reduceMotion > 0.5
        // Not with a Drop that the picture hasn't had yet, or the rings would jump just before they are gone.
        if u.beatHit > 0.5, !isCalm, !isDropping { swell.velocity += 1.6 * u.beatStrength }
        swell.go(to: 0, pace: 13, damping: 0.75, dt: dt)
        let grown = 1 + max(swell.value, -0.1)
        if !isCalm {
            twin.go(to: 1 - simd_smoothstep(12, 24, sinceBurst), pace: 7, damping: 0.6, dt: dt)
        }
        let aspect = u.resolution.x / max(u.resolution.y, 1)
        now.frame.twin = simd_clamp(twin.value, 0, 1)
        // The two of the bass cross in the middle, or they would be a pair of eyes. In their heart are the two of
        // the middle, one on top of the other, and those of the treble are on either side. Or the other way around.
        let isInside = arrangement == 1
        let apart = twin.value * aspect * (isInside ? SIMD3(0.2, 0.6, 0) : SIMD3(0.2, 0, 0.62))

        // A quiet part is dimmer and thinner and not much smaller, or most of the glass would be empty for as long as
        // it takes. The one inside of another stays inside, and where there is no bass the middle has its room.
        let least = SIMD3<Float>(0.8, 0.7, 0.7)
        var size = SIMD3<Float>(0.8, 0.56, 0.36) * (least + (1 - least) * bands) * grown
        size *= simd_mix(0.86, 1.08, full)
        size.y = simd_mix(1.3 * size.y, min(size.y, 0.7 * size.x), heard.x)
        size.z = min(size.z, 0.68 * size.y) * (isInside ? 1 + 0.5 * now.frame.twin : 1)
        let rings = simd_mix(SIMD3(1, 0.92, 0.84), SIMD3(1, 0.8, 0.6), SIMD3(repeating: tension))
        size += (rings * simd_mix(0.66, 0.42, tension) * grown - size) * circle
        size.y += (0.6 - size.y) * quiet
        size = simd_min(
            size * min(simd_mix(1, 0.88, now.frame.twin) * aspect, 1), SIMD3(repeating: 0.93))

        // The bass takes seven tenths of any window, and the two inside of it stay figures. Rings are round, but
        // in a very wide window they would leave both sides empty.
        let open = simd_clamp(
            aspect * SIMD3(0.92, 0.8, 0.8), SIMD3(repeating: 1), SIMD3(3.4, 1.6, 1.6))
        let closed = 1 + SIMD3(1.5, 1, 0.5) * simd_smoothstep(1.8, 3.6, aspect)
        let stretch = simd_min(
            simd_mix(open, closed, SIMD3(repeating: circle)), (0.93 * aspect - apart) / size)

        // The ring of a Drop runs out, and before it one runs in for every beat. It gets to the others when the
        // next beat comes.
        let away = 1 - coming(u, period: period)
        let isOut = ringing < 1.5
        now.frame.size = SIMD4(
            size, isOut ? 0.42 + Self.burstSpeed * ringing : size.x + (1.5 - size.x) * away)
        now.frame.stretch = SIMD4(stretch, isOut ? 1 : stretch.x)
        now.frame.apart = SIMD4(apart, 0)
    }

    /// How far it is from one of the beats that the figures go by to the next, 0 to 1.
    private func coming(_ u: VizUniforms, period: Float) -> Float {
        guard !isDropping else { return 1 }
        let step = Self.step(u, period: period)
        return (Float(Int(u.beatInBar) % step) + u.beatPhase) / Float(step)
    }

    private mutating func light(_ u: VizUniforms, full: Float, period: Float, dt: Float) {
        let isCalm = u.reduceMotion > 0.5
        // The ring of a Drop is gone after a second and a half, and so is all else that it lights up. It isn't brighter
        // than the beams, or at a low Sensitivity it would be all that one sees, and flash.
        // Without a Build there are no rings that this takes the place of. All of it at once on top of the figures was
        // 41 of 100 for macOS's detector in Mono. So there it takes a moment to come up.
        let comes = isUnexpected ? 1 - exp(-ringing / Self.surprise) : 1
        let hit = ringing < 1.5 ? comes * exp(-3 * ringing) * heard.max() : 0
        // The beat of a Drop lights up nothing before the picture has it, or there would be two steps on top of
        // each other.
        let beat = isDropping ? 0 : u.beat
        var light = SIMD3<Float>(1, 0.8, 0.4) * heard
        light *= simd_mix(simd_mix(0.42, 1.15, full), simd_mix(0.85, 1.05, tension), circle)
        light *= (0.85 + 0.5 * beat) * (1 + 0.5 * hit) * (1 - quiet)
        light.y += 0.4 * quiet
        // The same light is much closer together in a narrow window.
        let narrow = simd_clamp(u.resolution.x / max(u.resolution.y, 1) / 1.6, 0.6, 1)
        let near = isCalm ? 0 : pow(coming(u, period: period), 3)
        let inward = 0.8 * near * simd_smoothstep(0.5, 1, circle) * heard.max()
        // Half of the way has gone by after a third of the time, so there is always one that is bright.
        let shown = 1 - (1 - arrived) * (1 - arrived)
        now.frame.light = SIMD4(light * shown, hit > 0 ? 2 * hit : inward) * narrow
        now.frame.struck = 2 * hit * narrow
        leaving?.frame.light = left * SIMD4(1 - shown, 0)

        // A beat makes the lines a third wider and half as bright again, and hardly any larger. One that moves
        // far would pass the same places twice.
        let wide = SIMD4(simd_mix(0.7, 1.25, full), simd_mix(0.8, 1.1, full), 1, 1)
        now.frame.spot = SIMD4(0.0060, 0.0036, 0.0024, 0.008) * wide * (1 + 0.3 * beat + 0.2 * hit) * narrow

        now.frame.tube = Float((((Int(section ?? 0) + comebacks) % 3) + 3) % 3)
        now.frame.over = now.frame.tube == now.frame.was ? 1 : shown.min()
        if !isCalm { now.frame.was = now.frame.tube }
        // With Reduce Motion everything may have changed at once, and all of the glass must not.
        let slowly = isCalm ? Self.near(0.5, dt) : 1
        let glow = 0.5 * (full + beat * simd_mix(0.5, 1, full) + hit) * narrow
        now.frame.glow += (glow - now.frame.glow) * slowly
        now.frame.dark += (circle - now.frame.dark) * slowly
    }

    /// Which samples shake the middle and the treble, and how hard.
    ///
    /// As on a real one there is a trigger: the way around always begins at a crest of the beam's stronger note and
    /// has whole waves of it. So a sound that lasts makes a pattern that stands still. With just the newest samples
    /// it was another scribble in every frame.
    private mutating func shake(_ pairs: [Intervals.Pair], rate: Double, crest: (Float) -> Float) {
        // How long the way around may be and how far apart those are that are compared, in seconds. How far it goes.
        // And below which share of the loudest third a third is too soft to shake much.
        let longest: [Float] = [0, 0.03, 0.004], fine: [Float] = [0, 1 / 4_000, 1 / 16_000]
        let far: [Float] = [0, 0.06, 0.08], share: [Float] = [0, 0.1, 0.02]
        now.frame.tremor = .zero
        for beam in 1..<Self.beams where tones[beam] > 0 {
            let cycle = Float(rate) / tones[beam]
            let waves = max(min(tones[beam] * longest[beam], 30, 3_000 / cycle).rounded(.down), 1)
            now.frame.fine[beam] = Float(rate) * fine[beam]
            now.frame.span[beam] = waves * cycle
            let start = crest(tones[beam]) + (waves / 2).rounded(.up) * cycle
            // As many waves earlier as it takes to be over with the newest sample.
            let missing = max(now.frame.span[beam] + 3 * now.frame.fine[beam] - start, 0)
            now.frame.start[beam] = start + (missing / cycle).rounded(.up) * cycle
            now.frame.tremor[beam] =
                far[beam] / max(pairs[beam].loudness, share[beam] * loudest, 1e-4)
                * (1 - 0.85 * circle) * (1 - quiet)
                // As far on a treble that has all of the middle for itself, not as large a part of it.
                / (beam == 2 && arrangement == 1 ? 1 + now.frame.twin : 1)
        }
    }
}

/// Whether the bass is back that has been gone for four seconds, which is what a Drop sounds like to somebody
/// who knows nothing about the song.
nonisolated struct Comeback {
    /// The most there was of it in each quarter of a second before this one. Until there are four seconds
    /// nobody knows whether it was gone.
    private var past = [Float](repeating: .infinity, count: 16)
    private var most: Float = 0
    private var passed: Float = 0

    /// `bass` is an amplitude, and `atLeast` what counts as any.
    mutating func hears(_ bass: Float, atLeast: Float, isPlaying: Bool, dt: Float) -> Bool {
        guard isPlaying else {
            self = Comeback()
            return false
        }
        passed += dt
        if passed >= 0.25 {
            past.removeFirst()
            past.append(most)
            (most, passed) = (0, passed - 0.25)
        }
        let isBack = bass > 2.5 * past.max()! && bass > atLeast
        most = max(most, bass)
        if isBack { past[past.count - 1] = bass }
        return isBack
    }
}
