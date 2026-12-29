import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// Songs that go through `TapFeed` as they would come from a tap, with stored Readings for an answer. They play as
/// fast as they are taken, which is some fifty times as fast as they are.
///
/// Whether Music Understanding still says the same is for `make score-clock` to find out, and for the one test at
/// the end.
nonisolated struct SongListenerTests {
    /// Songs on their way from a tap to a listener. The first begins at host time 1,000.
    private nonisolated final class Playback {
        let play: SongPlay
        let analyzer = AudioAnalyzer()
        private let feed: TapFeed
        private let playlist: Playlist

        /// `intake` is where the tap puts its sound, for tests that don't want it to get to the listener.
        init(intake: ((AudioAnalyzer, SongListener) -> SoundIntake)? = nil) {
            let playlist = Playlist()
            play = SongPlay { try playlist.reading(of: $0) }
            let made =
                intake?(analyzer, play.listener) ?? SoundIntake(analyzer: analyzer, listener: play.listener)
            feed = TapFeed(intake: made)
            self.playlist = playlist
        }

        /// Goes on with a song from its beginning, for so many seconds or to its end.
        func add(_ song: TestSong, for seconds: Double = .infinity) async throws {
            let (sound, rate) = try song.sound()
            try playlist.begin(song, at: play.now)
            await add(sound.prefix(Int(min(seconds * rate, Double(sound.count)))), rate: rate)
        }

        func add(_ sound: ArraySlice<Float>, rate: Double = 44_100) async {
            feed.setRate(rate)
            await play.play(sound, rate: rate) { block, time in
                feed.write(block.flatMap { [$0, $0] }, channels: 2, at: time)
                await feed.settle()
            }
        }
    }

    /// What Music Understanding said about each of the songs, put where they are in the playback.
    private nonisolated final class Playlist: Sendable {
        /// The same in every Reading, so that it is easy to recognize.
        static let playing = Reading.Playing(vocal: 0.1, drum: 0.9, bass: 0.8, other: 0.4)
        private let songs = Mutex<[(start: Double, readings: [StoredReading])]>([])

        func begin(_ song: TestSong, at start: Double) throws {
            let readings = try song.readings()
            songs.withLock { $0.append((start, readings)) }
        }

        func reading(of window: SoundWindow) throws -> Reading {
            let song = try #require(songs.withLock { $0.last { $0.start <= window.start + 0.01 } })
            var reading = try #require(
                song.readings.reading(of: window, from: song.start), "\(window.start), \(window.end)")
            reading.playing = Self.playing
            return reading
        }
    }

    // MARK: - The score

    /// The two numbers that `score.py` ends with. The clock gets its sound in blocks of 512 and answers from the
    /// background, and has to do as well as the reference does on a list of Readings.
    @Test(arguments: TestSong.all)
    func itKnowsNearlyEveryBeat(song: TestSong) async throws {
        let playback = Playback()
        var announced = Announced()
        playback.play.onStep = { announced.note(playback.play.listener.state.clock, from: $0, to: $1) }
        try await playback.add(song)
        let judge = try #require(
            SongJudge(announced: announced.beats.map { $0 - 1_000 }, true: song.truth().beats))
        #expect(judge.announcedAndRight >= 0.95 && judge.found >= 0.95, "\(judge)")
        #expect(judge.isAtHalfTempo == (song.name == "drum-and-bass"))
    }

    // MARK: - One song after another

    /// Each of the three songs comes after each of the others, and every time a Reading of the old song is still being
    /// made. It mustn't bring back the old beat, and within two beats of the new one the count is on it. None of the
    /// songs is faster than 141 BPM as it is counted.
    @Test func everyNewSongIsFoundAndTheOldOneIsForgotten() async throws {
        let (house, bass, waltz) = (
            TestSong(name: "house"), TestSong(name: "drum-and-bass"), TestSong(name: "waltz")
        )
        let playback = Playback()
        let listener = playback.play.listener
        var (count, beats) = (BeatCount(), [] as [Double])
        // When each of the clock's grids began.
        var grids: [Int: Double] = [:]
        playback.play.onStep = { before, now in
            let clock = listener.state.clock
            if clock.isRunning, grids[clock.grids] == nil { grids[clock.grids] = before }
            let earlier = count.beats
            if let since = count.follow(clock, to: now, passed: now - before) { beats.append(now - since) }
            #expect(count.beats > earlier)
        }
        var last: Double?
        for song in [house, bass, waltz, house, bass, house, waltz, bass, house] {
            let start = playback.play.now
            if let last {
                #expect(playback.play.reader.isHolding)
                listener.startOver(at: start)
                #expect(!listener.state.clock.isRunning && listener.held == 0 && listener.state.isAsking)
                #expect(start - last < 0.25)
            }
            grids = [:]
            try await playback.add(song, for: 32)
            // So far that the next Reading has been asked for and isn't there yet.
            let (sound, rate) = try song.sound()
            var played = Int(32 * rate)
            while !playback.play.reader.isHolding {
                await playback.add(sound[played..<played + 512], rate: rate)
                played += 512
            }
            last = playback.play.reader.questions.last?.end

            let truth = try song.truth().beats.map { start + $0 }
            // It takes 5.7 to 7.7 s.
            let first = try #require(grids.values.min())
            #expect(first - start < 8)
            let period = 60 / Double(song.name == "house" ? 128 : song.name == "waltz" ? 140 : 89)
            // The waltz changes its grid twice more before it settles.
            let settled = beats.filter { beat in
                beat > first && !grids.values.contains { beat > $0 && beat <= $0 + 2 * period }
            }
            #expect(settled.count > 30)
            for beat in settled {
                let off = truth.map { abs($0 - beat) }.min() ?? 1
                #expect(off < 0.035, "\(song) \(beat - start)")
            }
            beats = []
        }
        // Not one of them had sound from two songs in it.
        #expect(playback.play.reader.questions.allSatisfy { $0.end - $0.start <= 16 })
    }

    /// A Reading that comes back late says something about the old song.
    @Test func aReadingOfTheOldSongIsThrownAway() async throws {
        let playback = Playback()
        let listener = playback.play.listener
        let song = TestSong(name: "house")
        try await playback.add(song, for: 10)
        let before = listener.state
        #expect(before.clock.isRunning)
        let silence = [Float](repeating: 0, count: 4_800)[...]
        let (sound, _) = try song.sound()
        for first in stride(from: 10 * 44_100, to: 17 * 44_100, by: 512) where !playback.play.reader.isHolding
        {
            await playback.add(sound[first..<first + 512])
        }
        listener.startOver(at: playback.play.now)
        let new = listener.state
        #expect(new.song == before.song + 1 && !new.clock.isRunning)
        await playback.add(silence)
        #expect(listener.state.isAsking)
        for _ in 0..<5 { await playback.add(silence) }
        #expect(!listener.state.isAsking)
        // Not even as a grid that waits for another Reading to agree.
        #expect(listener.state.clock == new.clock && listener.state.playing == new.playing)
    }

    /// Who played in the old song goes with it. Its clock was sure and would have asked again after six seconds, but the
    /// new one is asked about as soon as there is enough of it.
    @Test func nothingElseOfTheOldSongStaysEither() async throws {
        let playback = Playback()
        let (reader, listener) = (playback.play.reader, playback.play.listener)
        try await playback.add(TestSong(name: "house"), for: 12)
        #expect(listener.state.clock.confidence == 1 && listener.state.playing == Playlist.playing)
        let (asked, start) = (reader.questions.count, playback.play.now)
        #expect(start + 4.6 < reader.questions[asked - 1].end + 6)
        listener.startOver(at: start)
        #expect(listener.state.playing == Reading.Playing())
        try await playback.add(TestSong(name: "waltz"), for: 5)
        let first = try #require(reader.questions.dropFirst(asked).first)
        #expect(first.start >= start && first.end < start + 4.6)
    }

    /// Somebody skips ahead. Each of the songs had a sound to itself, if only for a moment, and so each has a number.
    /// Being told twice makes no difference.
    @Test func aSongThatIsSkippedWasOneToo() async {
        let playback = Playback()
        let (play, listener) = (playback.play, playback.play.listener)
        listener.startOver(at: play.now)
        #expect(listener.state.song == 0)
        for song in 1...3 {
            await playback.add([Float](repeating: 0.1, count: 22_050)[...])
            for _ in 0..<2 { listener.startOver(at: play.now) }
            #expect(listener.state.song == song)
        }
    }

    // MARK: - How much it holds, and when it asks

    @Test func itHoldsSixteenSecondsAndNoMore() async throws {
        let playback = Playback()
        let listener = playback.play.listener
        var most = 0.0
        playback.play.onStep = { _, _ in most = max(most, listener.held) }
        try await playback.add(TestSong(name: "house"), for: 40)
        #expect(most == 16)
        let questions = playback.play.reader.questions
        // The song begins with 0.4 s of silence, which doesn't count.
        #expect(try #require(questions.first).end < 1_004.5)
        #expect(questions.allSatisfy { $0.end - $0.start <= 16.0001 && $0.end - $0.start >= 4 })
        // Two until it runs, three more until it is sure, and from then on one every six seconds.
        #expect(questions.count == 9)
    }

    /// No question in silence, and none again when it goes on. After ten seconds another song may come, but only
    /// one, however long it takes.
    @Test func itAsksForNothingInSilence() async throws {
        let playback = Playback()
        let (play, listener) = (playback.play, playback.play.listener)
        try await playback.add(TestSong(name: "house"), for: 12)
        #expect(listener.state.clock.isRunning)
        let (asked, silent) = (play.reader.questions.count, play.now)
        let second = [Float](repeating: 0.0005, count: 44_100)[...]
        for _ in 0..<9 { await playback.add(second) }
        #expect(listener.state.clock.isRunning && listener.state.song == 0)
        for _ in 0..<30 { await playback.add(second) }
        #expect(!listener.state.clock.isRunning && listener.state.song == 1)
        #expect(listener.held == 0)
        // One can have been due when the music stopped.
        #expect(play.reader.questions.dropFirst(asked).allSatisfy { $0.end < silent + 1 })

        let start = play.now
        try await playback.add(TestSong(name: "waltz"), for: 8)
        #expect(listener.state.clock.isRunning && listener.state.song == 1)
        #expect(play.reader.questions.last { $0.start < start - 0.01 }?.end ?? 0 < silent + 1)
    }

    /// A file that is paused and a microphone that is let go of send nothing, not even silence. The frame loop goes on
    /// asking, and that has to be enough.
    @Test func aSourceThatHasStoppedIsSilentToo() async throws {
        let playback = Playback()
        let (play, listener) = (playback.play, playback.play.listener)
        try await playback.add(TestSong(name: "house"), for: 20)
        let (asked, stopped) = (play.reader.questions.count, play.now)
        for frame in 0..<60 * 60 {
            let state = listener.state(at: stopped + Double(frame) / 60)
            #expect(state.clock.isRunning == (frame < 10 * 60) && state.song == (frame < 10 * 60 ? 0 : 1))
        }
        #expect(listener.held == 0)
        // Whoever goes on after that begins the song that has been waiting, and not another one.
        play.wait(60)
        let start = play.now
        try await playback.add(TestSong(name: "waltz"), for: 10)
        #expect(listener.state.clock.isRunning && listener.state.song == 1)
        #expect(play.reader.questions.dropFirst(asked).allSatisfy { $0.start > start - 0.01 })
    }

    /// The tap rests while nobody can see the canvas, and a new one takes a moment. The silence goes on through that.
    /// `gap` is without any blocks, and after it comes silence, or another song that nobody has reported.
    @Test(arguments: [3, 60.0], [true, false])
    func aGapDoesNotEndTheSilence(gap: Double, isSilentAfterwards: Bool) async throws {
        let playback = Playback()
        let (play, listener) = (playback.play, playback.play.listener)
        try await playback.add(TestSong(name: "house"), for: 20)
        play.wait(gap)
        if isSilentAfterwards {
            await playback.add([Float](repeating: 0, count: 5 * 44_100)[...])
            #expect(listener.state.song == (gap > 10 ? 1 : 0))
            await playback.add([Float](repeating: 0, count: 5 * 44_100)[...])
            #expect(!listener.state.clock.isRunning && listener.state.song == 1)
        } else {
            try await playback.add(TestSong(name: "waltz"), for: 3)
            #expect(listener.state.clock.isRunning == (gap < 10))
            #expect(listener.state.song == (gap > 10 ? 1 : 0))
        }
    }

    @Test func itRestsWhenNobodyIsWatching() async throws {
        let playback = Playback()
        let (reader, listener) = (playback.play.reader, playback.play.listener)
        listener.rest(true)
        try await playback.add(TestSong(name: "house"), for: 10)
        #expect(reader.questions.isEmpty)
        listener.rest(false)
        await playback.add([Float](repeating: 0.1, count: 512)[...])
        #expect(reader.questions.count == 1)
        // It has kept listening, so there is something to ask about.
        #expect(try #require(reader.questions.first).start < 1_000.5)
    }

    /// Music Understanding can fail, and then it hasn't found a beat.
    @Test func aReadingThatFailsIsAMiss() async {
        let play = SongPlay { _ in throw CancellationError() }
        let intake = SoundIntake(analyzer: AudioAnalyzer(), listener: play.listener)
        await play.play([Float](repeating: 0.1, count: 48_000 * 20)[...], rate: 48_000) { block, time in
            block.withUnsafeBufferPointer {
                intake.take($0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time)
            }
        }
        // Every second from the fourth on, and every three after ten in vain.
        #expect(play.reader.questions.count == 12)
        #expect(!play.listener.state.clock.isRunning)
    }

    // MARK: - What was known a while ago

    /// Over AirPlay a frame is about a moment two seconds ago. For that long the listener knows what it knew then, whether
    /// another song has begun since, somebody has gone somewhere else in the file or has paused it.
    @Test func itRemembersWhatItKnew() async throws {
        let play = SongPlay { _ in Reading() }
        let (listener, map) = (play.listener, try TestSong(name: "house").map())
        /// So many seconds of sound, from `position` in the file on.
        func hear(_ seconds: Double, from position: Double?) async {
            let start = play.now
            let sound = [Float](repeating: 0.1, count: Int(seconds * 48_000))
            await play.play(sound[...], rate: 48_000) { block, time in
                block.withUnsafeBufferPointer {
                    listener.hear(
                        $0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time,
                        position: position.map { $0 + time - start })
                }
            }
        }
        /// The song and the position in it that a frame about a moment so many seconds ago gets to know.
        func place(_ ago: Double) -> (song: Int, position: Double?) {
            let state = listener.state(at: play.now - ago)
            return (state.song, state.known?.position(at: play.now - ago))
        }
        func expect(_ ago: Double, _ song: Int, _ position: Double?, line: Int = #line) {
            let now = place(ago)
            #expect(now.song == song && (now.position == nil) == (position == nil), "line \(line): \(now)")
            if let position { #expect(abs((now.position ?? 0) - position) < 0.03, "line \(line): \(now)") }
        }
        listener.know(map)
        await hear(4, from: 10)
        expect(0, 0, 14)
        expect(3.9, 0, 10.1)
        // That was before the first sound of it.
        expect(4.1, 0, nil)

        await hear(1, from: 40)
        expect(0, 0, 41)
        expect(0.5, 0, 40.5)
        expect(1.5, 0, 13.5)

        // It is paused, and the engine plays silence that is nowhere in the song.
        await hear(1, from: nil)
        expect(0, 0, nil)
        expect(1.5, 0, 40.5)
        expect(2.5, 0, 13.5)

        // Another song begins.
        listener.startOver(at: play.now)
        await hear(1, from: nil)
        expect(0, 1, nil)
        expect(1.5, 0, nil)
        expect(2.5, 0, 40.5)

        // Another Source has nothing to do with any of that.
        listener.startOver(at: play.now, isElsewhere: true)
        expect(2.5, 2, nil)

        // One song right after another, and there was nothing before the first of them.
        listener.know(map)
        await hear(1, from: 20)
        listener.startOver(at: play.now)
        listener.know(map)
        await hear(1, from: 60)
        expect(0.5, 3, 60.5)
        expect(1.5, 2, 20.5)
        expect(2.5, 2, nil)
    }

    /// The levels are those of the song that is heard, too, and the last one's go when nobody can hear it any more.
    @Test func theLevelsOfTheLastSongStayAsLong() {
        let levels = HeardLevels()
        func add(_ power: Double, until end: Double) {
            levels.append(
                [LevelMeter.Step](repeating: .init(all: power, bass: 0), count: 200), rate: 100, until: end)
        }
        func end(at time: Double) -> Double { levels.read(at: time) { $0.end } }
        add(0.1, until: 1_002)
        levels.clear(at: 1_002)
        #expect(end(at: 1_001) == 1_002 && end(at: 1_002) == -.infinity)
        add(0.2, until: 1_004)
        #expect(end(at: 1_001) == 1_002 && end(at: 1_002) == 1_004 && levels.end == 1_004)
        add(0.2, until: 1_006)
        #expect(end(at: 1_001) == 1_006)
        levels.clear(at: 1_006)
        levels.forget()
        #expect(end(at: 1_001) == -.infinity)
    }

    // MARK: - Without the flag

    /// What a shipped app does with system audio. The listener gets nothing, and the count goes by the Hits the way
    /// `SongFollower` has it, which is what `make visualizers` judges the visualizers with.
    @Test(arguments: TestSong.all)
    func withoutTheFlagTheCountFollowsTheHits(song: TestSong) async throws {
        var clock: SongClock?
        let playback = Playback { analyzer, listener in
            let made = SongClock(
                source: .systemAudio, listener: listener, playerIntegration: false, dimsFlashing: { false })
            clock = made
            return made.intake(for: .systemAudio, analyzer: analyzer)
        }
        let songClock = try #require(clock)
        songClock.advance(to: 1_000, hearing: AudioSnapshot())
        var (moments, beat) = ([] as [SongMoment], [] as [Float])
        // A picture for every other block, which is 43 in a second.
        var step = 0
        playback.play.onStep = { _, now in
            step += 1
            guard step % 2 == 0 else { return }
            let snapshot = playback.analyzer.latest(at: now)
            beat.append(snapshot.beat)
            moments.append(songClock.advance(to: now, hearing: snapshot))
        }
        try await playback.add(song)
        #expect(playback.play.listener.held == 0)
        #expect(playback.play.reader.questions.isEmpty)

        let expected = Self.followHits(beat, dt: 1_024 / 44_100)
        #expect(moments.count == expected.count && moments.count > 3_000)
        var wrong = 0
        // The last block isn't a whole one.
        for (moment, expected) in zip(moments, expected).dropLast() {
            let isSame =
                abs(moment.beats - expected.count) < 1e-6 && abs(moment.period - expected.period) < 1e-6
                && moment.strength == expected.strength && moment.bar == Int(expected.bar)
                && moment.beatInBar == Int(expected.beatInBar) && moment.section == Int(expected.section)
                && moment.beatsPerBar == 4 && !moment.hasGrid
            if !isSame { wrong += 1 }
        }
        #expect(wrong == 0)
        #expect(try #require(moments.last).pulses > 60)
        for (moment, next) in zip(moments, moments.dropFirst()) where next.pulses > moment.pulses {
            #expect(moment.sincePulse + 1_024 / 44_100 - next.sincePulse >= 0.34)
        }
    }

    // MARK: - Music Understanding itself

    /// All the others would pass if it stopped answering, or if the sandbox kept it from doing so. The first time
    /// takes half a minute, because macOS prepares its models. A runner on CI would do that every time. It failed
    /// once in about 25 runs, because now and then a Reading has fewer beats.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func musicUnderstandingFindsTheBeats() async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        var sound = SongSound()
        sound.append(
            Array(samples[Int(34 * rate)..<Int(50 * rate)]), count: Int(16 * rate), sampleRate: rate,
            at: 1_034)
        let reading = try await MusicUnderstandingReader().read(sound.window())
        #expect(reading.beats.count > 30 && reading.bars.count > 6)
        let truth = try song.truth()
        for beat in reading.beats {
            #expect(truth.beats.contains { abs(1_000 + $0 - beat) < 0.035 }, "\(beat)")
        }
        // Its last two seconds have drums and bass in them, and nobody sings.
        let playing = reading.playing
        #expect(playing.drum > 0.4 && playing.bass > 0.3 && playing.other > 0.3 && playing.vocal < 0.1)
    }

    /// Line for line what it says there, but in Double, so that only the rule can make a difference. `beat` is
    /// the Analyzer's.
    private static func followHits(
        _ beat: [Float], dt: Double
    ) -> [(
        count: Double, period: Double, strength: Double, bar: Double, beatInBar: Double, section: Double
    )] {
        var count = 0.0, goal = 0.0, period = 0.5, since = 99.0
        var section = 0.0, sinceSection = 0.0
        return beat.indices.map { k in
            since += dt
            sinceSection += dt
            if beat[k] > (k > 0 ? beat[k - 1] : 0), since >= 0.34 {
                if since < 1 { period += 0.3 * (since - period) }
                goal = floor(count) + 1
                since = 0
                if sinceSection >= 30 { (section, sinceSection) = (section + 1, 0) }
            }
            if count < goal {
                count = min(goal, count + 20 * dt)
            } else if since < 2 {
                count = min(count + dt / period, goal + 0.95)
            } else {
                count += dt / period
            }
            let bar = floor(count / 4)
            return (count, period, since < 2 ? 1 : 0, bar, floor(count) - 4 * bar, section)
        }
    }
}
