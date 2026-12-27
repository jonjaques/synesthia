import Foundation
import Testing

@testable import Synesthia

/// A click on the timeline, from the place on the line to the sound that is heard and the beat that the canvas counts.
/// It has to be there to within a tenth of a second, and the count and the map have to be there with it.
@Suite(.takesTurns)
struct TimelineJumpTests {
    /// What a click means a few points beside the mark, on a line of 320 points.
    private static func click(on mark: SongTimeline.Mark, of timeline: SongTimeline) -> SongTimeline.Target {
        timeline.target(at: timeline.fraction(of: mark.position) + 3 / 320, reach: 7 / 320)
    }

    // MARK: - A file

    /// An app that has this file open, or its Demo Track, in an engine that draws into memory.
    private func app(
        _ kind: AudioSourceKind, _ deck: FileSourceTests.Deck
    ) -> (app: AppState, clean: () -> Void) {
        let name = "TimelineJumpTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.set(kind.rawValue, forKey: "sourceKind")
        let app = AppState.madeUp(store, songClock: { _ in deck.clock }, fileSource: { _ in deck.source })
        return (app, { UserDefaults.standard.removePersistentDomain(forName: name) })
    }

    /// To every Drop and every Section, one after the other and from the last to the first, while it plays. The Demo Track
    /// has the map that comes with it, and any other file the one that was made of it.
    @Test(arguments: ["the Demo Track", "house", "drum-and-bass"])
    func aClickTakesAFileThere(name: String) async throws {
        let isDemo = name == "the Demo Track"
        let deck = try FileSourceTests.Deck(
            isDemo ? NobodyAsks() : FileSourceTests.Knowledge(analysis: TestSong(name: name).analysis()))
        let (app, clean) = app(isDemo ? .demo : .audioFile, deck)
        defer { clean() }
        #expect(app.songOnTimeline(at: deck.now) == nil)
        try await deck.source.play(url: isDemo ? #require(DemoTrack.url) : TestSong(name: name).file())
        await eventually { deck.source.map != nil }
        try await deck.draw(seconds: 1)

        let song = try #require(app.songOnTimeline(at: deck.now))
        #expect(song.canJump && abs(song.position - 1) < 0.05)
        let timeline = SongTimeline(song.map)
        #expect(!song.map.drops.isEmpty)
        for mark in timeline.marks.reversed() {
            let (clicked, frame) = (deck.now, deck.frame)
            await app.jump(to: Self.click(on: mark, of: timeline).position)
            // The timeline shows it at once.
            #expect(try #require(app.songOnTimeline(at: deck.now)).position == mark.position)
            // The canvas goes by the map again as soon as sound from there has come.
            try await deck.draw(until: { deck.listener.state(at: deck.now).known != nil })
            #expect(deck.frame - frame <= 12, "it took \(deck.frame - frame) frames")

            // The beat needs up to two beats to get there, because no two of them may come too close, and which one of its
            // bar it is, it says from the next bar line on.
            let beats = song.map.beats
            let settled = try #require(
                song.map.bars.first { $0 > mark.position + 2 * song.map.period(at: 0) })
            for _ in 0..<240 {
                let moment = try await deck.draw()
                let place = mark.position + deck.now - clicked
                guard place < timeline.length - 0.1 else { break }
                let known = try #require(deck.listener.state(at: deck.now).known)
                #expect(abs(known.position(at: deck.now) - place) < 0.1)
                #expect(abs(try #require(app.songOnTimeline(at: deck.now)).position - place) < 0.1)
                if mark.kind == .drop, place - mark.position < 1 {
                    #expect(min(moment.sinceDrop, moment.toDrop) < 3)
                }
                guard place > settled, let beat = beats.lastIndex(where: { $0 <= place }),
                    beat + 1 < beats.count,
                    // Not in the frames around a beat.
                    place - beats[beat] > 0.05, beats[beat + 1] - place > 0.05
                else { continue }
                let bar = try #require(song.map.bars.last { $0 <= place + 0.001 })
                let inBar = beat - (beats.firstIndex { $0 > bar - 0.001 } ?? 0)
                #expect(moment.beatInBar == inBar, "\(moment.beatInBar) and not \(inBar) at \(place)")
                let phase = (place - beats[beat]) / (beats[beat + 1] - beats[beat])
                #expect(abs(moment.beatPhase - phase) < 0.05)
            }
        }
        await deck.source.stop()
    }

