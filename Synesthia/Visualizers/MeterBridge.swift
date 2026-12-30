import Accelerate
import Foundation
import simd

/// What the instruments of Bars show, where its light stands and from where one looks at it: the part that
/// has a memory. `Faceplate` says where all of it is, and Bars.metal draws it.
///
/// It takes the uniforms, the Snapshot and the Faceplate, so it goes by the clock that the first two were
/// made with.
struct MeterBridge {
    /// What the shaders get to know of it. Mirrored by `BarsFrame` in Bars.metal.
    nonisolated struct Frame: Equatable {
        /// The camera. In w: the size of a pixel at the front of the machine, its focal length for half the
        /// width and for half the height of the picture, and how far away it is sharp.
        var eye = SIMD4<Float>(0, 0, 2.6, 0.001)
        var right = SIMD4<Float>(1, 0, 0, 1)
        var up = SIMD4<Float>(0, 1, 0, 1)
        var ahead = SIMD4<Float>(0, 0, -1, 2.6)
        // Boxes of the Faceplate: the middle, and half of the width and the height.
        var plate = SIMD4<Float>()
        var display = SIMD4<Float>()
        var field = SIMD4<Float>()
        /// The left needle and the right one, from 0 to 1 at +3 VU, and the light behind them.
        var needles = SIMD3<Float>()
        /// The light of the four lamps of the bar.
        var lamps = SIMD4<Float>()
        /// How far the row has filled up, how bright it is, and how many lamps it has on either side. Then
        /// how bright the line of the peaks is that a Drop has put up.
        var row = SIMD4<Float>()
        /// Where the studio light stands, and how strong it is.
        var key = SIMD4<Float>(-1, 1, 2, 1)
        /// Columns and segments, and 1 where the columns are tubes. Then how many beats ago the newest row
        /// began, where the display scrolls.
        var matrix = SIMD4<Float>(40, 22, 0, 0)
        /// What the display shows (`Layout`), what it showed before, how far that has changed, and where in
        /// `frame.music.past` this moment is.
        var act = SIMD4<Float>(0, 0, 1, 0)
        /// The same for its colors, then how many beats a row has where it scrolls, and what is left of a
        /// Drop.
        var hue = SIMD4<Float>(0, 0, 0.5, 0)
        /// How far the two knobs are turned, in radians to the right, and the metal, in the order of
        /// `finishes`.
        var knobs = SIMD3<Float>()
        /// How high the desk is, whether there is one, how much of the other light in the room is left, and
        /// how many times shorter than it is the machine stands in the polish.
        var desk = SIMD4<Float>(0, 0, 0, 1)
    }

    /// What the scope draws in this frame.
    nonisolated struct Trace: Equatable {
        /// The points of the line from the newest to the oldest, left in x and right in y.
        var points: [SIMD2<Float16>] = []
        /// What they are multiplied by, how thick the line is, and how bright.
        var look = SIMD3<Float>()
        /// What is left of what it drew before.
        var keep: Float = 0
    }

    /// One column of the display. Mirrored by a `float4` in Bars.metal.
    nonisolated struct Column: Equatable {
        /// What it shows, where its peak hangs, and how loud it is at this moment. All of them 0 to 1.
        var value: Float = 0
        var peak: Float = 0
        fileprivate(set) var live: Float = 0
        /// How high its light is, which falls more slowly than the column does.
        fileprivate(set) var light: Float = 0
        /// For how long it still stays where it is.
        fileprivate var stay: Float = 0
        /// How fast the peak falls, and for how long it still hangs.
        fileprivate var speed: Float = 0
        fileprivate var hang: Float = 0

        var floats: SIMD4<Float> { SIMD4(value, peak, live, light) }
    }

    /// How the display shows the spectrum. The raw values are what the shaders know them by.
    nonisolated enum Layout: Int { case bars, mirrored, scrolling }
    /// What the picker of the Option offers, in the order of the values that are stored.
    nonisolated static let layouts = ["With the Song", "Bars", "Mirrored", "Scrolling"]
    nonisolated static let finishes = ["Black", "Silver", "Champagne"]
    /// How many sets of colors there are.
    private nonisolated static let colors = 3
    /// With less Energy than this a part is a quiet one. In the test songs breaks and Builds are below it and
    /// what has drums in it is above.
    private nonisolated static let quiet: Float = 0.58

