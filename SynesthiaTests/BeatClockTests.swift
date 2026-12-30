import Foundation
import Testing

@testable import Synesthia

/// The clock and the count that follows it, on Readings of songs and on ones that are made up. Nothing here has any
/// sound in it, see `SongListenerTests` for that.
nonisolated struct BeatClockTests {
    /// Readings of a steady song in its first 40 seconds, or longer, and what is wrong with them.
    private struct Song {
        var bpm: Double
        var perBar = 4
        var length = 40.0
        /// The times are off by up to this much, one by one.
        var jitter = 0.0
        /// How many times too fast the Reading with this number counts, and whether it begins one beat later. At
        /// half the tempo that is the other half of the beats.
        var speed: (Int) -> Double = { _ in 1 }
        var isLate: (Int) -> Bool = { _ in false }
        /// Whether the Reading with this number hears another beat than the song has.
        var isWrong: (Int) -> Bool = { _ in false }
        var random = Dice(seed: 1)

        var period: Double { 60 / bpm }

        /// When a beat is. The first one is at host time 1,000.
        func beat(_ number: Double) -> Double { 1_000 + number * period }

        mutating func reading(_ number: Int, end: Double) -> Reading {
            var step = 1 / speed(number)
            var first = isLate(number) ? 1.0 : 0
            if isWrong(number) { (step, first) = (step * 1.13, first + 0.4) }
            var reading = Reading()
            let start = max(end - 16, 1_000)
            var beat = first + ((start - self.beat(first)) / (step * period)).rounded(.up) * step
            var index = Int((beat / step).rounded())
            while self.beat(beat) < end {
                let time = self.beat(beat) + jitter * (2 * random.roll() - 1)
                reading.beats.append(time)
                if index % perBar == 0 { reading.bars.append(time) }
                beat += step
                index += 1
            }
            return reading
        }
    }

    /// The same numbers every time.
    private struct Dice {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        /// From 0 to 1.
        mutating func roll() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    /// One frame of a picture that goes by the count.
    private struct Frame {
        var time: Double
        var count: BeatCount
        var clock: BeatClock
        var verdict: BeatClock.Verdict?
    }

    /// The clock and the count, frame by frame, and the times of the pulses. Whatever the Readings are, the count
    /// goes forward and the pulses keep their distance.
    private func play(_ song: Song, fps: Double = 60) -> (frames: [Frame], pulses: [Double]) {
        var (song, clock, count, pulse) = (song, BeatClock(), BeatCount(), Pulse())
        var (due, asked, waiting) = (1_004.0, 0, nil as (reading: Reading, end: Double)?)
        var (frames, pulses) = ([] as [Frame], [] as [Double])
        for index in 1...Int(song.length * fps) {
            let time = 1_000 + Double(index) / fps
            var verdict: BeatClock.Verdict?
            if waiting == nil, time >= due {
                waiting = (song.reading(asked, end: time), time)
                asked += 1
            }
            if let (reading, end) = waiting, time >= end + 0.25 {
                verdict = clock.read(beats: reading.beats, bars: reading.bars, end: end)
                (due, waiting) = (clock.nextReading(after: end), nil)
            }
            let before = (count: count, pulses: pulse.count)
            let beat = count.follow(clock, to: time, passed: 1 / fps)
            #expect(count.beats > before.count.beats)
            #expect(count.bar >= before.count.bar && count.bar <= before.count.bar + 1)
            #expect((beat != nil) == (count.beats.rounded(.down) > before.count.beats.rounded(.down)))
            pulse.step(passed: 1 / fps, start: beat, strength: 1)
            if pulse.count > before.pulses { pulses.append(time - pulse.age) }
            frames.append(Frame(time: time, count: count, clock: clock, verdict: verdict))
        }
        for (a, b) in zip(pulses, pulses.dropFirst()) { #expect(b - a >= 0.34 - 1e-6) }
        return (frames, pulses)
    }

    /// How far the clock is from the nearest beat, in seconds. `every` second one may be enough.
    private func error(_ frame: Frame, in song: Song, every: Double = 1) throws -> Double {
        let next = try #require(frame.clock.beat(at: frame.time)).rounded(.up)
        let time = try #require(frame.clock.when(next))
        let beat = (time - song.beat(0)) / (every * song.period)
        return abs(beat - beat.rounded()) * every * song.period
    }

    // MARK: - Against the reference

    /// Frame for frame what `scripts/songs/first_play.py` made of the same Readings, which is where the numbers in
    /// `scripts/songs/README.md` come from. The columns have four digits. A beat is off by a ten-thousandth of itself at most, and
    /// that is 0.07 ms.
    @Test(arguments: TestSong.all)
    func itCountsAsThePythonDoes(song: TestSong) throws {
        let expected = try song.firstPlay()
        let frames = try #require(expected["beats"]).count
        var (clock, count) = (BeatClock(), BeatCount())
        var (waiting, due) = (try song.readings()[...], 0.0)
        var wrong: [String: Int] = [:]
        for frame in 0..<frames {
            let now = Double(frame) / 60
            while let reading = waiting.first, reading.end + 0.25 <= now {
                waiting.removeFirst()
                guard reading.end >= due - 0.01 else { continue }
                clock.read(beats: reading.beats, bars: reading.bars, end: reading.end)
                due = clock.nextReading(after: reading.end)
            }
            _ = count.follow(clock, to: now, passed: 1 / 60)
            let phase = (Double(count.beatInBar) + count.beats - count.beats.rounded(.down))
            let actual = [
                "beats": count.beats, "period": count.period, "beat_in_bar": Double(count.beatInBar),
                "beats_per_bar": Double(clock.beatsPerBar),
                "bar_phase": min(phase / Double(clock.beatsPerBar), 0.999), "confidence": clock.confidence,
            ]
            for (name, value) in actual where abs((expected[name]?[frame] ?? -1) - value) > 0.0005 {
                wrong[name, default: 0] += 1
            }
        }
        #expect(wrong.isEmpty)
        #expect(clock.isRunning && clock.confidence == 1)
    }

    // MARK: - Readings that aren't perfect

    @Test(arguments: [70, 95, 128, 140, 168.0], [0, 0.01, 0.02])
    func itFindsTheBeatThroughJitter(bpm: Double, jitter: Double) throws {
        let song = Song(bpm: bpm, jitter: jitter)
        let (frames, pulses) = play(song)
        for frame in frames where frame.time > 1_010 {
            // A beat counts as right when it is less than 35 ms off.
            #expect(try error(frame, in: song) < (jitter > 0 ? 0.03 : 0.001))
            #expect(frame.clock.grids == 1)
        }
        // 340 ms is a little less than a beat of the fastest one.
        #expect(abs(Double(pulses.count { $0 > 1_010 }) - 30 * bpm / 60) <= 1)
    }

    /// Once in a while it counts twice as fast or half as fast, beginning on any beat.
    @Test(arguments: [2, 0.5], [false, true])
    func itKeepsCountingOneWay(speed: Double, isLate: Bool) throws {
        let song = Song(
            bpm: 100, length: 60, speed: { $0 % 3 == 2 ? speed : 1 }, isLate: { $0 % 3 == 2 && isLate })
        for frame in play(song).frames where frame.time > 1_006 {
            #expect(try error(frame, in: song) < 0.001)
            #expect(frame.clock.grids == 1)
            #expect(abs((frame.clock.period ?? 0) - 0.6) < 0.001)
        }
    }

    /// It neither goes there nor stops, and it asks again soon.
    @Test func oneWrongReadingChangesNothing() throws {
        let song = Song(bpm: 120, length: 60, isWrong: { $0 % 4 == 3 })
        let (frames, _) = play(song)
        #expect(frames.count { $0.verdict == .misses } > 3)
        for frame in frames where frame.time > 1_006 {
            #expect(try error(frame, in: song) < 0.001)
            #expect(frame.clock.grids == 1)
        }
        let answers = frames.filter { $0.verdict != nil && $0.time > 1_006 }
        for (answer, next) in zip(answers, answers.dropFirst()) where answer.verdict == .misses {
            #expect(next.time - answer.time < 2.1)
        }
    }

    /// At 178 and 190 BPM a Reading may begin with either half of the beats, and with every fourth beat or any
    /// other as the first of the bar. Every second beat is counted, and always the same ones.
    @Test(arguments: [178, 190.0], 0..<8)
    func aFastSongCountsAtHalf(bpm: Double, first: Int) throws {
        let song = Song(bpm: bpm, length: 60)
        var (clock, moments) = (BeatClock(), [] as [Double])
        for (index, end) in stride(from: 1_004.0, to: 1_060, by: 2).enumerated() {
            var copy = song
            let reading = copy.reading(0, end: end)
            // A different beat to begin with each time.
            let skipped = (first + index * 3) % 8
            clock.read(
                beats: Array(reading.beats.dropFirst(skipped)),
                bars: reading.bars.filter { _ in index % 4 != 1 },
                end: end)
            guard let period = clock.period else { continue }
            #expect(abs(period - 2 * song.period) < 0.001)
            #expect(clock.grids == 1)
            moments.append(try #require(clock.when(0)))
        }
        #expect(moments.count > 25)
        for moment in moments { #expect(abs(moment - moments[0]) < 0.002) }
    }

    /// And the count that follows has a pulse on each of those.
    @Test(arguments: [178, 190.0], [false, true])
    func aFastSongPulsesAtHalf(bpm: Double, isLate: Bool) {
        let (frames, pulses) = play(Song(bpm: bpm, length: 60, isLate: { $0 % 2 == 1 && isLate }))
        #expect(frames.last?.clock.grids == 1)
        let steps = zip(pulses.dropFirst(), pulses).map { $0 - $1 }.suffix(60)
        #expect(steps.allSatisfy { abs($0 - 120 / bpm) < 0.001 })
    }

    /// Music Understanding changes its mind about some songs, for minutes at a time. Once the clock was sure, it
    /// doesn't go along, although by then most Readings may count the other way.
    @Test(arguments: [(84, 2), (84, 0.5), (95, 2), (150, 0.5), (168, 0.5)], [false, true])
    func onceItIsSureItStaysWithOneTempo(_ tempo: (bpm: Double, other: Double), isLate: Bool) throws {
        let song = Song(
            bpm: tempo.bpm, length: 180, speed: { $0 < 6 || $0 % 10 < 2 ? 1 : tempo.other },
            isLate: { $0 % 4 == 1 && isLate })
        let frames = play(song).frames
        #expect(frames.first { $0.time > 1_015 }?.clock.confidence == 1)
        for frame in frames where frame.time > 1_015 {
            #expect(abs((frame.clock.period ?? 0) / song.period - 1) < 0.001)
            #expect(try error(frame, in: song) < 0.001)
            #expect(frame.clock.grids == 1)
        }
    }

    /// Speech and noise. Three in a row that fit nothing, and it stops. After ten it asks less often.
    @Test func itStopsWhenNothingFits() throws {
        var (clock, song, noise) = (BeatClock(), Song(bpm: 120), Dice(seed: 7))
        for end in stride(from: 1_004.0, to: 1_016, by: 2) {
            let reading = song.reading(0, end: end)
            clock.read(beats: reading.beats, bars: reading.bars, end: end)
        }
        #expect(clock.confidence == 1)
        #expect(clock.nextReading(after: 100) == 106)
        func babble(_ end: Double) -> [Double] {
            (0..<20).map { _ in end - 16 * noise.roll() }.sorted()
        }
        clock.read(beats: babble(1_020), bars: [], end: 1_020)
        #expect(clock.isRunning)
        #expect(clock.nextReading(after: 100) == 102)
        clock.read(beats: babble(1_022), bars: [], end: 1_022)
        clock.read(beats: [], bars: [], end: 1_024)
        #expect(!clock.isRunning && clock.confidence == 0)
        #expect(clock.beat(at: 1_030) == nil)
        #expect(clock.nextReading(after: 100) == 103)
    }

    @Test func itAsksLessOftenAfterTenInVain() {
        var clock = BeatClock()
        for vain in 0..<12 {
            #expect(clock.nextReading(after: 100) == (vain < 10 ? 101 : 103))
            clock.read(beats: [], bars: [], end: 0)
        }
    }

    /// The bar line is elected, and one that wanders doesn't take it along.
    @Test(arguments: [3, 4, 6])
    func itFindsTheBar(perBar: Int) throws {
        let song = Song(bpm: 120, perBar: perBar, length: 50)
        for frame in play(song).frames where frame.time > 1_012 {
            #expect(frame.clock.beatsPerBar == perBar)
            let next = try #require(frame.clock.beat(at: frame.time)).rounded(.up)
            let time = try #require(frame.clock.when(next))
            let beat = Int(((time - song.beat(0)) / song.period).rounded())
            #expect(frame.clock.beginsBar(Int(next)) == (beat % perBar == 0))
        }
    }

    // MARK: - Another song

    /// Up to 141 BPM the count is there within two beats of the new song, however it stood before. Above that it
    /// may only go so much faster that its beats stay 340 ms apart, and then it is four.
    @Test(arguments: [70, 90, 110, 128, 141, 150, 160, 172.0], 0..<8)
    func theCountIsOnTheNewBeatsSoon(bpm: Double, eighth: Int) throws {
        let song = Song(bpm: bpm)
        var clock = BeatClock()
        var readings = song
        for end in [1_010.0, 1_011] {
            let reading = readings.reading(0, end: end)
            clock.read(beats: reading.beats, bars: reading.bars, end: end)
        }
        #expect(clock.grids == 1)
        // It has been counting something else, and is anywhere between two beats.
        var count = BeatCount()
        let next = try #require(clock.beat(at: 1_012)).rounded(.up)
        let start = try #require(clock.when(next))
        _ = count.move(to: 100 + Double(eighth) / 8, period: 0.47, passed: 1)
        var (time, last) = (start, nil as Double?)
        let limit = bpm <= 141 ? 2.0 : 4
        while time < start + 12 * song.period {
            time += 1 / 60
            let before = count.beats
            let since = count.follow(clock, to: time, passed: 1 / 60)
            #expect(count.beats > before)
            guard let since else { continue }
            if let last { #expect(time - since - last >= 0.34 - 1e-6) }
            last = time - since
            guard time > start + limit * song.period else { continue }
            let beat = (time - since - song.beat(0)) / song.period
            #expect(abs(beat - beat.rounded()) * song.period < 0.002)
        }
    }

    /// The numbers of the grids go on, or the count would take the next one for the last.
    @Test func aNewSongIsANewGrid() {
        var (clock, song) = (BeatClock(), Song(bpm: 120))
        for round in 1...3 {
            #expect(!clock.isRunning)
            for end in [1_010.0, 1_011] {
                let reading = song.reading(0, end: end)
                clock.read(beats: reading.beats, bars: reading.bars, end: end)
            }
            #expect(clock.grids == round && clock.isRunning)
            clock.startOver()
        }
        #expect(clock.nextReading(after: 100) == 101)
    }

    enum OldSong: CaseIterable { case oneReading, untilItWasSure, tenInVain }

    /// Nothing of the old song stays. Its way of counting would halve or double the tempo of the new one, a grid that
    /// it had seen once would need no second Reading, and what it had in vain would make the first ones come late.
    @Test(arguments: [(120, 60), (80, 160), (120, 120.0)], OldSong.allCases)
    func aNewSongIsCountedLikeTheFirst(_ bpm: (old: Double, new: Double), after heard: OldSong) {
        var (clock, fresh) = (BeatClock(), BeatClock())
        var (old, new) = (Song(bpm: bpm.old), Song(bpm: bpm.new))
        for number in 0..<(heard == .oneReading ? 1 : heard == .tenInVain ? 10 : 6) {
            let end = 1_010.0 + 2 * Double(number)
            let reading = heard == .tenInVain ? Reading() : old.reading(0, end: end)
            clock.read(beats: reading.beats, bars: reading.bars, end: end)
        }
        #expect((clock.confidence == 1) == (heard == .untilItWasSure))
        clock.startOver()
        let grids = clock.grids
        #expect(clock.confidence == 0 && clock.nextReading(after: 100) == 101)
        for end in stride(from: 1_104.0, to: 1_120, by: 2) {
            let reading = new.reading(0, end: end)
            let verdict = clock.read(beats: reading.beats, bars: reading.bars, end: end)
            #expect(verdict == fresh.read(beats: reading.beats, bars: reading.bars, end: end))
            #expect(clock.grids == grids + fresh.grids)
            #expect(clock.period == fresh.period && clock.beat(at: end) == fresh.beat(at: end))
            #expect(clock.confidence == fresh.confidence)
            #expect(clock.nextReading(after: end) == fresh.nextReading(after: end))
        }
        #expect(clock.isRunning)
    }

    /// After hours in which nobody looked, a frame has thousands of beats in it.
    @Test func theCountCatchesUpAfterALongTime() {
        var count = BeatCount()
        let since = count.follow(BeatClock(), to: 7_200.1, passed: 7_200.1)
        #expect(count.beats == 14_400.2 && count.bar == 3_600 && count.beatInBar == 0)
        #expect(abs((since ?? 0) - 0.1) < 1e-6)
    }

    @Test(arguments: [(0, 0), (1, 4), (4, 4), (5, 8)])
    func aSectionBeginsOnAMultipleOfFourBars(bar: Int, next: Int) {
        var count = BeatCount()
        _ = count.move(to: 4 * Double(bar), period: 0.5, passed: 1)
        #expect(count.bar == bar)
        count.beginSection()
        #expect(count.bar == next)
    }
}
