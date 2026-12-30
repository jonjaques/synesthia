import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for what the instruments of Bars show, frame by frame, and for what its shaders share with it.
@MainActor
@Suite(.takesTurns)
struct MeterBridgeTests {

    /// A machine as the app has it, with the uniforms that `FrameComposer` makes.
    private struct Machine {
        /// The song. `go` moves its Count on, at 120 beats a minute.
        var moment = SongMoment()
        var snapshot = AudioSnapshot()
        var options: [Int: Float] = [
            BarsVisualizer.Opt.columns: 40, BarsVisualizer.Opt.segments: 22, BarsVisualizer.Opt.peaks: 1,
            BarsVisualizer.Opt.showDesk: 1,
        ]
        var sensitivity = 1.0
        var speed = 1.0
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it. A Song Map knows of it, and on a first play it is known a moment after
        /// it.
        var drop: Double?
        var hasMap = true
        /// How long ago the bass came back, in seconds, and whether the last Drop was that.
        private var sinceRise: Float = 1000
        var hadRise = false
        /// What the shaders get to see of the past, for the tests that ask them.
        var music: MusicTextures?

        private(set) var u = VizUniforms()
        private(set) var bridge = MeterBridge()
        var frame = MeterBridge.Frame()
        private(set) var time = 0.0
        private var composer = FrameComposer()
        private var follower = SongFollower()

        init() {
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
        }

        mutating func go(_ dt: Double = 1.0 / 64) {
            time += dt
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                let isKnown = left <= (hasMap ? 0 : -0.14)
                moment.toDrop = hasMap && left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = isKnown ? -left : SongMoment.farAway
                let build = hasMap ? 1 - left / 16 : min((16 - left) / 8, 1) * 0.55
                moment.build = isKnown ? moment.build * exp(-dt / 0.05) : max(build, 0)
            }
            draw(dt)
        }

        mutating func go(seconds: Double, _ dt: Double = 1.0 / 64) {
            for _ in 0..<Int((seconds / dt).rounded()) { go(dt) }
        }

        /// How many Sections more there have been than by the Hits.
        var sections = 0