    /// Decibels from the bottom of a column to its top, as the Analyzer maps them.
    nonisolated static let decibels: Float = 66
    /// A column goes up at once, or as good as. It stays there for longer than a sixteenth takes, and then it
    /// falls by so much of its height in a second, which is 79 decibels. Without that wait its top went out
    /// and on again between the hits of a roll, and that flashed.
    nonisolated static let fall: Float = 1.2
    nonisolated static let stay: Float = 0.15
    /// How fast the light of a column falls. If it fell with the column, every place on the way was lit twice
    /// for each hit: when the top went up past it, and when it came back down.
    private nonisolated static let dimming: Float = 0.4
    private nonisolated static let rise: Float = 0.008
    /// How long a peak hangs at a Peak Hold of 1, in seconds, and how it falls then.
    nonisolated static let hang: Float = 0.85
    private nonisolated static let gravity: Float = 1.6
    /// A needle takes 300 ms to 99% of where it goes and gets 1.3% too far, as IEC 60268-17 wants it.
    private nonisolated static let needle = (pace: Float(14.0), damping: Float(0.81))
    /// How strong a Pulse is that comes from a Hit alone, in the studio light and in the bulbs behind the
    /// needles.
    private nonisolated static let shareOfHits = (key: Float(0.3), bulbs: Float(0.6))
    /// How much more light there is in the room with a Drop.
    private nonisolated static let lift: Float = 0.6
    /// How many lamps the row has on either side of the lamps of the bar.
    nonisolated static let rowLamps = 14
    /// At most so many times shorter than it is the machine stands in the polish of the desk.
    private nonisolated static let shortest: Float = 2.4
    /// How far away the camera is. So far that nothing looks wide, and that a hand's breadth to the side is
    /// seen.
    nonisolated static let distance: Float = 2.6

    private(set) var columns: [Column] = []
    /// For how long the peaks are still up there because of a Drop.
    private var crown: Float = 0
    private var needles = [Spring(value: 0), Spring(value: 0)]
    /// What the Analyzer adds to the sound's loudness, in dB.
    private var gain: Float?
    /// What the scope multiplies the sound by, in dB.
    private var reach: Float?
    private var lamps = SIMD4<Float>(repeating: 0)
    private var fill: Float = 0
    private var rowLight: Float = 0

    private var section: Float?
    /// How many arrangements there have been. It begins with the Section of the song.
    private var act = 0
    /// What the song has chosen, whether the last one that doesn't scroll was mirrored, and the colors.
    private var chosen = Layout.bars
    private var isMirrored = false
    private var color = 0
    /// The colors of the last Drop. The next one gets others, however many Sections there are between them.
    private var colorOfDrop: Int?
    /// For how long there has been a new Section that the display hasn't gone along with yet.
    private var waiting: Float?
    /// Seconds since a Drop, also one that is only a Rise.
    private var sinceTurn = Float(SongMoment.farAway)
    private var layout: (now: Layout, before: Layout) = (.bars, .bars)
    private var set: (now: Int, before: Int) = (0, 0)
    private var change: Float = 1
    /// How many beats that takes, from the column in the middle to the last ones.
    private var opening: Float = 1
    /// Whether it was known in the last frame that a Drop was coming.
    private var isExpected = false
    private var sinceDrop = Float(SongMoment.farAway)
    private var drop: Float = 0

    /// Where the studio light is on its way from side to side, in radians, and the push that a Pulse gives
    /// it.
    private var swing = 0.9
    private var push: Float = 0
    private var dark: Float = 0
    private var pulse: (key: Float, bulbs: Float) = (0, 0)
    private var loud: Float = 0
    private var knobs = [Spring(value: 0), Spring(value: 0)]
    private var side = Spring(value: 1)
    private var sway = 0.0
    private var nod = Spring(value: 0)
    private var near = Spring(value: 0)
    private var hasBegun = false

