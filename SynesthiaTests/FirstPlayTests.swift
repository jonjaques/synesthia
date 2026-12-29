import Foundation
import Testing

@testable import Synesthia

/// What the app says about a song that it hears for the first time, next to `scripts/songs/first_play.py`, and the rules
/// for Drops, Builds and energy one by one, with levels that were written down by hand.
nonisolated struct FirstPlayTests {
    // MARK: - Against the reference

    /// Frame for frame what the Python made of the same sound and the same Readings, over the whole song.
    @Test(arguments: TestSong.all)
    func aFirstPlayIsWhatThePythonMakesOfIt(song: TestSong) throws {
        let expected = try song.firstPlay()
        let (samples, rate) = try song.sound()
        let levels = HeardLevels()
        var (meter, heard) = (LevelMeter(rate: rate), 0)
        var (follower, state) = (SongFollower(), SongListener.State())
        var (waiting, due) = (try song.readings()[...], 0.0)
        var wrong: [String: Int] = [:]
        follower.advance(to: -1 / 60, hearing: AudioSnapshot(), of: nil, most: 1)
        for frame in try #require(expected["since_drop"]).indices {
            let now = Double(frame) / 60
            let part = samples[heard..<min(Int(now * rate), samples.count)]
            let steps = part.withUnsafeBufferPointer { meter.measure($0.baseAddress, count: $0.count) }
            heard = part.endIndex
            levels.append(steps, rate: meter.stepRate, until: Double(heard) / rate - meter.waiting)
            while let reading = waiting.first, reading.end + 0.25 <= now {
                waiting.removeFirst()
                guard reading.end >= due - 0.01 else { continue }
                state.clock.read(beats: reading.beats, bars: reading.bars, end: reading.end)
                due = state.clock.nextReading(after: reading.end)
                state.playing = reading.playing
            }
            follower.advance(
                to: now, hearing: AudioSnapshot(), of: .init(state: state, levels: levels), most: 1)
            let moment = follower.moment
            let actual = [
                "beats": moment.beats, "period": moment.period, "bar": Double(moment.bar),
                "beat_in_bar": Double(moment.beatInBar), "beats_per_bar": Double(moment.beatsPerBar),
                "bar_phase": moment.barPhase, "confidence": moment.confidence, "strength": moment.strength,
                "since_drop": min(moment.sinceDrop * moment.period, 99), "section": Double(moment.section),
                "section_phase": moment.sectionPhase,
                "energy": moment.energy, "build": moment.build, "vocal": moment.vocal, "drum": moment.drum,
                "bass": moment.bassLine, "other": moment.other,
            ]
            #expect(actual.count == expected.count)
            for (name, value) in actual {
                // Whatever happens in a frame can happen in the one before or after, or halfway to it.
                let column = try #require(expected[name])
                let around = column[max(frame - 1, 0)..<min(frame + 2, column.count)]
                let most = name == "since_drop" ? 0.02 : 0.01
                let isSame =
                    try value > #require(around.min()) - most && value < #require(around.max()) + most
                if !isSame { wrong[name, default: 0] += 1 }
            }
        }
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(state.clock.confidence == 1)
    }

    /// The same from end to end: the sound in blocks through the listener, and Readings that come back from the
    /// background.
    @Test(arguments: TestSong.all)
    func theDropsAreHeardWhereThePythonHearsThem(song: TestSong) async throws {
        let (samples, rate) = try song.sound()
        let played = try await SongRehearsal(samples, rate: rate, readings: song.readings())
        let expected = try drops(#require(song.firstPlay()["since_drop"]))
        // It begins a frame later than the Python.
        let actual = drops(played.moments.map(\.sinceDrop)).map { $0 + 1 / played.fps }
        #expect(actual.count == expected.count && !actual.isEmpty)
        for (actual, expected) in zip(actual, expected) { #expect(abs(actual - expected) < 0.05) }
        for (actual, drop) in zip(actual, try song.truth().drops) {
            #expect(actual - drop > 0.05 && actual - drop < 0.12)
        }
        #expect(played.moments.allSatisfy { $0.toDrop == SongMoment.farAway && $0.build <= 0.6 })
        // Each of them comes after a Build, and is 1 in its frame.
        for drop in actual {
            #expect(played.moment(at: drop - 1).build > 0.3)
            #expect(played.moment(at: drop).drop == 1 && played.moment(at: drop).strength > 0.99)
            #expect(abs(played.moment(at: drop + 1.2).drop - 1 / 3) < 0.01)
        }
    }

    /// When the time since the last Drop goes back, in seconds.
    private func drops(_ since: [Double]) -> [Double] {
        since.indices.dropFirst().filter { since[$0] < since[$0 - 1] }.map { Double($0) / 60 }
    }

    // MARK: - The rule for a Drop

    /// Four beats in a bar, one level for each of them.
    private func ear(hears levels: [Double], loudest: Double? = nil) -> DropEar {
        var ear = loudest.map { DropEar(whole: [BeatBass($0)]) } ?? DropEar()
        for level in levels { ear.endBeat(BeatBass(level)) }
        return ear
    }

    /// Whether a beat that is so loud would be a Drop.
    private func isDrop(_ ear: DropEar, _ level: Double, bar: Int = 4, onBarLine: Bool = true) -> Bool {
        var ear = ear
        return ear.hearsDrop(level, beginning: 0, bar: bar, onBarLine: onBarLine)
    }

    private static let song = [Double](repeating: -10, count: 32) + [Double](repeating: -30, count: 16)

    /// Eight bars with bass, four without, and then a beat that is so loud.
    @Test(arguments: [
        // On a bar line 6 dB more than before is enough, but it has to be nearly as loud as ever.
        (-10, true, true), (-17.9, true, true), (-18.5, true, false), (-24.5, true, false),
        // Anywhere else it takes 12.
        (-17.9, false, true), (-19, false, false),
    ])
    func theBassComesBack(level: Double, onBarLine: Bool, isDrop: Bool) {
        #expect(self.isDrop(ear(hears: Self.song), level, onBarLine: onBarLine) == isDrop)
    }

    /// Louder by 6 dB isn't by 12.
    @Test(arguments: [
        (-16.1, false, false), (-15.9, true, false), (-10.1, true, false), (-9.9, true, true),
        (-3.9, true, true),
    ])
    func offTheBarLineItTakesMore(level: Double, onBarLine: Bool, offBarLine: Bool) {
        let ear = ear(hears: [Double](repeating: -10, count: 32) + [Double](repeating: -22, count: 16))
        #expect(isDrop(ear, level) == onBarLine && isDrop(ear, level, onBarLine: false) == offBarLine)
    }

    /// One loud beat in the last four bars, and what comes next isn't a Drop. In the bar before those it doesn't
    /// matter.
    @Test(arguments: 1...20)
    func theFourBarsBeforeCount(beatsAgo: Int) {
        var levels = Self.song
        levels[levels.count - beatsAgo] = -12
        #expect(isDrop(ear(hears: levels), -10) == (beatsAgo > 16))
    }

    /// Not in the first eight bars either, because a song that begins isn't a Drop.
    @Test func thereAreEightBarsBetweenTwo() {
        var ear = ear(hears: [Double](repeating: -30, count: 31))
        #expect(!isDrop(ear, -10))
        ear.endBeat(BeatBass(-30))
        #expect(isDrop(ear, -10))
        _ = ear.hearsDrop(-10, beginning: 0, bar: 4, onBarLine: true)
        // Half a bar less than four of it, and four without.
        for level in [Double](repeating: -10, count: 15) + [Double](repeating: -30, count: 16) {
            ear.endBeat(BeatBass(level))
        }
        #expect(!isDrop(ear, -10))
        ear.endBeat(BeatBass(-30))
        #expect(isDrop(ear, -10))
    }

    /// A waltz has 24 beats in eight bars.
    @Test func aBarCanHaveThreeBeats() {
        let ear = ear(hears: [Double](repeating: -10, count: 12) + [Double](repeating: -30, count: 12))
        #expect(isDrop(ear, -10, bar: 3) && !isDrop(ear, -10, bar: 4))
    }

    /// The loudest beat is forgotten at 0.025 dB per beat, unless it is that of the whole song.
    @Test func aSongCanBecomeQuieter() {
        let levels = [0.0] + [Double](repeating: -20, count: 400)
        let (first, whole) = (ear(hears: levels), ear(hears: levels, loudest: 0))
        #expect(isDrop(first, -14) && !isDrop(whole, -14) && !isDrop(whole, -8.1) && isDrop(whole, -8))
    }

    /// One beat, half a second long, with bass at some times and none at the others.
    private func beat(loud: Range<Int>, _ level: Double = -10) -> BeatBass {
        var levels = Levels()
        let steps = (0..<500).map {
            LevelMeter.Step(all: 1, bass: loud.contains($0) ? pow(10, level / 10) : 0)
        }
        levels.append(steps, rate: 1_000, until: 10.5)
        return BeatBass(of: levels, from: 10, to: 10.5)
    }

    /// The beginning of a beat is held against the beginnings of others and all of them, not against their average.
    @Test func beatsAreComparedOverTheSameTime() {
        let (kick, note, late) = (beat(loud: 0..<60), beat(loud: 0..<500), beat(loud: 300..<500))
        #expect(kick.count == 12 && abs(kick[0] + 10) < 0.1 && abs(kick[11] + 16) < 0.2)
        // A kick is no louder than the one before it, although it begins 9 dB above the average of that one.
        #expect(abs(kick.rise(over: [kick])) < 0.1)
        // A long note is louder than a kick, only not from the start.
        #expect(abs(note.rise(over: [kick]) - 6) < 0.2 && abs(note[0] - kick[0]) < 0.1)
        // Bass that comes late in the beat is bass too.
        #expect(abs(kick.rise(over: [late]) - 4) < 0.1)
        #expect(abs(note.rise(over: [kick, late, BeatBass(-12)]) - 2) < 0.1)
    }

    /// The kicks go on through a Build, and then the bass comes back under them. That is a Drop as soon as it has gone on
    /// for longer than a kick does.
    @Test func theBassComesBackUnderTheKicks() {
        var ear = DropEar()
        let (kick, full) = (beat(loud: 0..<60), beat(loud: 0..<500))
        for beat in [BeatBass](repeating: full, count: 32) + .init(repeating: kick, count: 16) {
            ear.endBeat(beat)
        }
        let heard = (0..<full.count).first {
            ear.hearsDrop(full[$0], beginning: $0, bar: 4, onBarLine: true)
        }
        #expect(heard == 11)
        for _ in 0..<32 { ear.endBeat(kick) }
        let isDrop = ear.hearsDrop(in: kick, bar: 4, onBarLine: true)
        #expect(!isDrop)
    }

    /// Nothing changes in it, so nothing drops, however slow the song is and however short its kicks are. The first 60
    /// ms of a kick are 6 dB and more above the average of the beat before. And when the kicks have been away, it is a
    /// Drop.
    @Test(arguments: [70, 90, 110, 128.0], [0.03, 0.05, 0.08])
    func aSteadyKickIsNoDrop(bpm: Double, decay: Double) throws {
        for (away, note) in [(0..<0, Levels.nothing), (0..<0, -28), (14..<20, Levels.nothing)] {
            let song = KickSong(
                bpm: bpm, bars: 30, decay: decay, away: away, note: note, isNoteEverywhere: true)
            let levels = KickSong.levels(of: song.sound)
            let map = try #require(song.map(levels: levels))
            #expect(map.drops == (away.isEmpty ? [] : [song.drop]))

            // The beats of the map are right, so they do for a First Play too.
            let grid = KnownSong(map, number: 1, at: SongPlace(position: 0, time: 0), repeats: false)
            var (firstPlay, drops) = (FirstPlay(), [Double]())
            for frame in 0..<Int(song.length * 60) {
                let time = Double(frame) / 60
                if firstPlay.hear(levels, on: grid, to: time) != nil { drops.append(time) }
            }
            #expect(drops.count == map.drops.count)
            for (heard, drop) in zip(drops, map.drops) { #expect(heard > drop && heard < drop + 0.08) }
        }
    }

    // MARK: - The rule for a Build

    /// It begins after a bar without bass, is 0.38 after 12 seconds, and ends after 32 bars.
    @Test(arguments: [
        (3, 0.5, 0), (4, 0.5, 0.0921), (24, 0.5, 0.3793), (12, 1, 0.3793), (100, 0.5, 0.5907),
        (128, 0.5, 0.5971),
        (129, 0.5, 0),
    ])
    func aBuildIsTheTimeWithoutBass(beats: Int, period: Double, build: Double) {
        let ear = ear(hears: [Double](repeating: -10, count: 32) + [Double](repeating: -30, count: beats))
        #expect(abs(ear.build(bar: 4, period: period) - build) < 0.0001)
        #expect(ear.withoutBass == beats)
    }

    /// Less than 8 dB below the loudest is still bass, and one beat of it is the end of the Build.
    @Test func bassEndsABuild() {
        var ear = ear(hears: Self.song)
        #expect(ear.build(bar: 4, period: 0.5) > 0.2)
        ear.endBeat(BeatBass(-17))
        #expect(ear.build(bar: 4, period: 0.5) == 0 && ear.withoutBass == 0)
    }

    /// Bass that was never there can't stay away.
    @Test func aSongWithoutBassNeverBuilds() {
        let ear = ear(hears: [Double](repeating: -10, count: 15) + [Double](repeating: -30, count: 64))
        #expect(ear.build(bar: 4, period: 0.5) == 0)
    }

    // MARK: - The rule for energy

    /// What it says about the last of these moments, a second apart.
    private func energy(
        of levels: [Double], drums: Double? = nil, barsSinceDrop: Double = .infinity, passed: Double = 1
    ) -> Double {
        var energy = Energy()
        return levels.reduce(0) { energy.now($1, drums: drums, barsSinceDrop: barsSinceDrop, passed: passed) }
    }

    /// Half loudness, 18 dB down from the loudest, and half drums.
    @Test(arguments: [
        (-10, 1, 1), (-10, 0, 0.5), (-19, 1, 0.75), (-19, 0, 0.25), (-28, 1, 0.5), (-50, 0, 0),
        (-19, nil, 0.5),
        (-10, nil, 1),
    ])
    func energyIsLoudnessAndDrums(level: Double, drums: Double?, expected: Double) {
        #expect(abs(energy(of: [-10, level], drums: drums, passed: 0) - expected) < 1e-9)
    }

    /// A Drop is as much as there can be, and four bars later it is what it is.
    @Test(arguments: [(0, 1), (1, 0.75), (2, 0.5), (3.9, 0.25), (8, 0.25)])
    func aDropIsFull(bars: Double, expected: Double) {
        #expect(energy(of: [-10, -19], drums: 0, barsSinceDrop: bars, passed: 0) == expected)
    }

    /// The loudest goes down by a tenth of a decibel in a minute.
    @Test func theLoudestIsForgottenSlowly() {
        #expect(abs(energy(of: [-10, -28], passed: 3_600) - 6 / 18.0) < 1e-9)
    }

    /// Nobody plays anything, and that isn't the loudest that a song can be.
    @Test func silenceHasNoEnergy() {
        #expect(energy(of: [Levels.nothing]) == 0 && energy(of: [-70]) < 0.5)
        #expect(energy(of: [-70, -20]) == 1 && energy(of: [-70, -20, -60]) == 0)
    }
}