    /// As the view does it, which doesn't wait for anything.
    private func click(_ app: AppState, _ place: Double) { app.jump(to: place) }

    /// Whoever clicks twice, or while the file is still starting, doesn't want it to stop. The second click comes before the
    /// first has done anything, and before it is where the music goes.
    @Test func clicksThatComeTooSoonDoNotStopTheMusic() async throws {
        let deck = try FileSourceTests.Deck(NobodyAsks())
        let (app, clean) = app(.demo, deck)
        defer { clean() }
        try deck.source.load(url: #require(DemoTrack.url))
        func isPlaying(from place: Double) async throws {
            await eventually {
                app.songOnTimeline(at: deck.now)?.position == place && deck.source.isRunning && app.isPlaying
            }
            try await deck.draw(seconds: 0.5)
            #expect(abs(try #require(app.songOnTimeline(at: deck.now)).position - place - 0.5) < 0.1)
        }
        app.togglePlay()
        click(app, 30)
        try await isPlaying(from: 30)
        for gap in 0..<4 {
            click(app, 40)
            for _ in 0..<gap { await Task.yield() }
            click(app, 60)
            try await isPlaying(from: 60)
        }
        await deck.source.stop()
    }

    /// The button says Pause while the file is on its way to another place, so that is what a click on it does.
    @Test func aPauseDuringAJumpIsAPause() async throws {
        let deck = try FileSourceTests.Deck(NobodyAsks())
        let (app, clean) = app(.demo, deck)
        defer { clean() }
        try deck.source.load(url: #require(DemoTrack.url))
        app.togglePlay()
        await eventually { deck.source.isRunning && app.isPlaying }
        for gap in 0..<4 {
            click(app, 30)
            for _ in 0..<gap { await Task.yield() }
            #expect(app.isPlaying)
            app.togglePlay()
            await eventually { !deck.source.isRunning && !app.isPlaying }
            try await Task.sleep(for: .milliseconds(100))
            #expect(
                !deck.source.isRunning && !app.isPlaying && app.songOnTimeline(at: deck.now)?.position == 30)
            app.togglePlay()
            await eventually { deck.source.isRunning && app.isPlaying }
        }
        await deck.source.stop()
    }

    /// Over AirPlay it takes two seconds until something is heard. The line goes by that, like the canvas. After a click it
    /// waits on the mark for the music from there.
    @Test func theLineShowsWhatIsHeard() async throws {
        let deck = try FileSourceTests.Deck(NobodyAsks())
        let (app, clean) = app(.demo, deck)
        defer { clean() }
        app.ear.follow(.madeUp("speaker", way: 2, isAirPlay: true))
        func shown() throws -> Double { try #require(app.songOnTimeline(at: deck.now)).position }
        func onTheCanvas() throws -> Double {
            let heard = deck.now - 2
            return try #require(deck.listener.state(at: heard).known).position(at: heard)
        }
        try await deck.source.play(url: #require(DemoTrack.url))
        try await deck.draw(seconds: 1)
        #expect(try shown() == 0)
        try await deck.draw(seconds: 3)
        #expect(try abs(shown() - 2) < 0.1 && abs(shown() - onTheCanvas()) < 0.1)

        let drops = try #require(app.songOnTimeline(at: deck.now)).map.drops
        await app.jump(to: drops[0])
        for _ in 0..<110 {
            #expect(try shown() == drops[0])
            _ = try await deck.draw()
        }
        try await deck.draw(seconds: 1.5)
        #expect(try shown() > drops[0] + 1 && abs(shown() - onTheCanvas()) < 0.1)
        // Twice in a row it is two Drops further on, and not the same one again.
        await app.jump(to: drops[0])
        #expect(app.place(.nextDrop) == drops[1])
        await deck.source.stop()
        #expect(abs(try shown() - drops[0]) < 0.1)
    }

    #if PLAYER_INTEGRATION
    // MARK: - A Player

    /// `house` has a Drop, and has been heard before.
    private func stage(
        connected: [MediaPlayer] = [], _ name: String = #function
    ) async throws -> (
        stage: MemoryStage, song: StageSong
    ) {
        let song = try StageSong(TestSong(name: "house"))
        let stage = await MemoryStage(connected: connected, test: name)
        try stage.remember(song, TestSong(name: "house").map())
        #expect(stage.files.count == 1)
        return (stage, song)
    }

    private func beat(_ stage: MemoryStage) -> SongMoment {
        stage.app.songClock.advance(to: stage.time, hearing: AudioSnapshot())
    }

    /// The Player gets there, the canvas has the beat of the new place at once, and the timeline shows it.
    @Test(arguments: [MediaPlayer.music, .spotify])
    func aClickTakesAPlayerThere(player: MediaPlayer) async throws {
        let (stage, song) = try await stage(connected: [player], "\(#function).\(player.id)")
        stage.begin(song, by: player)
        #expect(stage.app.songOnTimeline(at: stage.time) == nil, "nobody knows yet which song it is")
        await stage.go(on: 14)
        #expect(stage.isRight)
        let lookups = stage.finder.lookups
        let shown = try #require(stage.app.songOnTimeline(at: stage.time))
        #expect(shown.canJump && abs(shown.position - 14) < 0.1)

        let timeline = SongTimeline(shown.map)
        let drop = try #require(timeline.marks.last { $0.kind == .drop })
        #expect(drop.position > 16, "it is still to come")
        await stage.app.jump(to: Self.click(on: drop, of: timeline).position)
        #expect(stage.players.sent(to: player).filter { $0 == "set pPos" }.count == 1)
        let place = try #require(stage.air.place(at: stage.time, next: true)).position
        #expect(abs(place - drop.position) < 0.1, "\(place) and not \(drop.position)")
        // Not a frame goes by without the map.
        #expect(stage.known != nil)
        let moment = beat(stage)
        #expect(min(moment.sinceDrop, moment.toDrop) < 0.2)
        #expect(abs(try #require(stage.app.songOnTimeline(at: stage.time)).position - drop.position) < 0.1)

        stage.onStep = {
            #expect(stage.isRight)
            if let shown = stage.app.songOnTimeline(at: stage.time), let air = stage.air.place(at: stage.time)
            {
                #expect(abs(shown.position - air.position) < 0.1)
            } else {
                Issue.record("the timeline is gone")
            }
        }
        await stage.go(on: 12)
        // It is asked again whether that is right, like any song.
        #expect(stage.finder.lookups > lookups)
        // And back over all of it.
        await stage.app.jump(to: 1)
        await stage.go(on: 12)
        stage.onStep = {}
        stage.stop(player)
        await stage.settle()
        // Whoever jumps about hasn't played the song whole, so there is nothing to learn.
        #expect(stage.files.count == 1 && stage.analyst.asked == 0)
        #expect(stage.app.songOnTimeline(at: stage.time) == nil)
    }

    /// Without a connection it shows where the music is and sends the Player nowhere.
    @Test func withoutAConnectionItOnlyShows() async throws {
        let (stage, song) = try await stage()
        stage.begin(song)
        // The first Track that the app hears of can have been on for a while, so it takes four lookups and not two.
        await stage.go(on: 26)
        for _ in 0..<4 {
            let shown = try #require(stage.app.songOnTimeline(at: stage.time))
            #expect(!shown.canJump && abs(shown.position - stage.air.place(at: stage.time)!.position) < 0.1)
            await stage.go(on: 1)
        }
        #expect(stage.app.place(.nextDrop) == nil)
        await stage.app.jump(to: 30)
        #expect(stage.players.arrived(at: .music).isEmpty && stage.isRight)
    }

    /// The canvas lets go of the map when the music stops. The timeline stays, so that somebody can go on elsewhere.
    @Test func aPausedPlayerKeepsItsTimeline() async throws {
        let (stage, song) = try await stage(connected: [.music])
        stage.begin(song)
        await stage.go(on: 14)
        stage.pause(song)
        await stage.go(on: 3)
        #expect(stage.known == nil)
        let paused = try #require(stage.app.songOnTimeline(at: stage.time))
        #expect(paused.canJump && abs(paused.position - 14) < 0.1)

        await stage.app.jump(to: 30)
        #expect(try #require(stage.app.songOnTimeline(at: stage.time)).position == 30)
        // It goes on there, which is seen at once, and is recognized again after a while.
        stage.begin(song, from: 30)
        #expect(abs(try #require(stage.app.songOnTimeline(at: stage.time)).position - 30) < 0.1)
        for _ in 0..<13 {
            await stage.go(on: 1)
            let shown = try #require(stage.app.songOnTimeline(at: stage.time))
            #expect(abs(shown.position - stage.air.place(at: stage.time)!.position) < 1)
        }
        #expect(stage.isRight)
    }

    /// The Player is slow to answer, and by then another Track is on. What it says is about neither of the two.
    @Test func aJumpThatComesTooLateSaysNothingAboutTheNextTrack() async throws {
        let (stage, song) = try await stage(connected: [.music])
        let next = StageSong("another")
        stage.begin(song)
        await stage.go(on: 14)
        #expect(stage.isRight)
        stage.players.change(.music) { $0.hangsOn = ["set pPos"] }
        let jump = Task { await stage.app.jump(to: 30) }
        await eventually { stage.players.arrived(at: .music).contains("set pPos") }
        stage.begin(next)
        // Whoever goes to a place in a Player that is on another Track by now doesn't get there.
        stage.players.change(.music) { ($0.goes, $0.hangsOn) = (nil, []) }
        await jump.value
        #expect(stage.app.songOnTimeline(at: stage.time) == nil && stage.known == nil)
        await eventually { stage.app.remote.position.map { $0.seconds < 1 } ?? true }
        await stage.go(on: next.length)
        await stage.settle()
        // It was played whole, so it is learned like any other.
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 2)
    }

    /// The map is of another version. As soon as a Drop hasn't come, its marks are gone from the timeline as well.
    @Test func aMapThatBreaksItsPromiseIsNotOnTheTimeline() async throws {
        let map = try TestSong(name: "house").map()
        let song = StageSong("house", length: map.length, beats: map.beats)
        let stage = await MemoryStage()
        let store = stage.memory.store
        stage.remember(song, map)
        stage.begin(song)
        await stage.go(on: map.drops[0] - 2)
        #expect(stage.app.songOnTimeline(at: stage.time)?.map == map)
        // The canvas lets go first. Some seconds later a lookup finds that it was the right place, and the song is thrown
        // away. The timeline doesn't wait for that.
        var isDoubtful = false
        for _ in 0..<20 {
            await stage.go(on: 0.5)
            guard stage.known == nil else { continue }
            #expect(stage.app.songOnTimeline(at: stage.time) == nil, "\(stage.time)")
            isDoubtful = isDoubtful || store.count == 1
        }
        #expect(isDoubtful && stage.known == nil && store.count == 0)
        await stage.go(on: 10)
        #expect(stage.app.songOnTimeline(at: stage.time) == nil)
    }

    /// The same as with a file. A Player is two seconds ahead of an AirPlay speaker.
    @Test func theLineOfAPlayerShowsWhatIsHeard() async throws {
        let (stage, song) = try await stage(connected: [.music])
        stage.app.ear.follow(.madeUp("speaker", way: 2, isAirPlay: true))
        stage.begin(song)
        await stage.go(on: 14)
        func shown() throws -> Double { try #require(stage.app.songOnTimeline(at: stage.time)).position }
        #expect(abs(try shown() - 12) < 0.1)
        await stage.app.jump(to: 30)
        for _ in 0..<4 {
            #expect(abs(try shown() - 30) < 0.1)
            await stage.go(on: 0.5)
        }
        await stage.go(on: 2)
        #expect(abs(try shown() - 32) < 0.1)
    }

    /// Another Track has another timeline or none, and with the songs their timelines are forgotten as well.
    @Test func itGoesWithTheTrackAndWithTheSongs() async throws {
        let (stage, song) = try await stage(connected: [.music])
        stage.begin(song)
        await stage.go(on: 14)
        #expect(stage.app.songOnTimeline(at: stage.time) != nil)
        stage.begin(StageSong("another"))
        #expect(stage.app.songOnTimeline(at: stage.time) == nil)

        stage.begin(song)
        await stage.go(on: 14)
        #expect(stage.app.songOnTimeline(at: stage.time) != nil)
        stage.memory.forget()
        #expect(stage.app.songOnTimeline(at: stage.time) == nil)
        await stage.go(on: 1)
        #expect(stage.app.songOnTimeline(at: stage.time) == nil)
    }
    #endif
}

#if PLAYER_INTEGRATION
/// The same by itself, without any sound.
nonisolated struct TrackOnTimelineTests {
    private static let map = SongMap(
        length: 100, beats: Array(stride(from: 0.0, to: 100, by: 0.5)), bars: [0], sections: [0], drops: [],
        builds: [], playing: Data(count: 2_000), loudness: [Float](repeating: 0, count: 200))!

    private static func word(
        _ name: String = "a", plays: Bool = true, at position: Double? = nil, time: Double = 0
    ) -> TrackOnTimeline.Word {
        .init(names: [name], isPlaying: plays, position: position, time: time)
    }

    private static func known(at position: Double, time: Double) -> KnownSong {
        KnownSong(map, number: 1, at: SongPlace(position: position, time: time), repeats: false)
    }

    @Test func nothingIsShownUntilTheMapIsKnown() {
        var timeline = TrackOnTimeline()
        #expect(timeline.look(at: 0, known: nil, word: Self.word(at: 3)) == nil)
        #expect(timeline.look(at: 5, known: Self.known(at: 20, time: 5), word: Self.word())?.position == 20)
        #expect(timeline.look(at: 6, known: nil, word: nil) == nil)
        // It doesn't come back by itself.
        #expect(timeline.look(at: 7, known: nil, word: Self.word(at: 22)) == nil)
    }

    @Test func aPauseKeepsItsPlace() {
        var timeline = TrackOnTimeline()
        _ = timeline.look(at: 5, known: Self.known(at: 20, time: 5), word: Self.word())
        // The Player doesn't say where it is, and then it is where it was.
        #expect(timeline.look(at: 9, known: nil, word: Self.word(plays: false, time: 9))?.position == 20)
        // What it said before the pause is out of date, and what it says after it isn't.
        #expect(
            timeline.look(at: 9, known: nil, word: Self.word(plays: false, at: 17, time: 2))?.position == 20)
        #expect(
            timeline.look(at: 10, known: nil, word: Self.word(plays: false, at: 40, time: 10))?.position == 40
        )
        #expect(timeline.look(at: 11, known: nil, word: Self.word(plays: false, time: 11))?.position == 40)
        // It goes on, and only the Player can say where.
        #expect(timeline.look(at: 12, known: nil, word: Self.word(at: 41, time: 12))?.position == 41)
        #expect(timeline.look(at: 13, known: nil, word: Self.word(time: 13)) == nil)
    }

    /// A way to the ear of two seconds, and what is heard is never from before the place where the music went on.
    @Test func itShowsWhatIsHeard() {
        var timeline = TrackOnTimeline()
        func look(_ position: Double, _ time: Double, plays: Bool = true) -> Double? {
            timeline.look(
                at: time, known: plays ? Self.known(at: position, time: time) : nil,
                word: Self.word(plays: plays, at: position, time: time), way: 2)?.position
        }
        #expect(look(1, 1) == 0 && look(20, 20) == 18)
        // It stands still for the ear as well, and goes on from there.
        #expect(look(21, 21, plays: false) == 21)
        #expect(look(21.5, 30.5) == 21 && look(23.5, 32.5) == 21.5)
        timeline.go(to: SongPlace(position: 60, time: 33))
        #expect(look(60, 33) == 60 && look(61, 34) == 60 && look(63, 36) == 61)
        // Somebody has gone back in the Player itself, so nobody knows where it went on.
        #expect(look(40, 37) == 38 && look(99.5, 97) == 97.5)
    }

    @Test func anotherTrackHasNone() {
        var timeline = TrackOnTimeline()
        _ = timeline.look(at: 5, known: Self.known(at: 20, time: 5), word: Self.word())
        #expect(timeline.look(at: 6, known: nil, word: Self.word("b", at: 1, time: 6)) == nil)
        #expect(timeline.look(at: 7, known: nil, word: Self.word(at: 22, time: 7)) == nil)
    }
}
#endif