    /// The bands that a column shows. If there are more columns than bands, some show the same one.
    nonisolated static func bands(of column: Int, count: Int) -> Range<Int> {
        let all = AudioSnapshot.bandCount
        let first = column * all / count
        return first..<max((column + 1) * all / count, first + 1)
    }

    /// Reduce Motion takes a quarter off the Sensitivity, so that a picture reacts less. Here every column
    /// would be too short, so this puts it back.
    static func exact(_ u: VizUniforms) -> VizUniforms {
        var exact = u
        if u.reduceMotion > 0.5 { exact.sensitivity /= 0.75 }
        return exact
    }

    /// How far a needle goes for a loudness in VU, from 0 to 1 at +3. A real one follows the voltage.
    nonisolated static func deflection(_ vu: Float) -> Float { min(pow(10, (vu - 3) / 20), 1.06) }

    /// Where a hertz is on the display, from 0 at the left to 1, or nil if no band has it.
    ///
    /// The 64 bands are equal steps from 30 Hz to 16 kHz as one hears them, but each has at least one value
    /// of the Analyzer's FFT to itself, and those are 23 Hz apart at 48 kHz. So up to 850 Hz every band is
    /// one of them, and the octaves get closer together to the left. This has to count like
    /// `AudioAnalyzer.rebuildBandEdges`.
    nonisolated static func place(ofHertz hertz: Double, rate: Double) -> Float? {
        // The FFT takes in so many samples.
        let (bins, count) = (2_048.0, AudioSnapshot.bandCount)
        // The value that is the nearest to it. One of them stands for as much below it as above.
        let at = hertz * bins / rate + 0.5
        var last = -1.0
        for band in 0...count {
            let edge = 30 * pow(min(16_000, rate * 0.45) / 30, Double(band) / Double(count))
            let first = max((edge * bins / rate).rounded(.up), last + 1)
            if at < first {
                let into = (at - last) / (first - last)
                return band == 0 ? nil : Float((Double(band - 1) + into) / Double(count))
            }
            last = first
        }
        return nil
    }

    /// The frame for these uniforms. `now` is that of `frame.music`, and `plate` is what the camera has to
    /// get into the picture.
    mutating func advance(
        _ u: VizUniforms, _ snapshot: AudioSnapshot, on plate: Faceplate, now: Float = 0
    ) -> Frame {
        let u = Self.exact(u)
        let dt = min(max(u.dt, 0), 0.1)
        let isCalm = u.reduceMotion > 0.5
        let (isDrop, isDropOfRise) = (u.isDrop(after: sinceDrop), u.isDropOfRise(after: sinceDrop))
        sinceDrop = u.sinceDrop
        // The bass that comes back, where nobody knows of a Drop. It gets all that a Drop gets here, because
        // that is what people have with system audio. It doesn't come out of the dark, so its light is less
        // of a change by itself.
        let isRise = u.riseHit > 0.5 && !isDrop
        let period = 60 / min(max(u.bpm, 30), 300)

        play(u, snapshot, dt, isDrop: isDrop || isRise, period: period)
        swingNeedles(u, snapshot, dt)
        count(u, dt, isDrop: isDrop || isRise, period: period)
        choose(u, dt, isDrop: isDrop, isRise: isRise, isDropOfRise: isDropOfRise, period: period)

        var frame = Frame()
        light(u, dt, into: &frame)
        look(u, dt, isDrop: isDrop || isRise, isCalm: isCalm, on: plate, into: &frame)

        (frame.plate, frame.display, frame.field) = (
            plate.plate.floats, plate.display.floats, plate.field.floats
        )
        frame.lamps = lamps
        frame.row = SIMD4(fill, rowLight, Float(Self.rowLamps), min(crown / 0.25, 1))
        let segments = Int(u[parameter: BarsVisualizer.Opt.segments].rounded())
        let isTube = segments < 2
        let rows = isTube ? BarsVisualizer.mostRows : segments
        let step = Self.step(rows: rows, speed: u.speed)
        // A row begins with a beat, or with half of one.
        let isCounted = u.clockConfidence >= VizUniforms.leastConfidence
        let began = (isCounted ? u.beatPhase : now).truncatingRemainder(dividingBy: step)
        frame.matrix = SIMD4(Float(columns.count), Float(rows), isTube ? 1 : 0, began)
        frame.act = SIMD4(Float(layout.now.rawValue), Float(layout.before.rawValue), change, now)
        frame.hue = SIMD4(Float(set.now), Float(set.before), step, drop)
        hasBegun = true
        return frame
    }

