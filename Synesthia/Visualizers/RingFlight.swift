import Foundation
import simd

/// Where the camera is on its way through the rings of Spectrum Tunnel, and what every ring looks like: the
/// part of it that has a memory.
///
/// Rings have numbers, and the camera goes past one with every beat. How far it has come is `road`, in rings.
nonisolated struct RingFlight {
    /// What all rings have in common. Mirrored by `TunnelFrame` in Tunnel.metal.
    struct Frame: Equatable {
        /// How many rings follow, the nearest first.
        var count: Float = 0
        /// Where in `frame.music.past` this moment is.
        var now: Float = 0
        /// How much wider than high the tunnel is. More than 1 only in a wide window.
        var stretch: Float = 1
        var lens: Float = RingFlight.lens
        /// How bright the glass is by itself, and what the sound of this moment adds.
        var rest: Float = 0.05
        var live: Float = 0.2
        /// Up to how far away a ring is close.
        var near: Float = 1
        /// Where the light at the end of the tunnel is, and how large the last rings look.
        var endX: Float = 0
        var endY: Float = 0
        var reach: Float = 0.01
        /// How far what rushes past reaches from side to side, times how far away it is.
        var smear: Float = 0
        var spare: Float = 0
        /// The light at the end, and in `w` how much of it shows in the opening.
        var end = SIMD4<Float>(0, 0, 0, 0)
    }

    /// One ring of glass. Mirrored by `TunnelRing`.
    struct Ring: Equatable {
        /// Two colors, one from the lower left and one from the upper right. In `w` the light that beats have
        /// sent through it, and how much of it there is: less than 1 where it comes out of the dark.
        var color = SIMD4<Float>(0, 0, 0, 0)
        var other = SIMD4<Float>(0, 0, 0, 1)
        /// Its middle, seen from the camera, and how far away it is.
        var centerX: Float = 0
        var centerY: Float = 0
        var depth: Float = 1
        var size: Float = 1
        /// How far its corners are turned, as a part of the way from one corner to the next.
        var turn: Float = 0
        /// Which outline it has, which one it had before, and how far it has come from there.
        var shape: Float = 0
        var shapeBefore: Float = 0
        var morph: Float = 1
        /// The sound that it keeps, with Sensitivity and Ripple in it.
        var bass: Float = 0
        var middle: Float = 0
        var treble: Float = 0
        /// Beats since that was heard which lights it now.
        var hears: Float = 0
        var thickness: Float = 1
        /// How far its rays are turned, in rays.
        var turned: Float = 0
        /// How much light of a beat its color bears. A step of light in green is four times one in blue, and
        /// flashes.
        var room: Float = 1
        /// How much of the light at the end gets to it.
        var lit: Float = 0
        /// The line from its middle to that of the last ring, as far aside for each step of depth, and the
        /// circle around it, squared, in which the glass of all of them is.
        var driftX: Float = 0
        var driftY: Float = 0
        var reach: Float = 4
        /// How far out of focus it is.
        var blur: Float = 0
    }

    /// Bass, middle and treble, as they are in `VizUniforms`.
    typealias Sound = SIMD3<Float>

    /// Rings that can be seen at once.
    static let most = 26
    static let lens: Float = 1.5
    /// From one ring to the next, where a ring has a radius of 1.
    static let spacing: Float = 0.62
    /// How near a ring comes before it is gone. It is out of the picture by then, also at 32:9.
    static let nearest: Float = 0.42
    /// How far each ring is turned against the one in front, as a part of the way from corner to corner. That
    /// is 20° in a triangle, as in the icon.
    static let twist: Float = 1 / 6.0
    /// How many rings the light of a beat gets past in a second.
    static let lightSpeed: Float = 28
    /// Seconds that the light of a Drop takes to come up, and the glass to get thick and full of light.
    static let lightTime: Float = 0.3
    static let fillTime: Float = 0.25
    /// How many rays of treble each ring has. Mirrored by `kTunnelRays`.
    static let rays = 60

    enum Shape: Int, CaseIterable {
        case triangle, square, circle, hexagon, star

        /// How many corners it has, as in `tunnelCorners`. The rays have to go into them.
        var corners: Int { [3, 4, 1, 6, 5][rawValue] }
        /// How far those stick out.
        var point: Float { [0.125, 0.085, 0, 0.036, 0.15][rawValue] }
    }
    /// What Sections go through. Circles are only for who picks them: a tunnel of those has no spiral that a
    /// Build could wind up.
    static let order: [Shape] = [.triangle, .square, .star, .hexagon]

    // The road, in rings.
    private(set) var road = 0.0
    private var offset = 0.0
    private var lag = 0.0
    /// The `perBeat` that `offset` was made for. Nil while the Hits lead.
    private var grid: Double?
    private var beat: Double?
    private var strength: Float = 0
    /// Where only the Hits lead.
    private var kicks = 0
    private var sinceKick = 100.0
    private var kick = 0.0
    /// What a Hit gets of its light and its push: less right after another one, as in a roll on the snare.
    /// With all of it a Build flashed. After the bass has come back, both wait.
    private var share: Float = 1

    /// The rings that there are, by their numbers: when they set out, in beats of `frame.music`, what was to
    /// be heard then, and how much of the first of a bar is to be seen in it.
    private var rings: [Int: (at: Double, sound: Sound, first: Float)] = [:]
    /// The number of one that is the first of its bar.
    private var anyFirst = 0
    private var lights: [(age: Float, light: Float)] = []

    /// From one ring to the next, as a part of the way from corner to corner. More than a half is the other
    /// way around.
    private var twisted = Spring(value: Self.twist)
    private var isOtherHand = false
    /// How far the ring in front is turned.
    private var turned = 0.0
    private var spaced = Spring(value: 1)
    private var wound: Float = 0
    /// How much light there is in the opening at the end.
    private var star: Float = 0
    /// How much goes on: thin rims on black at 0, thick glass full of light at 1.
    private var full: Float = 0
    /// Whether nothing plays at all.
    private var still: Float = 0
    /// How much of a Drop is left. Whatever else would light up holds back for so long, or the second after
    /// it flashes.
    private var blaze: Float = 0
    private var sinceDrop = Float(SongMoment.farAway)
    private var sinceBounce: Float = 100
    private var bounce: Float = 1
    private var isFromRise = false
    /// The rings that a Drop adds are still going past.
    private var isRushing = false

    /// The look of this Section and of the one before, and how long ago the change set out from the camera.
    private var look: (shape: Shape, mood: Int) = (.triangle, 0)
    private var before: (shape: Shape, mood: Int) = (.triangle, 0)
    private var sinceLook: Float = 100
    private var hasLook = false
    /// The colors on the rings, and those of the Palette, which stay the same for minutes.
    private var colors: RingColors?
    private var known: (palette: Float, wave: PaletteWave, colors: RingColors)?

    /// How many rings go by in a beat, and how far apart they are next to `spacing`. Never more than one, or
    /// the picture would come and go more than three times a second.
    static func rings(speed: Float) -> (perBeat: Double, apart: Float) {
        let speed = max(speed, 0.05)
        guard speed < 0.75 else { return (1, speed > 1 ? pow(speed, 0.5) : pow(speed, 0.8)) }
        let perBeat = exp2((log2(speed / 0.75)).rounded(.down))
        return (Double(perBeat), pow(speed / perBeat, 0.8))
    }

    /// Half the way from corner to corner looks the same in both directions, and more than that like less. So
    /// it gets close to that and no further.
    static func twisted(_ wanted: Float) -> Float { wanted / pow(1 + pow(wanted / 0.45, 4), 0.25) }

    /// `wave` is that of the Palette, `beats` and `now` are those of `frame.music`, and `past` says what was
    /// to be heard so many beats ago. Only the first frame asks, for the rings that are on their way already.
    /// The Options are in the slots that `TunnelVisualizer.Opt` has for them.
    mutating func advance(
        _ u: VizUniforms, wave: PaletteWave, music beats: Double = 0, now: Float = 0,
        past: (Double) -> Sound = { _ in Sound() }
    ) -> (frame: Frame, rings: [Ring]) {
        var frame = Frame()
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        frame.now = now
        // Whoever comes in during a loud song sees a loud picture at once. When everything grew from 0 it
        // began with the thin rims of a quiet one.
        let isNew = !hasLook, settle = isNew ? Float.infinity : dt
        let colors = paint(u.palette, wave, dt)

        let isDrop = u.isDrop(after: sinceDrop)
        sinceDrop = u.sinceDrop
        let isRise = u.riseHit > 0.5 && !isDrop, onlyHits = u.clockConfidence == 0
        let (perBeat, apart) = Self.rings(speed: u.speed)

        let was = road
        drive(u, Double(dt), perBeat: perBeat, isCalm: isCalm)
        sinceBounce = min(sinceBounce + dt, 100)
        if isDrop || isRise {
            (sinceBounce, bounce, isFromRise) = (dt, isDrop ? 1 : 0.6, isRise)
            blaze = max(blaze, bounce)
            // Its light is on the rings now. What faded in the opening looked like a ball of steel.
            star = 0
            // Only what a Build has wound up springs to the other hand. Without one that was the longest way of all, and
            // a third of a field flashed.
            if wound > 0.25 { isOtherHand.toggle() }
            if !isCalm {
                // The rings that one shoots past. The road is that far behind at once, and catches up. It is
                // a whole bar of them, so that the thick ones still go past on the first of one.
                let more = onlyHits ? 4 : Double(u.beatsPerBar)
                (offset, lag, isRushing) = (offset + more, lag + more, true)
            }
        }
        blaze *= exp(-dt / 0.9)
        // Its light takes as long to come up as all others to go down. In a single frame it was a flash to
        // macOS, and if the others went first, there were dark frames in between. A Drop that fills the tunnel
        // in a tenth of a second and lights it in two still was one wherever it caught the rings in the wrong
        // place, which it did with Speed at 0.4 to 0.55.
        let come = min(sinceBounce / Self.lightTime, 1), holds = blaze * come

        // A Drop comes at about a half without a Song Map, and at 1 with one.
        let build = 0.75 * simd_smoothstep(0.03, 0.5, u.build) + 0.25 * simd_smoothstep(0.5, 1, u.build)
        follow(&wound, build, up: 0.45, down: 0.10, settle)
        // A Build fills the tunnel, however quiet it is. Where it was thin rims on black up to the Drop,
        // macOS took what followed for a flash. Where nobody listens the energy is near 1 in all that is loud.
        let loud =
            u.listens > 0.5 ? simd_smoothstep(0.12, 0.65, u.energy) : simd_smoothstep(0.30, 0.95, u.energy)
        let isAfter = sinceBounce < 1
        follow(&still, u.energy < 0.05 ? 1 : 0, up: 1.5, down: 0.4, settle)
        follow(
            &full, isAfter ? 1 : max(loud, 0.8 * wound, 0.5 * still), up: isAfter ? Self.fillTime : 0.5,
            down: 1.4,
            settle)

        let bounces = sinceBounce < 2 && !isCalm
        let tight = wound * (isCalm ? 0.5 : 1)
        // A whole way from corner to corner looks like none. So the other hand can be reached through no twist at all or
        // through half of the way. Through none all rings stand alike for a moment, and with circles 45% of a field
        // flashed. Through the half it is far where there is little Twist: all edges crossed the same places several
        // times, and that was 40%.
        let hand: Float = isOtherHand ? -1 : 1
        twisted.value -= twisted.value.rounded(.down)
        let cut: Float = u.p0 < 0.6 ? 0.5 : 0.05
        let isPast = isOtherHand ? twisted.value > cut : twisted.value > 1 - cut
        let twist = (isPast ? 1 : 0) + hand * Self.twisted(Self.twist * u.p0 * (1 + 1.5 * tight))
        let wide = isCalm ? 0 : 0.2 * bounce * exp(-sinceBounce / 1.2)
        let apartNow = (1.3 - 0.3 * full) * (1 - 0.52 * tight) * (1 + wide)
        if isNew { (twisted.value, spaced.value) = (twist, apartNow) }
        let twistBefore = Double(twisted.value)
        // On a Drop the rings are apart before one can see them again. If they came to rest later they would
        // cross the same places once more, and the waltz flashed.
        twisted.go(to: twist, pace: bounces ? 9 : 3, damping: bounces ? 0.8 : 1, dt: dt)
        spaced.go(to: apartNow, pace: sinceBounce < 0.5 ? 16 : 3, dt: dt)

        // Another twist turns every ring around the camera, and on its way each of them turns a little.
        let first = Int(road.rounded(.down))
        let along = Float(road - road.rounded(.down))
        turned += (was - was.rounded(.down)) * (Double(twisted.value) - twistBefore)
        turned += 0.096 * sin(2 * .pi * Double(twisted.value)) * (road - was)
        turned -= (road.rounded(.down) - was.rounded(.down)) * Double(twisted.value)
        turned -= turned.rounded(.down)

        send(u, dt, isCalm: isCalm)
        turn(u, dt)

        let aspect = u.resolution.x / max(u.resolution.y, 1)
        frame.stretch = max(pow(aspect / 1.6, 0.9), 1)
        // Brighter rings have to be dark earlier, or they flash when they are gone.
        frame.near = max(apart, 1) * pow(max(u.p1, 1), 0.2) * pow(min(max(u.sensitivity, 1), 3), 0.3)
        // Above 1 the sliders have to wait until a Drop is over as well.
        let held = 1 - min(2 * holds, 1)
        let (shine, pulse) = (
            u.p1 > 1 ? 1 + (u.p1 - 1) * held : u.p1, u.p3 > 1 ? 1 + (u.p3 - 1) * held : u.p3
        )
        let calmer = 0.16 + 0.84 * full
        // Less Sensitivity is a Drop with less light and a Build with more light in the glass itself. Out of
        // the dark that the sound leaves there, the whole light of a Drop was a flash to macOS.
        let dampened = min(u.sensitivity, 1)
        frame.rest =
            pow(shine, 0.7) * 0.075 * (calmer * (1 - 0.35 * wound) + 0.6 * still + wound * (1 - dampened))
        frame.live = 0.36 * calmer * (1 - 0.5 * wound) * (1 - min(1.5 * holds, 0.85))

        let step = max(Self.spacing * apart * max(spaced.value, 0.2), 0.1)
        let bend = Bend(road: road, u.p2 * (isCalm ? 0.5 : 1), room: min(aspect / 1.6, 1) / frame.stretch)
        // How large a ring is, how far away, and where its middle, with `k` rings in front of it.
        func size(_ k: Float) -> Float { 1 - 0.45 * tight * min(max(k, 0) / 20, 1) }
        func depth(_ k: Float) -> Float { Self.nearest + (k + 1) * step }
        func middle(_ k: Float) -> SIMD2<Float> {
            // The ring that the camera looks at has the others behind it in its opening.
            let gate = min(k, Bend.gate)
            return bend.at(k, depth: depth(k), opening: size(gate) / depth(gate))
        }
        let live = Sound(u.bass, u.mid, u.treble)
        // While the camera rushes, each ring is a smear that reaches to the next one. As sharp rings those of
        // a Drop flashed in nine tenths of the picture. It does so at once: on the way there one frame had
        // light everywhere, and that was a flash as well.
        // And it lasts until all of them have come to rest. Where they got sharp a tenth of a second sooner, the rims of
        // circles still moved, and that was one time too many over the same places.
        let rush = 1 - simd_smoothstep(0.25, 0.6, sinceBounce)
        frame.smear = isCalm ? 0 : 1.7 * rush * step
        // The most light that a color gets from a beat.
        let room = 0.2 - 0.075 * min(1.7 * holds, 1)
        // Above 1 the canvas is bright already when the bass comes back, and most of all in Mono. More than a
        // quarter of it flashed there. It stays that way when the clock finds the beat in the meantime.
        let bright = isFromRise ? max(u.sensitivity, 1) : 1
        let flood = colors.flood * dampened / bright * bounce * come * exp(-sinceBounce)
        var list: [Ring] = []
        for place in 0..<Self.most {
            let number = first + place
            if rings[number] == nil {
                // At the start all of them are new, and most have been on their way for a while. Further back
                // than 31 beats nobody knows what there was.
                let earlier = Double(Self.most - 1 - place) / perBeat
                let loudest = stride(from: 0, to: earlier < 1 ? 0 : 1, by: 0.125).reduce(Sound()) {
                    simd_max($0, past((earlier - $1).truncatingRemainder(dividingBy: 31)))
                }
                rings[number] = (beats - earlier, loudest, -1)
            }
            if beats - rings[number]!.at < 1 { rings[number]!.sound = simd_max(rings[number]!.sound, live) }
            let isFirst: Float = isFirst(number, u, perBeat: perBeat) ? 1 : 0
            if rings[number]!.first < 0 { rings[number]!.first = isFirst }
            follow(&rings[number]!.first, isFirst, up: 0.2, down: 0.2, dt)
            let (_, sound, first) = rings[number]!
            var ring = Ring()
            let k = Float(place) - along
            ring.depth = depth(k)
            let center = middle(k)
            (ring.centerX, ring.centerY) = (center.x, center.y)
            ring.size = size(k)
            ring.turn = Float(
                (turned - Double(place) * Double(twisted.value)).truncatingRemainder(dividingBy: 1))
            // Twice the Ripple bends them by half as much again, or the glass would fold over in the corners.
            func bent(_ loud: Float, _ most: Float) -> Float {
                let much = simd_smoothstep(0.15, most, HorizonFlight.heard(loud, u)) * u.p4
                return 1.35 * much / (1 + 0.35 * much)
            }
            (ring.bass, ring.middle) = (bent(sound.x, 0.80), bent(sound.y, 0.60))
            ring.treble = min(2 * HorizonFlight.heard(sound.z, u), 1) * u.p4
            ring.hears = max(k, 0) * 0.12
            ring.thickness = (0.50 + 0.65 * full) * (1 + 0.35 * first)
            // What is close is out of focus. A smear reaches twice as far as the tunnel winds from this ring
            // to the next, if that is more, or the far end of it flickers where one sees it from the side.
            let next = middle(k + 1) * ring.depth / (ring.depth + step)
            ring.blur = 0.11 * max(1 - ring.depth / 1.7, 0)
            ring.blur += frame.smear * max(1 / ring.depth, 2 * simd_distance(center, next) / step)
            ring.lit = exp((k - Float(Self.most - 1)) / 3)

            // Another look comes from the camera and runs into the depth.
            let since = sinceLook - max(k, 0) / 18
            ring.shape = Float(look.shape.rawValue)
            ring.shapeBefore = Float(before.shape.rawValue)
            ring.morph = simd_smoothstep(0, 0.3, since)
            let corners = (ring.morph < 0.5 ? before : look).shape.corners
            ring.turned = (ring.turn * Float(Self.rays / corners)).truncatingRemainder(dividingBy: 1)

            let t = min(max(log(ring.depth / 0.9) / log(8 / 0.9), 0), 1)
            var one = simd_mix(
                colors.at(t - 0.05, mood: before.mood), colors.at(t - 0.05, mood: look.mood),
                SIMD3(repeating: ring.morph))
            var other = simd_mix(
                colors.at(t + 0.09, mood: before.mood), colors.at(t + 0.09, mood: look.mood),
                SIMD3(repeating: ring.morph))
            let counts = first * (1 - holds), pale = SIMD3(repeating: 0.12 * counts)
            one = simd_mix(one, SIMD3(repeating: one.max()), pale) * (1 + 0.3 * counts)
            other = simd_mix(other, SIMD3(repeating: other.max()), pale) * (1 + 0.3 * counts)
            // Of what Pulse adds, a ring that is close keeps little, because it is large. In the depth it
            // shows.
            let above = max(pulse - 1, 0), isNear = 1 - simd_smoothstep(1.2, 4, ring.depth)
            let light = RingColors.luminance(other) * (1 + (0.1 + 0.7 * isNear) * above)
            ring.room = min(1, room / max(light, 0.01))
            // While nothing plays a slow light wanders into the depth, or the canvas would be black.
            let crest = Float(((Double(number) - 2.2 * road) / 16).truncatingRemainder(dividingBy: 1))
            let slow = still * 1.6 * pow(0.5 + 0.5 * cos(2 * .pi * crest), 3)
            ring.color = SIMD4(
                one,
                self.light(k, crest: 2 * above * (1 - isNear)) * pulse * (0.4 + 0.6 * full) + flood + slow)
            let far = Float(Self.most)
            ring.other = SIMD4(
                other, simd_smoothstep(far - 1, far - 6, k) * simd_smoothstep(-0.98, -0.7, k))
            list.append(ring)
        }
        rings = rings.filter { $0.key >= first }
        clear(&list)
        frame.count = Float(list.count)
        // The light at the end is in the middle of what one can see of the opening. Where the last ring is it
        // was often half hidden, and it jumped with every new one.
        var (low, high) = (SIMD2<Float>(repeating: -100), SIMD2<Float>(repeating: 100))
        for k in stride(from: Float(2), through: 22, by: 2) {
            low = simd_max(low, (middle(k) - size(k)) / depth(k))
            high = simd_min(high, (middle(k) + size(k)) / depth(k))
        }
        (frame.endX, frame.endY) = ((low.x + high.x) / 2, (low.y + high.y) / 2)
        frame.reach = size(22) / depth(22)
        let burst = min(sinceBounce / 0.06, 1) * exp(-sinceBounce / 0.35) * bounce
        // Only a Build that is known ahead gets that far. `build` takes a moment to go down after the Drop.
        let glare = sinceBounce < 2 ? 0 : simd_smoothstep(0.5, 1, u.build) * wound
        follow(&star, glare, up: 0.05, down: 0.2, settle)
        frame.end = SIMD4(
            simd_mix(list[list.count - 1].other.rgb, SIMD3(repeating: 1), SIMD3(repeating: 0.5)), 0)
        frame.end *= 0.5 * wound + 1.2 * burst
        frame.end.w = star
        return (frame, list)
    }

    /// Whether a ring is the first of its bar. With the clock it is known on which beat it will go past, and
    /// that is asked in every frame: the clock can find the bars, or others, while a ring is on its way.
    /// Where only the Hits lead it is every fourth one, and so it is where a bar has a single ring or less.
    private mutating func isFirst(_ number: Int, _ u: VizUniforms, perBeat: Double) -> Bool {
        guard u.clockConfidence > 0, Double(u.beatsPerBar) * perBeat >= 1.5 else {
            return (number - anyFirst).isMultiple(of: 4)
        }
        let ahead = (Double(number) - offset) / perBeat - Double(u.beats.rounded(.down))
        let bars = (Double(u.beatInBar) + ahead) / Double(u.beatsPerBar)
        guard abs(bars - bars.rounded()) < 0.01 else { return false }
        anyFirst = number
        return true
    }

    /// The light that a ring has from the last beats, `k` rings ahead. It jumps from ring to ring into the
    /// depth, and `crest` is how much brighter it is where it has just come.
    private func light(_ k: Float, crest: Float) -> Float {
        lights.reduce(0) { sum, light in
            let since = light.age - max(k, 0) / Self.lightSpeed
            return since < 0 ? sum : sum + light.light * exp(-since / 0.20) * (1 + crest * exp(-since / 0.06))
        }
    }

    /// The circle in which a ring lies with the loudest sound that it can keep and as much out of focus as it
    /// gets.
    static func outer(_ ring: Ring, point: Float) -> Float {
        let width = 0.12 * (1 + 0.5 * ring.bass) * ring.thickness
        return ring.size * (1 + point + 0.11 * ring.bass + width) + 0.5 * ring.blur + 0.06
    }

    /// Works out which rays can't meet any of the rings behind a ring. That is most of those that the glass
    /// has thrown aside, and the picture is done with them.
    private func clear(_ list: inout [Ring]) {
        let end = list[list.count - 1], point = max(look.shape.point, before.shape.point)
        for index in list.indices {
            let ring = list[index]
            let drift =
                SIMD2(end.centerX - ring.centerX, end.centerY - ring.centerY)
                / max(end.depth - ring.depth, 0.01)
            var reach: Float = 0
            for other in list[index...] {
                let aside =
                    SIMD2(other.centerX - ring.centerX, other.centerY - ring.centerY)
                    - drift * (other.depth - ring.depth)
                reach = max(reach, simd_length(aside) + Self.outer(other, point: point))
            }
            (list[index].driftX, list[index].driftY, list[index].reach) = (drift.x, drift.y, reach * reach)
        }
    }

    /// The colors of the rings go after those of the Palette. While one cover fades into the next, another
    /// place in it can become the brightest, and then all ways through it end somewhere else from one frame
    /// to the next.
    private mutating func paint(_ palette: Float, _ wave: PaletteWave, _ dt: Float) -> RingColors {
        if known?.palette != palette || known?.wave != wave {
            known = (palette, wave, RingColors(palette: Int(palette + 0.5), wave: wave))
        }
        var painted = colors ?? known!.colors
        painted.follow(known!.colors, dt)
        colors = painted
        return painted
    }

    private mutating func send(_ u: VizUniforms, _ dt: Float, isCalm: Bool) {
        for index in lights.indices { lights[index].age += dt }
        guard u.beatHit > 0.5 else { return }
        let (inBar, perBar) = u.clockConfidence > 0 ? (Int(u.beatInBar), Int(u.beatsPerBar)) : (kicks % 4, 4)
        kicks += 1
        guard !isCalm || NightRide.isLitInCalm(inBar, of: perBar) else { return }
        let loud = u.clockConfidence > 0 ? 1 : share * (0.35 + 0.65 * u.energy)
        lights.insert(
            (0, loud * (1 - exp(-1.6 * u.beat)) * (inBar == 0 ? 1.2 : 1) * (1 - 0.7 * blaze)), at: 0)
        lights = Array(lights.prefix(4))
    }

    /// Another Section has another look. If one is still on its way, the next one waits.
    private mutating func turn(_ u: VizUniforms, _ dt: Float) {
        sinceLook = min(sinceLook + dt, 100)
        let section = Int(u.section)
        let choice = Int(u.p5.rounded())
        let count = Self.order.count
        let shape =
            choice > 0
            ? Shape(rawValue: min(choice, Shape.allCases.count) - 1)!
            : Self.order[((section % count) + count) % count]
        let wanted = (
            shape: shape, mood: ((section % RingColors.moods) + RingColors.moods) % RingColors.moods
        )
        if !hasLook {
            (hasLook, look, before) = (true, wanted, wanted)
        } else if wanted != look, sinceLook > 1.9 {
            (before, look, sinceLook) = (look, wanted, 0)
        }
    }

    /// Moves the road on. With the clock a ring goes past with every beat. Where only the Hits lead, the
    /// Count waits for the next one, and the camera goes on without it.
    private mutating func drive(_ u: VizUniforms, _ dt: Double, perBeat: Double, isCalm: Bool) {
        let (count, phase) = (Double(u.beats.rounded(.down)), Double(u.beatPhase))
        if count != beat { (beat, strength) = (count, u.beatStrength) }
        if u.clockConfidence == 0, grid != nil { (grid, lag) = (nil, 0) }
        if sinceBounce >= 1 { isRushing = false }
        // After a Drop it is there within a quarter of a second, or its last ring would creep past. Otherwise it takes its
        // time. A fast song has more than two rings in a second as it is, and with half a ring more on top of that a third
        // of a field flashed.
        let left = lag * exp(-dt / (isRushing ? 0.12 : 1.5))
        let caughtUp = lag - (isRushing ? max(left - 5 * dt, min(left, 0)) : left)
        lag -= caughtUp
        guard u.clockConfidence > 0 else {
            road += caughtUp
            if u.beatHit > 0.5 {
                share = 0.15 + 0.85 * simd_smoothstep(0.34, 0.48, Float(sinceKick))
                (sinceKick, kick) = (0, isCalm ? 0 : Double(u.beat * share * max(1 - 2 * blaze, 0)))
            }
            let pace = Double(u.bpm) / 60 * perBeat
            road += NightRide.roll(sinceKick + dt, pace: pace, strength: kick)
            road -= NightRide.roll(sinceKick, pace: pace, strength: kick)
            sinceKick += dt
            return
        }
        (sinceKick, kick) = (100, 0)
        let way = isCalm ? phase : NightRide.way(phase: phase, strength: Double(strength))
        let place = (count + way) * perBeat
        // At a low Speed not every beat has a ring. The first of a bar gets one, if the bars allow it.
        let bar = Double(u.beatsPerBar) * perBeat
        let hasBars = bar == bar.rounded()
        let first = (count - Double(u.beatInBar)) * perBeat
        let isOff = hasBars && abs(first + offset - (first + offset).rounded()) > 0.01
        if grid != perBeat || isOff {
            // The nearest place where a ring fits to the Count. When it was always the next one, the camera went past
            // four rings in a second where the clock found the beat right after a Drop, and half of a field flashed.
            let fraction = hasBars ? first.rounded(.up) - first : 0
            offset = (road - place - fraction).rounded(hasLook ? .toNearestOrAwayFromZero : .up) + fraction
            // Whoever has just come in is on the beat at once.
            if !hasLook { road = place + offset }
            (lag, isRushing) = (place + offset - road, false)
            grid = perBeat
        }
        // It never goes back. If that place is behind it, it goes slowly until the Count is there, and `lag` has to know of
        // that, or it stands still later. If the Count stands still itself, it doesn't get far.
        let least = lag < -0.01 && lag > -0.75 ? Double(u.bpm) / 240 * perBeat * dt : 0
        road = max(road + least, place + offset - lag)
        lag = place + offset - road
    }

    private func follow(_ value: inout Float, _ target: Float, up: Float, down: Float, _ dt: Float) {
        value += (target - value) * (1 - exp(-dt / (target > value ? up : down)))
    }

    /// How the tunnel winds. The camera is on its line and looks at a ring some way ahead, so what is close
    /// stays where it is, and the end of the tunnel wanders. It also turns its head a little, or the opening
    /// would be in the middle of the picture for the whole evening.
    private struct Bend {
        /// The ring that it looks at.
        static let gate: Float = 8

        let road: Double
        let far: Float
        let here: SIMD2<Float>
        let ahead: SIMD2<Float>
        /// How far aside it all is for each step of depth.
        let aside: SIMD2<Float>

        /// With less than 1 of `room` it turns less from side to side, in a window that is narrower than
        /// 16:10 or so wide that a side would be black.
        init(road: Double, _ far: Float, room: Float) {
            (self.road, self.far) = (road, far)
            here = Self.line(road)
            ahead = Self.line(road + Double(Self.gate))
            // Twice as far would leave half of the picture empty.
            let turned = far / (1 + 0.5 * max(far - 1, 0))
            aside =
                turned
                * SIMD2(
                    0.17 * room * Float(sin(road * 0.071 + 0.6)), 0.11 * Float(sin(road * 0.053 + 2)))
        }

        private static func line(_ place: Double) -> SIMD2<Float> {
            SIMD2(
                Float(sin(place * 0.113) + 0.5 * sin(place * 0.047 + 1)),
                Float(0.7 * sin(place * 0.091 + 2) + 0.4 * sin(place * 0.059)))
        }

        /// Where the middle of a ring is. It never gets out of `opening`, which is how large a ring in front
        /// of it looks. With Bend at 2 the farthest ones were loose crumbs beside the tunnel.
        func at(_ k: Float, depth: Float, opening: Float) -> SIMD2<Float> {
            let wanted = 1.1 * far * (Self.line(road + Double(k)) - here - (ahead - here) * k / Self.gate)
            let much = simd_length(wanted) / (depth * 0.6 * opening)
            return wanted / pow(1 + pow(much, 4), 0.25) + aside * depth
        }
    }
}

