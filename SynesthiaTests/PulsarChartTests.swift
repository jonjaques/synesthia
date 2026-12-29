import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the paper that Pulsar's lines are drawn on: which moment of the music every line shows, and how it
/// moves on. And for the structs that it hands to the shaders.
@MainActor
@Suite(.takesTurns)
struct PulsarChartTests {

    /// A chart as the app has it: frame by frame, with the uniforms that `FrameComposer` makes and the beats that
    /// `MusicTextures` counts.
    private struct Recorder {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var speed = 1.0
        var isCalm = false
        /// By the `id` of the option. The others have their default.
        var options: [String: Double] = [:]
        var sensitivity = 1.0
        var level: Float = 0.5
        var (bass, treble) = (Float(0.5), Float(0.3))
        var resolution = SIMD2<Float>(1920, 1200)
        /// The beat with a Drop on it that a Song Map knows of.
        var drop: Double?

        private(set) var u = VizUniforms()
        private(set) var frame = PulsarChart.Frame()
        private(set) var lines: [PulsarChart.Line] = []
        /// `MusicTextures.beats`, and where in its texture this moment is.
        private(set) var beats = 0.0
        var now: Float = 0.37
        private var (chart, composer) = (PulsarChart(), FrameComposer())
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
                moment.build = left > 0 ? max(1 - left / 16, 0) : 0
            }
            beats += min(dt / moment.period, 1)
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
            beats += dt / moment.period
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            var snapshot = AudioSnapshot()
            (snapshot.level, snapshot.bass, snapshot.treble) = (level, bass, treble)
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: PulsarVisualizer.descriptor)
            (tuning.speed, tuning.sensitivity) = (speed, sensitivity)
            tuning.options.merge(options) { $1 }
            u = composer.uniforms(
                tuning: tuning, descriptor: PulsarVisualizer.descriptor, resolution: resolution, sinceBuild: 1
            )
            (frame, lines) = chart.advance(u, beats: beats, now: now)
        }

        /// How many bars it still knows.
        var bars: Int? {
            (Mirror(reflecting: chart).children.first { $0.label == "firsts" }?.value as? [Any])?.count
        }

        /// The line on which a moment is, counted from the front, with its fraction. `beat` is one of `beats`.
        func line(of beat: Double) -> Double? {
            let ago = beats - beat
            guard let behind = lines.firstIndex(where: { Double($0.ago) >= ago }) else { return nil }
            guard behind > 0 else { return 0 }
            let (near, far) = (Double(lines[behind - 1].ago), Double(lines[behind].ago))
            return Double(behind - 1) + (ago - near) / max(far - near, 1e-9)
        }
    }

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes are
    /// checked on the other side, by a `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        #expect(MemoryLayout<PulsarChart.Frame>.stride == 160)
        #expect(MemoryLayout<PulsarChart.Line>.stride == 44)
        try check(PulsarChart.Frame(), "PulsarFrame")
        try check(PulsarChart.Line(), "PulsarLine")
    }

    private func check<Value: BitwiseCopyable>(_ empty: Value, _ type: String) throws {
        var value = empty
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { index, field in
            let isPair = field.1 is SIMD2<Float16>
            return "x == \(index) ? float4(\(isPair ? "float2(f.\(field.0)), 0.0, 0.0" : "f.\(field.0)")) : "
        }.joined()
        let answers = try SharedShader.answers(
            named + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Pulsar.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let pair = (value as? SIMD2<Float16>).map { SIMD4(Float($0.x), Float($0.y), 0, 0) }
            let expected = try pair ?? value as? SIMD4<Float> ?? SIMD4(repeating: #require(value as? Float))
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    /// `setBytes` takes 4 KB and no more.
    @Test func theLinesFitIntoOneCall() {
        #expect(PulsarChart.mostLines * MemoryLayout<PulsarChart.Line>.stride <= 4096)
        for wanted in stride(from: Float(1), through: 200, by: 7) {
            for height: Float in [100, 480, 1200, 2880, 4320] {
                let count = PulsarChart.lines(wanted: wanted, height: height)
                #expect(count >= 18 && Int(count.rounded(.up)) <= PulsarChart.mostLines)
            }
        }
    }

    /// Where there are fewer pixels there are fewer lines, so that they don't become one gray area.
    @Test func aSmallWindowHasFewerLines() {
        #expect(PulsarChart.lines(wanted: 72, height: 1200) == 72)
        #expect(PulsarChart.lines(wanted: 72, height: 480) < 40)
        #expect(PulsarChart.lines(wanted: 30, height: 480) == 30)
    }

    /// What the frame loop and the options say gets as far as the shaders.
    @Test func itHandsOnWhatItIsTold() {
        var recorder = Recorder()
        recorder.options = ["lines": 41, "height": 0.8]
        for now in [0.25, 0.71] as [Float] {
            recorder.now = now
            recorder.go()
            #expect(recorder.frame.now == now)
        }
        #expect(recorder.frame.lines == 41 && recorder.lines.count == 41)
        #expect(recorder.frame.tall == 0.8)
    }

    // MARK: - The paper

    /// More lines show the same beats finer, and not more of them. A beat always takes whole lines, and no line asks for
    /// music that `MusicTextures` has forgotten.
    @Test func thePictureShowsAsManyBeatsWithAnyNumberOfLines() {
        for lines in stride(from: Float(18), through: 90, by: 0.5) {
            let pace = PulsarChart.pace(speed: 1, lines: lines)
            #expect((13...27).contains(Double(lines) / pace), "\(lines) lines")
            for speed in [0.2, 0.7, 1, 1.6, 3] {
                let pace = PulsarChart.pace(speed: speed, lines: lines)
                #expect(pace == pace.rounded() && pace >= 1 && Double(lines) / pace <= 31)
            }
        }
        #expect(PulsarChart.pace(speed: 1, lines: 72) == 4)
        #expect(PulsarChart.pace(speed: 1, lines: 36) == 2)
    }

    /// Every line shows an older moment than the one before it, and no moment is left out between them.
    @Test func everyLineIsOlderThanTheOneInFront() {
        var recorder = Recorder()
        for _ in 0..<(40 * 32) {
            recorder.go()
            for (line, behind) in zip(recorder.lines, recorder.lines.dropFirst()) {
                #expect(line.span >= 0 && abs(line.ago + line.span - behind.ago) < 1e-3)
            }
            #expect(recorder.lines[0].ago == 0)
        }
        // The music on it is from the last eighteen beats.
        #expect(abs(recorder.lines.last!.ago - 71 / 4) < 0.3)
    }

    /// A third of a beat after it came, every beat lies between the same two lines as it will when the next one comes. So
    /// it is the same ridges that one sees meanwhile, and not a flicker of what is between them.
    @Test func theBeatsRestBetweenTheSameLines() {
        var recorder = Recorder()
        for _ in 0..<(60 * 32) {
            recorder.go()
            guard recorder.moment.beats > 24, recorder.moment.beatPhase > 0.3 else { continue }
            for back in 0...12 {
                let (line, ago) = (recorder.lines[4 * back + 3], Double(back) + recorder.moment.beatPhase)
                #expect(Double(line.ago) <= ago && Double(line.ago + line.span) > ago, "\(back) beats ago")
            }
        }
    }

    /// It never runs back and never stops, whatever the strength of the beats.
    @Test(arguments: [0, 0.4, 1])
    func itOnlyGoesForward(strength: Double) throws {
        var recorder = Recorder()
        recorder.moment.strength = strength
        for _ in 0..<(8 * 32) { recorder.go() }
        let mark = recorder.beats
        var before = 0.0
        for _ in 0..<(12 * 32) {
            recorder.go()
            let line = try #require(recorder.line(of: mark))
            #expect(line > before)
            before = line
        }
        #expect(abs(before - 48) < 1)
        // Every beat pulls it on, and without one it goes evenly.
        let half = PulsarChart.way(phase: 0.3, strength: strength)
        #expect(strength == 0 ? half == 0.3 : half > 0.5)
        #expect(PulsarChart.way(phase: 0, strength: strength) == 0)
        #expect(PulsarChart.way(phase: 1, strength: strength) == 1)
    }

    /// Where only the Hits lead, the Count waits for the next one for up to a second. The paper has to go on in every
    /// frame, at about the pace of the song.
    @Test(arguments: [0.5, 1, 1.5], [false, true])
    func thePaperGoesOnWhileTheCountWaits(every distance: Double, isCalm: Bool) throws {
        var recorder = Recorder()
        recorder.isCalm = isCalm
        for step in 0..<(8 * 64) {
            recorder.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: distance))
        }
        let (start, pace) = (recorder.beats, isCalm ? 3.0 : 4)
        var (before, waits) = (0.0, 0)
        for step in (8 * 64)..<(14 * 64) {
            let count = recorder.moment.beats
            recorder.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: distance))
            waits += recorder.moment.beats == count ? 1 : 0
            let line = try #require(recorder.line(of: start))
            #expect(line > before, "at \(Double(step) / 64) s")
            before = line
        }
        #expect(distance == 0.5 || waits > 30)
        #expect(abs(before / (recorder.beats - start) - pace) < 0.5, "\(before)")
    }

    /// Every Hit pulls the paper on, which is how it shows them. With Reduce Motion none does.
    @Test(arguments: [false, true])
    func aHitPullsThePaper(isCalm: Bool) throws {
        var recorder = Recorder()
        recorder.isCalm = isCalm
        var (after, later) = ([] as [Double], [] as [Double])
        var mark = 0.0
        for step in 0..<(10 * 64) {
            if step % 64 == 0 { mark = recorder.beats }
            let before = recorder.line(of: mark) ?? 0
            recorder.roll(sinceHit: Double(step % 64) / 64)
            guard step > 5 * 64 else { continue }
            if step % 64 == 5 { after.append(try #require(recorder.line(of: mark)) - before) }
            if step % 64 == 36 { later.append(try #require(recorder.line(of: mark)) - before) }
        }
        for (after, later) in zip(after, later) {
            #expect(isCalm ? abs(after / later - 1) < 0.1 : after > 1.5 * later, "\(after) and \(later)")
        }
        #expect(after.count > 3)
    }

    /// The clock finds the beat in the middle of a song and loses it again. What is on the paper stays on it, and a few
    /// seconds later the beats are on the lines again.
    @Test(arguments: [0.3, 1, 2.2])
    func theClockComesAndGoes(speed: Double) throws {
        var recorder = Recorder()
        recorder.speed = speed
        for turn in 0..<3 {
            var mark = (beats: recorder.beats, line: 0.0)
            func follow(_ recorder: Recorder) {
                // Until it is out at the back.
                guard let line = recorder.line(of: mark.beats) else {
                    mark = (recorder.beats, 0)
                    return
                }
                #expect(line >= mark.line - 1e-3 && line - mark.line < 3, "\(line) after \(mark.line)")
                mark.line = line
            }
            for step in 0..<Int(5.3 * 64) {
                recorder.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.47))
                follow(recorder)
            }
            // From somewhere in a beat on.
            var known = Recorder().moment
            (known.beats, known.period, known.pulses) = (100.37 + Double(turn), 0.5, recorder.moment.pulses)
            recorder.moment = known
            for step in 0..<(16 * 32) {
                recorder.go()
                follow(recorder)
                guard step > 8 * 32, recorder.moment.beatPhase > 0.95 else { continue }
                let line = try #require(recorder.line(of: recorder.beats - recorder.moment.beatPhase - 1))
                let pace = PulsarChart.pace(speed: speed, lines: 72)
                let next = try #require(recorder.line(of: recorder.beats - recorder.moment.beatPhase - 2))
                #expect(abs(next - line - pace) < 0.3, "Speed \(speed)")
            }
        }
    }

    /// The window was hidden for two minutes, and the Count went on. The paper is where it was.
    @Test func aHiddenWindowLeavesThePaperAlone() throws {
        var recorder = Recorder()
        for _ in 0..<(20 * 32) { recorder.go() }
        let before = recorder.lines
        recorder.moment.beats += 240
        recorder.go()
        for (line, old) in zip(recorder.lines, before) {
            #expect(abs(line.ago - old.ago) < 0.5)
        }
    }

    /// A Float can't tell the frames of a beat apart after a day.
    @Test func itIsAsSmoothAfterADay() {
        var (fresh, late) = (Recorder(), Recorder())
        late.moment.beats = 200_000
        for _ in 0..<1_500 {
            fresh.go()
            late.go()
            for (line, other) in zip(fresh.lines, late.lines) { #expect(abs(line.ago - other.ago) < 1e-3) }
        }
        for _ in 0..<1_500 {
            late.go(0.5)
            #expect(late.lines.allSatisfy { (0...Float(PulsarChart.circle)).contains($0.row) })
        }
        // It forgets the bars that nobody sees any more.
        #expect(late.beats > 1_500 && (1...30).contains(late.bars ?? 0))
    }

    /// How strong a beat is can change while it lasts, on a Drop that is heard a moment late for example. The paper would
    /// be somewhere else then, and stand still until the rest has caught up.
    @Test func aBeatKeepsItsStrength() throws {
        var recorder = Recorder()
        for _ in 0..<(8 * 32) { recorder.go() }
        let mark = recorder.beats
        var before = 0.0
        for _ in 0..<(12 * 32) {
            recorder.go()
            recorder.moment.strength = recorder.moment.beatPhase > 0.3 ? 0.15 : 1
            let line = try #require(recorder.line(of: mark))
            #expect(line > before, "at \(recorder.moment.beatPhase) of a beat")
            before = line
        }
    }

    /// Without any music there is no hurry.
    @Test func inSilenceThePaperIsSlower() throws {
        func lines(level: Float) throws -> Double {
            var recorder = Recorder()
            recorder.level = level
            for _ in 0..<(4 * 64) { recorder.roll(sinceHit: 100) }
            let mark = recorder.beats
            for _ in 0..<(4 * 64) { recorder.roll(sinceHit: 100) }
            return try #require(recorder.line(of: mark))
        }
        let (music, silence) = (try lines(level: 0.5), try lines(level: 0))
        #expect(abs(music - 32) < 1 && (0.3...0.5).contains(silence / music), "\(music) and \(silence)")
    }

    /// Making the window lower takes the last lines away one after the other.
    @Test func theNumberOfLinesGlides() {
        var recorder = Recorder()
        for _ in 0..<64 { recorder.go() }
        #expect(recorder.frame.lines == 72)
        for height in [600, 1200] as [Float] {
            recorder.resolution.y = height
            for _ in 0..<(4 * 64) {
                let before = recorder.frame.lines
                recorder.go()
                #expect(abs(recorder.frame.lines - before) < 2)
                #expect(recorder.lines.count == Int(recorder.frame.lines.rounded(.up)))
            }
            #expect(recorder.frame.lines == PulsarChart.lines(wanted: 72, height: height))
        }
    }

    // MARK: - What is on it

    /// Whoever picks it in the middle of a song sees the bars of what has been, or it would have no color until the
    /// next one. Where nobody knows the bars it has some color anyway, and in silence none.
    @Test(arguments: [3, 4])
    func theFirstFrameHasColors(perBar: Int) {
        var recorder = Recorder(perBar: perBar)
        recorder.moment.beats = 101.4
        recorder.go()
        for line in recorder.lines where line.accent > 0.5 {
            let beat = recorder.moment.beats - Double(line.ago)
            #expect(Int(beat.rounded(.down)) % perBar == 0, "\(beat)")
        }
        #expect(recorder.lines.count { $0.accent > 0.5 } >= 16 / perBar)
        for (level, isColorful) in [(Float(0.5), true), (0, false)] {
            var recorder = Recorder()
            recorder.level = level
            recorder.roll(sinceHit: 100)
            #expect(recorder.lines.contains { $0.accent > 0.5 } == isColorful)
        }
    }

    /// Every Section has another arrangement of the spectrum and another accent. What is on the paper stays as it was, and
    /// no line ever has a mixture of two accents.
    @Test(arguments: [0, 0.4])
    func everySectionHasItsOwn(late: Double) {
        var recorder = Recorder()
        func section(at beat: Double) -> Int { Int((beat / 8).rounded(.down)) }
        for _ in 0..<(56 * 32) {
            // It is known as late as that.
            recorder.moment.section = max(section(at: recorder.moment.beats + 1.0 / 32 - late), 0)
            recorder.go()
            guard recorder.moment.beatPhase > 0.6 else { continue }
            for line in recorder.lines {
                let beat = recorder.moment.beats - Double(line.ago)
                guard beat > 0.6, abs(beat / 4 - (beat / 4).rounded()) > 0.02 else { continue }
                #expect(line.color == Float(section(at: beat) % 3), "\(beat)")
                // It turns within a beat or so.
                guard (2.5 + late..<7.7).contains(beat - 8 * Double(section(at: beat))) else { continue }
                let forms = [1 - line.forms.x - line.forms.y, line.forms.x, line.forms.y]
                #expect(forms[section(at: beat) % 3] > 0.95, "\(beat)")
            }
        }
    }

    /// Where only the Hits lead, every fourth one begins a bar. If they are few it is the next one after a bar's
    /// time, or nothing in the picture would have a color.
    @Test(arguments: [(0.5, 4), (0.75, 4), (1.25, 2)])
    func everyFourthHitIsInColor(distance: Double, hits: Int) {
        var recorder = Recorder()
        var (starts, before) = ([] as [Double], Float(1))
        for step in 0..<(50 * 64) {
            let time = Double(step) / 64
            recorder.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            let accent = recorder.lines[0].accent
            if accent > 0.5, before <= 0.5, time > 12 { starts.append(time) }
            before = accent
        }
        #expect(starts.count >= 5)
        for (start, next) in zip(starts, starts.dropFirst()) {
            #expect(abs(next - start - Double(hits) * distance) < 0.1, "\(starts)")
        }
    }

    /// The second Drop of the house is as loud as it gets, and these are the Hits that the Analyzer finds from there
    /// on. The front is in color all the same.
    @Test func theLoudestPartHasColorByHits() {
        let hits = [
            35.7, 36.07, 36.42, 36.77, 37.12, 37.47, 37.82, 38.18, 38.88, 39.35, 39.82, 44.5, 44.97, 49.65,
            56.7,
        ]
        var recorder = Recorder()
        var (time, without, worst) = (30.0, 0.0, 0.0)
        while time < 60 {
            time += 1.0 / 64
            recorder.roll(sinceHit: time - (hits.last { $0 <= time } ?? 0))
            without = recorder.lines.prefix(24).contains { $0.accent > 0.5 } ? 0 : without + 1.0 / 64
            worst = max(worst, without)
        }
        #expect(worst < 0.3, "\(worst) s without any")
    }

    /// One bar is one stripe of color, on as many lines as it takes to see it among the gray ones, and never on more
    /// than five, however many there are to a beat.
    @Test(arguments: [0.2, 1, 2, 3], [true, false])
    func aBarTakesUpToFiveLines(speed: Double, hasClock: Bool) throws {
        var recorder = Recorder()
        recorder.speed = speed
        var often: [Int: Int] = [:]
        for step in 0..<(30 * 64) {
            if hasClock { recorder.go() } else { recorder.roll(sinceHit: Double(step % 32) / 64) }
            guard step > 20 * 64, recorder.moment.beatPhase > 0.8 else { continue }
            for stripe in recorder.lines.dropFirst(6).map({ $0.accent > 0.5 }).split(separator: false) {
                often[stripe.count, default: 0] += 1
            }
        }
        #expect(often.keys.allSatisfy { $0 <= 5 }, "\(often)")
        let usual = try #require(often.max { $0.value < $1.value }).key
        #expect((speed < 1 ? 2...3 : speed == 1 ? 3...4 : 5...5).contains(usual), "\(often)")
    }

    /// Loud parts are high and wide, quiet ones low and narrow. In a Build the ridge gets narrow and stays as high.
    @Test func theRidgeFollowsTheSong() {
        func front(energy: Double, build: Double) -> PulsarChart.Line {
            var recorder = Recorder()
            (recorder.moment.energy, recorder.moment.build) = (energy, build)
            for _ in 0..<(8 * 64) { recorder.go() }
            return recorder.lines[0]
        }
        let (quiet, loud) = (front(energy: 0.15, build: 0), front(energy: 0.95, build: 0))
        #expect(quiet.loud < 0.05 && loud.loud > 0.95)
        #expect(quiet.wide < 0.9 * loud.wide && loud.wide > 0.95)
        let build = front(energy: 0.5, build: 1)
        #expect(build.wide < 0.9 * front(energy: 0.5, build: 0).wide && build.loud > 0.7)
    }

    /// Most breaks have no hi-hats, and many no bass. What there is gets the width then, and gives it back
    /// when the rest comes in again.
    @Test func whatThereIsFillsTheWidth() {
        var recorder = Recorder()
        (recorder.bass, recorder.treble) = (0.03, 0.01)
        recorder.go()
        // It has just come in and doesn't have to find that out first.
        #expect(recorder.lines.allSatisfy { $0.part.x > 0.1 && $0.part.y < 0.7 })
        (recorder.bass, recorder.treble) = (0.5, 0.3)
        for _ in 0..<64 { recorder.go() }
        #expect(recorder.lines[0].part.x < 0.01 && recorder.lines[0].part.y > 0.98)
        #expect(recorder.lines[40].part.y < 0.7, "what is on the paper stays as it was")
        recorder.treble = 0.01
        // A bar without a hi-hat is no break yet.
        for _ in 0..<32 { recorder.go() }
        #expect(recorder.lines[0].part.y > 0.85)
        for _ in 0..<(5 * 64) { recorder.go() }
        #expect(recorder.lines[0].part.y < 0.66 && recorder.lines[0].part.x < 0.01)
    }

    /// The first beat of every bar is in color, for as long as it is in the picture, and no other one.
    @Test func theFirstBeatOfABarStaysInColor() throws {
        var recorder = Recorder(perBar: 3)
        for _ in 0..<(40 * 32) {
            recorder.go()
            guard recorder.moment.beats > 24, recorder.moment.beatPhase > 0.9 else { continue }
            let count = Int(recorder.moment.beats)
            for back in 1...12 {
                let ago = Float(recorder.moment.beatPhase) + Float(back)
                let accent = recorder.lines.filter { (ago - 0.3...ago).contains($0.ago) }.map(\.accent).max()
                #expect(
                    try (#require(accent) > 0.5) == ((count - back) % 3 == 0), "\(back) beats before \(count)"
                )
            }
        }
    }

    /// Quiet music can go without a Hit for minutes, and nobody knows where its bars are. It has a color anyway, now and
    /// then. Silence has none.
    @Test(arguments: [0.5, 0] as [Float])
    func musicWithoutHitsHasAColorToo(level: Float) {
        var recorder = Recorder()
        recorder.level = level
        for step in 0..<(20 * 32) {
            recorder.roll(sinceHit: 100)
            guard step > 12 * 32 else { continue }
            let accents = recorder.lines.count { $0.accent > 0.5 }
            #expect(level > 0 ? (6...14).contains(accents) : accents == 0, "\(accents) lines")
        }
    }

    /// The ridge of a Drop is in front when it comes, and one can watch it go for the next four bars.
    @Test func theRidgeOfADropTravelsAway() throws {
        var recorder = Recorder()
        recorder.drop = 32
        while recorder.moment.beats < 32 {
            recorder.go()
            #expect(recorder.lines.allSatisfy { $0.lift == 0 } || recorder.moment.beats >= 32)
        }
        while recorder.moment.beatPhase < 0.3 { recorder.go() }
        #expect(
            recorder.lines[...4].map(\.lift).max()! > 0.6 && recorder.lines[6...].allSatisfy { $0.lift == 0 })
        var before = 0
        while recorder.moment.beats < 48 {
            recorder.go()
            let heights = recorder.lines.map(\.lift)
            let top = try #require(heights.indices.max { heights[$0] < heights[$1] })
            #expect(top >= before - 1 && heights[top] > 0.6)
            before = top
        }
        #expect((60...68).contains(before))
    }

    /// What follows a Drop is as wide and as high as it gets, although the song's energy only gets there seconds later,
    /// and its Section has its own arrangement and accent at once.
    @Test func aDropIsLoudAtOnce() {
        var recorder = Recorder()
        (recorder.moment.energy, recorder.drop) = (0.1, 32)
        while recorder.moment.beats < 15 { recorder.go() }
        #expect(recorder.lines[0].loud < 0.05 && recorder.lines[0].wide < 0.9)
        while recorder.moment.beats < 31.96 { recorder.go() }
        #expect(recorder.lines[0].lift == 0)
        recorder.moment.section = 1
        for _ in 0..<2 { recorder.go() }
        #expect(recorder.lines[0].forms.x > 0.95 && recorder.lines[0].color == 1)
        for _ in 0..<48 { recorder.go() }
        #expect(recorder.lines[0].loud > 0.95 && recorder.lines[0].wide > 1)
    }

    /// Two Drops can be eight beats apart, and both are in the picture then.
    @Test func everyDropHasItsRidge() {
        var recorder = Recorder()
        for drop in [32, 38, 44.0] {
            recorder.drop = drop
            while recorder.moment.beats < drop + 2 { recorder.go() }
        }
        let ridges = recorder.lines.map { $0.lift > 0.3 }.split(
            separator: false, omittingEmptySubsequences: true)
        #expect(ridges.count == 3, "\(ridges.map(\.count))")
    }

    /// A Song Map finds out better where in the song the music is, and the Drop is a little less long ago. That is no
    /// other one. The next one is.
    @Test func aCorrectionIsNoDrop() {
        var recorder = Recorder()
        recorder.drop = 32
        while recorder.moment.beats < 33.4 { recorder.go() }
        let light = recorder.frame.floodLight
        recorder.drop = 32.3
        recorder.go()
        #expect(recorder.frame.flood > 1 && abs(recorder.frame.floodLight - light) < 0.05)
        while recorder.moment.beats < 48 { recorder.go() }
        // One ridge, and its lines are next to each other.
        let ridge = recorder.lines.indices.filter { recorder.lines[$0].lift > 0.1 }
        #expect(!ridge.isEmpty && ridge.last! - ridge.first! == ridge.count - 1 && ridge.count < 10)
        recorder.drop = 48.1
        while recorder.moment.beats < 48.3 { recorder.go() }
        #expect(recorder.frame.flood < 0.3)
    }

    /// Light sets out from the front on every beat, and is at the last line when the next one comes.
    @Test func everyBeatSendsLight() {
        var recorder = Recorder()
        for _ in 0..<(8 * 32) { recorder.go() }
        var before = recorder.frame
        for _ in 0..<(8 * 32) {
            recorder.go()
            let frame = recorder.frame
            defer { before = frame }
            if recorder.moment.beatPhase < 0.02 {
                #expect(frame.waves[0] < 0.15 && frame.waveLight[0] > 0.95)
                #expect(frame.waves[1] > 0.85 && frame.waveLight[1] < 0.25)
            } else {
                #expect(frame.waves[0] > before.waves[0] && frame.waveLight[0] < before.waveLight[0])
            }
        }
        recorder.moment.pulseStrength = 0
        for _ in 0..<(8 * 32) { recorder.go() }
        #expect(recorder.frame.waveLight == SIMD4())
    }

    /// Tilt takes the lines apart, or lays them on top of each other. The last one is in the picture either way.
    @Test func tiltSpreadsTheLines() {
        func frame(tilt: Double) -> PulsarChart.Frame {
            var recorder = Recorder()
            recorder.options["tilt"] = tilt
            recorder.go()
            return recorder.frame
        }
        func top(_ frame: PulsarChart.Frame) -> Float { frame.front + frame.spread / 3 }
        let (flat, usual, steep) = (frame(tilt: 0.5), frame(tilt: 1), frame(tilt: 1.3))
        #expect(usual.spread == PulsarChart.spread && usual.front == PulsarChart.front && usual.tall == 1)
        #expect(flat.spread < 0.6 * usual.spread && steep.spread > 1.08 * usual.spread)
        #expect(steep.front < usual.front && usual.front < flat.front && steep.tall < 0.9)
        #expect((0.65...0.75).contains(top(usual)) && top(steep) < 0.95 && top(flat) > 0)
    }

    /// Every setting that would flash or make stripes takes some light away, and none of the defaults does.
    @Test func theSlidersEndsAreDarker() {
        func light(sensitivity: Float = 1, height: Float = 1, tilt: Float = 1, pace: Float = 4) -> Float {
            PulsarChart.light(sensitivity: sensitivity, height: height, tilt: tilt, pace: pace)
        }
        #expect(light() == 1 && light(sensitivity: 0.2) == 1 && light(tilt: 0.5) == 1 && light(pace: 1) == 1)
        for (part, least) in [
            (light(sensitivity: 3), light(sensitivity: 9)), (light(height: 2), light(height: 9)),
            (light(height: 0.3), light(height: 0)), (light(tilt: 1.3), light(tilt: 2)),
            (light(pace: 10), light(pace: 12)),
        ] { #expect(part < 0.8 && part == least) }
        var recorder = Recorder()
        recorder.go()
        #expect(recorder.frame.light == 1)
        (recorder.sensitivity, recorder.speed) = (3, 3)
        recorder.options = ["height": 2, "tilt": 1.3]
        recorder.go()
        #expect(recorder.frame.light == light(sensitivity: 3, height: 2, tilt: 1.3, pace: 12))
    }

    /// A line is as thick a part of any picture, but never so thin that it breaks up, and there are always enough points.
    @Test func theLinesFitTheCanvas() {
        func frame(_ width: Float, _ height: Float) -> PulsarChart.Frame {
            var recorder = Recorder()
            recorder.resolution = SIMD2(width, height)
            recorder.go()
            return recorder.frame
        }
        let (small, usual, large) = (frame(480, 480), frame(1920, 1200), frame(5120, 2880))
        #expect(small.weight == 0.56)
        #expect(abs(large.weight / usual.weight - 2.4) < 0.01)
        #expect(usual.step <= 2.5 && large.step <= 5.1)
        for (frame, width) in [(small, Float(480)), (usual, 1920), (large, 5120)] {
            #expect(frame.columns <= Float(PulsarChart.mostColumns))
            #expect(abs(frame.columns * frame.step - width) < 0.01)
        }
    }

    /// Ten seconds with a Build of eight up to a Drop, and what follows.
    private func drop(rate: Double, top: Float = 0.5, isCalm: Bool = false) -> [PulsarChart.Frame] {
        var chart = PulsarChart()
        return (0..<Int(14 * rate)).map { step in
            let time = Double(step) / rate
            var u = VizUniforms()
            u.resolution = SIMD2(1920, 1200)
            let beats = time * 2
            (u.beats, u.beatPhase, u.beatStrength) = (Float(beats), Float(beats - beats.rounded(.down)), 1)
            (u.clockConfidence, u.dt, u.level, u.reduceMotion) = (1, Float(1 / rate), 0.5, isCalm ? 1 : 0)
            (u.p0, u.p1, u.p2, u.p3) = (72, 1, 1, 1)
            u.build = time < 10 ? top * Float(max(time - 2, 0) / 8) : 0
            u.sinceDrop = time < 10 ? VizUniforms.farAway : Float((time - 10) * 2)
            return chart.advance(u, beats: beats, now: 0).frame
        }
    }

    /// Without a Song Map a Drop comes when `build` is at about a half. By then the camera is down and the light gone.
    @Test(arguments: [0.5, 1] as [Float])
    func theCameraGoesDownInABuildAndIsBackWithTheDrop(top: Float) {
        let frames = drop(rate: 60, top: top)
        func at(_ time: Double) -> PulsarChart.Frame { frames[Int((time * 60).rounded())] }
        #expect(at(1.9).spread == PulsarChart.spread && at(1.9).dark == 0)
        #expect(at(9.9).spread < 0.62 * PulsarChart.spread)
        #expect(at(9.9).front > PulsarChart.front + (top < 1 ? 0.1 : 0.2))
        // With a map one sees how close it is, because the camera has come close as well.
        #expect(top < 1 ? at(9.9).zoom < 1.35 : at(9.9).zoom > 1.5 && at(9.9).tall > 1.3)
        #expect(at(9.9).dark > 0.8)
        // It is up in the very frame of the Drop, swings a little further, and rests a few seconds later.
        #expect(at(10).spread > 0.8 * PulsarChart.spread && at(10).front == PulsarChart.front)
        #expect((1.05...1.15).contains(at(10).zoom))
        #expect(frames[600...].map(\.spread).max()! > 1.02 * PulsarChart.spread)
        #expect(abs(at(13.9).spread - PulsarChart.spread) < 0.1 && abs(at(13.9).zoom - 1) < 0.02)
        // The dark is gone at once. The light comes up over some frames, is at the last line within half a second
        // and goes away again.
        #expect(at(10.2).dark < 0.15 && at(10).floodLight < 0.2 && at(10.15).floodLight > 0.6)
        #expect(at(10.1).flood < 0.4 && at(10.5).flood > 1.2 && at(10.5).floodLight > 0.5)
        #expect(at(11).floodLight > 0.25 && at(13.9).floodLight < 0.02)
    }

    /// The ridge of a Drop is the highest thing there is, and it has to be in the picture from the first frame on. A
    /// camera that was still down in the Build had it above the top edge.
    @Test(arguments: [0.5, 1] as [Float])
    func theRidgeOfADropFitsIntoThePicture(top: Float) {
        for (index, frame) in drop(rate: 60, top: top).enumerated().dropFirst(600) {
            for line in 0..<72 {
                // As the shader has it, with as much height as a ridge and the mountains under it can have.
                let per = 1 / (1 + 0.5 * Float(line) / 72),
                    lift = PulsarChart.ridge(Float(line) - Float(index - 600) / 8)
                let y =
                    frame.front + frame.spread * (1 - per) + (0.3 + 0.55 * lift) * frame.tall * per
                    * frame.zoom
                #expect(y < 1, "line \(line) at \(Float(index - 600) / 60) s")
            }
        }
    }

    /// With Reduce Motion it stays where it is, and only the light goes.
    @Test func withReduceMotionTheCameraStays() {
        for frame in drop(rate: 60, isCalm: true) {
            #expect(frame.spread == PulsarChart.spread && frame.front == PulsarChart.front && frame.zoom == 1)
        }
        #expect(drop(rate: 60, isCalm: true)[594].dark > 0.8)
    }

    /// The same at 30 and at 120 frames a second.
    @Test func aDropIsTheSameAtAnyFrameRate() {
        let (slow, fast) = (drop(rate: 30), drop(rate: 120))
        for (index, frame) in slow.enumerated() {
            // The step at a Drop falls into the frame that has it, so for one frame they are apart.
            guard abs(Double(index) / 30 - 10) > 0.15 else { continue }
            let other = fast[index * 4 + 3]
            #expect(abs(frame.spread - other.spread) < 0.25, "\(Double(index) / 30)")
            #expect(abs(frame.dark - other.dark) < 0.12, "\(Double(index) / 30)")
        }
    }

    /// In silence it turns into the record of a star that is on the sleeve, and with the first sound back again. What
    /// was drawn stays as it was.
    @Test func silenceIsWrittenDownToo() {
        var recorder = Recorder()
        recorder.level = 0
        recorder.go()
        #expect(recorder.lines.allSatisfy { $0.still > 0.99 })
        recorder.level = 0.5
        for _ in 0..<64 { recorder.go() }
        #expect(recorder.lines[0].still < 0.01 && recorder.lines[40].still > 0.99)
    }

    // MARK: - The shaders

    /// The fine structure hangs on the beat, and that starts over after a circle. Nobody may see where.
    @Test func theNoiseHasNoSeam() throws {
        for often in [1, 2, 6] {
            let places = (0..<8).map { Float($0) * 1.7 + 0.3 }
            func rows(_ row: String) throws -> [SIMD4<Float>] {
                try SharedShader.answers(
                    "float4(pulsarNoise(x, \(row), \(often)))", places.map { (VizUniforms(), $0) },
                    in: SharedShader.File("Pulsar.metal", "PulsarFrame", [PulsarChart.Frame()]))
            }
            for (end, start) in zip(try rows("1023.9999"), try rows("0.0")) {
                #expect(abs(end.x - start.x) < 1e-3, "\(often) to a beat")
            }
        }
    }

    /// A mountain is as high as it can get where its crest is, and nowhere below its foot.
    @Test(arguments: [0.12, 0.4])
    func aCrestIsRoundAndNoHigherThanOne(round: Float) throws {
        let answers = try SharedShader.answers(
            "float4(pulsarCrest(x, 3.0, 1, \(round)), pulsarCrest(x + 0.004, 3.0, 1, \(round)), 0.0, 0.0)",
            (0..<4_000).map { (VizUniforms(), Float($0) * 0.004) },
            in: SharedShader.File("Pulsar.metal", "PulsarFrame", [PulsarChart.Frame()]))
        let heights = answers.map(\.x)
        #expect(heights.allSatisfy { (0...1).contains($0) } && heights.max()! > 0.999)
        // Without the rounding the slope changes at once where it is highest.
        let turns = zip(answers, answers.dropFirst()).map { abs(($1.y - $1.x) - ($0.y - $0.x)) }
        #expect(turns.max()! < 0.01 / round * 0.12, "\(turns.max()!)")
    }

    // MARK: - Its colors

    /// `Own` is what the app shows on the button of the Palette.
    @Test func itsOwnColorsAreThoseOfTheDescriptor() {
        let own = PulsarVisualizer.descriptor.ownColors
        #expect(PulsarColors.own.paper == own[0] * 0.99 && PulsarColors.own.accents == Array(own.dropFirst()))
    }

    /// In every Palette one can point at the ridge of a Drop, and tell a Section from the next by its accent wherever
    /// there are two colors.
    @Test func theAccentsStandOutInEveryPalette() {
        let covers = [
            CoverColors([0.9, 0.2, 0.1], [0.1, 0.3, 0.8], [0.9, 0.8, 0.2], [0.2, 0.6, 0.3]),
            CoverColors([0.1, 0.3, 0.8], [0.15, 0.35, 0.7], [0.1, 0.25, 0.5], [0.8, 0.9, 1.0]),
        ]
        let palettes = [0, 1, 2, 3].map { Palettes.wave($0, through: nil) } + covers.map(PaletteWave.through)
        for (index, palette) in palettes.enumerated() {
            let colors = PulsarColors(palette)
            #expect(colors.accents.count == 3 && colors.paper.min() >= 0 && colors.paper.max() <= 1.01)
            #expect((PulsarColors.own.bold..<1.4).contains(colors.bold), "\(index)")
            for accent in colors.accents {
                #expect(PulsarColors.distance(accent, colors.paper) > 0.3, "\(index)")
                #expect(
                    accent.min() >= 0 && (0.2...0.43).contains(PulsarColors.luminance(accent)), "\(index)")
            }
            for (one, other) in [(0, 1), (0, 2), (1, 2)] {
                let apart = PulsarColors.distance(colors.accents[one], colors.accents[other])
                // Ember and the second cover have one color and its neighbors.
                #expect(apart > ([1, 5].contains(index) ? 0.05 : 0.35), "\(index)")
            }
        }
    }

    /// Where all is one color, or none, the lines of a bar are thicker, and nearly as light as the others at their
    /// brightest. Any lighter they would flash, and with half of it the front was gray.
    @Test func withoutColorsTheAccentIsThicker() {
        let gray = CoverColors([0.5, 0.5, 0.5], [0.7, 0.7, 0.7], [0.3, 0.3, 0.3], [0.9, 0.9, 0.9])
        for palette in [Palettes.wave(4, through: nil), .through(gray)] {
            let colors = PulsarColors(palette)
            for accent in colors.accents {
                #expect(
                    (0.75...0.9).contains(
                        PulsarColors.luminance(accent) / PulsarColors.luminance(colors.paper)))
            }
            #expect(colors.bold == 1.4 && PulsarColors.luminance(colors.paper) > 0.7)
        }
    }
}