    // MARK: The display

    /// How many beats a row has where the display scrolls: a half, or a whole one at a low Speed. With a
    /// quarter at a high one all of it moved up eight times a second, and a small window flashed on 30% of
    /// itself. No more rows than `frame.music` remembers.
    nonisolated static func step(rows: Int, speed: Float) -> Float {
        var step: Float = speed < 0.7 ? 1 : 0.5
        while step * Float(rows) > Float(MusicTextures.reach) { step /= 2 }
        return step
    }

    private mutating func play(
        _ u: VizUniforms, _ snapshot: AudioSnapshot, _ dt: Float, isDrop: Bool, period: Float
    ) {
        let count = min(
            max(Int(u[parameter: BarsVisualizer.Opt.columns].rounded()), 1), AudioSnapshot.bandCount)
        if columns.count != count { columns = [Column](repeating: Column(), count: count) }
        let hold = max(u[parameter: BarsVisualizer.Opt.peaks], 0)
        let rise = 1 - exp(-dt / Self.rise)
        crown = isDrop && hold > 0 ? max(u.beatsPerBar * period, Self.hang * hold) : max(crown - dt, 0)
        for index in columns.indices {
            var column = columns[index]
            var loudest: Float = 0
            for band in Self.bands(of: index, count: count) { loudest = max(loudest, snapshot.bands[band]) }
            let value = HorizonFlight.heard(loudest, u)
            column.live = value
            if value >= column.value {
                column.value += (value - column.value) * rise
                column.stay = Self.stay
            } else {
                column.value = max(value, column.value - Self.fall * max(dt - column.stay, 0))
                column.stay = max(column.stay - dt, 0)
            }
            column.light = max(column.value, column.light - Self.dimming * dt)
            if isDrop, hold > 0 {
                // Up to the top, where it hangs for a bar. So fast that nobody sees it pass, for the same
                // reason as below.
                (column.hang, column.speed) = (crown, -40)
            }
            if column.speed < 0 {
                column.peak = min(column.peak - column.speed * dt, 1)
                if column.peak >= 1 { column.speed = 0 }
            } else if column.value >= column.peak {
                (column.peak, column.speed) = (column.value, 0)
                column.hang = max(column.hang - dt, Self.hang * hold)
            } else if column.hang > 0 {
                column.hang -= dt
            } else {
                column.speed += Self.gravity * dt
                column.peak = max(column.peak - column.speed * dt, column.value)
            }
            columns[index] = column
        }
    }

    // MARK: The needles

    /// The root of the mean square of the newest 21 ms of a channel, in decibels below full scale.
    private nonisolated static func loudness(_ stereo: [SIMD2<Float>], channel: Int, rate: Double) -> Float {
        let count = min(max(Int(rate * 0.0213), 64), stereo.count)
        guard count > 0 else { return AudioSnapshot.silence }
        var square: Float = 0
        stereo.withUnsafeBufferPointer { samples in
            samples.baseAddress!.withMemoryRebound(to: Float.self, capacity: 2 * samples.count) {
                vDSP_measqv($0 + 2 * (samples.count - count) + channel, 2, &square, vDSP_Length(count))
            }
        }
        return square.isFinite ? 10 * log10(max(square, 1e-12)) : AudioSnapshot.silence
    }

