import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Spectrum Tunnel that has a memory, and for what the shaders make of it.
@MainActor @Suite(.takesTurns)
struct RingFlightTests {

    /// A flight as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Flight {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var sensitivity = 1.0
        var isCalm = false
        var options: [String: Double] = [:]
        var palette = Palettes.own
        var cover: CoverColors?
        var size = SIMD2<Float>(1920, 1200)
        /// Bass, middle and treble.
        var sound = RingFlight.Sound(0.5, 0.4, 0.2)
        /// What was to be heard before the first frame.
        var past: (Double) -> RingFlight.Sound = { _ in RingFlight.Sound() }
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?
        /// The beat of the Count on which the bars begin.
        var firstBeat = 0

        private(set) var u = VizUniforms()
        private(set) var frame = RingFlight.Frame()
        private(set) var rings: [RingFlight.Ring] = []
        /// How far it has come in this frame, in rings.
        private(set) var step = 0.0
        private(set) var way = 0.0
        private var (flight, composer) = (RingFlight(), FrameComposer())
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, everybody knows it, and it is loud.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength, moment.energy) = (perBar, 1, 0.8)
        }

        /// Which of the rings are thick, counted from the one that goes past next.
        var thick: [Int] {
            let (usual, gone) = (
                rings.map(\.thickness).min()!, rings[0].depth < RingFlight.nearest + 0.001 ? 1 : 0
            )
            return rings.indices.filter { rings[$0].thickness > 1.2 * usual }.map { $0 - gone }
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = (Int(beat) - firstBeat + moment.beatsPerBar) % moment.beatsPerBar
            moment.bar = Int(beat) / moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                moment.toDrop = left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                moment.build = left > 0 ? max(0, 1 - left / 16) : 0
            }
            draw(dt)
        }

        /// The next frame where only the Hits lead, `sinceHit` seconds after one.
        mutating func roll(_ dt: Double = 1.0 / 64, sinceHit: Double, loud: Double = 0) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            snapshot.bass = Float(loud)
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            moment.energy = loud
            draw(dt, snapshot)
        }

        private mutating func draw(_ dt: Double, _ heard: AudioSnapshot? = nil) {
            let descriptor = TunnelVisualizer.descriptor
            var snapshot = heard ?? AudioSnapshot()
            if heard == nil { (snapshot.bass, snapshot.mid, snapshot.treble) = (sound.x, sound.y, sound.z) }
            composer.advance(
                snapshot: snapshot, moment: moment, cover: cover, time: 0, dt: Float(dt),
                reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: descriptor)
            (tuning.speed, tuning.sensitivity, tuning.paletteIndex) = (speed, sensitivity, palette)
            for (id, value) in options { tuning.options[id] = value }
            u = composer.uniforms(
                tuning: tuning, descriptor: descriptor, resolution: size, sinceBuild: 1)
            let before = flight.road
            (frame, rings) = flight.advance(u, wave: u.paletteWave, music: moment.beats, past: past)
            step = flight.road - before
            way += step
        }
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes
    /// are checked on the other side, by a `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        func check<Value: BitwiseCopyable>(_ value: Value, _ type: String, floats: Int) throws {
            #expect(MemoryLayout<Value>.stride == floats * 4)
            var value = value
            withUnsafeMutableBytes(of: &value) { bytes in
                let all = bytes.bindMemory(to: Float.self)
                for index in all.indices { all[index] = Float(index + 1) }
            }
            let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
            let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
            let answers = try SharedShader.answers(
                named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
                in: SharedShader.File("Tunnel.metal", type, [value]))
            for ((name, value), answer) in zip(fields, answers) {
                let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
                #expect(answer == expected, "\(type).\(name)")
            }
        }
        try check(RingFlight.Frame(), "TunnelFrame", floats: 16)
        try check(RingFlight.Ring(), "TunnelRing", floats: 28)
        let tunnel = SharedShader.File("Tunnel.metal", "TunnelFrame", [RingFlight.Frame()])
        let counts = try SharedShader.answers(
            "float4(kTunnelPoints, kTunnelRays, sizeof(TunnelPoint), 0)", [(VizUniforms(), 0)], in: tunnel)[0]
        #expect(counts.x == Float(TunnelVisualizer.points))
        #expect(counts.y == Float(RingFlight.rays), "or they slide along the glass as it turns")
        #expect(counts.z == Float(TunnelVisualizer.pointLength))
        // Both sides know the corners. The rays go around with them, so there have to be as many for each.
        let corners = try SharedShader.answers(
            "tunnelCorners(int(x))", RingFlight.Shape.allCases.map { (VizUniforms(), Float($0.rawValue)) },
            in: tunnel)
        for (shape, corners) in zip(RingFlight.Shape.allCases, corners) {
            #expect(corners.x == Float(shape.corners) && corners.y == shape.point, "\(shape)")
            #expect(Int(counts.y).isMultiple(of: shape.corners))
        }
    }

    // MARK: - The road

    /// A ring goes past with every beat, and a thick one on the first of every bar. A Drop rushes past a
    /// whole bar of them, so that is still so after it.
    @Test(arguments: [3, 4], [false, true])
    func oneRingForEveryBeat(perBar: Int, hasDrop: Bool) {
        var flight = Flight(perBar: perBar)
        if hasDrop { flight.drop = Double(4 * perBar) }
        // Up to the third bar after the Drop.
        for _ in 0..<(7 * perBar * 32) { flight.go() }
        let start = flight.way
        for beat in 0..<(8 * perBar) {
            #expect(flight.moment.beatPhase == 0 && abs(flight.way - start - Double(beat)) < 0.01)
            let thick = flight.thick
            #expect(thick.count >= (RingFlight.most - 1) / perBar)
            #expect(thick.allSatisfy { ($0 + beat).isMultiple(of: perBar) }, "\(thick), \(beat) beats later")
            // They are paler and brighter as well, next to the two around them.
            let least = flight.rings.map(\.thickness).min()!
            let isThick = flight.rings.map { $0.thickness > 1.2 * least }
            if let one = isThick.indices.first(where: { $0 > 3 && isThick[$0] }) {
                let (first, around) = (flight.rings[one].color.rgb, [one - 1, one + 1])
                func usual(_ value: (SIMD3<Float>) -> Float) -> Float {
                    around.reduce(0) { $0 + value(flight.rings[$1].color.rgb) } / 2
                }
                let pale = first.min() / first.max() - usual { $0.min() / $0.max() }
                let light = RingColors.luminance(first) / usual(RingColors.luminance)
                #expect(pale > 0.05 && light > 1.2, "\(pale), \(light)")
            }
            for _ in 0..<32 {
                flight.go()
                #expect(flight.step > 0, "it only goes forward")
            }
        }
    }

    /// The clock can find the bars, or others, when all rings are on their way already. Those that go past
    /// from then on are the right ones, and none of them jumps.
    @Test func theBarsAreFoundOnTheWay() {
        var flight = Flight()
        for _ in 0..<(8 * 32) { flight.go() }
        #expect(flight.thick.first == 0)
        flight.firstBeat = 1
        for _ in 0..<(8 * 32) {
            let (before, gone) = (flight.rings, Int(flight.way))
            flight.go()
            for (one, other) in zip(before.dropFirst(Int(flight.way) - gone), flight.rings) {
                #expect(abs(one.thickness - other.thickness) < 0.05)
            }
        }
        #expect(flight.thick.allSatisfy { $0 % 4 == 1 }, "\(flight.thick)")
    }

    /// Below a Speed of 0.75 not every beat has a ring. The first of a bar has one, wherever the Count began,
    /// or no ring would ever be thick. A bar with a single ring makes every fourth one thick.
    @Test(arguments: [(0.5, 0), (0.5, 1), (0.5, 2), (0.5, 3), (0.3, 1)])
    func barsHaveAThickRingAtALowSpeed(speed: Double, firstBeat: Int) {
        var flight = Flight()
        (flight.speed, flight.firstBeat) = (speed, firstBeat)
        let distance = speed < 0.375 ? 4 : 2
        // Until none is left of those that were there at the start. Here too it is one ring in 2 or 4 beats.
        for _ in 0..<(28 * distance * 32) { flight.go() }
        for _ in 0..<(8 * 32) {
            flight.go()
            let thick = flight.thick
            #expect(thick.count >= RingFlight.most / distance)
            #expect(zip(thick, thick.dropFirst()).allSatisfy { $1 - $0 == distance }, "\(thick)")
        }
        // Up to the next first beat of a bar, when one of them is where the camera is.
        while flight.moment.beatInBar != 0 || flight.moment.beatPhase != 0 { flight.go() }
        #expect(speed < 0.375 || flight.thick.first == 0, "\(flight.thick)")
    }

    /// The Hits come and go, and nobody knows a bar. Every fourth ring is thick all the same, through pauses,
    /// rolls and the bass that comes back.
    @Test func everyFourthRingByTheHits() {
        var flight = Flight()
        for step in 0..<(40 * 64) {
            let time = Double(step) / 64
            let since =
                switch time {
                case 8..<14: time - 7.5
                case 20..<24: time.truncatingRemainder(dividingBy: 0.15)
                default: time.truncatingRemainder(dividingBy: 0.5)
                }
            flight.roll(sinceHit: since, loud: (8..<24).contains(time) ? 0.3 : 0.9)
            guard step > 0 else { continue }
            let thick = flight.thick
            #expect(thick.count >= 6)
            #expect(zip(thick, thick.dropFirst()).allSatisfy { $1 - $0 == 4 }, "\(thick) at \(time) s")
        }
    }

    /// A ring keeps the loudest that was to be heard in its first beat, for as long as it is on its way: 26
    /// beats, and at a low Speed 104.
    @Test(arguments: [1, 0.5, 0.3])
    func everyRingKeepsItsSound(speed: Double) {
        var flight = Flight()
        flight.speed = speed
        flight.past = { ago in
            #expect(ago < 31, "nobody knows what there was before")
            return RingFlight.Sound(repeating: ago > 20 ? 0.6 : 0.3)
        }
        let perBeat = RingFlight.rings(speed: Float(speed)).perBeat
        var kept: [Int: RingFlight.Sound] = [:]
        flight.go()
        let old = flight.rings.map(\.bass)
        #expect(old.max()! > 2 * old.min()! && old.min()! > 0.1, "those under way ask what there was")
        for step in 1..<(140 * 32) {
            let beat = Double(step) / 32
            flight.sound = beat.truncatingRemainder(dividingBy: 1) < 0.5 ? [0.3, 0.2, 0.1] : [0.2, 0.2, 0.1]
            // One loud beat in seven, as loud as it gets only at its end.
            if Int(beat).isMultiple(of: 7) {
                flight.sound *= 2 * Float(beat.truncatingRemainder(dividingBy: 1)) + 0.5
            }
            flight.go()
            for (place, ring) in flight.rings.enumerated() {
                let number = Int(flight.way.rounded(.down)) + place
                let sound = RingFlight.Sound(ring.bass, ring.middle, ring.treble)
                if let before = kept[number] {
                    #expect(before == sound, "ring \(number) at beat \(beat)")
                } else if Double(RingFlight.most - 1 - place) > 1.1 * perBeat {
                    kept[number] = sound
                }
            }
        }
        #expect(Set(kept.values.map(\.x)).count > 2, "not all of them are the same")
    }

    /// Sensitivity is in what they keep as well. What plays now lights the ring in front first and those in
    /// the depth later.
    @Test func howLoudARingIsAndWhen() {
        func kept(_ sensitivity: Double) -> [RingFlight.Ring] {
            var flight = Flight()
            flight.sensitivity = sensitivity
            for _ in 0..<(30 * 32) { flight.go() }
            return flight.rings
        }
        let (usual, less) = (kept(1), kept(0.5))
        for (one, other) in zip(usual, less) {
            #expect(other.bass < 0.7 * one.bass && other.middle < 0.7 * one.middle)
            #expect(other.treble < 0.7 * one.treble)
        }
        #expect(usual[0].hears < 0.01 && usual.last!.hears > 2)
        #expect(zip(usual.dropFirst(), usual.dropFirst(2)).allSatisfy { $1.hears > $0.hears + 0.1 })
    }

    /// Most of the way to the next ring comes right at the start of a beat, or nobody would see it. With
    /// Reduce Motion the camera glides.
    @Test(arguments: [false, true])
    func everyBeatPushes(isCalm: Bool) {
        var flight = Flight()
        flight.isCalm = isCalm
        for _ in 0..<(8 * 32) { flight.go() }
        let start = flight.way
        for _ in 0..<8 { flight.go() }
        let quarter = flight.way - start
        // `FrameComposer` halves the Speed for Reduce Motion, and then only every other beat has a ring.
        let pace = RingFlight.rings(speed: flight.u.speed).perBeat
        #expect(abs(quarter - (isCalm ? 0.25 * pace : NightRide.way(phase: 0.25, strength: 1))) < 1e-3)
    }

    /// With Speed they are further apart or closer together. More than one in a beat would flash.
    @Test func thereIsNeverMoreThanOneRingInABeat() {
        for speed in stride(from: Float(0.1), through: 3, by: 0.05) {
            let (perBeat, apart) = RingFlight.rings(speed: speed)
            #expect(perBeat <= 1 && exp2(log2(perBeat).rounded()) == perBeat)
            #expect((0.55...1.8).contains(apart), "\(apart) at \(speed)")
        }
        #expect(RingFlight.rings(speed: 1) == (1, 1))
        let paces = stride(from: Float(0.2), through: 3, by: 0.1).map {
            Float(RingFlight.rings(speed: $0).perBeat) * RingFlight.rings(speed: $0).apart
        }
        #expect(zip(paces, paces.dropFirst()).allSatisfy { $0 < $1 }, "faster is faster")
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat, for a second and
    /// more. The camera goes on in every frame.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func itGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var flight = Flight()
        flight.isCalm = isCalm
        var waits = 0
        for step in 0..<Int(20 * 64) {
            let (time, before) = (Double(step) / 64, flight.moment.beats)
            flight.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += flight.moment.beats == before ? 1 : 0
            let rings = flight.step * 64
            #expect((0.4...7).contains(rings), "\(rings) rings a second at \(time) s")
        }
        #expect(distance == 0.5 || waits > 100)
    }

    /// The clock finds the beat in the middle of a song and loses it again. Neither turns the camera back or
    /// throws it ahead.
    @Test func theClockComesAndGoes() {
        var flight = Flight()
        for turn in 0..<3 {
            for step in 0..<(5 * 64) {
                flight.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.47))
                #expect(flight.step > 0 && flight.step < 0.2)
            }
            var known = Flight().moment
            (known.beats, known.pulses) = (100.37 + Double(turn), flight.moment.pulses)
            flight.moment = known
            for step in 0..<(8 * 32) {
                flight.go()
                #expect(flight.step >= 0 && flight.step < 0.2)
                #expect(step == 0 || flight.step > 0)
            }
        }
    }

    /// Where the clock finds the beat, the next ring can be anywhere. The camera waits for it or hurries, whichever
    /// is less, and is on the beat soon after. With a whole ring more in the second after the bass had come back, the tunnel
    /// flashed. While it waits it goes slowly and never stands still, also where a ring is eight beats long.
    @Test(
        arguments: Array(stride(from: 0.0, to: 1, by: 0.125)),
        [(1, false), (0.5, false), (0.3, false), (0.5, true), (0.3, true)])
    func theClockTakesOverGently(phase: Double, how: (speed: Double, isCalm: Bool)) {
        var flight = Flight()
        (flight.speed, flight.isCalm) = how
        // The bass comes back 0.4 to 1.0 s before that.
        let back = 4.6 - 0.7 * phase
        var hasRisen = false
        for step in 0..<(5 * 64) {
            let time = Double(step) / 64
            flight.roll(sinceHit: time.truncatingRemainder(dividingBy: 0.47), loud: time < back ? 0.3 : 0.9)
            hasRisen = hasRisen || flight.u.riseHit > 0.5
        }
        #expect(hasRisen)
        var known = Flight().moment
        (known.beats, known.pulses) = (100 + phase, flight.moment.pulses)
        flight.moment = known
        flight.go()
        let (perBeat, start) = (RingFlight.rings(speed: flight.u.speed).perBeat, flight.way)
        for _ in 0..<64 {
            flight.go()
            #expect(flight.step > 0)
        }
        // Two beats of this song.
        #expect(abs(flight.way - start - 2 * perBeat) < 0.55, "\(flight.way - start) rings")
        var before = flight.moment.beats
        for step in 0..<(6 * 64) {
            flight.go()
            #expect(flight.step > 0)
            defer { before = flight.moment.beats }
            guard step > 4 * 64, flight.moment.beats.rounded(.down) > before.rounded(.down) else { continue }
            // As the beat falls a ring is right at the camera, or half of the way to it at half the Speed.
            let left =
                (flight.rings[0].depth - RingFlight.nearest) / (flight.rings[1].depth - flight.rings[0].depth)
            #expect(abs((Double(left) / perBeat).remainder(dividingBy: 1)) < 0.1, "\(left)")
        }
    }

    /// Nobody has seen anything yet, so there is nothing to catch up with.
    @Test(arguments: [0, 0.3, 0.7])
    func whoeverComesInIsOnTheBeat(phase: Double) {
        var flight = Flight()
        flight.moment.beats = 100 + phase
        for _ in 0..<(4 * 32) {
            let before = flight.moment.beats.rounded(.down)
            flight.go()
            guard flight.moment.beats.rounded(.down) > before else { continue }
            let left =
                (flight.rings[0].depth - RingFlight.nearest) / (flight.rings[1].depth - flight.rings[0].depth)
            // It went past in this frame, or will in the next one.
            #expect(abs(left.remainder(dividingBy: 1)) < 0.2, "\(left)")
        }
    }

    /// A fast song has more than two rings in a second as it is. With half a ring more within half a second a third of a
    /// field flashed, a second and more after the bass had come back. It makes no difference how long ago that was, as long
    /// as the rings of the Drop are gone.
    @Test(arguments: Array(stride(from: 0.0, to: 1, by: 0.125)), [nil, 0.7, 0.9])
    func itTakesItsTimeToGetToTheBeat(phase: Double, sinceRise: Double?) {
        var flight = Flight()
        var hasRisen = false
        for step in 0..<(5 * 64) {
            let time = Double(step) / 64
            flight.roll(
                sinceHit: time.truncatingRemainder(dividingBy: 0.47),
                loud: time < 5 - (sinceRise ?? 5) ? 0.3 : 0.9)
            hasRisen = hasRisen || flight.u.riseHit > 0.5
        }
        #expect(hasRisen == (sinceRise != nil))
        var known = Flight().moment
        (known.beats, known.pulses) = (100 + phase, flight.moment.pulses)
        flight.moment = known
        flight.go()
        let start = flight.way
        // One beat of this song.
        for _ in 0..<32 { flight.go() }
        #expect((0.4...1.2).contains(flight.way - start), "\(flight.way - start) rings")
    }

    /// A Float can't tell the frames of a beat apart after a day.
    @Test func itIsAsSmoothAfterADay() {
        var (fresh, late) = (Flight(), Flight())
        late.moment.beats = 200_000
        for _ in 0..<2_000 {
            fresh.go()
            late.go()
            #expect(abs(fresh.way - late.way) < 1e-3)
        }
        for (one, other) in zip(fresh.rings, late.rings) {
            #expect(abs(one.depth - other.depth) < 1e-3 && one.thickness == other.thickness)
        }
    }

    /// No ring jumps from one frame to the next, whatever the song does, but for those that rush past as a
    /// smear on a Drop. When the nearest is gone, the second takes its place exactly.
    @Test(arguments: [nil, 24.0])
    func noRingJumps(drop: Double?) {
        var flight = Flight()
        flight.drop = drop
        for step in 0..<(48 * 32) {
            let (before, gone) = (flight.rings, Int(flight.way))
            if step == 40 * 32 { flight.moment.section += 1 }
            flight.go()
            guard step > 0, flight.frame.smear == 0 else { continue }
            let past = Int(flight.way) - gone
            for (one, other) in zip(before.dropFirst(past), flight.rings) where one.depth > 1 {
                // In the picture: how large it is, and how far its corners go around.
                let (a, b) = (one.size / one.depth, other.size / other.depth)
                #expect(abs(a - b) < 0.2, "at \(step)")
                #expect(abs((one.turn - other.turn).remainder(dividingBy: 1)) * a < 0.15, "at \(step)")
                #expect(abs(one.morph - other.morph) < 0.2 || one.shape != other.shape)
            }
        }
    }

    // MARK: - The light

    /// The light of a beat starts at the camera and gets from ring to ring into the depth. The whole tunnel
    /// never lights up at once.
    @Test func theLightRunsIntoTheDepth() {
        var flight = Flight()
        for _ in 0..<(8 * 32) { flight.go() }
        var brightest: [Int] = []
        for _ in 0..<20 {
            flight.go()
            let light = flight.rings.map { $0.color.w }
            brightest.append(light.indices.max { light[$0] < light[$1] }!)
            #expect(light.count { $0 > 0.6 } < RingFlight.most / 2)
        }
        #expect(brightest.first! <= 1 && brightest.last! >= 7)
        #expect(zip(brightest, brightest.dropFirst()).allSatisfy { $0 <= $1 })
    }

    /// Where only the Hits lead, a roll on the snare has three a second. If each of them had all of its light
    /// and its push, a Build would flash.
    @Test func aRollHoldsBack() {
        func most(every distance: Double) -> (light: Float, pace: Double) {
            var flight = Flight()
            var most = (light: Float(0), pace: 0.0)
            for step in 0..<(10 * 64) {
                flight.roll(
                    sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: distance), loud: 0.6)
                guard step > 5 * 64 else { continue }
                most = (
                    max(most.light, flight.rings[1].color.w),
                    max(most.pace, flight.step * 64 * flight.moment.period)
                )
            }
            return most
        }
        let (kicks, roll) = (most(every: 0.5), most(every: 0.35))
        #expect(kicks.light > 0.15 && roll.light < 0.5 * kicks.light, "\(roll.light) of \(kicks.light)")
        #expect(roll.pace < 0.7 * kicks.pace, "\(roll.pace) of \(kicks.pace)")
    }

    /// Nobody knows by the Hits how sure a beat is, but how loud the song is, and a quiet one has less light.
    @Test func quietHitsHaveLessLight() {
        func most(loud: Double) -> Float {
            var (flight, most) = (Flight(), Float(0))
            for step in 0..<(10 * 64) {
                flight.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.5), loud: loud)
                if step > 5 * 64 { most = max(most, flight.rings[1].color.w) }
            }
            // What `full` makes of it is another matter.
            let full = (flight.rings.map(\.thickness).min()! - 0.5) / 0.65
            return most / (0.4 + 0.6 * full)
        }
        #expect(most(loud: 0.35) < 0.75 * most(loud: 0.95))
    }

    /// `pulse` turns it up and down, and with Reduce Motion every other beat has none.
    @Test func howManyBeatsHaveLight() {
        func lit(_ change: (inout Flight) -> Void) -> [Float] {
            var flight = Flight()
            change(&flight)
            // From the middle of a beat to the middle of the next.
            for _ in 0..<(8 * 32 + 16) { flight.go() }
            return (0..<8).map { _ in
                (0..<32).reduce(Float(0)) { most, _ in
                    flight.go()
                    return max(most, flight.rings[1].color.w)
                }
            }
        }
        let usual = lit { _ in }
        #expect(usual.allSatisfy { $0 > 0.4 })
        #expect(lit { $0.options["pulse"] = 0 }.allSatisfy { $0 < 1e-6 })
        for (one, two) in zip(usual, lit { $0.options["pulse"] = 2 }) {
            #expect((2...2.3).contains(two / one))
        }
        let calm = lit { $0.isCalm = true }
        #expect(calm.count { $0 > 0.3 } == 4 && calm.count { $0 < 0.15 } == 4, "\(calm)")
    }

    /// Pulse at 2 has to be another picture than at 1. In front, where a ring is large, a part of what it
    /// adds is taken back, or it would flash. In the depth it runs ahead as a crest.
    @Test func pulseShowsInTheDepth() {
        func most(_ pulse: Double) -> [Float] {
            var flight = Flight()
            flight.options["pulse"] = pulse
            for _ in 0..<(8 * 32) { flight.go() }
            var most = [Float](repeating: 0, count: RingFlight.most)
            for _ in 0..<32 {
                flight.go()
                for (place, ring) in flight.rings.enumerated() {
                    most[place] = max(most[place], ring.color.w * ring.room)
                }
            }
            return most
        }
        let more = zip(most(2), most(1)).map { $0 / $1 }
        #expect(more[0] < 1.4 && more[10...18].allSatisfy { $0 > 2.5 }, "\(more)")
    }

    /// One light at a time after a Drop, or the first two seconds flash: what the sound lights holds back, so
    /// do the next beats, and Glow and Pulse add nothing before it is over.
    @Test func aDropHoldsTheOtherLightsBack() {
        func light(
            _ options: [String: Double]
        ) -> (before: RingFlight.Frame, after: [RingFlight.Frame], beat: Float) {
            var flight = Flight()
            (flight.options, flight.drop) = (options, 16)
            for _ in 0..<(16 * 32 - 1) { flight.go() }
            let before = flight.frame
            var (after, beat) = ([RingFlight.Frame](), Float(0))
            for step in 0..<(8 * 32) {
                flight.go()
                after.append(flight.frame)
                if step == 34 { beat = flight.rings[1].color.w - flight.rings[RingFlight.most - 1].color.w }
            }
            return (before, after, beat)
        }
        let (usual, high) = (light([:]), light(["glow": 2.5, "pulse": 2]))
        // They go down while that of the Drop comes up.
        #expect(usual.after[0].live > 0.85 * usual.before.live)
        #expect(usual.after[13..<32].allSatisfy { $0.live < 0.4 * usual.after.last!.live })
        #expect(usual.beat < 0.4)
        #expect(abs(high.beat - usual.beat) < 0.1, "\(high.beat) and \(usual.beat)")
        for step in 13..<24 { #expect(abs(high.after[step].rest - usual.after[step].rest) < 1e-3) }
        #expect(high.after.last!.rest > 1.5 * usual.after.last!.rest)
    }

    /// A quiet song has thin rings far apart that hardly shine, a loud one thick ones close together. It
    /// takes a moment to get from one to the other.
    @Test func quietAndLoudLookDifferent() {
        var flight = Flight()
        func look(energy: Double) -> (thickness: Float, apart: Float, light: Float) {
            flight.moment.energy = energy
            for _ in 0..<(16 * 32 + 8) { flight.go() }
            let rings = flight.rings
            return (
                rings[5].thickness, rings[6].depth - rings[5].depth, flight.frame.rest + flight.frame.live
            )
        }
        let (quiet, loud) = (look(energy: 0.12), look(energy: 0.7))
        #expect(loud.thickness > 2 * quiet.thickness && loud.apart < 0.8 * quiet.apart)
        #expect(loud.light > 4 * quiet.light)
        flight.moment.energy = 0.12
        flight.go()
        #expect(flight.frame.live > 0.9 * loud.light * 0.36 / (0.36 + 0.075), "one frame is not enough")
    }

    /// While nothing plays the glass glows by itself, and a slow light wanders into the depth. Both go when
    /// music comes, however quiet it is.
    @Test func silenceIsNotBlack() {
        var flight = Flight()
        (flight.moment.energy, flight.moment.pulseStrength) = (0, 0)
        for _ in 0..<(16 * 32) { flight.go() }
        let rest = flight.frame.rest
        var (last, brightest): ([RingFlight.Ring], [Int]) = ([], [])
        for _ in 0..<(16 * 32) {
            flight.go()
            let rings = flight.rings, lights = rings.map(\.color.w)
            // Once a beat a ring is gone, and each has the place of the one before it.
            let isNext = !last.isEmpty && rings[0].depth > last[0].depth
            for (one, before) in zip(rings, last.dropFirst(isNext ? 1 : 0)) {
                #expect(abs(one.color.w - before.color.w) < 0.1, "no ring lights up at once")
            }
            last = rings
            // One period is sixteen rings, and there is always one light among them.
            brightest.append(lights[2..<18].enumerated().max { $0.element < $1.element }!.offset)
            #expect(lights[2..<18].max()! > 1.2 && lights[2..<18].min()! < 0.05)
        }
        let thickness = flight.rings[5].thickness
        let steps = zip(brightest, brightest.dropFirst()).map { $1 - $0 }.filter { $0 != 0 }
        #expect(steps.filter { $0 > 0 }.count > 12, "it goes into the depth")
        flight.moment.energy = 0.12
        for _ in 0..<(8 * 32) { flight.go() }
        #expect(flight.frame.rest < 0.4 * rest && flight.rings.allSatisfy { $0.color.w < 0.02 })
        #expect(flight.rings.allSatisfy { $0.thickness < 1.36 / 1.35 * thickness }, "and thin rims come back")
    }

    /// Whoever comes in during a loud song sees thick glass from the first frame on, and in the middle of a
    /// Build a tunnel that is wound up already.
    @Test func itBeginsInTheMiddle() {
        for build in [0.0, 1] {
            var flight = Flight()
            flight.moment.build = build
            flight.go()
            let (first, start) = (flight.rings[5], shape(flight))
            for _ in 0..<(16 * 32) { flight.go() }
            #expect(abs(flight.rings[5].thickness / first.thickness - 1) < 0.36, "one of them may be a first")
            #expect(
                abs(shape(flight).twist - start.twist) < 0.01 && abs(shape(flight).apart - start.apart) < 0.01
            )
        }
    }

    // MARK: - Builds, Drops and Sections

    /// How far ring 6 is turned against ring 5, and how far apart they are.
    private func shape(_ flight: Flight) -> (twist: Float, apart: Float) {
        let rings = flight.rings
        return ((rings[5].turn - rings[6].turn).remainder(dividingBy: 1), rings[6].depth - rings[5].depth)
    }

    /// A Build twists the tunnel tighter and pulls the rings together, and what comes near its end lets light
    /// in at the end of the tunnel. If it breaks off, the tunnel opens again.
    @Test func aBuildWindsTheTunnelUp() {
        var flight = Flight()
        for _ in 0..<(8 * 32) { flight.go() }
        let usual = shape(flight)
        #expect(abs(usual.twist - RingFlight.twisted(RingFlight.twist)) < 1e-3)
        #expect(abs(usual.apart - RingFlight.spacing) < 1e-3)
        var last = usual
        for quarter in 1...4 {
            for step in 0..<(4 * 32) {
                flight.moment.build = (Double(quarter - 1) + Double(step) / 128) / 4
                flight.go()
                #expect(flight.moment.build > 0.5 || flight.frame.end.w == 0, "it is dark for half of it")
            }
            let now = shape(flight)
            #expect(now.twist >= last.twist && now.apart <= last.apart)
            last = now
        }
        #expect(last.twist > 1.9 * usual.twist && last.apart < 0.55 * usual.apart)
        #expect(flight.rings[1].size > 0.95 && flight.rings[20].size < 0.65, "it is a drill")
        #expect(flight.frame.end.w > 0.7 && flight.rings.last!.lit > 0.7 && flight.rings[15].lit < 0.05)
        flight.moment.build = 0
        for _ in 0..<(12 * 32) { flight.go() }
        #expect(abs(shape(flight).apart - usual.apart) < 0.01 && flight.frame.end.max() < 0.01)
    }

    /// The light at the end is in the middle of what one sees of the opening, also where the tunnel winds
    /// away. It hung on the last ring once, was half hidden and jumped with every beat.
    @Test func theLightAtTheEndIsInTheMiddle() {
        var flight = Flight()
        for _ in 0..<(8 * 32) { flight.go() }
        var last: SIMD2<Float>?, furthest: Float = 0
        for _ in 0..<(64 * 32) {
            flight.moment.build = 0.9
            flight.go()
            let light = SIMD2(flight.frame.endX, flight.frame.endY)
            // How far it is to the nearest edge on every side, to the left and to the right.
            var (left, right) = (Float.infinity, Float.infinity)
            for ring in flight.rings.dropFirst(4).dropLast(3) {
                left = min(left, light.x - (ring.centerX - ring.size) / ring.depth)
                right = min(right, (ring.centerX + ring.size) / ring.depth - light.x)
            }
            #expect(left > 0 && abs(left - right) < 0.35 * (left + right), "\(left) and \(right)")
            if let last { furthest = max(furthest, simd_distance(light, last)) }
            last = light
        }
        #expect(furthest < 0.004, "\(furthest)")
    }

    /// A quiet song has thin rims on black, but not up to its Drop. A Build fills the tunnel.
    @Test func aQuietBuildFillsTheTunnel() {
        var (flight, still) = (Flight(), Flight())
        (flight.drop, flight.moment.energy, still.moment.energy) = (16, 0.1, 0.1)
        for _ in 0..<(16 * 32 - 1) {
            flight.go()
            still.go()
        }
        #expect(flight.rings[5].thickness > 1.5 * still.rings[5].thickness)
        #expect(flight.frame.live > 1.5 * still.frame.live)
    }

    /// With a Drop the camera shoots past a whole bar of rings, all of them light up, they spring apart and
    /// the tunnel turns the other way. That happens once, and with Reduce Motion there is only the light.
    ///
    /// Down and up again is a flash to macOS. So it doesn't get darker right before a Drop that a Song Map
    /// knows of, there is no dark frame in between, and the light takes a moment to come.
    @Test(arguments: [false, true])
    func aDropLetsGo(isCalm: Bool) {
        var flight = Flight()
        (flight.drop, flight.isCalm) = (16, isCalm)
        for _ in 0..<(13 * 32) { flight.go() }
        let earlier = flight.frame.live
        for _ in 0..<(3 * 32 - 1) { flight.go() }
        #expect(flight.frame.live > 0.85 * earlier)
        let hand = shape(flight).twist
        let (start, before) = (flight.way, flight.moment.beats)
        func light() -> Float { flight.rings.reduce(0) { $0 + $1.color.w } / Float(RingFlight.most) }
        var (widest, last, early, brightest) = (Float(0), light(), Float(0), Float(0))
        for step in 1...(8 * 32) {
            flight.go()
            if step < 13 { #expect((0..<0.6).contains(light() - last), "\(light() - last) at \(step)") }
            last = light()
            if step == 6 { early = last }
            brightest = max(brightest, last)
            if step == 8 { #expect(flight.rings.allSatisfy { $0.color.w > 1 }) }
            if step == 12 { #expect(flight.frame.end.w < 0.02, "no light stays in the opening") }
            if step == 32 { #expect(isCalm || flight.way - start > 4.7, "they are gone within a beat") }
            // Sharp rings that pass one after another would flash.
            let isSmear = flight.frame.smear > 1.1 * shape(flight).apart
            #expect(isSmear == (!isCalm && step < 16) || (16...38).contains(step))
            #expect(flight.frame.smear == 0 || step < 39)
            widest = max(widest, shape(flight).apart)
        }
        // In two tenths of a second it was a flash where the Drop caught the rings in the wrong place.
        #expect(early < 0.48 * brightest, "\(early) of \(brightest) after a tenth of a second")
        let more = flight.way - start - (flight.moment.beats - before) * (isCalm ? 0.5 : 1)
        #expect(isCalm ? abs(more) < 0.1 : abs(more - 4) < 0.1, "\(more)")
        #expect(isCalm || widest > 1.1 * RingFlight.spacing)
        #expect(hand * shape(flight).twist < 0)
        #expect(flight.frame.end.max() < 0.02)
        for _ in 0..<(16 * 32) {
            flight.go()
            #expect(flight.frame.smear == 0)
        }
    }

    /// What a Build has wound up springs to the other hand, through no twist at all with little Twist and otherwise through
    /// half of the way from corner to corner. Through the half it is far with little Twist, and every edge went past the
    /// same places several times. Through none all rings stand alike for a moment, and circles flashed. So did everything
    /// that turned without a Build.
    @Test(arguments: [0.1, 0.25, 0.5, 0.7, 1, 2, 3], [false, true])
    func aDropTakesTheRightWayToTheOtherHand(twist: Double, hasBuild: Bool) {
        var flight = Flight()
        flight.options = ["twist": twist]
        if hasBuild { flight.drop = 16 }
        for _ in 0..<(16 * 32 - 1) { flight.go() }
        let start = shape(flight).twist
        var (last, way, net) = (start, Float(0), Float(0))
        for step in 0..<(8 * 32) {
            if !hasBuild { flight.moment.sinceDrop = Double(step) / 32 }
            flight.go()
            let now = shape(flight).twist
            let part = (now - last).remainder(dividingBy: 1)
            (last, way, net) = (now, way + abs(part), net + part)
        }
        let rest = RingFlight.twisted(RingFlight.twist * Float(twist))
        let wanted = !hasBuild ? rest - start : twist < 0.6 ? -rest - start : 1 - rest - start
        #expect(abs(net - wanted) < 0.02, "\(net) and not \(wanted)")
        #expect(way < abs(net) + 0.15, "it goes there and doesn't turn around, \(way) for \(net)")
    }

    /// Less Sensitivity is less light on a Drop, and more in the glass itself up to there. All of it, out of
    /// what the sound leaves then, was a flash to macOS.
    @Test func lessSensitivityIsASmallerDrop() {
        func drop(_ sensitivity: Double) -> (rest: Float, light: Float) {
            var flight = Flight()
            (flight.drop, flight.sensitivity) = (16, sensitivity)
            for _ in 0..<(16 * 32 - 1) { flight.go() }
            let rest = flight.frame.rest
            for _ in 0..<13 { flight.go() }
            return (rest, flight.rings.reduce(0) { $0 + $1.color.w } / Float(RingFlight.most))
        }
        let (usual, less, more) = (drop(1), drop(0.2), drop(3))
        #expect(less.rest > 1.5 * usual.rest && less.light < 0.4 * usual.light && less.light > 0.4)
        #expect(more.rest == usual.rest && abs(more.light / usual.light - 1) < 0.01)
    }

    /// Seen from the side, the far end of a tunnel that winds flickers if the rings that shoot past there are
    /// sharp.
    @Test func theSmearReachesAside() {
        var flight = Flight()
        (flight.drop, flight.options["bend"]) = (16, 2)
        for _ in 0..<(16 * 32 + 5) { flight.go() }
        var most: Float = 0
        for (one, next) in zip(flight.rings, flight.rings.dropFirst()) {
            let way = simd_distance(
                SIMD2(one.centerX, one.centerY) / one.depth, SIMD2(next.centerX, next.centerY) / next.depth)
            #expect(one.blur > way * one.depth)
            most = max(most, way * one.depth / (flight.frame.smear / one.depth))
        }
        #expect(most > 1, "or this says nothing")
    }

    /// Where nobody knows of a Drop, the bass that comes back does it, with less light. The next Hits don't
    /// push the camera on top of that.
    @Test func theBassThatComesBackLetsGo() {
        func way(
            loud: Double, sensitivity: Double = 1
        ) -> (way: Double, smear: Float, light: Float, first: Double, usual: Double) {
            var flight = Flight()
            flight.sensitivity = sensitivity
            var (smear, light, first, usual) = (Float(0), Float(0), 0.0, 0.0)
            for step in 0..<(20 * 64) {
                let time = Double(step) / 64
                flight.roll(
                    sinceHit: time.truncatingRemainder(dividingBy: 0.5), loud: time < 14 ? 0.3 : loud)
                (smear, light) = (max(smear, flight.frame.smear), max(light, flight.rings.last!.color.w))
                if (14.5..<15).contains(time) { first = max(first, flight.step) }
                if (18..<19).contains(time) { usual = max(usual, flight.step) }
            }
            return (flight.way, smear, light, first, usual)
        }
        let (usual, back) = (way(loud: 0.3), way(loud: 0.95))
        #expect(usual.smear == 0 && back.smear > 0.5 && back.light > 1)
        #expect(abs(back.way - usual.way - 4) < 0.1, "\(back.way - usual.way)")
        #expect(back.first < 0.85 * back.usual, "\(back.first) of \(back.usual)")
        // With more Sensitivity the glass is bright before it. In Mono 30% of a field flashed there.
        let bright = way(loud: 0.95, sensitivity: 3).light
        #expect(bright < 0.6 * back.light, "\(bright) of \(back.light)")
    }

    /// The light of a rise stays as it is when the clock finds the beat a moment later. With much Sensitivity it used to
    /// get three times as bright in that frame.
    @Test func theClockLeavesTheLightOfARiseAlone() {
        var flight = Flight()
        flight.sensitivity = 3
        var sinceRise: Int?
        for step in 0..<(20 * 64) where sinceRise ?? 0 < 32 {
            let time = Double(step) / 64
            flight.roll(sinceHit: time.truncatingRemainder(dividingBy: 0.5), loud: time < 14 ? 0.3 : 0.95)
            sinceRise = flight.u.riseHit > 0.5 ? 0 : sinceRise.map { $0 + 1 }
        }
        let before = flight.rings.last!.color.w
        var known = Flight().moment
        (known.beats, known.pulses) = (100.3, flight.moment.pulses)
        flight.moment = known
        flight.go()
        #expect(sinceRise == 32 && before > 0.1 && flight.rings.last!.color.w < before)
    }

    /// Another Section gives the rings another shape and other colors. The change runs into the depth, and a
    /// second one waits for the first.
    @Test func aSectionChangesTheRings() {
        var flight = Flight()
        for _ in 0..<(4 * 32) { flight.go() }
        let before = flight.rings
        #expect(before.allSatisfy { $0.shape == before[0].shape && $0.morph == 1 })
        flight.moment.section += 1
        for _ in 0..<32 { flight.go() }
        #expect(flight.rings[1].shape != before[1].shape && flight.rings[1].morph == 1)
        #expect(flight.rings[20].morph == 0 && flight.rings[20].shapeBefore == before[20].shape)
        // Without the light of the beats, which is in the same place, and where no first of a bar is or was. That
        // one has another color as well.
        func change(_ place: Int) -> Float {
            let (now, then) = (flight.rings[place], before[place])
            #expect(max(now.thickness, then.thickness) < 1.2 * flight.rings.map(\.thickness).min()!)
            return min(
                simd_distance(now.color.rgb, then.color.rgb), simd_distance(now.other.rgb, then.other.rgb))
        }
        #expect(change(2) > 0.2 && change(18) < 0.01, "\(change(2)) and \(change(18))")
        flight.moment.section += 1
        for _ in 0..<32 { flight.go() }
        #expect(flight.rings[1].shape == Float(RingFlight.order[1].rawValue), "the next one waits")
        for _ in 0..<(8 * 32) { flight.go() }
        #expect(flight.rings.allSatisfy { $0.shape == Float(RingFlight.order[2].rawValue) && $0.morph == 1 })
        // Whoever has picked a shape gets only the colors.
        flight.options["shape"] = 5
        for _ in 0..<(8 * 32) { flight.go() }
        #expect(flight.rings.allSatisfy { $0.shape == Float(RingFlight.Shape.star.rawValue) })
        // A Build can't wind up a tunnel of circles.
        #expect(!RingFlight.order.contains(.circle))
    }

    // MARK: - The Options

    @Test func theSlidersDoWhatTheirNamesSay() {
        func rings(_ options: [String: Double]) -> (frame: RingFlight.Frame, rings: [RingFlight.Ring]) {
            var flight = Flight()
            flight.options = options
            for _ in 0..<(40 * 32 + 8) { flight.go() }
            return (flight.frame, flight.rings)
        }
        func twist(_ value: Double) -> Float {
            let rings = rings(["twist": value]).rings
            return abs((rings[5].turn - rings[6].turn).remainder(dividingBy: 1))
        }
        #expect(twist(0) == 0 && twist(1) > 0.15 && twist(2) > 1.5 * twist(1) && twist(3) > twist(2))
        #expect(twist(3) < 0.5, "from half on it would look less twisted")
        func bend(_ value: Double) -> Float {
            let ring = rings(["bend": value]).rings[20]
            return simd_length(SIMD2(ring.centerX, ring.centerY))
        }
        #expect(bend(0) == 0 && bend(1) > 0.1 && (1.1...2).contains(bend(2) / bend(1)))
        let (none, usual, much) = (
            rings(["ripple": 0]).rings[5], rings([:]).rings[5], rings(["ripple": 2]).rings[5]
        )
        #expect(none.bass == 0 && none.middle == 0 && none.treble == 0)
        #expect(usual.bass > 0.3 && (1.2...1.8).contains(much.bass / usual.bass))
        #expect(rings(["glow": 2.5]).frame.rest > 1.5 * rings([:]).frame.rest)
    }

    /// What is brighter gets dark further ahead. In Mono a quarter of the picture flashed with Sensitivity at
    /// 3, whenever a ring had gone past.
    @Test func brighterRingsGoDarkEarlier() {
        func near(_ change: (inout Flight) -> Void) -> Float {
            var flight = Flight()
            change(&flight)
            flight.go()
            return flight.frame.near
        }
        let usual = near { _ in }
        #expect(near { $0.sensitivity = 0.2 } == usual && near { $0.options["glow"] = 0.3 } == usual)
        #expect(near { $0.sensitivity = 3 } > 1.3 * usual && near { $0.options["glow"] = 2.5 } > 1.15 * usual)
        #expect(near { $0.speed = 3 } > 1.5 * usual, "there the rings are further apart")
    }

    /// A window much wider than 16:10 has a wider tunnel, or 32:9 would have black sides.
    @Test func aWideWindowHasAWideTunnel() {
        func stretch(_ width: Float) -> Float {
            var flight = Flight()
            flight.size = SIMD2(width, 1200)
            flight.go()
            return flight.frame.stretch
        }
        #expect(stretch(1200) == 1 && stretch(1920) == 1 && (1.8...2.2).contains(stretch(4267)))
    }

    /// However far the tunnel winds, it is one tunnel: what is far away is seen through the opening of the
    /// rings in front. With Bend at 2 the last ones once hung beside it. And the opening isn't in the middle
    /// for the whole evening, but never near the edge.
    @Test(arguments: [1, 2.0])
    func theTunnelHoldsTogether(bend: Double) {
        var flight = Flight()
        flight.options["bend"] = bend
        var (low, high) = (SIMD2<Float>(repeating: 9), SIMD2<Float>(repeating: -9))
        for step in 0..<(200 * 32) {
            flight.go()
            guard step.isMultiple(of: 11) else { continue }
            func place(_ ring: RingFlight.Ring) -> SIMD2<Float> {
                SIMD2(ring.centerX, ring.centerY) / ring.depth
            }
            let gate = flight.rings[8]
            for ring in flight.rings[9...] {
                #expect(simd_distance(place(ring), place(gate)) < 0.75 * gate.size / gate.depth)
            }
            // In the picture, where 1 is its edge.
            let end = RingFlight.lens * SIMD2(flight.frame.endX / 1.6, flight.frame.endY)
            (low, high) = (simd_min(low, end), simd_max(high, end))
        }
        #expect(high.x - low.x > 0.35 && high.y - low.y > 0.25, "\(low) to \(high)")
        #expect(simd_max(-low, high).max() < 0.5, "\(low) to \(high)")
    }

    /// A ring comes out of the dark at the far end and goes back into it at the camera. If it came all at
    /// once, every beat would add one with a jerk.
    @Test func ringsComeAndGoGently() {
        var flight = Flight()
        for _ in 0..<(8 * 32) { flight.go() }
        for _ in 0..<(4 * 32) {
            let (before, gone) = (flight.rings, Int(flight.way))
            flight.go()
            let there = flight.rings.map(\.other.w)
            #expect(there.last! < 0.12 && there[3..<18].allSatisfy { $0 == 1 })
            if Int(flight.way) > gone { #expect(before[0].other.w < 0.4) }
            for (one, other) in zip(before.dropFirst(Int(flight.way) - gone), flight.rings)
            where one.depth > 1 {
                #expect(abs(one.other.w - other.other.w) < 0.15)
            }
        }
    }

    // MARK: - Colors

    /// One cover fades into the next, and on the way another place in the Palette becomes the brightest. The
    /// rings go through all colors from there, and from violet to orange they once went in a single frame.
    @Test func anotherCoverFadesIn() {
        // The same in every run.
        var seed: UInt64 = 7
        func next() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / Float(1 << 24)
        }
        func color() -> SIMD3<Float> { SIMD3(next(), next(), next()) }
        func cover() -> CoverColors { CoverColors(color(), color(), color(), color()) }
        var flight = Flight()
        (flight.palette, flight.cover) = (Palettes.cover, cover())
        flight.go(1 / 60)
        for _ in 0..<40 {
            flight.cover = cover()
            let first = flight.rings[10]
            var most: Float = 0
            for _ in 0..<90 {
                let (before, gone) = (flight.rings, Int(flight.way))
                flight.go(1 / 60)
                for (one, other) in zip(before.dropFirst(Int(flight.way) - gone), flight.rings) {
                    most = max(most, simd_distance(one.color.rgb, other.color.rgb))
                }
            }
            #expect(most < 0.12, "\(most)")
            #expect(simd_distance(first.color.rgb, flight.rings[10].color.rgb) > 0.03, "it comes")
        }
    }

    /// The end of the tunnel is the brightest, and no ring is a black hole or far too bright for its size, in
    /// any Palette and in any mood.
    @Test(arguments: Palettes.names.indices)
    func everyPaletteLightsTheEnd(palette: Int) {
        var flight = Flight()
        flight.palette = palette
        flight.cover = CoverColors([0.8, 0.3, 0.2], [0.9, 0.8, 0.5], [0.2, 0.4, 0.6], [0.5, 0.2, 0.4])
        flight.go()
        // They go through its colors on the way there, as those of the icon do.
        let (near, far) = (flight.rings[1].color.rgb, flight.rings[20].color.rgb)
        #expect(simd_distance(near, far) > 0.25, "\(near) and \(far)")
        let colors = RingColors(palette: palette, wave: flight.u.paletteWave)
        for mood in 0..<RingColors.moods {
            let light = stride(from: Float(0), through: 1, by: 0.05).map {
                RingColors.luminance(colors.at($0, mood: mood))
            }
            #expect(light.allSatisfy { $0 > 0.015 && $0 < 0.95 }, "\(light)")
            #expect(light.prefix(8).allSatisfy { $0 < 0.35 }, "\(light)")
            #expect(light.last! > 0.2, "\(light)")
            #expect(light.last! > light.first!, "\(light)")
        }
    }

    // MARK: - The outline

    private struct Point {
        var radius, slope, width, glow, spark: Float
    }

    /// What `tunnelPoint` says about each ring at all its places. All of them go into one question, because
    /// every question compiles the shaders.
    private func outlines(of rings: [RingFlight.Ring], _ music: MusicTextures? = nil) throws -> [[Point]] {
        let places = TunnelVisualizer.points
        var u = VizUniforms()
        u.sensitivity = 1
        let questions = (0..<2 * places).flatMap { place in rings.map { _ in (u: u, x: Float(place)) } }
        let point = "tunnelPoint(u, past, now, f, fmod(x, \(places).0))"
        let answers = try SharedShader.answers(
            "x < \(places).0 ? float4(\(point).radius, \(point).slope, \(point).width, 0) "
                + ": float4(\(point).glow, \(point).spark, 0, 0)",
            questions, music: music, in: SharedShader.File("Tunnel.metal", "TunnelRing", rings))
        return rings.indices.map { ring in
            (0..<places).map { place in
                let shape = answers[place * rings.count + ring]
                let light = answers[(place + places) * rings.count + ring]
                return Point(
                    radius: shape.x, slope: shape.y, width: shape.z, glow: light.x, spark: light.y)
            }
        }
    }

    /// 32 beats of the same sound.
    private func music(_ bands: Range<Int>) throws -> MusicTextures {
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var (snapshot, moment) = (AudioSnapshot(), SongMoment())
        snapshot.bands = snapshot.bands.indices.map { bands.contains($0) ? 0.8 : 0 }
        moment.hasGrid = true
        for step in 0...(32 * 16) {
            moment.beats = Double(step) / 16
            music.advance(to: moment, hearing: snapshot, passed: 0)
        }
        return music
    }

    private func ring(
        _ shape: RingFlight.Shape, bass: Float = 0, middle: Float = 0, treble: Float = 0
    )
        -> RingFlight.Ring
    {
        var ring = RingFlight.Ring()
        (ring.shape, ring.shapeBefore) = (Float(shape.rawValue), Float(shape.rawValue))
        (ring.bass, ring.middle, ring.treble) = (bass, middle, treble)
        return ring
    }

    /// The bass that a ring keeps pushes its corners out and makes it thicker, and the middle pulls its sides
    /// in. Treble leaves the outline alone: as flutes in the glass it looked like a hose.
    @Test func theOutlineShowsWhatTheRingKeeps() throws {
        let rings = RingFlight.order.flatMap {
            [ring($0), ring($0, bass: 1), ring($0, middle: 1), ring($0, treble: 1)]
        }
        let outlines = try outlines(of: rings)
        for (index, shape) in RingFlight.order.enumerated() {
            let (plain, bass) = (outlines[4 * index], outlines[4 * index + 1])
            let (middle, treble) = (outlines[4 * index + 2], outlines[4 * index + 3])
            // Place 0 is a corner, and half of the way to the next one is a side.
            let (corner, side) = (0, TunnelVisualizer.points / shape.corners / 2)
            #expect(plain[corner].radius > plain[side].radius, "\(shape)")
            #expect(bass[corner].radius > plain[corner].radius + 0.06, "\(shape)")
            #expect(abs(bass[side].radius - plain[side].radius) < 0.005, "\(shape)")
            #expect(zip(bass, plain).allSatisfy { abs($0.width - 1.5 * $1.width) < 1e-3 }, "\(shape)")
            #expect(middle[side].radius < plain[side].radius - 0.04, "\(shape)")
            #expect(abs(middle[corner].radius - plain[corner].radius) < 1e-4, "\(shape)")
            #expect(zip(treble, plain).allSatisfy { $0.radius == $1.radius && $0.width == $1.width })
        }
    }

    /// The bass of now lights the corners of a ring and the middle its sides, and the treble only the rays
    /// there.
    @Test func whatPlaysNowLightsItsPlaces() throws {
        let side = TunnelVisualizer.points / 6
        func light(_ bands: Range<Int>) throws -> (corner: Point, side: Point) {
            let points = try outlines(of: [ring(.triangle)], music(bands))[0]
            return (points[0], points[side])
        }
        let (bass, middle, treble) = (try light(0..<10), try light(26..<42), try light(52..<64))
        #expect(bass.corner.glow > 0.5 && bass.side.glow < 0.01 && bass.side.spark == 0)
        #expect(middle.side.glow > 0.5 && middle.corner.glow < 0.01 && middle.side.spark == 0)
        #expect(treble.side.spark > 0.5 && treble.corner.spark == 0 && treble.side.glow < 0.01)
    }

    /// The picture divides by the slope, so where it jumped the edge of the glass had teeth. It is that of
    /// the radius and changes a little from one place to the next, also while one shape turns into another.
    @Test func theSlopeIsSmooth() throws {
        var rings: [RingFlight.Ring] = []
        for shape in RingFlight.Shape.allCases {
            for (bent, morph) in [(Float(0), Float(1)), (1, 1), (1.6, 1), (1.6, 0.5)] {
                var ring = ring(shape, bass: bent, middle: bent)
                (ring.shapeBefore, ring.morph) = (Float(RingFlight.Shape.star.rawValue), morph)
                rings.append(ring)
            }
        }
        for (ring, points) in zip(rings, try outlines(of: rings)) {
            for place in points.indices {
                let (before, after) = (points[(place + 255) % 256], points[(place + 1) % 256])
                let slope = points[place].slope
                #expect(abs(after.slope - slope) < 0.25, "\(ring.shape), \(ring.bass) at \(place)")
                let real = (after.radius - before.radius) / (4 * .pi / 256)
                #expect(abs(real - slope) < 0.03, "\(ring.shape), \(ring.bass) at \(place)")
            }
        }
    }

    /// Every shape with the loudest sound there is stays within the circle by which the picture knows that a
    /// ray has passed all of them, or a ring would have a piece missing. And it leaves a hole in the middle.
    @Test func theOutlineIsWithinItsCircle() throws {
        var rings: [RingFlight.Ring] = []
        for shape in RingFlight.Shape.allCases {
            for bent in [Float(0), 1, 1.6] {
                for (size, thickness) in [(Float(1), Float(0.5)), (0.55, 1.55), (1, 1.55)] {
                    var ring = ring(shape, bass: bent, middle: bent)
                    (ring.size, ring.thickness, ring.blur) = (size, thickness, 0.11)
                    rings.append(ring)
                }
            }
        }
        for (ring, points) in zip(rings, try outlines(of: rings)) {
            let shape = RingFlight.Shape(rawValue: Int(ring.shape))!
            let outer = RingFlight.outer(ring, point: shape.point)
            for point in points {
                // What is out of focus is half of `blur` wider on both sides. A steep place is a little
                // wider, as `even` in the shader has it.
                let slope2 = pow(point.slope / point.radius, 2)
                let width = point.width * sqrt(1 + slope2 / (1 + 3 * slope2))
                #expect(point.radius + width + 0.5 * ring.blur < outer, "\(shape), \(ring.bass)")
                #expect(point.radius - width > 0.2 * ring.size, "\(shape), \(ring.bass)")
                #expect(point.width > 0.015 * ring.size, "\(shape), \(ring.bass)")
            }
        }
    }

    /// A ray that is outside of `reach` and on its way out meets no ring any more, so all of those that
    /// follow have to be inside of it.
    @Test func everyRingBehindIsInTheCircle() {
        var flight = Flight()
        (flight.drop, flight.options) = (24, ["bend": 2, "ripple": 2])
        for step in 0..<(40 * 32) {
            if step == 30 * 32 { flight.moment.section += 1 }
            flight.go()
            guard step.isMultiple(of: 7) else { continue }
            for (index, ring) in flight.rings.enumerated() {
                for other in flight.rings[index...] {
                    let along = other.depth - ring.depth
                    let aside = SIMD2(
                        other.centerX - ring.centerX - ring.driftX * along,
                        other.centerY - ring.centerY - ring.driftY * along)
                    let point = RingFlight.Shape.allCases[Int(other.shape)].point
                    #expect(
                        simd_length(aside) + RingFlight.outer(other, point: point) < sqrt(ring.reach) + 1e-3)
                }
            }
        }
    }

    /// The rings that are under way when the visualizer comes in ask for the sound of their beat.
    @Test func theSoundOfAnEarlierBeat() throws {
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var (snapshot, moment) = (AudioSnapshot(), SongMoment())
        moment.hasGrid = true
        // In beat 10 there is only bass, in beat 20 only treble, and it goes on to beat 40.
        for step in 0...(40 * 16) {
            moment.beats = Double(step) / 16
            let band = Int(moment.beats) == 10 ? 0..<16 : Int(moment.beats) == 20 ? 44..<64 : 0..<0
            snapshot.bands = snapshot.bands.indices.map { band.contains($0) ? 0.8 : 0 }
            music.advance(to: moment, hearing: snapshot, passed: 0)
        }
        #expect(simd_distance(TunnelVisualizer.sound(in: music, ago: 29.5), [0.8, 0, 0]) < 0.01)
        #expect(simd_distance(TunnelVisualizer.sound(in: music, ago: 19.5), [0, 0, 0.8]) < 0.01)
        #expect(TunnelVisualizer.sound(in: music, ago: 5) == RingFlight.Sound())
        #expect(TunnelVisualizer.sound(in: music, ago: 60) == RingFlight.Sound())
    }
}

nonisolated extension SIMD4<Float> {
    /// Without the light that is in the fourth.
    fileprivate var rgb: SIMD3<Float> { SIMD3(x, y, z) }
}
