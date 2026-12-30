import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the part of Event Horizon that has a memory, and for what the shaders make of it.
@MainActor
@Suite(.takesTurns)
struct HorizonFlightTests {

    /// A flight as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Flight {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var isCalm = false
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var u = VizUniforms()
        private(set) var frame = HorizonFlight.Frame()
        /// How far the disk has turned, in beats since the start. It is `turn` and `turnRest` without the circle.
        private(set) var way = 0.0
        private var (flight, composer) = (HorizonFlight(), FrameComposer())
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength) = (perBar, 1)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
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
                moment.build = left > 0 && left < 16 ? 1 - left / 16 : 0
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var snapshot = AudioSnapshot()
            snapshot.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm,
                music: nil)
            var tuning = VisualizerTuning.defaults(for: EventHorizonVisualizer.descriptor)
            tuning.speed = speed
            u = composer.uniforms(
                tuning: tuning, descriptor: EventHorizonVisualizer.descriptor, resolution: SIMD2(1920, 1200),
                sinceBuild: 1)
            frame = flight.advance(u)
            let now = Double(frame.turn) + Double(frame.turnRest)
            way += (now - way).remainder(dividingBy: HorizonFlight.circle)
        }
    }

    /// Uniforms of a song at 120 beats a minute, for whatever has nothing to do with the disk.
    private static func uniforms(
        beats: Double, dt: Float = 1 / 60, _ change: (inout VizUniforms) -> Void = { _ in }
    ) -> VizUniforms {
        var u = VizUniforms()
        u.resolution = SIMD2(1920, 1200)
        (u.beats, u.beatPhase, u.beatStrength) = (Float(beats), Float(beats - beats.rounded(.down)), 1)
        (u.beatInBar, u.clockConfidence, u.listens) = (Float(Int(beats) % 4), 1, 1)
        u.dt = dt
        (u[parameter: EventHorizonVisualizer.Opt.tilt], u[parameter: EventHorizonVisualizer.Opt.disk]) = (
            1, 1
        )
        change(&u)
        return u
    }

    /// Whether a ring has set out in this frame.
    private static func sends(_ flight: Flight, after before: Flight) -> Bool {
        flight.u.beatHit > 0.5 && flight.frame.ringAt[0] < before.frame.ringAt[0]
            || flight.frame.ringLight[0] > 0 && before.frame.ringLight[0] == 0
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The size is
    /// checked on the other side, by a `static_assert`.
    @Test func theFrameIsLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<HorizonFlight.Frame>.stride == 176)
        var frame = HorizonFlight.Frame()
        withUnsafeMutableBytes(of: &frame) { bytes in
            for (index, float) in bytes.bindMemory(to: Float.self).indices.enumerated() {
                bytes.bindMemory(to: Float.self)[float] = Float(index + 1)
            }
        }
        let fields = Mirror(reflecting: frame).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { "x == \($0) ? float4(f.\($1.0)) : " }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [frame]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected = try value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(name)")
        }
    }

    /// Every slider moves what its name says. Two that are swapped still have the right slots in Swift.
    @Test func theShaderFindsTheOptions() throws {
        func ask(_ expression: String, _ u: [VizUniforms]) throws -> [SIMD4<Float>] {
            var frame = HorizonFlight.Frame()
            (frame.ringAt[0], frame.ringLight[0]) = (6, 0.8)
            return try SharedShader.answers(
                expression, u.map { ($0, 6) },
                in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [frame]))
        }
        typealias Opt = EventHorizonVisualizer.Opt
        let slots = try ask(
            "float4(kHorizonTilt, kHorizonDisk, kHorizonStars, kHorizonRings)", [VizUniforms()])
        #expect(slots[0] == SIMD4([Opt.tilt, Opt.disk, Opt.stars, Opt.rings].map(Float.init)))
        let light = try ask(
            "float4(horizonRings(u, f, x))",
            [0, 1, 2].map { strength in
                Self.uniforms(beats: 0) {
                    ($0[parameter: Opt.rings], $0[parameter: Opt.stars]) = (strength, 1)
                }
            }
        ).map(\.x)
        #expect(light[0] == 0 && abs(light[1] - 0.8) < 1e-3 && abs(light[2] - 1.6) < 1e-3)
    }

    // MARK: - The disk

    @Test func theDiskGoesByTheBeat() {
        var flight = Flight()
        flight.go()
        let start = flight.moment.beats
        for _ in 0..<(200 * 32) {
            let before = flight.way
            flight.go()
            #expect(flight.way > before, "it only goes forward")
        }
        let way =
            flight.moment.beats.rounded(.down) + NightRide.way(phase: flight.moment.beatPhase, strength: 1)
        #expect(abs(flight.way - way + NightRide.way(phase: start, strength: 1)) < 0.01)
    }

    /// Most of a beat's turn comes right at its start, or nobody would see the push. With Reduce Motion it is as even as
    /// the music. `theDiskGoesByTheBeat` looks at whole beats only and wouldn't notice.
    @Test(arguments: [false, true])
    func everyBeatPushesTheDisk(isCalm: Bool) {
        var flight = Flight()
        flight.isCalm = isCalm
        for _ in 0..<64 { flight.go() }
        #expect(flight.moment.beatPhase == 0)
        let start = flight.way
        for _ in 0..<8 { flight.go() }
        let quarter = flight.way - start
        for _ in 0..<24 { flight.go() }
        // `FrameComposer` halves the Speed for Reduce Motion.
        #expect(abs(flight.way - start - (isCalm ? 0.5 : 1)) < 1e-3)
        #expect(abs(quarter - (isCalm ? 0.125 : NightRide.way(phase: 0.25, strength: 1))) < 1e-3)
        #expect(isCalm || quarter > 0.5)
    }

    /// Where only the Hits lead, each of them pushes it too.
    @Test func everyHitPushesTheDisk() {
        var flight = Flight()
        var (after, before) = (0.0, 0.0)
        for step in 0..<(16 * 64) {
            let (time, way) = (Double(step) / 64, flight.way)
            let since = time.truncatingRemainder(dividingBy: 1)
            flight.roll(sinceHit: since)
            guard time > 4 else { continue }
            if since < 0.15 { after += flight.way - way }
            if since >= 0.85 { before += flight.way - way }
        }
        #expect(after > 1.5 * before)
    }

    /// Speed is how far the disk turns in a beat. The comets' tails go by the same pace, within what looks like one.
    @Test func speedTurnsTheDisk() {
        var (usual, fast) = (Flight(), Flight())
        fast.speed = 2
        for _ in 0..<(12 * 32) {
            usual.go()
            fast.go()
        }
        #expect(abs(fast.way - 2 * usual.way) < 0.01)
        #expect(usual.frame.pace == 1 && fast.frame.pace == 2)
        fast.speed = 3
        fast.go()
        #expect(fast.frame.pace == 2.5)
        fast.speed = 0.2
        fast.go()
        #expect(fast.frame.pace == 0.4)
    }

    /// Where only the Hits lead, the Count waits for the next one just short of a beat, for a second and more. The disk
    /// goes on in every frame, at about the pace of the song, and every Hit sends out a ring.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func theDiskGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) {
        var flight = Flight()
        flight.isCalm = isCalm
        var (waits, rings) = (0, 0)
        for step in 0..<Int(20 * 64) {
            let (time, before) = (Double(step) / 64, flight)
            flight.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            guard time > 4 else { continue }
            waits += flight.moment.beats == before.moment.beats ? 1 : 0
            let beats = (flight.way - before.way) * 64
            #expect((1.0...6).contains(beats), "\(beats) beats a second at \(time) s")
            rings += Self.sends(flight, after: before) ? 1 : 0
        }
        #expect(distance == 0.5 || waits > 100)
        // With Reduce Motion it is every other one.
        #expect(abs(Double(rings) - 16 / distance / (isCalm ? 2 : 1)) <= 1.5, "\(rings)")
    }

    /// The clock finds the beat in the middle of a song and loses it again. Neither turns the disk back or throws it
    /// ahead.
    @Test func theClockComesAndGoes() {
        var flight = Flight()
        for turn in 0..<3 {
            for step in 0..<(5 * 64) {
                let before = flight.way
                flight.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.47))
                #expect(flight.way > before && flight.way - before < 0.2)
            }
            var known = Flight().moment
            (known.beats, known.pulses) = (100.37 + Double(turn), flight.moment.pulses)
            flight.moment = known
            for step in 0..<(8 * 32) {
                let before = flight.way
                flight.go()
                #expect(flight.way >= before && flight.way - before < 0.2)
                #expect(step == 0 || flight.way > before)
            }
        }
    }

    /// A Float can't tell the frames of a beat apart after a day. The disk goes by whole beats that start over.
    @Test func itIsAsSmoothAfterADay() {
        var (fresh, late) = (Flight(), Flight())
        late.moment.beats = 200_000
        for _ in 0..<2_000 {
            fresh.go()
            late.go()
            #expect(abs(fresh.way - late.way) < 1e-3)
        }
        for _ in 0..<5_000 {
            let before = late.way
            late.go(0.5)
            #expect(abs(late.way - before - 1) < 1e-3 && (0..<4096).contains(late.frame.turn))
        }
    }

    /// The gas next to the hole overtakes what is further out, as Kepler has it, and none of it jumps when the count of
    /// the beats starts over.
    @Test func theGasIsInOrbit() throws {
        func gone(_ turn: Float, _ rest: Float) throws -> [Float] {
            var frame = HorizonFlight.Frame()
            (frame.turn, frame.turnRest) = (turn, rest)
            return try SharedShader.answers(
                "float4(horizonGone(f, x))", [3, 4, 6, 9, 12].map { (VizUniforms(), $0) },
                in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [frame])
            ).map(\.x)
        }
        let (still, soon) = (try gone(0, 0), try gone(0, 0.5))
        let (last, first) = (try gone(4095, 0.999), try gone(0, 0))
        for (index, r) in [3, 4, 6, 9, 12].enumerated() as EnumeratedSequence<[Float]> {
            #expect(
                abs((soon[index] - still[index]) / (soon[0] - still[0]) - pow(r / 3, -1.5)) < 0.01, "at \(r)")
            #expect(abs((last[index] - first[index]).remainder(dividingBy: 1)) < 1e-3, "at \(r)")
        }
    }

    /// The shaders have a row for every circle of the gas, and the buffer has as many as they count.
    @Test func everyCircleHasARow() throws {
        let answers = try SharedShader.answers(
            "float4(kHorizonRows[6])", [(VizUniforms(), 0)],
            in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [HorizonFlight.Frame()]))
        #expect(answers[0].x == Float(EventHorizonVisualizer.rows))
    }

    // MARK: - The comets

    /// What the comets give at places on the disk, with the same loudness in all bands for the last beats.
    private static func comets(
        loud: Float, at places: [SIMD2<Float>], blur: Float = 0.01, _ frame: HorizonFlight.Frame
    ) throws -> [Float] {
        let music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        var (snapshot, moment) = (AudioSnapshot(), SongMoment())
        snapshot.bands = snapshot.bands.map { _ in loud }
        moment.hasGrid = true
        for step in 0...(16 * 16) {
            moment.beats = Double(step) / 16
            music.advance(to: moment, hearing: snapshot, passed: 0)
        }
        var frame = frame
        frame.now = music.now
        // Options that this visualizer doesn't have carry the place and the blur.
        return try SharedShader.answers(
            "float4(horizonComets(u, f, past, u.p[10], x, u.p[11]))",
            places.map { place in
                var u = uniforms(beats: 0)
                (u[parameter: 10], u[parameter: 11]) = (place.x, blur)
                return (u, place.y)
            }, music: music, in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [frame])
        ).map(\.x)
    }

    /// A grid over the whole disk, or over what a few circles have of it.
    private static func places(_ radii: [Float]) -> [SIMD2<Float>] {
        radii.flatMap { r in (0..<128).map { SIMD2(r, Float($0) / 128 * 2 * .pi) } }
    }

    /// They are the treble and nothing else. Their circles reach over the disk, and their heads leave the gas behind:
    /// half a beat later the light is somewhere else than where the gas has carried it.
    @Test func cometsAreTheTreble() throws {
        let radii = Array(stride(from: Float(3.2), to: 9, by: 0.02))
        let frame = HorizonFlight.Frame()
        #expect(try Self.comets(loud: 0, at: Self.places(radii), frame).allSatisfy { $0 == 0 })
        let light = try Self.comets(loud: 0.8, at: Self.places(radii), frame)
        let bright = radii.indices.filter { light[($0 * 128)..<(($0 + 1) * 128)].max()! > 0.5 }
        #expect(bright.count > radii.count / 20 && bright.count < radii.count / 2)

        let r = radii[bright[bright.count / 2]]
        var later = frame
        later.turnRest = 0.5
        let gone = try SharedShader.answers(
            "float4(horizonGone(f, x))", [(VizUniforms(), r)],
            in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [later]))[0].x
        let (here, there) = (Self.places([r]), Self.places([r]).map { $0 + SIMD2(0, gone * 2 * .pi) })
        let was = try Self.comets(loud: 0.8, at: here, frame)
        let carried = try Self.comets(loud: 0.8, at: there, later)
        let ahead = try Self.comets(loud: 0.8, at: there.map { $0 + SIMD2(0, gone * 2 * .pi) }, later)
        #expect(zip(was, carried).contains { abs($0 - $1) > 0.4 })
        #expect(zip(was, ahead).allSatisfy { abs($0 - $1) < 0.02 })
    }

    /// Where a pixel sees a lot of the disk, a comet is as wide as that. It still ends within its own circle, or the next
    /// one cut it off in a straight line.
    @Test func cometsEndWithinTheirCircles() throws {
        let frame = HorizonFlight.Frame()
        let borders = (10..<30).flatMap {
            [Float($0) * frame.comets - 0.004, Float($0) * frame.comets + 0.004]
        }
        for blur in [0.01, 0.05, 0.09, 0.13] as [Float] {
            let light = try Self.comets(loud: 1, at: Self.places(borders), blur: blur, frame)
            #expect(light.max()! < 0.01, "a pixel sees \(blur)")
        }
    }

    /// A small window has fewer circles for them, because in front of the hole there are few pixels for all of them.
    @Test func smallWindowsHaveFewerComets() {
        #expect(
            [2160, 1200, 950, 480, 240, 100].map { HorizonFlight.lanes(height: $0) }
                == [0.32, 0.32, 0.32, 0.64, 1.28, 1.28])
        func lanes(_ width: Float, _ height: Float) -> Float {
            var flight = HorizonFlight()
            return flight.advance(Self.uniforms(beats: 0) { $0.resolution = SIMD2(width, height) }).comets
        }
        #expect(lanes(1920, 1200) == 0.32 && lanes(480, 480) > lanes(960, 960))
    }

    // MARK: - The rings

    /// They run out through the disk, whose area they cover evenly, and four are on their way.
    @Test func aRingRunsOut() {
        var flight = Flight()
        while flight.moment.beats < 20.95 { flight.go() }
        let frame = flight.frame
        for index in 0..<3 {
            #expect(frame.ringAt[index] < frame.ringAt[index + 1])
            #expect(frame.ringLight[index] > 1.5 * frame.ringLight[index + 1])
        }
        #expect(frame.ringAt[0] > 6 && frame.ringAt[3] > 11 && frame.ringLight[3] > 0)
        // On the beat it is in the disk already, or nobody would see it begin.
        #expect(HorizonFlight.reach(0) > HorizonFlight.inner + 0.4)
        let areas = [0, 0.1, 0.2].map { pow(HorizonFlight.reach($0), 2) }
        #expect(abs(areas[2] - 2 * areas[1] + areas[0]) < 1e-3)
    }

    /// The first beat of a bar sends a brighter one than the others.
    @Test func theFirstBeatSendsABrighterRing() {
        var flight = Flight()
        var light: [Int: Float] = [:]
        for _ in 0..<(8 * 32) {
            let before = flight
            flight.go()
            if Self.sends(flight, after: before) {
                light[flight.moment.beatInBar] = flight.frame.ringLight[0]
            }
        }
        #expect(light.count == 4)
        #expect(light[0]! > 1.1 * light[1]! && abs(light[1]! - light[3]!) < 1e-3)
    }

    /// Every Hit is as strong as the next, in a quiet part as well. So where only they lead, `energy` says how bright the
    /// rings are. Where nobody listens, the hole is also seen from further away while there is little of it.
    @Test func aQuietPartIsQuietWhereNobodyListens() {
        func after(_ energy: Float, clock: Float) -> HorizonFlight.Frame {
            var (flight, frame) = (HorizonFlight(), HorizonFlight.Frame())
            for step in 0..<(20 * 60) {
                let beats = Double(step) / 30
                frame = flight.advance(
                    Self.uniforms(beats: beats) {
                        ($0.clockConfidence, $0.energy, $0.beatHit) = (clock, energy, step % 30 == 0 ? 1 : 0)
                        ($0.beat, $0.listens) = ($0.beatHit, clock)
                    })
            }
            return frame
        }
        let (quiet, loud) = (after(0.1, clock: 0), after(1, clock: 0))
        #expect(quiet.ringLight[0] < 0.4 * loud.ringLight[0])
        #expect(quiet.away.w > loud.away.w + 2)
        let (weak, strong) = (after(0.1, clock: 1), after(1, clock: 1))
        #expect(weak.ringLight == strong.ringLight && abs(weak.away.w - strong.away.w) < 0.01)
    }

    /// By the Hits alone, twelve seconds of a loud part, six of a quiet one and what comes after that. `riseHit` is what
    /// `FrameComposer` would say.
    private func rise(
        clock: Float = 0, energy: (quiet: Float, loud: Float) = (0.3, 0.8), again: Float? = nil,
        _ change: (inout VizUniforms) -> Void = { _ in }
    ) -> [(time: Float, frame: HorizonFlight.Frame)] {
        var (flight, ear) = (HorizonFlight(), Rise())
        return (0..<(26 * 60)).map { step in
            let time = Float(step) / 60,
                isQuiet = 12..<18 ~= time || again.map { $0..<($0 + 3) ~= time } == true
            let u = Self.uniforms(beats: Double(step) / 30) {
                ($0.clockConfidence, $0.listens) = (clock, clock)
                ($0.energy, $0.bass) = isQuiet ? (energy.quiet, 0.05) : (energy.loud, 0.6)
                $0.level = $0.energy
                $0.riseHit = ear.comes($0.bass, energy: $0.energy, 1 / 60) && clock == 0 ? 1 : 0
                change(&$0)
            }
            return (time, flight.advance(u))
        }
    }

    /// No Build has sent the camera away before a rise, so its light brings it closer than that of a Drop. When the clock
    /// found the beat half a second later, it used to back off again.
    @Test func theClockLeavesARiseAlone() {
        let without = rise()
        let found = rise { if $0.beats > 37.2 { ($0.clockConfidence, $0.listens) = (1, 1) } }
        for (one, other) in zip(without, found) where one.time < 21 {
            #expect(abs(one.frame.away.w - other.frame.away.w) < 0.05, "at \(one.time)")
        }
    }

    /// Where a wave sets out, in seconds.
    private static func waves(_ frames: [(time: Float, frame: HorizonFlight.Frame)]) -> [Float] {
        zip(frames, frames.dropFirst()).filter { $1.frame.waveLight > $0.frame.waveLight }.map(\.1.time)
    }

    /// Nobody knows of a Drop where only the Hits lead, so it goes by the bass that comes back after a quieter stretch. The
    /// camera falls in then, and a wave goes out through the disk. That isn't for songs with a clock, which knows
    /// better, and there are never two of them within ten seconds.
    @Test func itHearsTheBassComeBack() throws {
        let frames = rise()
        let waves = Self.waves(frames)
        #expect(try waves.count == 1 && (18.05...18.3).contains(#require(waves.first)))
        func at(_ time: Float) throws -> HorizonFlight.Frame {
            try #require(frames.last { $0.time <= time }).frame
        }
        #expect(try at(17.9).away.w > at(11.9).away.w + 2 && at(17.9).glow < 0.5 * at(11.9).glow)
        #expect(try at(18.9).away.w < at(17.9).away.w - 4 && at(18.9).away.w > 9)
        #expect(try at(18.3).blaze > 0.4 && at(18.3).waveLight > 0.4 && at(18.9).glow > 2 * at(17.9).glow)

        #expect(Self.waves(rise(clock: 1)).isEmpty)
        #expect(Self.waves(rise(energy: (0.79, 0.8))).isEmpty, "as loud as ever, with less bass")
        #expect(Self.waves(rise(again: 21)).count == 1)
        let calm = rise { $0.reduceMotion = 1 }
        #expect(calm.allSatisfy { $0.frame.away.w == HorizonFlight.calmDistance })
        #expect(Self.waves(calm).count == 1)
    }

    /// There can be half a minute without a Hit in the loudest part of a song. Then the gas is brighter, because no
    /// ring lights it. The Beat Clock never stops like that.
    @Test func theGasMakesUpForMissingHits() {
        func glow(clock: Float, hits: Bool) -> Float {
            var (flight, glow) = (HorizonFlight(), Float(0))
            for step in 0..<600 {
                glow =
                    flight.advance(
                        Self.uniforms(beats: Double(step) / 30) {
                            ($0.clockConfidence, $0.listens, $0.energy, $0.level) = (clock, clock, 0.9, 0.4)
                            $0.beatHit = hits && step % 30 == 0 ? 1 : 0
                            $0.beat = $0.beatHit
                        }
                    ).glow
            }
            return glow
        }
        #expect(glow(clock: 0, hits: false) > glow(clock: 0, hits: true) + 0.2)
        #expect(abs(glow(clock: 1, hits: false) - glow(clock: 1, hits: true)) < 1e-4)
    }

    /// In a dark disk and right after a Drop they flash, so they hold back in both and are as bright as ever later.
    @Test func ringsHoldBackAroundADrop() {
        func brightest(_ change: @escaping (inout VizUniforms, Double) -> Void) -> [Float] {
            var flight = HorizonFlight()
            return (0..<24).map { beat in
                (0..<32).map { step in
                    let beats = Double(beat) + Double(step) / 32
                    let u = Self.uniforms(beats: beats, dt: 1 / 64) {
                        ($0.beatHit, $0.beat) = (step == 0 ? 1 : 0, 1)
                        change(&$0, beats)
                    }
                    return flight.advance(u).ringLight.max()
                }.max()!
            }
        }
        let usual = brightest { _, _ in }
        let around = brightest { u, beats in
            u.build = beats < 12 ? 0.5 : 0
            u.sinceDrop = beats < 12 ? VizUniforms.farAway : Float(beats - 12)
        }
        #expect(around[11] < 0.5 * usual[11] && around[12] < 0.5 * usual[12])
        #expect(around[23] > 0.9 * usual[23])
        // Ring Strength can't make up for it. The shader doubles all of this.
        let strong = brightest { u, beats in
            u.sinceDrop = beats < 12 ? VizUniforms.farAway : Float(beats - 12)
            u[parameter: EventHorizonVisualizer.Opt.rings] = 2
        }
        #expect(2 * strong[12] < 0.6 * usual[12])
    }

    /// The first beat of every bar and every other one after it, and never two in a row.
    @Test(arguments: [(3, [0]), (4, [0, 2]), (5, [0, 2])])
    func reduceMotionLeavesTheBeatsOfABarAlone(perBar: Int, sent: [Int]) {
        var flight = Flight(perBar: perBar)
        flight.isCalm = true
        var beats = Set<Int>()
        for _ in 0..<(8 * perBar * 32) {
            let before = flight
            flight.go()
            if Self.sends(flight, after: before) { beats.insert(flight.moment.beatInBar) }
        }
        #expect(beats == Set(sent))
    }

    // MARK: - The camera

    @Test func withReduceMotionTheCameraKeepsItsDistance() {
        var flight = HorizonFlight()
        for step in 0..<3000 {
            let beats = Double(step) / 30
            let frame = flight.advance(
                Self.uniforms(beats: beats) {
                    ($0.reduceMotion, $0.section) = (1, Float(step / 700))
                    $0.build = Float(step % 900) / 900
                    $0.sinceDrop = Float(beats.truncatingRemainder(dividingBy: 30))
                })
            #expect(frame.away.w == HorizonFlight.calmDistance)
        }
    }

    /// Ten seconds with a Build of eight up to a Drop, and what follows.
    private func drop(
        rate: Double, top: Float = 0.5, disk: Float = 1
    ) -> [(time: Double, frame: HorizonFlight.Frame)] {
        var flight = HorizonFlight()
        return (0..<Int(14 * rate)).map { step in
            let time = Double(step) / rate
            let u = Self.uniforms(beats: time * 2, dt: Float(1 / rate)) {
                $0.build = time < 10 ? top * Float(max(time - 2, 0) / 8) : 0
                $0.sinceDrop = time < 10 ? VizUniforms.farAway : Float((time - 10) * 2)
                $0[parameter: EventHorizonVisualizer.Opt.disk] = disk
            }
            return (time, flight.advance(u))
        }
    }

    /// The wave of a Drop is as fast as a ring, about: it is through the bright part of the disk within a second.
    @Test func theWaveRunsOut() throws {
        let frames = drop(rate: 60)
        let places = try [10.05, 10.5, 11, 12].map { time in
            try #require(frames.last { $0.time <= time }).frame.waveAt
        }
        #expect(zip(places, places.dropFirst()).allSatisfy { $0 < $1 })
        #expect(places[0] < 4 && (5.5...7).contains(places[1]) && (7.5...9).contains(places[2]))
    }

    /// Without a Song Map a Drop comes when `build` is at about a half. By then the disk is dark, and the camera is far
    /// away.
    @Test(arguments: [0.5, 1] as [Float])
    func theCameraFallsInOnADrop(top: Float) throws {
        let frames = drop(rate: 60, top: top)
        func at(_ time: Double) throws -> HorizonFlight.Frame {
            try #require(frames.last { $0.time <= time }).frame
        }
        let usual = HorizonFlight.poses[0].distance
        #expect(try abs(at(1.9).away.w - usual) < 0.01)
        #expect(try at(9.9).away.w > usual + 3)
        #expect(try at(9.9).dark > 0.85)
        #expect(try at(10.5).dark < 0.1 && at(10.1).blaze > 0.9 && at(10.1).waveLight > 0.8)
        // Closer than it belongs, and never into the hole.
        let closest = frames.map(\.frame.away.w).min()!
        #expect(closest < usual - 1 && closest > 9)
        #expect(try abs(at(13.9).away.w - usual) < 0.6)
        #expect(try at(13.9).blaze < 0.1 && at(13.9).waveLight < 0.02)
    }

    /// The smallest disk came on all at once with a Drop, out of the dark. It keeps some of its light in a Build and gets
    /// less from the wave, and the usual one has nothing of that.
    @Test func aSmallDiskIsHeldBackAroundADrop() throws {
        func around(_ size: Float) throws -> (dark: Float, wave: Float) {
            let frames = drop(rate: 60, top: 1, disk: size)
            let before = try #require(frames.last { $0.time <= 9.9 }).frame
            return try (before.dark, #require(frames.last { $0.time <= 10.1 }).frame.waveLight)
        }
        let (usual, small, between) = try (around(1), around(0.5), around(0.75))
        #expect(abs(small.dark - 0.5 * usual.dark) < 1e-3 && abs(small.wave - 0.5 * usual.wave) < 1e-3)
        #expect((small.dark...usual.dark).contains(between.dark))
        #expect(try around(1.5) == usual)
    }

    /// The same at 30 and at 120 frames a second.
    @Test func aDropIsTheSameAtAnyFrameRate() {
        let (slow, fast) = (drop(rate: 30), drop(rate: 120))
        for (index, moment) in slow.enumerated() {
            // The step at a Drop falls into the frame that has it, so for one frame they are apart.
            guard abs(moment.time - 10) > 0.1 else { continue }
            let other = fast[index * 4 + 3].frame
            #expect(abs(moment.frame.away.w - other.away.w) < 0.4, "\(moment.time)")
            #expect(abs(moment.frame.dark - other.dark) < 0.12, "\(moment.time)")
            #expect(abs(moment.frame.blaze - other.blaze) < 0.05, "\(moment.time)")
        }
    }

    /// With a Song Map something falls in for the last eight beats, faster and faster, and is through the horizon when the
    /// Drop comes.
    @Test func somethingFallsInBeforeADropThatIsKnown() {
        var flight = Flight()
        flight.drop = 40
        while flight.moment.beats < 31.9 { flight.go() }
        #expect(flight.frame.fallLight == 0)
        while flight.moment.beats < 34 { flight.go() }
        #expect(flight.frame.fallLight > 0.7 && flight.frame.fallAt > 11)
        while flight.moment.beats < 39.96 {
            let before = flight.frame.fallAt
            flight.go()
            #expect(flight.frame.fallAt < before)
        }
        #expect(flight.frame.fallAt < HorizonFlight.inner - 1)
        while flight.moment.beats < 41 { flight.go() }
        #expect(flight.frame.fallLight < 0.01)
    }

    /// Another Section has another view and another heat. The heat comes out of the hole, and the camera takes its time.
    @Test func aSectionChangesTheView() {
        var flight = HorizonFlight()
        let (from, to) = (HorizonFlight.poses[4], HorizonFlight.poses[5])
        let first = flight.advance(Self.uniforms(beats: 0) { $0.section = 4 })
        #expect(first.mood == from.heat && first.away.w == from.distance)
        var last = first
        for step in 1..<(16 * 60) {
            let frame = flight.advance(
                Self.uniforms(beats: Double(step) / 30) { $0.section = step < 60 ? 4 : 5 })
            // No picture has a jump in it.
            #expect(simd_length(frame.away - last.away) < 0.15)
            if step == 61 {
                #expect(frame.moodAt < 3 && frame.mood == to.heat && frame.moodBefore == from.heat)
            }
            if step == 60 + 240 { #expect(frame.moodAt > 18) }
            last = frame
        }
        #expect(abs(asin(last.away.y) - to.height) < 0.05)
    }

    /// Two Sections within a second: a new song and a Drop can do that. The second heat waits until the first is through,
    /// or the gas that the first hadn't reached would have changed its color in one frame.
    @Test func noHeatComesAllAtOnce() throws {
        var flight = HorizonFlight()
        let frames = (0..<(12 * 60)).map { step in
            flight.advance(
                Self.uniforms(beats: Double(step) / 30) {
                    $0.section = step < 60 ? 4 : step < 102 ? 5 : 3
                })
        }
        for r in [2.6, 5, 9, 14] as [Float] {
            let heat = try SharedShader.answers(
                "float4(horizonMood(f, x))", frames.map { _ in (VizUniforms(), r) },
                in: SharedShader.File("EventHorizon.metal", "HorizonFrame", frames)
            ).map(\.x)
            #expect(zip(heat, heat.dropFirst()).allSatisfy { abs($0 - $1) < 0.3 }, "at \(r)")
            #expect(heat.first == HorizonFlight.poses[4].heat && heat.contains { abs($0 + 0.05) < 1e-3 })
            #expect(abs(heat.last! - HorizonFlight.poses[3].heat) < 1e-3, "at \(r)")
        }
    }

    /// Its long glide would drown the beat if it didn't go with it: most of its way comes right after one. So does the
    /// front of the heat.
    @Test func theCameraGlidesWithTheBeat() {
        var flight = HorizonFlight()
        var (glide, front) = (SIMD2<Float>(0, 0), SIMD2<Float>(0, 0))
        var last = flight.advance(Self.uniforms(beats: 0) { $0.section = 4 })
        for step in 1..<(4 * 32) {
            let beats = Double(step) / 32
            let frame = flight.advance(
                Self.uniforms(beats: beats, dt: 1 / 64) { $0.section = beats < 1 ? 4 : 5 })
            if beats >= 1 {
                let half = step % 32 < 16 ? 0 : 1
                glide[half] += abs(frame.away.w - last.away.w)
                if beats >= 2 { front[half] += frame.moodAt - last.moodAt }
            }
            last = frame
        }
        #expect(glide[0] > 1.5 * glide[1] && front[0] > 1.5 * front[1], "\(glide) \(front)")
    }

    /// Tilt lifts the camera out of the plane, and a larger disk is seen from further away.
    @Test func theOptionsMoveTheCamera() {
        func away(tilt: Float = 1, disk: Float = 1) -> SIMD4<Float> {
            var flight = HorizonFlight()
            return flight.advance(
                Self.uniforms(beats: 0) {
                    $0[parameter: EventHorizonVisualizer.Opt.tilt] = tilt
                    $0[parameter: EventHorizonVisualizer.Opt.disk] = disk
                }
            ).away
        }
        #expect(abs(away(tilt: 0).y) < 0.01)
        #expect(away(tilt: 2).y > 1.8 * away().y && away().y > 0.1)
        #expect(away(disk: 1.5).w > 1.2 * away().w && away(disk: 0.5).w < 0.8 * away().w)
        #expect(away(tilt: 2).w == away().w)
    }

    /// In every Section and at both ends of Tilt the camera looks at the hole with a level head, and never from right
    /// above, where nobody could say what is up.
    @Test func theCameraLooksAtTheHole() {
        for section in 0..<HorizonFlight.poses.count {
            for tilt in [0, 1, 2] as [Float] {
                var flight = HorizonFlight()
                let frame = flight.advance(
                    Self.uniforms(beats: 0) {
                        ($0.section, $0[parameter: EventHorizonVisualizer.Opt.tilt]) = (Float(section), tilt)
                    })
                let (away, right) = (frame.away[SIMD3(0, 1, 2)], frame.right[SIMD3(0, 1, 2)])
                let above = frame.above[SIMD3(0, 1, 2)]
                #expect(abs(simd_length(away) - 1) < 1e-4 && abs(simd_length(above) - 1) < 1e-4)
                #expect(abs(simd_dot(away, right)) < 1e-4 && abs(simd_dot(right, above)) < 1e-4)
                #expect(simd_length(simd_cross(right, above) - away) < 1e-4)
                #expect(above.y > 0 && abs(away.y) < 0.99)
            }
        }
    }

    /// It goes around the hole slowly, and up and down a little, so a long Section isn't a photograph. With Reduce
    /// Motion that takes several times as long.
    @Test func theCameraIsNeverStill() {
        func way(isCalm: Bool) -> (around: Float, heights: ClosedRange<Float>) {
            var (flight, around, heights) = (HorizonFlight(), Float(0), [Float]())
            var last: SIMD4<Float>?
            for step in 0..<(100 * 60) {
                let away = flight.advance(
                    Self.uniforms(beats: Double(step) / 30) { $0.reduceMotion = isCalm ? 1 : 0 }
                ).away
                if let last {
                    around += atan2(last.x * away.z - last.z * away.x, last.x * away.x + last.z * away.z)
                }
                heights.append(asin(away.y))
                last = away
            }
            return (around, heights.min()!...heights.max()!)
        }
        let (usual, calm) = (way(isCalm: false), way(isCalm: true))
        #expect((1.2...1.6).contains(usual.around) && (0.5...0.7).contains(calm.around))
        let height = HorizonFlight.poses[0].height
        #expect(abs(usual.heights.lowerBound - height + 0.022) < 1e-3)
        #expect(abs(usual.heights.upperBound - height - 0.022) < 1e-3)
        #expect(calm.heights.upperBound - calm.heights.lowerBound < 0.03)
    }

    /// The less of the disk there is to see, the longer the exposure, or one Section would be twice as bright as the
    /// next. It is the same from below, and stays within bounds where Tilt lays the disk flat.
    @Test func theExposureEvensOutTheSections() {
        let steps = stride(from: 0, through: 1, by: 0.1).map { HorizonFlight.exposure(above: Float($0)) }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 > $1 })
        #expect(steps[0] < 2 && steps[10] > 0.4)
        #expect(HorizonFlight.exposure(above: -0.1) == HorizonFlight.exposure(above: 0.1))
    }

    /// In a wide one there is no room for a disk that lies open or leans, so the camera is lower, more level and
    /// closer. Around a Drop it is less close, because the streaks went by so large that they flashed.
    @Test func aWideWindowHasAViewOfItsOwn() {
        func view(_ aspect: Float, build: Float = 0) -> (far: Float, height: Float, lean: Float) {
            var (flight, frame) = (HorizonFlight(), HorizonFlight.Frame())
            for step in 0..<300 {
                frame = flight.advance(
                    Self.uniforms(beats: Double(step) / 30) {
                        ($0.section, $0.resolution, $0.build) = (1, SIMD2(1000 * aspect, 1000), build)
                    })
            }
            return (frame.away.w, asin(frame.away.y), asin(frame.right.y / cos(asin(frame.away.y))))
        }
        let (usual, wide) = (view(1.6), view(32.0 / 9))
        #expect((0.2...0.8).contains(wide.height / usual.height))
        #expect((0.3...0.5).contains(wide.lean / usual.lean))
        #expect(wide.far < 0.8 * usual.far)
        #expect(view(32.0 / 9, build: 1).far / view(1.6, build: 1).far > wide.far / usual.far + 0.08)
    }

    /// The disk covers what is behind it nearly up to its end, except where the arch under the hole comes out below it:
    /// where the camera is low, and not in a wide window, where the front of the disk reaches down to the edge.
    @Test func theArchComesOutWhereTheCameraIsLow() {
        func arch(section: Int, aspect: Float = 1.6) -> Float {
            var flight = HorizonFlight()
            return flight.advance(
                Self.uniforms(beats: 0) {
                    ($0.section, $0.resolution) = (Float(section), SIMD2(1000 * aspect, 1000))
                }
            ).arch
        }
        #expect(arch(section: 2) == 1 && arch(section: 1) == 0 && arch(section: 5) == 0)
        #expect(arch(section: 0, aspect: 1) > arch(section: 0, aspect: 32.0 / 9))
    }

    /// From within its plane the disk is thinner than a pixel. Its front has to be there all the same, right across the
    /// hole: it was gone, or a dotted line. With Tilt at 0 the camera goes through that plane by itself.
    @Test(arguments: [1, 0.5])
    func theFrontOfTheDiskNeverGoesOut(disk: Double) async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let visualizer = try #require(
            await workshop.build(EventHorizonVisualizer.descriptor.make, width: 640, height: 400))
        let dark = try darkColumns(of: visualizer, disk: disk, context)
        // It was on both sides of the plane and in it.
        #expect(dark.map(\.height).min()! < -0.02 && dark.map(\.height).max()! > 0.02)
        #expect(dark.contains { abs($0.height) < 0.001 })
        for (height, columns) in dark {
            #expect(columns == 0, "\(columns) columns of the hole at a height of \(height)")
        }
    }

    /// That line takes away what is drawn right above it, and so it left a black cut at both ends of a small disk whose
    /// front was high enough without it. So in a small window, from where the camera stands at the end of a Build, there is
    /// none, and in the plane there is one for every disk.
    @Test(arguments: [0.5, 0.75, 1] as [Float])
    func theLineIsOnlyForAThinFront(disk: Float) throws {
        func thin(tilt: Float) throws -> Float {
            var flight = HorizonFlight()
            var (u, frame) = (VizUniforms(), HorizonFlight.Frame())
            for step in 0..<600 {
                u = Self.uniforms(beats: Double(step) / 30) {
                    ($0.resolution, $0.build) = (SIMD2(480, 480), 1)
                    $0[parameter: EventHorizonVisualizer.Opt.tilt] = tilt
                    $0[parameter: EventHorizonVisualizer.Opt.disk] = disk
                }
                frame = flight.advance(u)
            }
            frame.away.y = tilt == 0 ? 0 : frame.away.y
            return try SharedShader.answers(
                "float4(horizonThin(u, f, kHorizonDeep * u.p[kHorizonDisk]))", [(u, 0)],
                in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [frame]))[0].x
        }
        #expect(try thin(tilt: 1) < 0.05)
        #expect(try thin(tilt: 0) == 1)
    }

    /// Flies with Tilt at 0, and counts the columns of pixels in the hole that the disk leaves dark.
    private func darkColumns(
        of visualizer: any Visualizer, disk: Double, _ context: MetalRenderContext
    ) throws -> [(height: Float, columns: Int)] {
        let (width, height) = (640, 400)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        let music = try MusicTextures(device: context.device)
        var snapshot = AudioSnapshot()
        snapshot.bands = snapshot.bands.map { _ in 0.5 }
        (snapshot.bass, snapshot.level) = (0.5, 0.5)
        var tuning = VisualizerTuning.defaults(for: EventHorizonVisualizer.descriptor)
        (tuning.options["tilt"], tuning.options["disk"], tuning.speed) = (0, disk, 3)
        var (composer, flight) = (FrameComposer(), HorizonFlight())
        var dark: [(height: Float, columns: Int)] = []
        for step in 0..<240 {
            composer.advance(
                snapshot: snapshot, moment: SongMoment(), time: Float(step) / 10, dt: 0.1,
                reduceMotion: false,
                music: music)
            let u = composer.uniforms(
                tuning: tuning, descriptor: EventHorizonVisualizer.descriptor,
                resolution: SIMD2(Float(width), Float(height)), sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: u, snapshot: snapshot,
                    music: music))
            commands.commit()
            commands.waitUntilCompleted()
            // The same flight as the visualizer's own.
            let frame = flight.advance(u, now: music.now)
            let above = asin(frame.away.y)
            guard step > 8, step % 6 == 0 || abs(above) < 0.006 else { continue }

            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            // Where the hole is, and how large. Within the hairline there is only the disk.
            let half = Float(height) / 2
            let (x, y) = (Float(width) / 2 + frame.aimX * half, half - frame.aimY * half)
            let radius = 0.85 * frame.right.w * 2.598 / frame.above.w * half
            let columns = stride(from: x - 0.9 * radius, through: x + 0.9 * radius, by: 1).count { column in
                let reach = (radius * radius - (column - x) * (column - x)).squareRoot()
                return stride(from: y - reach, through: y + reach, by: 1).allSatisfy { row in
                    bytes[(Int(row) * width + Int(column)) * 4 + 2] < 60
                }
            }
            dark.append((above, columns))
        }
        return dark
    }

    /// In a narrow window it backs away until the disk fits in. The hole is still there to be seen.
    @Test(arguments: [0.6, 1, 1.6, 2.4, 32.0 / 9] as [Float])
    func theDiskFitsIntoTheWindow(aspect: Float) {
        for section in 0..<HorizonFlight.poses.count {
            var flight = HorizonFlight()
            let frame = flight.advance(
                Self.uniforms(beats: 0) {
                    ($0.section, $0.resolution) = (Float(section), SIMD2(1000 * aspect, 1000))
                })
            let (size, shadow) = (frame.right.w * 8 / frame.away.w, frame.right.w * 2.6 / frame.above.w)
            #expect(size + abs(frame.aimX) < aspect * 1.1, "Section \(section)")
            #expect(shadow > 0.18 * min(aspect, 1) && shadow + abs(frame.aimY) < 0.6, "Section \(section)")
            // And there is no empty wall on either side of it. This leaves out that light is bent, which matters little
            // at the ends of the disk.
            let (away, right) = (frame.away[SIMD3(0, 1, 2)], frame.right[SIMD3(0, 1, 2)])
            let ends = stride(from: Float(0), to: 2 * .pi, by: 0.05).compactMap { angle -> Float? in
                let ray = 10.5 * SIMD3(cos(angle), 0, sin(angle)) - away * frame.away.w
                let depth = -simd_dot(ray, away)
                return depth > 1 ? frame.right.w * simd_dot(ray, right) / depth + frame.aimX : nil
            }
            #expect(ends.min()! < -0.6 * aspect && ends.max()! > 0.6 * aspect, "Section \(section)")
        }
    }

    // MARK: - The light

    /// The large light follows how loud it is and what goes on, slowly. The bass blows up the inner gas, fast enough to be
    /// seen and too slow to flash. The shaders get the place in the past that they are handed.
    @Test func theLightFollowsTheMusic() {
        func play(_ seconds: Float, isCalm: Bool = false) -> HorizonFlight.Frame {
            var (flight, frame) = (HorizonFlight(), HorizonFlight.Frame())
            for step in 0..<Int(4 * 60) {
                let isLoud = Float(step) / 60 < seconds
                frame = flight.advance(
                    Self.uniforms(beats: Double(step) / 30) {
                        ($0.level, $0.energy, $0.bass) = isLoud ? (1, 1, 1) : (0, 0, 0)
                        $0.reduceMotion = isCalm ? 1 : 0
                    }, now: 12.5)
            }
            return frame
        }
        let (loud, quiet, just) = (play(4), play(0), play(3.8))
        #expect(loud.glow > 0.95 && quiet.glow == 0 && just.glow > 0.7)
        #expect(loud.swell > 0.95 && quiet.swell == 0 && (0.5...0.75).contains(just.swell))
        #expect(abs(play(4, isCalm: true).swell - 0.4 * loud.swell) < 1e-3)
        #expect(loud.now == 12.5)
    }

    /// Sensitivity reaches the large light and the inner gas as it reaches the bands, and lifts neither above 1.
    @Test func sensitivityReachesTheLight() throws {
        func play(_ sensitivity: Float) -> (glow: Float, swell: Float) {
            var (flight, frame) = (HorizonFlight(), HorizonFlight.Frame())
            for step in 0..<600 {
                frame = flight.advance(
                    Self.uniforms(beats: Double(step) / 30) {
                        ($0.level, $0.bass, $0.sensitivity) = (0.5, 0.5, sensitivity)
                    })
            }
            return (frame.glow, frame.swell)
        }
        let (weak, usual, strong) = (play(0.2), play(1), play(3))
        #expect(
            abs(weak.swell - 0.1) < 1e-3 && abs(usual.swell - 0.5) < 1e-3 && abs(strong.swell - 0.875) < 1e-3)
        #expect(abs(weak.glow - 0.2 * usual.glow) < 1e-3 && abs(strong.glow - 1.75 * usual.glow) < 1e-3)

        // It is the shaders' own curve.
        let questions = ([0.2, 1, 3] as [Float]).flatMap { gain in
            ([0, 0.3, 0.8, 1, 1.2] as [Float]).map { value in
                (Self.uniforms(beats: 0) { $0.sensitivity = gain }, value)
            }
        }
        for (question, answer) in zip(questions, try SharedShader.answers("float4(heard(u, x))", questions)) {
            #expect(abs(HorizonFlight.heard(question.1, question.0) - answer.x) < 1e-3)
        }
    }

    /// With Reduce Motion a Drop doesn't move the camera, and its wave is a third as bright.
    @Test func aDropIsCalmWithReduceMotion() {
        func wave(isCalm: Bool) -> Float {
            var flight = HorizonFlight()
            return flight.advance(
                Self.uniforms(beats: 0) { ($0.sinceDrop, $0.reduceMotion) = (0, isCalm ? 1 : 0) }
            ).waveLight
        }
        #expect(wave(isCalm: false) > 0.95 && (0.3...0.4).contains(wave(isCalm: true)))
    }

    /// What is cold is brown. With less green than blue in it, it was plum, and salmon where it was brighter.
    @Test func coldGasIsNeverPurple() throws {
        let heats = Array(stride(from: Float(-0.3), through: 0.9, by: 0.05))
        var own = VizUniforms()
        own.palette = Float(Palettes.own)
        let answers = try SharedShader.answers(
            "float4(horizonFire(u, x), 0.0)", heats.map { (own, $0) },
            in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [HorizonFlight.Frame()]))
        for (heat, color) in zip(heats, answers) {
            #expect(color.x > color.y && color.y > 1.2 * color.z, "\(heat)")
        }
    }

    /// The table has its columns where the shader looks for them, and most of them next to the rays that the hole just
    /// catches.
    @Test func theTableIsReadWhereItIsWritten() throws {
        let columns: [Float] = [0.15, 0.3, 0.45, 0.499, 0.5, 0.501, 0.55, 0.7, 0.9, 1]
        let answers = try SharedShader.answers(
            "float4(horizonColumn(horizonImpact(x)), horizonImpact(x), 0.0, 0.0)",
            columns.map { (VizUniforms(), $0) },
            in: SharedShader.File("EventHorizon.metal", "HorizonFrame", [HorizonFlight.Frame()]))
        for (column, answer) in zip(columns, answers) {
            #expect(abs(answer.x - column) < 2e-3, "\(column)")
        }
        #expect(zip(answers, answers.dropFirst()).allSatisfy { $0.y < $1.y })
        #expect(abs(answers[4].y - 2.598) < 1e-3)
        #expect(try answers[9].y > farthestRay())
    }

    /// How far from the hole the ray in the corner of a window would pass, at the most: in a narrow one, with the largest
    /// disk, at the end of a Build. Beyond the end of the table all rays are the same, and the sky was drawn out into
    /// spokes.
    private func farthestRay() throws -> Float {
        let rays = [0.4, 0.6, 1, 1.6, 2.4, 32.0 / 9].flatMap { (aspect: Float) in
            (0..<HorizonFlight.poses.count).map { section in
                var (flight, frame) = (HorizonFlight(), HorizonFlight.Frame())
                for step in 0..<600 {
                    frame = flight.advance(
                        Self.uniforms(beats: Double(step) / 30) {
                            ($0.section, $0.build) = (Float(section), 1)
                            $0[parameter: EventHorizonVisualizer.Opt.disk] = 1.5
                            $0.resolution = SIMD2(1000 * aspect, 1000)
                        })
                }
                let corner = simd_length(SIMD2(aspect + abs(frame.aimX), 1 + abs(frame.aimY)))
                return corner / simd_length(SIMD2(corner, frame.right.w)) * frame.above.w
            }
        }
        return try #require(rays.max())
    }
}