    private mutating func swingNeedles(_ u: VizUniforms, _ snapshot: AudioSnapshot, _ dt: Float) {
        // What Normalize Loudness has added is what is left of the level without the loudness. At either end
        // of the scale nobody can tell, so it stays what it was.
        if (0.03...0.97).contains(snapshot.level), snapshot.loudness > -70 {
            let now = snapshot.level * 60 - 60 - snapshot.loudness
            gain = gain.map { $0 + (now - $0) * (1 - exp(-dt / 0.3)) } ?? now
        }
        for channel in 0..<2 {
            // The Analyzer puts the loudest of a song at 8 dB below full scale. That is a little over 0 VU.
            let vu =
                Self.loudness(snapshot.stereo, channel: channel, rate: snapshot.stereoRate) + (gain ?? 0) + 9
            let target = snapshot.level < 0.01 ? 0 : HorizonFlight.heard(min(Self.deflection(vu), 1), u)
            needles[channel].go(to: target, pace: Self.needle.pace, damping: Self.needle.damping, dt: dt)
            // The pin at either end.
            if needles[channel].value < 0 || needles[channel].value > 1.04 {
                needles[channel].value = min(max(needles[channel].value, 0), 1.04)
                needles[channel].velocity *= -0.2
            }
        }
    }

    /// What the scope draws of the sound: both channels from 200 Hz to 6 kHz. Kick and bass are the loudest
    /// there is in nearly all music, and the same on both sides. With them the scope of any song was an
    /// upright line that nothing else could be seen in. And the hi-hats made a ball of hair out of everything
    /// that has a shape.
    nonisolated static func middle(of stereo: ArraySlice<SIMD2<Float>>, rate: Double) -> [SIMD2<Float>] {
        // Two Butterworth filters of the second order, after the "Cookbook formulae for audio EQ biquad
        // filter coefficients" by R. Bristow-Johnson. They know nothing of the frame before: 10 ms of sound
        // are enough for them.
        func filter(_ hertz: Double, isHighPass: Bool) -> [Float] {
            let turn = 2 * Double.pi * hertz / max(rate, 4 * hertz)
            let (c, a) = (cos(turn), sin(turn) / 2.0.squareRoot())
            let edge = (isHighPass ? 1 + c : 1 - c) / 2
            return [edge, isHighPass ? -2 * edge : 2 * edge, edge, -2 * c, 1 - a].map { Float($0 / (1 + a)) }
        }
        var sound = Array(stereo)
        guard sound.count > 2 else { return sound }
        for filter in [filter(200, isHighPass: true), filter(6_000, isHighPass: false)] {
            // vDSP begins with the third value and leaves the first two alone.
            var result = [SIMD2<Float>](repeating: .zero, count: sound.count)
            sound.withUnsafeBytes { from in
                result.withUnsafeMutableBytes { to in
                    let from = from.bindMemory(to: Float.self).baseAddress!
                    let to = to.bindMemory(to: Float.self).baseAddress!
                    for channel in 0..<2 {
                        vDSP_deq22(from + channel, 2, filter, to + channel, 2, vDSP_Length(sound.count - 2))
                    }
                }
            }
            sound = result
        }
        return sound
    }

    /// All that has come in since the last frame, so that the line has no gaps at 30 frames a second and gets
    /// no brighter at 120.
    mutating func trace(_ snapshot: AudioSnapshot, dt: Float) -> Trace {
        // Of a frame that comes later than that the oldest part is left out.
        let dt = min(max(dt, 0), 0.04)
        let rate = max(snapshot.stereoRate, 8_000)
        // The line is as fine at any rate, and all of its points go into the 4 KB that a shader gets without
        // a buffer.
        let every = max(Int((rate / 24_000).rounded(.up)), 1)
        let steps = min(
            Int((Double(dt) * rate / Double(every)).rounded(.up)), AudioSnapshot.stereoCount / every - 1)
        var trace = Trace(look: SIMD3(0, 0.0085, 0.30), keep: pow(0.0005, dt / 0.32))
        guard steps > 0 else { return trace }
        let settled = Int(0.010 * rate)
        let sound = Self.middle(of: snapshot.stereo.suffix(steps * every + 1 + settled), rate: rate)
        let points = stride(from: sound.count - 1, through: 0, by: -every).prefix(steps + 1).map { sound[$0] }
        let square = points.reduce(0) { $0 + simd_length_squared($1) } / Float(max(points.count, 1))
        // Sound can have anything in it. What isn't a number stays in the filter until the end of the frame.
        guard square.isFinite else { return trace }
        trace.points = points.map { SIMD2(Float16($0.x), Float16($0.y)) }
        // As large as the tube is, however little there is in the middle. It takes its time for that, so that
        // what is struck is larger than what goes on, and it leaves alone what nobody can hear.
        if square > 1e-7 {
            let now = min(20 * log10(0.65) - 10 * log10(square), 40)
            let last = reach ?? now
            reach = last + (now - last) * (1 - exp(-dt / (now < last ? 0.5 : 2.5)))
        }
        trace.look.x = pow(10, (reach ?? 0) / 20)
        return trace
    }