/// The colors of the glass from the ring in front to the end of the tunnel, as amounts of light.
nonisolated struct RingColors: Equatable {
    /// How many ways through the colors there are. Another Section takes another one.
    static let moods = 3

    /// From the ring in front, which is magenta in the icon, to the farthest.
    private static let own: [[SIMD3<Float>]] = [
        [
            [0.90, 0.02, 0.28], [0.62, 0.03, 0.66], [0.26, 0.06, 0.92], [0.02, 0.24, 0.95],
            [0.04, 0.70, 0.55], [0.42, 1.0, 0.36],
        ],
        [
            [0.10, 0.05, 0.85], [0.36, 0.05, 0.90], [0.74, 0.04, 0.70], [0.95, 0.06, 0.30],
            [1.00, 0.28, 0.10], [1.0, 0.72, 0.30],
        ],
        [
            [0.02, 0.34, 0.60], [0.02, 0.22, 0.92], [0.22, 0.08, 0.95], [0.62, 0.06, 0.80],
            [0.95, 0.10, 0.62], [0.42, 0.26, 1.0], [0.06, 0.72, 1.0],
        ],
    ]

    /// Where in a Palette each of those ways begins, passes and ends. Most of Ember is gray or purple, and
    /// Violet has an orange in it, so they keep to the part that has their name.
    private static let ways: [Int: [SIMD3<Float>]] = [
        1: [[0.27, 0.12, -0.09], [0.06, 0.24, -0.05], [0.16, 0.28, -0.02]],
        2: [[-0.45, -0.28, -0.06], [-0.22, -0.42, -0.10], [-0.04, -0.34, -0.12]],
        3: [[0.55, 0.47, 0.39], [0.41, 0.53, 0.40], [0.46, 0.54, 0.41]],
    ]

    /// How much light a Drop gives it. With as much in Mono as in the visualizer's own colors a fifth of the
    /// picture flashed.
    private(set) var flood: Float
    /// Every way at `places` places, with all stops among them.
    private var table: [[SIMD3<Float>]]
    private static let places = 31

    init(palette: Int, wave: PaletteWave) {
        let isOwn = palette == Palettes.own
        flood = isOwn ? 5 : 2.6
        // Any other goes through most of its colors, to the brightest at the end of the tunnel.
        let end = (0..<24).map { Float($0) / 24 }.max {
            Self.luminance(wave.color($0)) < Self.luminance(wave.color($1))
        }!
        let ways = Self.ways[palette] ?? [0.70, -0.55, 0.42].map { [end - $0, end - $0 / 2, end] }
        table = (0..<Self.moods).map { mood in
            (0..<Self.places).map { index in
                let t = Float(index) / Float(Self.places - 1)
                if isOwn { return Self.on(Self.own[mood], t) }
                let place = Self.on((0..<3).map { SIMD3(repeating: ways[mood][$0]) }, t).x
                return Self.glass(wave.color(place), t)
            }
        }
    }

    static func luminance(_ color: SIMD3<Float>) -> Float { simd_dot(color, [0.2126, 0.7152, 0.0722]) }

    /// `t` is 0 in front and 1 at the end.
    func at(_ t: Float, mood: Int) -> SIMD3<Float> { Self.on(table[mood], t) }

    /// Goes after the colors of another Palette, each of them straight to its new one and never faster than
    /// in a third of a second through all there is. A cover that fades into the next is slower than that by
    /// itself.
    mutating func follow(_ wanted: RingColors, _ dt: Float) {
        guard self != wanted else { return }
        flood = wanted.flood
        for mood in table.indices {
            for place in table[mood].indices {
                let way = wanted.table[mood][place] - table[mood][place], share = 3 * dt / simd_length(way)
                table[mood][place] = share < 1 ? table[mood][place] + way * share : wanted.table[mood][place]
            }
        }
    }

    /// The place `t`, from 0 to 1, on a way with stops.
    private static func on(_ stops: [SIMD3<Float>], _ t: Float) -> SIMD3<Float> {
        let place = min(max(t, 0), 1) * Float(stops.count - 1), index = min(Int(place), stops.count - 2)
        return simd_mix(stops[index], stops[index + 1], SIMD3(repeating: place - Float(index)))
    }

    /// What a color of a Palette is in glass.
    private static func glass(_ color: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        // A Palette has dark places, and glass of that color would be a hole. So it gives its hue, and only
        // half of how bright it is.
        let color = simd_max(color, SIMD3(repeating: 0.01)), strongest = color.max()
        var light = pow(color / strongest, 1.7) * (0.5 + 0.5 * pow(strongest, 1.7))
        light = simd_mix(light, SIMD3(repeating: light.max()), SIMD3(repeating: 0.12 * t * t * t))
        // What is close is large, and white glass has five times the light of blue. It would flash.
        return light * min(1, (0.14 + 0.66 * t * t * t) / luminance(light))
    }
}

nonisolated extension SIMD4<Float> {
    fileprivate var rgb: SIMD3<Float> { SIMD3(x, y, z) }
}

nonisolated private func pow(_ base: SIMD3<Float>, _ power: Float) -> SIMD3<Float> {
    SIMD3(pow(base.x, power), pow(base.y, power), pow(base.z, power))
}