        /// The bass comes back in the next frame.
        mutating func rise() { sinceRise = -1 }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long
        /// ago the last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            snapshot.beat = Float(exp(-8 * sinceHit))
            snapshot.loudness = -10
            follower.advance(to: time, hearing: snapshot, of: nil, most: 1)
            moment = follower.moment
            moment.section += sections
            draw(dt)
        }

        /// The next frame, about this moment of a song.
        mutating func show(_ moment: SongMoment, _ dt: Double) {
            time += dt
            self.moment = moment
            draw(dt)
        }

        /// The same for so many seconds with two kicks in each.
        mutating func roll(kicksFor seconds: Int) {
            for step in 0..<(64 * seconds) { roll(sinceHit: Double(step % 32) / 64) }
        }

        /// The layout and the colors of the display.
        var look: SIMD2<Float> { SIMD2(frame.act.x, frame.hue.x) }

        private mutating func draw(_ dt: Double) {
            var tuning = VisualizerTuning(paletteIndex: Palettes.own)
            (tuning.sensitivity, tuning.speed) = (sensitivity, speed)
            composer.advance(
                snapshot: snapshot, moment: moment, time: Float(time), dt: Float(dt), reduceMotion: isCalm,
                music: music)
            u = composer.uniforms(
                tuning: tuning, descriptor: BarsVisualizer.descriptor, resolution: resolution, sinceBuild: 10)
            for (slot, value) in options { u.setParameter(slot, to: value) }
            (u.riseHit, sinceRise) = sinceRise < 0 ? (1, 0) : (0, sinceRise + Float(dt))
            (u.sinceRise, u.hadRise) = (sinceRise, hadRise ? 1 : 0)
            let plate = Faceplate(
                aspect: resolution.x / resolution.y, hasDesk: options[BarsVisualizer.Opt.showDesk] == 1)
            frame = bridge.advance(u, snapshot, on: plate, now: music?.now ?? 0)
        }

        /// What the scope draws of the sound that is there.
        mutating func trace(dt: Float) -> MeterBridge.Trace { bridge.trace(snapshot, dt: dt) }

        /// A tone in either channel, so loud that a needle stands at so many VU. `gain` is what the Analyzer
        /// adds to it for that, in decibels: the sound itself has so much less.
        mutating func play(_ left: Float, _ right: Float, gain: Float = 0) {
            snapshot.stereo = (0..<AudioSnapshot.stereoCount).map {
                let wave = sin(2 * Float.pi * 1_000 * Float($0) / 48_000) * Float(2).squareRoot()
                return SIMD2(pow(10, (left - 9 - gain) / 20), pow(10, (right - 9 - gain) / 20)) * wave
            }
            let loudest = max(left, right) - 9
            (snapshot.loudness, snapshot.level) = (loudest - gain, (loudest + 60) / 60)
        }
    }

    // MARK: The display

    /// The rule that comes before all others here: a column stands where its loudest band does.
    @Test(arguments: [8, 13, 40, 64], [false, true])
    func aColumnShowsItsBandsExactly(count: Int, isCalm: Bool) {
        var machine = Machine()
        machine.isCalm = isCalm
        machine.options[BarsVisualizer.Opt.columns] = Float(count)
        for round in 0..<3 {
            machine.snapshot.bands = (0..<64).map { Float(($0 * 37 + round * 23) % 64) / 63 }
            machine.go(seconds: 1.5)
            #expect(machine.bridge.columns.count == count)
            for (index, column) in machine.bridge.columns.enumerated() {
                let loudest = MeterBridge.bands(of: index, count: count).map { machine.snapshot.bands[$0] }
                    .max()!
                #expect(abs(column.value - loudest) < 0.0005, "column \(index)")
            }
        }
    }

    @Test(arguments: [8, 13, 40, 63, 64])
    func everyBandHasItsColumn(count: Int) {
        let ranges = (0..<count).map { MeterBridge.bands(of: $0, count: count) }
        #expect(ranges.first!.lowerBound == 0 && ranges.last!.upperBound == 64)
        #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound && !$0.isEmpty })
    }

    /// Up within two frames, and down at one speed whatever the frame rate, after a moment.
    @Test(arguments: [30.0, 60, 120])
    func aColumnFallsLikeAMeter(rate: Double) {
        var machine = Machine()
        machine.snapshot.bands = [Float](repeating: 0.9, count: 64)
        machine.go(1 / rate)
        machine.go(1 / rate)
        #expect(machine.bridge.columns[0].value > 0.75)
        machine.go(seconds: 0.5, 1 / rate)
        machine.snapshot.bands = [Float](repeating: 0, count: 64)
        machine.go(seconds: 0.1, 1 / rate)
        #expect(machine.bridge.columns[0].value > 0.899)
        machine.go(seconds: 0.4, 1 / rate)
        let expected = 0.9 - MeterBridge.fall * (0.5 - MeterBridge.stay)
        #expect(abs(machine.bridge.columns[0].value - expected) < 0.045)
        machine.go(seconds: 1, 1 / rate)
        #expect(machine.bridge.columns[0].value == 0)
    }

    @Test func aPeakHangsAndThenFalls() {
        var machine = Machine()
        machine.snapshot.bands[0] = 0.8
        machine.go(seconds: 0.2)
        machine.snapshot.bands[0] = 0.1
        machine.go(seconds: Double(MeterBridge.hang) - 0.1)
        #expect(machine.bridge.columns[0].peak > 0.79)
        #expect(machine.bridge.columns[0].value < 0.3)
        machine.go(seconds: 1.6)
        #expect(abs(machine.bridge.columns[0].peak - 0.1) < 0.001)

        machine = Machine()
        machine.options[BarsVisualizer.Opt.peaks] = 0
        machine.snapshot.bands[0] = 0.8
        machine.go(seconds: 0.2)
        machine.snapshot.bands[0] = 0.1
        machine.go(seconds: 1)
        #expect(machine.bridge.columns[0].peak < 0.2, "without a Peak Hold nothing hangs")
    }

    @Test func sensitivityLiftsWhatIsQuietAndStopsAtTheTop() {
        for (sensitivity, quiet, loud) in [(0.5, Float(0.2), Float(0.5)), (1, 0.4, 1), (3, 0.784, 1)] {
            var machine = Machine()
            machine.sensitivity = sensitivity
            (machine.snapshot.bands[0], machine.snapshot.bands[63]) = (0.4, 1)
            machine.go(seconds: 0.5)
            #expect(abs(machine.bridge.columns[0].value - quiet) < 0.001)
            #expect(abs(machine.bridge.columns[39].value - loud) < 0.001)
        }
    }

    /// The columns get the number they show, whatever else goes on. A Pulse moves the light and never the
    /// display.
    @Test func aPulseLeavesTheDisplayAlone() {
        var machine = Machine()
        machine.snapshot.bands = (0..<64).map { Float($0) / 80 }
        machine.go(seconds: 1.9)
        let (columns, matrix) = (machine.bridge.columns.map(\.floats), machine.frame.matrix)
        for _ in 0..<32 {
            machine.go()
            #expect(machine.bridge.columns.map(\.floats) == columns)
            #expect(machine.frame.matrix.lowHalf == matrix.lowHalf && machine.frame.matrix.z == matrix.z)
        }
        #expect(machine.moment.beats > 4.2, "there was a Pulse in it")
    }

    /// The light of every segment of one column, from the bottom to the top.
    private func segments(
        _ columns: [(value: Float, peak: Float)], light: Float? = nil, _ layout: MeterBridge.Layout,
        rows: Int, drop: Float = 0
    ) throws -> [[Float]] {
        var machine = Machine()
        machine.go()
        machine.frame.hue.w = drop
        machine.frame.act.x = Float(layout.rawValue)
        machine.frame.matrix.y = Float(rows)
        let questions = columns.flatMap { column in
            (0..<rows).map { row in
                var u = VizUniforms()
                (u.level, u.beat, u.beatPhase) = (column.value, column.peak, height(ofRow: row, layout, rows))
                u.energy = light ?? column.value
                u.setParameter(BarsVisualizer.Opt.peaks, to: 1)
                return (u: u, x: Float(row))
            }
        }
        // By the light of the same one when it is the last that is on, because every height has a color of
        // its own.
        let answers = try SharedShader.answers(
            """
            float4(barsSegment(u, f, float4(u.level, u.beat, 0.0, u.energy), float2(3.0, x), f.act.x, 0.0, past)
                   / barsSegment(u, f, float4(u.beatPhase, 0.0, 0.0, u.beatPhase), float2(3.0, x), f.act.x, 0.0,
                                 past), 0.0)
            """, questions, in: SharedShader.File("Bars.metal", "BarsFrame", [machine.frame]))
        return columns.indices.map { index in answers[(index * rows)..<((index + 1) * rows)].map(\.y) }
    }

    /// How loud it has to be until all of a segment is on.
    private func height(ofRow row: Int, _ layout: MeterBridge.Layout, _ rows: Int) -> Float {
        let high = Float(rows) / 2
        return layout == .bars
            ? Float(row + 1) / Float(rows) : (abs(Float(row) + 0.5 - high) + 0.5) / high
    }

    /// What the shader lights of a column is as much as the column is high, whichever way and in how many
    /// rows. With an odd number of them, the one in the middle of a mirrored display belongs to both halves.
    @Test(arguments: [
        (MeterBridge.Layout.bars, 22), (.bars, 17), (.mirrored, 22), (.mirrored, 16), (.mirrored, 23),
        (.mirrored, 5),
    ])
    func theSegmentsAreAsHighAsTheColumn(layout: MeterBridge.Layout, rows: Int) throws {
        let values: [Float] = [0, 0.03, 0.25, 0.5, 0.777, 1]
        let light = try segments(values.map { ($0, 0) }, layout, rows: rows)
        for (value, light) in zip(values, light) {
            if layout == .mirrored {
                for row in 0..<rows { #expect(abs(light[row] - light[rows - 1 - row]) < 0.001) }
            }
            // From the bottom up, or from the middle.
            let up = Array(layout == .bars ? light[...] : light[(rows / 2)...])
            let first: Float = layout == .mirrored && rows % 2 == 1 ? 0.5 : 1
            let lit = up.prefix { $0 > 0.0001 }.count
            #expect(up[lit...].allSatisfy { $0 < 0.0001 }, "\(value) of \(rows) rows has a gap")
            // All that are on count in full, but for the last one.
            let last = lit > 0 ? up[lit - 1] * (lit == 1 ? first : 1) : 0
            let height = last + (lit > 1 ? first + Float(lit - 2) : 0)
            let high = Float(rows) * (layout == .mirrored ? 0.5 : 1)
            #expect(abs(height - value * high) < 0.02, "\(value) of \(rows) rows reads \(height / high)")
            // It gets darker to the foot, where nobody looks, and is never out there.
            let on = up.prefix(max(lit - 1, 0))
            #expect(on.allSatisfy { $0 > 0.12 } && Array(on) == on.sorted())
        }
        // The light stays up there for a while when a column falls. It is no part of its height.
        for (light, falling) in try zip(light, segments(values.map { ($0, 0) }, light: 1, layout, rows: rows))
        {
            #expect(light.map { $0 > 0.0001 } == falling.map { $0 > 0.0001 })
        }
    }

    /// The light of a column comes down more slowly than its top does. If it came along, a place on the way
    /// was lit twice for every hit, and a small window flashed on a quarter of itself.
    @Test func theLightOfAColumnTakesLongerToComeDown() {
        var machine = Machine()
        machine.snapshot.bands = [Float](repeating: 0.9, count: 64)
        machine.go(seconds: 0.5)
        #expect(machine.bridge.columns[0].floats == SIMD4(0.9, 0.9, 0.9, 0.9))
        machine.snapshot.bands = [Float](repeating: 0.3, count: 64)
        machine.go(seconds: 0.5)
        let falling = machine.bridge.columns[0]
        #expect(falling.value < 0.55 && (0.74..<0.78).contains(falling.light))
        machine.go(seconds: 1.5)
        #expect(machine.bridge.columns[0].light == 0.3)
        machine.snapshot.bands = [Float](repeating: 0.8, count: 64)
        machine.go(seconds: 0.1)
        #expect(machine.bridge.columns[0].light == machine.bridge.columns[0].value, "up it goes with it")
    }

    /// The peak that rests on a column adds nothing to its height. One that hangs above it has a segment to
    /// itself.
    @Test(arguments: [MeterBridge.Layout.bars, .mirrored])
    func aPeakIsAtTheTopOfItsSegment(layout: MeterBridge.Layout) throws {
        let (rows, high) = (20, layout == .bars ? 20 : 10)
        for step in 1...high {
            let value = Float(step) / Float(high)
            let light = try segments([(value, 0), (value, value), (0, value)], layout, rows: rows)
            for row in 0..<rows { #expect(abs(light[1][row] - light[0][row]) < 0.001, "\(step), row \(row)") }
            let lit = light[2].indices.filter { light[2][$0] > 0.001 }
            #expect(lit == (layout == .bars ? [step - 1] : [10 - step, 9 + step]), "\(step)")
        }
    }

    // MARK: The display that scrolls

    @Test func aRowIsHalfABeatAndAllOfThemAreRemembered() {
        #expect(MeterBridge.step(rows: 22, speed: 1) == 0.5)
        #expect(MeterBridge.step(rows: 22, speed: 3) == 0.5 && MeterBridge.step(rows: 22, speed: 0.5) == 1)
        for rows in 2...BarsVisualizer.mostRows {
            for speed in [Float(0.25), 1, 3] {
                #expect(
                    MeterBridge.step(rows: rows, speed: speed) * Float(rows) <= Float(MusicTextures.reach))
            }
        }
    }

    /// Every half beat has a loudness of its own. A row shows that of one of them, and still does when it is
    /// a row higher.
    @Test func aRowKeepsWhatItShowsOnItsWayUp() throws {
        var machine = Machine()
        machine.music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        machine.options[BarsVisualizer.Opt.display] = 3
        func loud(_ half: Int) -> Float { 0.3 + 0.6 * Float((half * 7) % 11) / 10 }
        let rows = 12
        for frame in 1...1_100 {
            // What is heard in the next frame.
            let half = Int(((machine.moment.beats + 1 / 60 / machine.moment.period) * 2).rounded(.down))
            machine.snapshot.bands = [Float](repeating: loud(half), count: 64)
            machine.go(1.0 / 60)
            // In the middle of a half beat, and somewhere else in it every time.
            guard frame > 960, frame % 13 == 0 else { continue }
            let now = Int((machine.moment.beats * 2).rounded(.down))
            let into = machine.moment.beats * 2 - Double(now)
            guard (0.2...0.95).contains(into) else { continue }
            let answers = try SharedShader.answers(
                "float4(barsHeardIn(u, f, x, 20.0, 0.0, past))", (0..<rows).map { (machine.u, Float($0)) },
                music: machine.music, in: SharedShader.File("Bars.metal", "BarsFrame", [machine.frame]))
            for row in 1..<rows {
                #expect(abs(answers[row].x - loud(now - row)) < 0.03, "row \(row), \(into) into it")
            }
        }
    }

    /// A row shows what the columns would have shown: the loudest of their bands, here of 64 that have
    /// nothing in common with those beside them or with what they were half a beat ago.
    @Test(arguments: [8, 13, 40, 64])
    func aRowHasTheLoudestBandOfEveryColumn(count: Int) throws {
        var machine = Machine()
        machine.music = try MusicTextures(device: #require(MetalRenderContext.shared).device)
        machine.options[BarsVisualizer.Opt.display] = 3
        machine.options[BarsVisualizer.Opt.columns] = Float(count)
        func loud(_ band: Int, _ half: Int) -> Float { Float((band * 37 + half * 23) % 64) / 63 }
        // To the middle of half a beat, with no frame just where one begins: rounding would decide which it
        // belongs to.
        while machine.moment.beats < 8.2 {
            let half = Int(((machine.moment.beats + 1 / 57 / machine.moment.period) * 2).rounded(.down))
            machine.snapshot.bands = (0..<64).map { loud($0, half) }
            machine.go(1.0 / 57)
        }
        let now = Int((machine.moment.beats * 2).rounded(.down))
        let answers = try SharedShader.answers(
            "float4(barsHeardIn(u, f, floor(x / 64.0), fmod(x, 64.0), 0.0, past))",
            (1...4).flatMap { row in (0..<count).map { (machine.u, Float(64 * row + $0)) } },
            music: machine.music, in: SharedShader.File("Bars.metal", "BarsFrame", [machine.frame]))
        for (index, answer) in answers.enumerated() {
            let (row, column) = (1 + index / count, index % count)
            let loudest = MeterBridge.bands(of: column, count: count).map { loud($0, now - row) }.max()!
            #expect(abs(answer.x - loudest) < 0.01, "row \(row), column \(column)")
        }
    }

    /// The peaks belong to the moment and not to the past, so the scrolling display has their line for a bar
    /// after a Drop and never else, however high they are.
    @Test func theLineOfThePeaksIsThereAfterADrop() throws {
        var machine = Machine()
        machine.options[BarsVisualizer.Opt.display] = 3
        machine.drop = 12
        machine.snapshot.bands = [Float](repeating: 1, count: 64)
        func top() throws -> Float {
            #expect(machine.bridge.columns.allSatisfy { $0.peak == 1 } && machine.frame.act.x == 2)
            return try SharedShader.answers(
                "float4(barsSegment(u, f, float4(0.0, 1.0, 0.0, 0.0), float2(3.0, x), f.act.x, 0.0, past), 0.0)",
                [(machine.u, Float(machine.frame.matrix.y - 1))],
                in: SharedShader.File("Bars.metal", "BarsFrame", [machine.frame]))[0].x
        }
        while machine.moment.beats < 11.9 { machine.go() }
        #expect(try top() == 0)
        // It comes up in a tenth of a bar and never goes back meanwhile.
        var seen: [(beat: Double, light: Float)] = []
        while machine.moment.beats < 13 {
            machine.go()
            if machine.moment.beats >= 12 { seen.append((machine.moment.beats, try top())) }
        }
        let last = seen.last!.light
        #expect(last > 0.5 && seen[0].light < 0.2 * last, "\(seen)")
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $0.light <= $1.light + 1e-4 }, "\(seen)")
        #expect(seen.first { $0.light > 0.99 * last }!.beat < 12.9)
        while machine.moment.beats < 17 { machine.go() }
        #expect(try top() == 0)
    }

    /// One layout gives way to the other from the middle outward, and no column has both. It begins as soon
    /// as it has been told to, and the scale beside the display goes along at the end.
    @Test func aChangeOpensLikeAShutter() throws {
        let columns = 40
        var before = 0
        for step in 0...20 {
            var frame = MeterBridge.Frame()
            frame.act.z = Float(step) / 20
            let answers = try SharedShader.answers(
                "float4(barsIsNew(f, x) ? 1.0 : 0.0)",
                ((0..<columns).map { (Float($0) + 0.5) / Float(columns) } + [-0.06, 1.06]).map {
                    (VizUniforms(), $0)
                },
                in: SharedShader.File("Bars.metal", "BarsFrame", [frame])
            ).map { $0.x == 1 }
            #expect(answers.suffix(2).allSatisfy { $0 == (step == 20) })
            let isNew = Array(answers.prefix(columns))
            let count = isNew.count { $0 }
            #expect(isNew == isNew.reversed() && count >= before)
            #expect((0..<columns / 2 - 1).allSatisfy { !isNew[$0] || isNew[$0 + 1] })
            if step < 2 { #expect(count == 2 * step) }
            if step == 20 { #expect(count == columns) }
            before = count
        }
    }

    /// The three sets of colors follow each other within a song. If one of them has less light than the
    /// others, a Drop that brings it makes the room darker. No Palette may have one that is nearly black
    /// either, and what is loud is brighter than what is below it.
    @Test(arguments: Palettes.names.indices)
    func everySetOfColorsHasAsMuchLight(palette: Int) throws {
        // The colors of a cover can be anything.
        let covers = [
            [
                SIMD3<Float>(0.03, 0.02, 0.02), SIMD3(0.5, 0.02, 0.02), SIMD3(0.02, 0.03, 0.4),
                SIMD3(0.9, 0.8, 0.2),
            ],
            [SIMD3<Float>](repeating: SIMD3(0.01, 0.01, 0.02), count: 4),
        ]
        for cover in palette == Palettes.cover ? covers : Array(covers.prefix(1)) {
            var u = VizUniforms()
            u.palette = Float(palette)
            u.cover = CoverColors(cover[0], cover[1], cover[2], cover[3])
            let light = try SharedShader.answers(
                """
                float4(dot(barsInk(u, x, 0.1), kBarsWeights), dot(barsInk(u, x, 0.62), kBarsWeights),
                       dot(barsInk(u, x, 0.99), kBarsWeights), 0.0)
                """, [0, 1, 2].map { (u, Float($0)) },
                in: SharedShader.File("Bars.metal", "BarsFrame", [MeterBridge.Frame()]))
            for light in light {
                #expect(light.x > 0.14 && (0.35...0.75).contains(light.y), "\(palette): \(light)")
                #expect(light.x < light.y, "\(palette): \(light)")
            }
            let middle = light.map(\.y)
            #expect(middle.max()! < 1.5 * middle.min()!, "\(palette): \(middle)")
        }
    }

    // MARK: The needles

    /// IEC 60268-17: 99% of the way after 300 ms, and between 1 and 1.5% too far.
    @Test(arguments: [30.0, 60, 120])
    func aNeedleTakes300Milliseconds(rate: Double) {
        var machine = Machine()
        machine.play(0, 0)
        let end = MeterBridge.deflection(0)
        var (arrival, most) = (0.0, Float(0))
        for step in 1...Int(rate) {
            machine.go(1 / rate)
            if arrival == 0, machine.frame.needles.x >= 0.99 * end { arrival = Double(step) / rate }
            most = max(most, machine.frame.needles.x)
        }
        #expect(abs(arrival - 0.3) < 0.035, "\(arrival)")
        #expect((1.005...1.016).contains(most / end), "\(most / end)")
        #expect(abs(machine.frame.needles.x - end) < 0.004)
    }

    @Test func leftAndRightHaveANeedleEach() {
        var machine = Machine()
        machine.isCalm = true
        machine.play(0, -10)
        machine.go(seconds: 2)
        #expect(abs(machine.frame.needles.x - MeterBridge.deflection(0)) < 0.01)
        #expect(abs(machine.frame.needles.y - MeterBridge.deflection(-10)) < 0.01)
        machine.play(-30, 2)
        machine.go(seconds: 2)
        #expect(machine.frame.needles.x < 0.05)
        #expect(abs(machine.frame.needles.y - MeterBridge.deflection(2)) < 0.01)
        machine.snapshot = AudioSnapshot()
        machine.go(seconds: 2)
        #expect(machine.frame.needles.x < 0.01 && machine.frame.needles.y < 0.01)
    }

    /// Normalize Loudness lifts a quiet song, and the needles say how loud it is with that.
    @Test(arguments: [Float(-6), 12, 24])
    func theNeedlesHaveWhatTheAnalyzerAdds(gain: Float) {
        var machine = Machine()
        machine.play(0, -10, gain: gain)
        machine.go(seconds: 2)
        #expect(abs(machine.frame.needles.x - MeterBridge.deflection(0)) < 0.01)
        #expect(abs(machine.frame.needles.y - MeterBridge.deflection(-10)) < 0.01)
    }

    /// The scope draws all of the sound and nothing twice, and forgets at one speed. So it is equally bright
    /// at any frame rate.
    @Test func theScopeDrawsAllOfTheSoundAtAnyFrameRate() {
        var machine = Machine()
        machine.play(0, 0)
        for rate in [Float(30), 60, 120] {
            let trace = machine.trace(dt: 1 / rate)
            let samples = 2 * Float(trace.points.count - 1)
            // To the next step of the line, and no farther.
            #expect((-0.1...2.1).contains(samples - 48_000 / rate), "\(samples) samples in a frame")
            #expect(abs(pow(trace.keep, rate * 0.32) - 0.0005) < 0.0001)
        }
        // It never asks for more than there is, also not when frames were left out, and Metal takes 4 KB at
        // the most.
        for rate in [8_000.0, 44_100, 48_000, 96_000, 192_000] {
            machine.snapshot.stereoRate = rate
            #expect((200...1_024).contains(machine.trace(dt: 3).points.count))
        }
        machine.snapshot.stereo = []
        #expect(machine.trace(dt: 1 / 60).points.isEmpty)
    }

    /// Mids and voices are what has a shape there. Kick and bass are the same on both sides in nearly all
    /// music, and hi-hats are noise.
    @Test(arguments: [44_100.0, 48_000, 96_000])
    func theScopeShowsTheMiddleOfTheSound(rate: Double) {
        func gain(_ hertz: Double) -> Float {
            let sound = (0..<Int(rate / 10)).map {
                SIMD2(1, -0.5) * Float(sin(2 * .pi * hertz * Double($0) / rate))
            }
            let heard = MeterBridge.middle(of: sound[...], rate: rate).suffix(sound.count / 2)
            let most = heard.reduce(SIMD2<Float>.zero) { simd_max($0, abs($1)) }
            #expect(abs(most.y - 0.5 * most.x) < 0.01, "each channel by itself")
            return most.x
        }
        #expect(gain(50) < 0.08 && gain(100) < 0.27)
        #expect([400, 1_000, 3_000].map(gain).allSatisfy { (0.94...1.01).contains($0) })
        #expect(gain(13_000) < 0.25)
    }

    /// The figure is as large however loud the song is, and a kick under it neither makes it smaller nor
    /// turns it into an upright line.
    @Test func theFigureKeepsItsSize() {
        /// Half of how wide and how high it is on average, in halves of the tube.
        func size(_ loud: Float, kick: Float) -> SIMD2<Float> {
            var machine = Machine()
            machine.snapshot.stereo = (0..<AudioSnapshot.stereoCount).map { sample in
                func tone(_ hertz: Float) -> Float { sin(2 * .pi * hertz * Float(sample) / 48_000) }
                return loud * SIMD2(tone(500) + kick * tone(50), tone(750) + kick * tone(50))
            }
            var trace = MeterBridge.Trace()
            for _ in 0..<600 { trace = machine.trace(dt: 1 / 60) }
            let square = trace.points.reduce(SIMD2<Float>.zero) {
                let point = trace.look.x * SIMD2(Float($1.x), Float($1.y))
                let place = SIMD2(point.y - point.x, point.x + point.y) * Float(0.5).squareRoot()
                return $0 + place * place
            }
            let mean = square / Float(trace.points.count)
            return SIMD2(mean.x.squareRoot(), mean.y.squareRoot())
        }
        let sizes = [size(0.3, kick: 0), size(0.03, kick: 0), size(0.1, kick: 4)]
        for size in sizes {
            #expect(
                abs(simd_length(size) - simd_length(sizes[0])) < 0.05 && simd_length(size) > 0.5, "\(sizes)")
            #expect(size.y < 1.3 * size.x, "\(sizes)")
        }
        // What nobody can hear isn't blown up.
        #expect(simd_length(size(0.0001, kick: 0)) < 0.1)
    }

    /// Sound can have anything in it. The scope stays dark then, and goes on with what comes after it.
    @Test func whatIsNoNumberIsNotDrawn() {
        var machine = Machine()
        machine.play(0, 0)
        let before = machine.trace(dt: 1 / 60)
        machine.snapshot.stereo[AudioSnapshot.stereoCount - 100].x = .nan
        #expect(machine.trace(dt: 1 / 60).points.isEmpty)
        machine.play(0, 0)
        let after = machine.trace(dt: 1 / 60)
        #expect(after.points == before.points && abs(after.look.x - before.look.x) < 0.01 * before.look.x)
    }

    // MARK: The lamps

    /// The first lamp belongs to the first beat alone, in a bar of any length.
    @Test(arguments: [(3, [0, 1, 2]), (4, [0, 1, 2, 3]), (5, [0, 1, 2, 3, 1]), (6, [0, 1, 2, 3, 1, 2])])
    func oneLampForEveryBeatOfTheBar(beats: Int, order: [Int]) {
        var machine = Machine()
        machine.moment.beatsPerBar = beats
        machine.go(seconds: 0.25)
        for _ in 0..<(4 * beats) {
            let lamps = machine.frame.lamps
            let brightest = (0..<4).max { lamps[$0] < lamps[$1] }!
            #expect(brightest == order[machine.moment.beatInBar])
            #expect(lamps[brightest] > 0.4 && lamps.sum() - lamps[brightest] < 0.2)
            // To the middle of the next beat.
            machine.go(seconds: 0.5)
        }
    }

    /// With kicks a second and a half apart the Count waits. The lamp of the last one stays on, the next kick
    /// lights the next, and the light and the camera go on in the meantime.
    @Test func itGoesOnBetweenKicksThatAreFarApart() {
        var machine = Machine()
        var beats: [Int] = []
        var before = machine.frame
        var still = 0
        for step in 0..<(64 * 24) {
            let since = (Double(step) / 64).truncatingRemainder(dividingBy: 1.5)
            machine.roll(sinceHit: since)
            guard step > 64 * 6 else { continue }
            if abs(since - 1.2) < 0.005 {
                beats.append((0..<4).max { machine.frame.lamps[$0] < machine.frame.lamps[$1] }!)
                #expect(machine.frame.lamps.max() > 0.3)
            }
            if step.isMultiple(of: 16) {
                if simd_distance(machine.frame.key, before.key) < 0.004 { still += 1 }
                #expect(simd_distance(machine.frame.eye, before.eye) > 0.0001)
                before = machine.frame
            }
        }
        #expect(still < 3, "at either end of its way the light turns around")
        #expect(beats.count > 8)
        for (one, next) in zip(beats, beats.dropFirst()) { #expect(next == (one + 1) % 4) }
    }

    /// The row fills up all the way through a Build, and the last lamps belong to the Drop, also where nobody
    /// knows when that comes.
    @Test(arguments: [true, false])
    func theRowIsFullWithTheDrop(hasMap: Bool) {
        var machine = Machine()
        (machine.drop, machine.hasMap) = (20, hasMap)
        var fill: Float = 0
        while machine.moment.beats < 19.9 {
            machine.go()
            #expect(machine.frame.row.x >= fill - 0.001)
            fill = machine.frame.row.x
        }
        #expect((0.75...0.995).contains(fill), "\(fill)")
        while machine.moment.beats < 20.2 { machine.go() }
        #expect(machine.frame.row.x > 0.9)
        machine.go(seconds: 2)
        #expect(machine.frame.row.x == 0)
    }

    // MARK: What the song does

    /// The bar lasts as long as those of the song do.
    @Test(arguments: [3, 4])
    func peaksHangAtTheTopForABarAfterADrop(beats: Int) {
        var machine = Machine()
        machine.moment.beatsPerBar = beats
        machine.drop = 12
        machine.snapshot.bands = [Float](repeating: 0.3, count: 64)
        while machine.moment.beats < 11.9 { machine.go() }
        #expect(machine.bridge.columns.allSatisfy { $0.peak < 0.35 } && machine.frame.row.w == 0)
        while machine.moment.beats < 12.4 { machine.go() }
        #expect(machine.bridge.columns.allSatisfy { $0.peak == 1 })
        #expect(machine.frame.row.w == 1)
        while machine.moment.beats < 11.8 + Double(beats) { machine.go() }
        #expect(machine.bridge.columns.allSatisfy { $0.peak == 1 })
        while machine.moment.beats < 12.4 + Double(beats) { machine.go() }
        #expect(machine.bridge.columns.allSatisfy { $0.peak < 1 })
        machine.go(seconds: 2)
        #expect(machine.bridge.columns.allSatisfy { $0.peak < 0.35 })
        // What the columns show stays what is heard.
        #expect(machine.bridge.columns.allSatisfy { abs($0.value - 0.3) < 0.001 })
    }

    /// They are up there in one frame, and their light isn't. As a cut to other bars it was a flash for macOS's
    /// detector at a low Sensitivity.
    @Test(arguments: [MeterBridge.Layout.bars, .mirrored])
    func theLineOfADropComesUpInAMoment(layout: MeterBridge.Layout) throws {
        var machine = Machine()
        machine.drop = 12
        while machine.moment.beats < 12 { machine.go() }
        var (times, frames): ([Double], [MeterBridge.Frame]) = ([], [])
        while machine.moment.beats < 13 {
            times.append(machine.moment.beats - 12)
            frames.append(machine.frame)
            machine.go()
        }
        let light = try frames.map { frame in
            try segments([(0.1, 1)], layout, rows: 22, drop: frame.hue.w)[0][21]
        }
        #expect(light[0] < 0.1 && light.last! > 0.99, "\(light)")
        #expect(zip(light, light.dropFirst()).allSatisfy { $0 <= $1 + 1e-4 }, "\(light)")
        // All of it before the next beat, and half of it within a sixteenth.
        #expect(light[try #require(times.firstIndex { $0 > 0.6 })] > 0.99, "\(light)")
        #expect(light[try #require(times.firstIndex { $0 > 0.3 })] > 0.5, "\(light)")
    }

    /// Where nobody knows of a Drop, the bass that comes back is one: the peaks go up, the row is full, there
    /// is more light in the room and the camera jumps. The display opens within a few frames and doesn't cut,
    /// because it is in the middle of a kick by then, and that would put out half of what has just come on.
    @Test func aRiseIsADrop() {
        var machine = Machine()
        machine.snapshot.bands = [Float](repeating: 0.3, count: 64)
        machine.roll(kicksFor: 6)
        let before = machine.look
        #expect(machine.frame.row.x == 0 && machine.bridge.columns.allSatisfy { $0.peak < 0.35 })
        var without = machine
        machine.rise()
        for step in 0..<6 {
            machine.roll(sinceHit: Double(step) / 64)
            without.roll(sinceHit: Double(step) / 64)
        }
        #expect(machine.look.x != before.x && machine.look.y != before.y)
        #expect((0.3...0.9).contains(machine.frame.act.z))
        #expect(machine.frame.row.x > 0.9 && machine.frame.hue.w > 0.8)
        #expect(machine.bridge.columns.allSatisfy { $0.peak == 1 })
        #expect(machine.frame.eye.w < 0.99 * without.frame.eye.w)
        #expect(machine.frame.desk.z > 1.4 * without.frame.desk.z)
        #expect(without.look == before && without.frame.row.x == 0)

        for step in 6..<12 { machine.roll(sinceHit: Double(step) / 64) }
        #expect(machine.frame.act.z == 1)
    }

    /// By the Hits a Section is only half a minute, and one can begin with the kick that brings back the bass
    /// or a moment before or after it. That is one change and not two. Without a Rise it takes three seconds.
    @Test(arguments: [-7, -4, -1, 0, 0.1, 0.4, 1.5, 2.5])
    func aSectionNextToARiseIsNoSecondChange(before: Double) {
        /// When the display changes in ten seconds, if a Section begins after eight.
        func changes(rise: Double?) -> [Double] {
            var machine = Machine()
            var (look, times) = (SIMD2<Float>?.none, [Double]())
            for step in 0..<(64 * 18) {
                let time = Double(step) / 64
                if time == 8 { machine.sections = 1 }
                if time == rise { machine.rise() }
                machine.roll(sinceHit: Double(step % 32) / 64)
                if let look, look != machine.look { times.append(time) }
                look = machine.look
            }
            return times
        }
        let rise = ((8 + before) * 64).rounded() / 64
        let times = changes(rise: rise)
        #expect(times == [rise])
        let alone = changes(rise: nil)
        #expect(alone.count == 1 && (2.9...3.1).contains(alone.first! - 8), "\(alone)")
    }

    /// The clock can find the beat after the bass has come back and hear the same Drop once more, some beats late. Its
    /// Section has the display already.
    @Test(arguments: [1, 5, 8, 16], [true, false])
    func theClockLeavesTheDisplayOfARiseAlone(sinceDrop: Double, hadRise: Bool) {
        var machine = Machine()
        machine.snapshot.level = 0.5
        machine.roll(kicksFor: 6)
        machine.rise()
        for step in 0..<Int(sinceDrop * 32) - 12 { machine.roll(sinceHit: Double(step % 32) / 64) }
        let look = machine.look
        (machine.moment.hasGrid, machine.moment.confidence, machine.moment.strength) = (true, 1, 1)
        (machine.moment.energy, machine.hadRise, machine.hasMap) = (0.9, hadRise, false)
        machine.drop = machine.moment.beats - sinceDrop
        machine.moment.section += 1
        machine.go(seconds: 4)
        #expect((machine.look == look) == hadRise)
    }

    /// As the Pulse comes, the studio light and the bulbs behind the needles get brighter. A Hit is worth a
    /// third of that for the one and a little over half for the others.
    @Test func thePulseIsInTheLight() {
        /// How far either goes up and down in the last two seconds, by where it is on average.
        func swing(_ next: (inout Machine, Int) -> Void) -> SIMD2<Float> {
            var machine = Machine()
            machine.snapshot.level = 0.8
            var seen: [SIMD2<Float>] = []
            for step in 0..<(64 * 10) {
                next(&machine, step)
                if step >= 64 * 8 { seen.append(SIMD2(machine.frame.key.w, machine.frame.needles.z)) }
            }
            let (least, most) = seen.reduce((seen[0], seen[0])) {
                (simd_min($0.0, $1), simd_max($0.1, $1))
            }
            return (most - least) / (seen.reduce(.zero, +) / Float(seen.count))
        }
        let known = swing { machine, _ in machine.go() }
        #expect(known.x > 0.35 && known.y > 0.6, "\(known)")
        let hits = swing { machine, step in machine.roll(sinceHit: Double(step % 32) / 64) } / known
        #expect((0.15...0.45).contains(hits.x) && (0.4...0.8).contains(hits.y), "\(hits)")
    }

    /// It takes the light a step farther on its way, too.
    @Test func thePulseMovesTheLight() {
        var machine = Machine()
        machine.go(seconds: 2.25)
        func way(_ seconds: Double) -> Float {
            let before = machine.frame.key
            machine.go(seconds: seconds)
            return simd_distance(machine.frame.key.lowHalf, before.lowHalf)
        }
        let without = way(0.2)
        machine.go(seconds: 0.03)
        #expect(way(0.2) > 2.5 * without)
    }

    /// In a Build it gets dark around the machine and never on it, and with the Drop the light is back at
    /// once.
    @Test func aBuildIsDarkAndTheDropIsNot() {
        var machine = Machine()
        machine.snapshot.level = 0.9
        machine.drop = 48
        while machine.moment.beats < 31.9 { machine.go() }
        let before = machine.frame
        while machine.moment.beats < 47.9 { machine.go() }
        #expect(machine.frame.desk.z < 0.35 * before.desk.z)
        #expect(machine.frame.key.w < 0.35 * before.key.w)
        #expect(
            machine.frame.needles.z > 0.68 * before.needles.z && machine.frame.needles.z < before.needles.z)
        // It comes closer in the meantime.
        #expect(machine.frame.eye.w < 0.98 * before.eye.w)
        // It is more than before for a bar, because what the display shows after a Drop can be less than in
        // the Build.
        while machine.moment.beats < 48.6 { machine.go() }
        #expect(machine.frame.desk.z > 1.25 * before.desk.z && machine.frame.key.w > 1.25 * before.key.w)
        while machine.moment.beats < 64 { machine.go() }
        #expect(abs(machine.frame.desk.z / before.desk.z - 1) < 0.05)
    }

    /// A quiet part is played in a darker room.
    @Test func theRoomFollowsTheLoudness() {
        let light = [Float(0.15), 0.4, 0.9].map { level in
            var machine = Machine()
            machine.snapshot.level = level
            machine.moment.energy = Double(level)
            machine.go(seconds: 6)
            return machine.frame.desk.z
        }
        #expect(light[0] < 0.62 && light[1] > light[0] + 0.05 && light[2] > 0.95, "\(light)")
    }

    /// The Director brings it on in any part of a song, and not all of them begin alike. The scrolling
    /// display has nothing to show then.
    @Test func itBeginsWithTheSectionOfTheSong() {
        for (section, layout) in [(0, MeterBridge.Layout.bars), (1, .mirrored), (3, .mirrored), (6, .bars)] {
            var machine = Machine()
            machine.moment.section = section
            machine.go()
            let first = machine.frame
            #expect(first.act.x == Float(layout.rawValue) && first.act.y == first.act.x && first.act.z == 1)
            #expect(first.hue.x == Float(section % 3) && first.hue.y == first.hue.x)
            // The camera and the knob are where they belong and don't have to go there first.
            #expect((first.eye.x > 0) == section.isMultiple(of: 2))
            #expect(abs(first.knobs.y - 0.62 * (Float(layout.rawValue) - 1)) < 0.05)
        }
    }

    /// The knob says what the display shows, and the camera goes to the other side with every Section.
    @Test func theKnobAndTheCameraGoAlong() {
        var machine = Machine()
        for section in 0..<4 {
            machine.moment.section = section
            machine.go(seconds: 6)
            #expect(abs(machine.frame.knobs.y - 0.62 * (machine.frame.act.x - 1)) < 0.01)
            #expect((section.isMultiple(of: 2) ? 1 : -1) * machine.frame.eye.x > 0.05)
        }
    }

    /// Somebody picks a layout while the display goes over to another: that waits until it has, or half of it
    /// would jump.
    @Test func oneChangeWaitsForTheOther() {
        var machine = Machine()
        machine.moment.energy = 0.8
        machine.go(seconds: 0.5)
        machine.moment.section = 1
        machine.go(seconds: 1.125)
        #expect(machine.frame.act.x == Float(MeterBridge.Layout.mirrored.rawValue))
        #expect((0.1..<0.7).contains(machine.frame.act.z))
        machine.options[BarsVisualizer.Opt.display] = 3
        machine.go(seconds: 0.125)
        #expect(machine.frame.act.x == Float(MeterBridge.Layout.mirrored.rawValue))
        machine.go(seconds: 2)
        #expect(
            machine.frame.act.x == Float(MeterBridge.Layout.scrolling.rawValue) && machine.frame.act.z == 1)
        #expect(machine.frame.act.y == Float(MeterBridge.Layout.mirrored.rawValue))
    }

    /// Bars and mirrored bars take turns, and a quiet part gets the display that scrolls. Two parts that
    /// follow each other never look alike. How much goes on in one is only known a moment after it has begun,
    /// so the display waits for two beats.
    @Test func aQuietPartShowsWhatHasJustBeen() {
        var machine = Machine()
        machine.moment.energy = 0.8
        machine.go(seconds: 0.5)
        #expect(machine.frame.act.x == Float(MeterBridge.Layout.bars.rawValue))
        let parts: [(energy: Double, layout: MeterBridge.Layout)] = [
            (0.8, .mirrored), (0.3, .scrolling), (0.9, .bars), (0.7, .mirrored), (0.4, .scrolling),
            (0.2, .bars),
            (0.5, .scrolling), (0.65, .mirrored),
        ]
        for part in parts {
            let before = machine.look
            machine.moment.section += 1
            machine.go(seconds: 0.5)
            machine.moment.energy = part.energy
            machine.go(seconds: 0.45)
            #expect(machine.look == before)
            machine.go(seconds: 0.125)
            #expect(machine.frame.act.x == Float(part.layout.rawValue) && machine.frame.act.z < 0.35)
            #expect(machine.look.y != before.y)
            machine.go(seconds: 1)
            #expect(machine.frame.act.z == 1)
        }
    }

    /// A song that has just begun has half of its Energy at the most until the drums are heard. That isn't a quiet part.
    @Test(arguments: [(0.45, false), (0.2, true)])
    func theStartOfASongIsNotQuiet(energy: Double, isQuiet: Bool) {
        var machine = Machine()
        machine.go(seconds: 10)
        (machine.moment.hasGrid, machine.moment.isListenedTo, machine.moment.strength) = (false, true, 0)
        (machine.moment.energy, machine.moment.section) = (energy, 1)
        machine.go(seconds: 4)
        #expect((machine.frame.act.x == Float(MeterBridge.Layout.scrolling.rawValue)) == isQuiet)
    }

    /// With a Drop the display cuts, because a cross-fade flashed. It never goes to the layout that scrolls,
    /// also not after a quiet Build. The Section that begins with the Drop comes a frame before or after it
    /// and is no second change.
    @Test(arguments: [-1, 0, 1])
    func aDropCutsTheDisplay(late: Int) {
        var machine = Machine()
        machine.moment.energy = 0.3
        machine.drop = 8
        for step in 1...(64 * 10) {
            // The Drop is in the 256th frame.
            if step == 256 + late { machine.moment.section += 1 }
            machine.go()
            let isAfter = step >= 256
            #expect(machine.look == (isAfter ? SIMD2(Float(MeterBridge.Layout.mirrored.rawValue), 1) : .zero))
            #expect(machine.frame.act.z == 1)
        }
    }

    /// On a first play a Drop is known a moment after its kick. The display is full of that by then, and a
    /// cut in the middle of it flashed. So it opens from the middle, beginning with the same frame, and is
    /// through before the next eighth. Whatever it was just about to do gives way to that.
    @Test(arguments: [nil, 5.6] as [Double?])
    func aDropThatNobodySawComingOpensTheDisplay(section: Double?) {
        var machine = Machine()
        (machine.moment.energy, machine.drop, machine.hasMap) = (0.8, 8, false)
        var seen: [SIMD2<Float>] = []
        while machine.moment.beats < 8.5 {
            if let section, machine.moment.beats < section, machine.moment.beats + 1.0 / 32 >= section {
                machine.moment.section += 1
            }
            let before = machine.look
            machine.go()
            if machine.moment.sinceDrop < 1 {
                seen.append(SIMD2(machine.frame.act.z, before == machine.look ? 0 : 1))
            }
        }
        #expect(seen[0].y == 1 && seen.dropFirst().allSatisfy { $0.y == 0 }, "\(seen)")
        #expect(seen[0].x > 0 && seen[0].x < 0.3 && seen.last!.x == 1)
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $1.x - $0.x < 0.3 && $1.x >= $0.x })
        #expect(machine.look.x != 2 && machine.frame.row.w == 1)
    }

    /// However many Sections there are between two of them.
    @Test(arguments: 0...4)
    func everyDropHasOtherColorsThanTheLast(sections: Int) {
        var machine = Machine()
        machine.moment.energy = 0.8
        machine.drop = 8
        while machine.moment.beats < 8.1 { machine.go() }
        let last = machine.look.y
        machine.go(seconds: 3)
        for _ in 0..<sections {
            machine.moment.section += 1
            machine.go(seconds: 3)
        }
        machine.drop = machine.moment.beats.rounded() + 4
        while machine.moment.sinceDrop > 0.5 { machine.go() }
        #expect(machine.look.y != last && machine.look.x != 2)
    }

    /// Whole songs with their maps, among them the Demo Track, which is the first thing that everybody sees.
    /// Every Drop has to cut to bars or mirrored bars in other colors than the last one had, and the quiet
    /// parts have to be found: the Build before the Drop has a layout of its own.
    @Test(arguments: ["demo"] + TestSong.all.map(\.name))
    func everyDropOfASongIsSeen(name: String) async throws {
        let (map, sound, rate, readings): (SongMap, [Float], Double, [StoredReading])
        if name == "demo" {
            let song = try DemoSong.shared.get()
            (sound, rate, readings) = (song.middle, song.rate, [])
            let file = try #require(DemoTrack.url)
            map = try #require(SongMapper().bundledMap(of: file))
        } else {
            let song = TestSong(name: name)
            (sound, rate) = try song.sound()
            (map, readings) = try (song.map(), song.readings())
        }
        let song = await SongRehearsal(sound, rate: rate, readings: readings, map: map, fps: 30)
        var machine = Machine()
        var (drops, scrolls, before) = ([SIMD2<Float>](), 0, SongMoment.farAway)
        for (index, moment) in song.moments.enumerated() {
            if index.isMultiple(of: 300) { await Task.yield() }
            let look = machine.look
            machine.show(moment, 1.0 / 30)
            if SongMoment.isDrop(Float(moment.sinceDrop), after: Float(before)) {
                #expect(machine.look != look && machine.frame.act.z == 1, "at \(Double(index + 1) / 30) s")
                drops.append(machine.look)
            }
            if machine.look.x == 2, look.x != 2 { scrolls += 1 }
            before = moment.sinceDrop
        }
        #expect(drops.count == map.drops.count && drops.count > 0 && scrolls > 0, "\(drops), \(scrolls)")
        #expect(drops.allSatisfy { $0.x != Float(MeterBridge.Layout.scrolling.rawValue) }, "\(drops)")
        for (one, next) in zip(drops, drops.dropFirst()) { #expect(one.y != next.y) }
    }

    @Test func theOptionsGetToTheShaders() {
        var machine = Machine()
        machine.go()
        #expect(machine.frame.matrix.lowHalf == SIMD2(40, 22) && machine.frame.matrix.z == 0)
        #expect(machine.frame.desk.y == 1 && machine.frame.knobs.z == 0)
        machine.options[BarsVisualizer.Opt.segments] = 0
        machine.options[BarsVisualizer.Opt.showDesk] = 0
        machine.options[BarsVisualizer.Opt.finish] = 2
        machine.go()
        #expect(machine.frame.matrix.z == 1 && machine.frame.matrix.y == Float(BarsVisualizer.mostRows))
        #expect(machine.frame.desk.y == 0 && machine.frame.knobs.z == 2)
    }

    @Test(arguments: 1...3)
    func theDisplayCanBeSetToOneLayout(choice: Int) {
        var machine = Machine()
        machine.options[BarsVisualizer.Opt.display] = Float(choice)
        for _ in 0..<4 {
            machine.go(seconds: 1)
            #expect(machine.frame.act.x == Float(choice - 1))
            machine.moment.section += 1
        }
    }

    // MARK: The camera

    /// All of the machine is in the picture, from either side and in the middle of a Build, or the row of
    /// lamps would run out of it.
    @Test(arguments: [0.6, 1, 1.45, 1.6, 2.33, 3.56] as [Float])
    func theWholeMachineIsInThePicture(aspect: Float) {
        for hasDesk in [true, false] {
            var machine = Machine()
            machine.resolution = SIMD2(1000 * aspect, 1000)
            machine.options[BarsVisualizer.Opt.showDesk] = hasDesk ? 1 : 0
            machine.drop = 60
            for beat in 1...100 {
                if beat.isMultiple(of: 25) { machine.moment.section += 1 }
                machine.go(seconds: 0.5)
                let frame = machine.frame
                for corner in [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(-1, 1), SIMD2(1, 1)] {
                    let place =
                        SIMD3(corner * SIMD2(frame.plate.z, frame.plate.w), 0)
                        - SIMD3(frame.eye.x, frame.eye.y, frame.eye.z)
                    func along(_ axis: SIMD4<Float>) -> Float {
                        simd_dot(place, SIMD3(axis.x, axis.y, axis.z))
                    }
                    let seen =
                        SIMD2(along(frame.right) * frame.right.w, along(frame.up) * frame.up.w)
                        / along(frame.ahead)
                    #expect(max(abs(seen.x), abs(seen.y)) < 1, "\(seen) at beat \(beat)")
                }
            }
        }
    }

    /// The desk shows the machine shorter than it is, so that more than the feet of the columns fits below
    /// it: two thirds of their height in every window with a machine of the usual shape.
    @Test(arguments: [1.45, 1.6, 1.78, 2.2] as [Float])
    func theDeskShowsTheColumns(aspect: Float) {
        var machine = Machine()
        machine.resolution = SIMD2(1000 * aspect, 1000)
        machine.go(seconds: 0.5)
        let frame = machine.frame
        #expect((1.5...2.4).contains(frame.desk.w), "\(frame.desk.w)")
        // The ray at the lower edge of the picture, down to where the front is.
        let ahead = SIMD3(frame.ahead.x, frame.ahead.y, frame.ahead.z)
        let lowest = ahead - SIMD3(frame.up.x, frame.up.y, frame.up.z) / frame.up.w
        let below = frame.desk.x - (frame.eye.y - lowest.y * frame.eye.z / lowest.z)
        let plate = Faceplate(aspect: aspect, hasDesk: true)
        // How high up the machine what is mirrored there is.
        let top = plate.plate.bottom + (below - Faceplate.feet) * frame.desk.w
        let share = (top - plate.field.bottom) / (2 * plate.field.half.y)
        #expect(share > 0.66, "\(share) of the columns at \(frame.desk.w)")
    }

    // MARK: What the shaders share with it

    /// The lamps of the bar go from left to right, and the row fills up from its ends, as
    /// `everyLightIsInTheList` has them.
    @Test func everyLampHasItsNumber() throws {
        var frame = MeterBridge.Frame()
        frame.lamps = SIMD4(0.1, 0.2, 0.3, 0.4)
        frame.row = SIMD4(0.5, 1, Float(MeterBridge.rowLamps), 0)
        let light = try SharedShader.answers(
            "float4(barsLamp(f, x))", (4..<8 + MeterBridge.rowLamps).map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Bars.metal", "BarsFrame", [frame])
        ).map(\.x)
        #expect(light[0..<4] == [0.1, 0.2, 0.3, 0.4])
        #expect(light[4...] == ArraySlice([Float](repeating: 1, count: 7) + [Float](repeating: 0, count: 7)))
    }

    @Test func theShaderHasTheSameNumbers() throws {
        #expect(MemoryLayout<MeterBridge.Frame>.stride == 16 * 16)
        #expect(MemoryLayout<BarsVisualizer.Solid>.stride == 32)
        #expect(MemoryLayout<Engraving.Label>.stride == 48)
        let answers = try SharedShader.answers(
            "x < 0.5 ? float4(kBarsTurn, kBarsPivot, kBarsNeedle, float(kBarsPeaks))"
                + " : float4(float(kBarsFirstRing[int(x)] - kBarsFirstRing[int(x) - 1] - 1), 0.0, 0.0, 0.0)",
            (0...7).map { (u: VizUniforms(), x: Float($0)) },
            in: SharedShader.File("Bars.metal", "float", [Float(0)]))
        #expect(
            answers[0]
                == SIMD4(Engraving.turn, Engraving.pivot, Engraving.needle, Float(BarsVisualizer.Opt.peaks)))
        #expect(
            answers[1...].map { Int($0.x) }
                == (0..<7).map { BarsVisualizer.Solid.Profile(rawValue: $0)!.parts })
    }
}