    // MARK: The lamps

    private mutating func count(_ u: VizUniforms, _ dt: Float, isDrop: Bool, period: Float) {
        // The first lamp says where a bar begins. In a longer one the other three go on taking turns.
        let number = Int(u.beatInBar)
        let beat = number < 4 ? number : 1 + (number - 1) % 3
        let strength = min(1, 1.6 * u.beatStrength)
        for index in 0..<4 {
            let target = index == beat ? strength * (0.55 + 0.45 * exp(-5 * u.beatPhase * period)) : 0
            lamps[index] += (target - lamps[index]) * (1 - exp(-dt / (target > lamps[index] ? 0.008 : 0.09)))
        }
        // A map says how far a Build has come. On a First Play it is a guess that stays under 0.6, so the row
        // fills up nearly as far with that, and what is left of it belongs to the Drop.
        let build = min(max(u.build, 0), 1)
        let target = u.toDrop < VizUniforms.farAway ? build : 1 - pow(1 - build, 2.2)
        if isDrop {
            (fill, rowLight) = (1, 1)
        } else if target > fill {
            fill += (target - fill) * (1 - exp(-dt / 0.12))
        } else {
            fill = max(target, fill - dt / (2.5 * period))
        }
        rowLight += ((fill > 0.004 ? 1 : 0) - rowLight) * (1 - exp(-dt / 0.2))
    }

    // MARK: What the song does

    /// What the display shows in this part of the song.
    ///
    /// Bars and mirrored bars take turns. A quiet part gets the display that scrolls, because there is little
    /// to see in the bars then and something in what has just been. A Drop never does: there the past is the
    /// quiet part before it, and all that had just come back was a single row at the bottom.
    private mutating func choose(
        _ u: VizUniforms, _ dt: Float, isDrop: Bool, isRise: Bool, isDropOfRise: Bool, period: Float
    ) {
        // The Director brings it on in any part of a song, and not all of them should begin alike.
        if !hasBegun {
            act = max(Int(u.section), 0)
            isMirrored = !act.isMultiple(of: 2)
            chosen = isMirrored ? .mirrored : .bars
            color = act % Self.colors
        }
        func goOn(isQuiet: Bool) {
            act += 1
            color = (color + 1) % Self.colors
            if isQuiet, chosen != .scrolling {
                chosen = .scrolling
            } else {
                isMirrored.toggle()
                chosen = isMirrored ? .mirrored : .bars
            }
        }
        let isCounted = u.clockConfidence >= VizUniforms.leastConfidence
        // Every Drop begins a Section, a frame before it or after it. By the Hits one is only half a minute,
        // and begins with a kick as the Drop does. Both of them are one change. So are a Rise and the Section of its
        // Drop, when the clock hears that late.
        sinceTurn += dt
        if let section, u.section != section, sinceTurn > (isCounted ? 2 : 8),
            !(isDropOfRise && u.isSinceRise(sinceTurn))
        {
            waiting = 0
        }
        section = u.section
        if isDrop || isRise {
            goOn(isQuiet: false)
            if color == colorOfDrop { color = (color + 1) % Self.colors }
            (colorOfDrop, waiting, sinceTurn) = (color, nil, 0)
        } else if let waited = waiting {
            // In its first moment the Energy is still that of the part before it.
            let isTime = waited + dt >= (isCounted ? 2 * period : 3)
            waiting = isTime ? nil : waited + dt
            // While somebody listens and hasn't heard any drums yet, a loud song has a half of that.
            let isEarly = u.listens > 0.5 && !isCounted
            if isTime { goOn(isQuiet: u.energy < (isEarly ? 0.5 : 1) * Self.quiet) }
        }
        let picked = Int(u[parameter: BarsVisualizer.Opt.display].rounded())
        let wanted = Layout(rawValue: picked - 1) ?? chosen
        drop = isDrop || isRise ? 1 : drop * exp(-dt / (0.45 * u.beatsPerBar * period))
        // With a Drop it is a cut. While one layout faded into the other, the short columns of the hi-hats
        // went out and on again as everything else came in, and that flashed. Without a Song Map a Drop is
        // only known when its kick is already on the display, and so is a Rise. A cut in the middle of that
        // is another flash, so with those two the shutter opens, and fast.
        let isTurn = isDrop || isRise
        if !hasBegun || isDrop && isExpected {
            (layout, set, change) = ((wanted, wanted), (color, color), 1)
        } else if wanted != layout.now || color != set.now, isTurn || change >= 1 {
            // Any other wish waits until the last one is through, or half of the display would jump.
            (layout, set, change) = ((wanted, layout.now), (color, set.now), 0)
            opening = isTurn ? 0.25 : 0.75
        }
        isExpected = u.toDrop < VizUniforms.farAway
        change = min(change + dt / (opening * period), 1)
    }

    private mutating func light(_ u: VizUniforms, _ dt: Float, into frame: inout Frame) {
        // It stands to one side and wanders to the other and back, by itself and a step farther with every
        // Pulse.
        if u.beatHit > 0.5 { push += 0.34 * u.beat }
        let step = push * (1 - exp(-dt / 0.07))
        push -= step
        swing += Double(step) + Double(dt * u.speed) * 0.16
        swing.formTruncatingRemainder(dividingBy: 2 * .pi)
        // In a Build it gets dark in the room, and what the machine shows stays.
        let build = min(max(u.build, 0), 1)
        let target = min(1.6 * build, 1)
        dark += (target - dark) * (1 - exp(-dt / (target > dark ? 0.8 : 0.12)))
        // As the Pulse comes and goes, without the jump. Where the Hits lead it is a drum and not always the
        // beat, so it gets less of the light.
        let isCounted = u.clockConfidence >= VizUniforms.leastConfidence
        func follow(_ value: inout Float, _ share: Float) {
            let beat = u.beat * (isCounted ? 1 : share)
            value += (beat - value) * (1 - exp(-dt / (beat > value ? 0.012 : 0.06)))
        }
        follow(&pulse.key, Self.shareOfHits.key)
        follow(&pulse.bulbs, Self.shareOfHits.bulbs)
        // A quiet part is played in a darker room. When the bass comes back, so does the light, and not a
        // second later.
        let now = max(u.energy, 0.8 * u.level)
        loud += (now - loud) * (1 - exp(-dt / (now > loud && drop > 0.4 ? 0.2 : 1.5)))
        // As if it had been on for a while, because it may come in anywhere.
        if !hasBegun { (loud, dark, near.value) = (now, target, target) }
        let turned = -2.2 + 3.6 * loud, chosen = 0.62 * (Float(layout.now.rawValue) - 1)
        if !hasBegun { (knobs[0].value, knobs[1].value) = (turned, chosen) }
        let share = min(max((loud - 0.15) / 0.55, 0), 1)
        // A Drop lights up all of the room, and that takes a bar to go.
        let left = (1 - 0.72 * dark) * (0.5 + 0.5 * share) * (1 + Self.lift * drop)
        frame.key = SIMD4(
            -0.25 + 1.25 * Float(sin(swing)), 1.25, 1.9 + 0.25 * Float(cos(swing)),
            left * (0.84 + 0.6 * pulse.key))
        frame.needles = SIMD3(
            needles[0].value, needles[1].value, (1 - 0.27 * dark) * (0.50 + 0.80 * pulse.bulbs))
        knobs[0].go(to: turned, pace: 2.2, damping: 0.9, dt: dt)
        knobs[1].go(to: chosen, pace: 13, damping: 0.62, dt: dt)
        frame.knobs = SIMD3(
            knobs[0].value, knobs[1].value, u[parameter: BarsVisualizer.Opt.finish].rounded())
        frame.desk.z = left
    }

    // MARK: The camera

    private mutating func look(
        _ u: VizUniforms, _ dt: Float, isDrop: Bool, isCalm: Bool, on plate: Faceplate,
        into frame: inout Frame
    ) {
        let slow = Double(dt) * Double(u.speed) * (isCalm ? 0.4 : 1)
        sway = (sway + slow).truncatingRemainder(dividingBy: 1000 * .pi)
        side.go(to: act.isMultiple(of: 2) ? 1 : -1, pace: isCalm ? 0.5 : 0.85, dt: dt)
        if !hasBegun { side.value = act.isMultiple(of: 2) ? 1 : -1 }
        if u.beatHit > 0.5 { nod.velocity += 0.22 * u.beat }
        if isDrop { nod.velocity += isCalm ? 0.1 : 0.5 }
        nod.go(to: 0, pace: 17, damping: 0.55, dt: dt)
        near.go(to: dark, pace: isDrop || dark < near.value ? 5 : 1.6, damping: 0.8, dt: dt)

        // The farther the ends of the machine are from its middle, the less far to the side one may stand, or
        // they are out of focus.
        let most = asin(min(0.17 / plate.plate.half.x, 0.26))
        let yaw = most * (side.value + 0.34 * Float(sin(0.23 * sway))) / 1.34
        let pitch = 0.115 + 0.022 * Float(sin(0.17 * sway + 1))
        let hasDesk = u[parameter: BarsVisualizer.Opt.showDesk] > 0.5
        let distance = Self.distance
        let ahead = -SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let aspect = max(u.resolution.x, 1) / max(u.resolution.y, 1)
        let middle = SIMD3<Float>(
            0.012 * Float(sin(0.31 * sway)), (hasDesk ? -0.045 : 0) - 0.03 * near.value, 0)
        let eye = middle - distance * ahead
        let right = simd_normalize(simd_cross(ahead, SIMD3(0, 1, 0)))
        let up = simd_cross(right, ahead)

        // All of the machine has to be in the picture, the near end too: how high the picture has to be at
        // least, for each of its corners.
        var least: Float = 0
        for corner in [SIMD2<Float>(-1, -1), SIMD2(1, -1), SIMD2(-1, 1), SIMD2(1, 1)] {
            let way = SIMD3(plate.plate.middle + corner * plate.plate.half, 0) - eye
            let seen = max(abs(simd_dot(way, right)) / aspect, abs(simd_dot(way, up)))
            least = max(least, 2 * distance * seen / simd_dot(way, ahead))
        }
        let rest = max(1.025 * least, 1)
        let span = max(max(rest * (1 - 0.055 * near.value), 1.02 * least) * (1 - nod.value), 1.002 * least)
        let lens = 2 * distance / span
        frame.eye = SIMD4(eye, span / max(u.resolution.y, 1))
        frame.right = SIMD4(right, lens / aspect)
        frame.up = SIMD4(up, lens)
        frame.ahead = SIMD4(ahead, distance)
        let desk = plate.plate.bottom - Faceplate.feet
        // The polish shows the machine upside down, and a wide window ends where only the feet of the columns
        // are in it. Those are always lit, so all that was there was a bar of light. It stands there shorter
        // than it is, so that one sees the tops as well. How far below the desk's edge the picture ends,
        // where the front of the machine is:
        let lowest = ahead - up / lens
        let below = desk - (eye.y - lowest.y * eye.z / lowest.z)
        let seen = max(below - Faceplate.feet, 0.01)
        frame.desk = SIMD4(
            desk, hasDesk ? 1 : 0, frame.desk.z,
            min(max((plate.field.top - plate.plate.bottom) / seen, 1), Self.shortest))
    }
}
