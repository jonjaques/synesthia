import Foundation
import QuartzCore
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// What follows from the notifications of Music and Spotify: which Track plays alone, where it is, and whether all of it
/// was played. Everything here is a value that is told what time it is.
struct PlayersWordTests {
    /// Two Players that say what a test wants them to, and somebody who writes down what is made of it.
    private nonisolated struct Listener {
        var word = PlayersWord()
        var time = 1_000.0
        var whole: [Double?] = []

        @discardableResult
        mutating func hear(
            _ title: String?, isPlaying: Bool = true, length: Double? = 200, position: Double? = nil,
            asked: SongPlace? = nil, from player: MediaPlayer = .music
        ) -> PlayersWord.News {
            let track = title.map {
                NowPlayingTrack(title: $0, artist: "", album: "", identity: "", isPlaying: isPlaying)
            }
            return note(
                word.hear(
                    PlayerReport(
                        track.map(PlayerUpdate.track) ?? .stopped, length: length, position: position,
                        at: time),
                    from: player.id, asked: asked))
        }

        /// A connected Player has been asked what is playing.
        @discardableResult
        mutating func ask(
            _ title: String?, isPlaying: Bool = true, _ player: MediaPlayer = .music
        ) -> PlayersWord.News {
            // Its own id for the Track isn't the one that it broadcasts, and the spaces are still there.
            let track = title.map {
                NowPlayingTrack(title: "\($0) ", artist: "", album: "", identity: "?", isPlaying: isPlaying)
            }
            return note(
                word.hear(
                    PlayerReport(track.map(PlayerUpdate.track) ?? .stopped, at: time, isAnswer: true),
                    from: player.id))
        }

        @discardableResult
        mutating func note(_ news: PlayersWord.News) -> PlayersWord.News {
            if let ended = news.ended { whole.append(ended.length) }
            return news
        }
    }

    // MARK: - What is in a notification

    @Test func bothPlayersSayHowLongATrackIs() throws {
        let music = try #require(
            PlayerReport(
                [
                    "Name": "Teardrop", "Artist": "A", "Album": "B", "Player State": "Playing",
                    "PersistentID": NSNumber(value: -7), "Total Time": NSNumber(value: 329_773),
                ], at: 5))
        #expect(music.length == 329.773 && music.position == nil && music.time == 5)
        guard case .track(let track) = music.update else { return #expect(Bool(false)) }
        #expect(track.title == "Teardrop" && track.isPlaying)

        let spotify = try #require(
            PlayerReport(
                [
                    "Name": "Teardrop", "Player State": "Paused", "Track ID": "spotify:track:1",
                    "Duration": NSNumber(value: 329_773), "Playback Position": NSNumber(value: 12.5),
                ], at: 6))
        #expect(spotify.length == 329.773 && spotify.position == 12.5)
    }

    /// Nobody promises any of these numbers. What makes no sense counts as not said.
    @Test func aLengthIsANumberOrNothing() {
        let said: [(Any, Double?)] = [
            (NSNumber(value: 0), nil), (NSNumber(value: -1), nil), (NSNumber(value: Double.nan), nil),
            ("a while", nil), ("329773", 329.773),
            // Seconds after all.
            (NSNumber(value: 329.773), 329.773),
        ]
        for (value, length) in said {
            let report = PlayerReport(["Name": "A", "Player State": "Playing", "Duration": value], at: 0)
            #expect(report != nil && report?.length == length, "\(value)")
        }
    }

    @Test func whatIsNotAboutATrackIsNoReport() {
        #expect(PlayerReport(nil, at: 0) == nil)
        #expect(PlayerReport(["Total Time": 200_000], at: 0) == nil)
        #expect(PlayerReport(["Player State": "Stopped"], at: 3) == PlayerReport(.stopped, at: 3))
    }

    /// All the way from the `userInfo`, on whichever thread it comes in, to what song memory hears.
    @Test func aNotificationArrivesWithEverythingInIt() async throws {
        let observer = NowPlayingObserver()
        var reports: [MediaPlayer: PlayerReport] = [:]
        observer.onReport = { reports[$0] = $1 }
        let before = CACurrentMediaTime()
        await Task.detached {
            observer.receive(
                ["Name": "Teardrop", "Player State": "Playing", "Total Time": 329_773], from: .music)
            observer.receive(
                ["Name": "Angel", "Player State": "Paused", "Duration": 378_000, "Playback Position": 12.5],
                from: .spotify)
        }.value
        for _ in 0..<5_000 {
            if reports.count == 2 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        let (music, spotify) = try (#require(reports[.music]), #require(reports[.spotify]))
        #expect(music.length == 329.773 && music.position == nil && !music.isAnswer)
        #expect(spotify.length == 378 && spotify.position == 12.5)
        for report in [music, spotify] {
            #expect(report.time >= before && report.time <= CACurrentMediaTime())
        }
        #expect(observer.current?.track.title == "Teardrop")
    }

    // MARK: - Played whole

    @Test func aTrackThatTookAsLongAsItIsWasPlayedWhole() {
        var listener = Listener()
        #expect(listener.hear("A").began?.start == 1_000)
        listener.time += 200.4
        let news = listener.hear("B", length: 180)
        #expect(news.ended?.length == 200 && news.began?.length == 180 && news.isElsewhere)
        // The last one of a playlist, after which the Player stops or pauses.
        listener.time += 179
        listener.hear(nil)
        #expect(listener.whole == [200, 180] && listener.word.play == nil && listener.word.playing == 0)
    }

    private nonisolated static let mishaps: [(name: String, happen: @Sendable (inout Listener) -> Void)] = [
        ("it is skipped", { _ in }),
        (
            "it is paused",
            {
                $0.hear("A", isPlaying: false)
                $0.time += 40
                $0.hear("A")
                $0.time += 100
            }
        ),
        (
            "it is paused for a moment",
            {
                $0.hear("A", isPlaying: false)
                $0.time += 0.5
                $0.hear("A")
                $0.time += 100
            }
        ),
        (
            "somebody jumps, and the Player is connected",
            {
                $0.note($0.word.hear(position: 140, at: $0.time))
                $0.time += 60
            }
        ),
        (
            "somebody jumps to and fro",
            {
                $0.note($0.word.hear(position: 140, at: $0.time))
                $0.time += 10
                $0.note($0.word.hear(position: 110, at: $0.time))
                $0.time += 90
            }
        ),
        (
            "somebody jumps, and nobody says so",
            { $0.time += 60 }
        ),
        (
            "the Player says that it is somewhere else",
            {
                $0.hear("A", position: 30)
                $0.time += 100
            }
        ),
        (
            "Spotify plays as well",
            {
                $0.hear("Z", from: .spotify)
                $0.time += 100
            }
        ),
        (
            "Spotify plays for a moment",
            {
                $0.hear("Z", from: .spotify)
                $0.time += 1
                $0.hear("Z", isPlaying: false, from: .spotify)
                $0.time += 99
            }
        ),
        (
            "Music is quit",
            {
                $0.hear(nil)
                $0.time += 100
            }
        ),
    ]

    /// 100 of its 200 seconds go by, and then something happens.
    @Test(arguments: mishaps.map(\.name))
    func itWasNotPlayedWhole(if mishap: String) throws {
        var listener = Listener()
        listener.hear("Before")
        listener.time += 50
        listener.hear("A")
        listener.time += 100
        try #require(Self.mishaps.first { $0.name == mishap }).happen(&listener)
        listener.hear("B")
        #expect(listener.whole.isEmpty)
        // And the next one is a new chance.
        guard listener.word.playing == 1 else { return }
        listener.time += 200
        listener.hear("C")
        #expect(listener.whole == [200])
    }

    @Test func aTrackWithoutALengthNeverCounts() {
        var listener = Listener()
        listener.hear("A", length: nil)
        listener.time += 200
        listener.hear("B")
        #expect(listener.whole.isEmpty)
    }

    /// Spotify was playing before the app was started, and says so when somebody turns the volume up.
    @Test func aTrackThatWasOnBeforeDoesNotCount() {
        var listener = Listener()
        #expect(listener.hear("A", position: 60, from: .spotify).began == nil)
        #expect(listener.word.position(at: 1_010) == 70)
        listener.time += 140
        listener.hear("B", position: 0, from: .spotify)
        #expect(listener.whole.isEmpty)
        // Music doesn't say where it is, so its first Track counts only if it takes as long as it is.
        var other = Listener()
        other.hear("A")
        #expect(other.word.position(at: 1_010) == nil)
        other.time += 140
        other.hear("B")
        #expect(other.whole.isEmpty && other.word.position(at: 1_150) == 10)
    }

    /// Music posts everything under two names.
    @Test func anEchoIsNoNews() {
        var listener = Listener()
        listener.hear("A")
        listener.time += 0.01
        #expect(listener.hear("A") == PlayersWord.News())
        listener.time += 199.9
        listener.hear("A", isPlaying: false)
        #expect(listener.hear("A", isPlaying: false) == PlayersWord.News())
        #expect(listener.whole == [200])
    }

    @Test(arguments: [nil, 0.2])
    func aTrackThatRepeatsIsPlayedWholeEveryTime(position: Double?) {
        var listener = Listener()
        listener.hear("A", position: position)
        for _ in 0..<3 {
            listener.time += 200
            let news = listener.hear("A", position: position)
            #expect(news.ended != nil && news.began != nil && news.isElsewhere)
        }
        #expect(listener.whole.count == 3)
        let later = listener.word.position(at: listener.time + 5) ?? -1
        #expect(abs(later - 5 - (position ?? 0)) < 0.001)
    }

    /// The same without a word from the Player, only that its position is back at 0.
    @Test func soIsOneThatNobodyAnnounces() {
        var listener = Listener()
        listener.hear("A")
        listener.time += 199
        listener.note(listener.word.hear(position: 199, at: listener.time))
        listener.time += 1.4
        let news = listener.note(listener.word.hear(position: 0.4, at: listener.time))
        #expect(news.ended != nil && news.began?.start == 1_200)
    }

    /// Somebody presses "Previous" in the middle of a Track. Music says that it is playing what it was playing.
    @Test func goingBackToTheStartIsAJump() {
        var listener = Listener()
        listener.hear("A")
        listener.time += 60
        let news = listener.hear("A")
        #expect(news.isElsewhere && news.ended == nil)
        #expect(listener.word.position(at: listener.time) == nil)
        listener.time += 200
        listener.hear("B")
        #expect(listener.whole == [200])
    }

    /// Music has said the same again, and there it was, when it was last asked, relative to where it would have been.
    /// Without an answer from this Track nobody knows, and it could be anything.
    @Test(
        arguments: [(0.4, true), (-0.9, true), (-59, false), (20, false), (nil, false)] as [(Double?, Bool)])
    func aConnectedPlayerThatRepeatsItselfWasAskedAMomentAgo(isOff: Double?, isNoNews: Bool) {
        var listener = Listener()
        listener.hear("Before")
        listener.time += 50
        listener.hear("A")
        listener.time += 60
        let asked = isOff.map { SongPlace(position: 59.3 + $0, time: listener.time - 0.7) }
        #expect((listener.hear("A", asked: asked) == PlayersWord.News()) == isNoNews)
        let position = listener.word.position(at: listener.time)
        #expect((position == nil) == (isOff == nil) && abs((position ?? 60) - 60 - (isOff ?? 0)) < 0.001)
        listener.time += 140
        listener.hear("B")
        #expect(listener.whole == (isNoNews ? [200] : []))
    }

    /// The app hears of Music for the first time, and not that the Track has been on for a while. It is told a minute later.
    @Test func whereItWasSaysWhetherItWasPlayedWhole() {
        for (position, isWhole) in [(60.0, true), (100, false)] {
            var listener = Listener()
            listener.hear("A")
            listener.time += 60
            let asked = SongPlace(position: position, time: listener.time)
            #expect(listener.hear("A", asked: asked) == PlayersWord.News())
            #expect((listener.word.play != nil) == isWhole)
            #expect(listener.word.position(at: listener.time) == position)
        }
    }

    /// The last answer is from before the Track began again. So is the one that the app has at hand until the next one comes.
    @Test func anAnswerFromBeforeTheLastWordIsOutOfDate() {
        var listener = Listener()
        listener.hear("A")
        listener.time += 200
        let asked = SongPlace(position: 199.4, time: listener.time - 0.6)
        listener.note(listener.word.hear(position: asked.position, at: asked.time))
        let news = listener.hear("A", asked: asked)
        #expect(news.ended != nil && news.began?.start == listener.time)
        listener.time += 0.01
        #expect(listener.hear("A", asked: asked) == PlayersWord.News())
        #expect(listener.word.hear(position: asked.position, at: asked.time) == PlayersWord.News())
        #expect(listener.word.play?.start == 1_200)
        // The other one's answer says nothing about Music.
        listener.time += 60
        listener.hear("Z", from: .spotify)
        listener.hear("A", asked: SongPlace(position: 5, time: listener.time))
        listener.hear("Z", isPlaying: false, from: .spotify)
        #expect(listener.word.position(at: listener.time) == nil)
    }

    // MARK: - Where it is

    @Test func theClockGoesOnFromWhatWasSaidLast() {
        var listener = Listener()
        #expect(listener.word.position(at: 1_000) == nil && listener.word.length == nil)
        listener.hear("Before")
        listener.time = 1_050
        listener.hear("A", length: 210)
        #expect(listener.word.position(at: 1_060) == 10 && listener.word.length == 210)
        listener.time = 1_070
        #expect(listener.hear("A", isPlaying: false, length: 210).isElsewhere)
        #expect(listener.word.position(at: 1_080) == nil && listener.word.playing == 0)
        listener.time = 1_100
        #expect(listener.hear("A", length: 210).isElsewhere)
        #expect(listener.word.position(at: 1_105) == 25)

        // A connected Player knows better, and a little better is no jump.
        #expect(!listener.word.hear(position: 25.75, at: 1_105).isElsewhere)
        #expect(listener.word.position(at: 1_106) == 26.75)
        #expect(listener.word.hear(position: 100, at: 1_106).isElsewhere)
        #expect(listener.word.position(at: 1_107) == 101)
        // The sound says that somebody has gone somewhere else.
        listener.word.correct(20, at: 1_110)
        #expect(listener.word.position(at: 1_111) == 21)
    }

    @Test func withTwoOfThemNobodyKnows() {
        var listener = Listener()
        listener.hear("Before")
        listener.hear("A")
        #expect(listener.hear("Z", from: .spotify).isElsewhere)
        #expect(listener.word.playing == 2 && listener.word.position(at: 1_010) == nil)
        #expect(!listener.word.hear(position: 80, at: 1_010).isElsewhere)
        listener.time = 1_020
        // The other one goes on where it was all the time.
        #expect(listener.hear(nil, from: .spotify).isElsewhere)
        #expect(listener.word.playing == 1 && listener.word.position(at: 1_030) == 30)
    }

    // MARK: - When it is asked

    /// The app has been started in the middle of a Track.
    @Test func anAnswerSaysWhoPlaysAndNotSinceWhen() {
        var listener = Listener()
        #expect(listener.ask("A") == PlayersWord.News())
        #expect(listener.word.playing == 1 && listener.word.play == nil)
        #expect(listener.word.position(at: 1_010) == nil)
        listener.time += 1
        #expect(listener.word.hear(position: 61, at: listener.time) == PlayersWord.News())
        #expect(listener.word.position(at: 1_011) == 71)
        // Its next broadcast is about the same Track.
        listener.time += 2
        #expect(!listener.hear("A", position: 63).isElsewhere && listener.word.length == 200)
        listener.time += 137
        #expect(listener.hear("B").began != nil && listener.whole.isEmpty)
        listener.time += 200
        listener.hear("C")
        #expect(listener.whole == [200])
    }

    /// Nobody has touched it since before the app was started. Whatever the other one plays, both are heard.
    @Test(arguments: [true, false])
    func onlyAnAnswerSaysThatTheOtherOnePlaysToo(isFirst: Bool) {
        var listener = Listener()
        listener.hear("Before")
        if isFirst { listener.ask("Z", .spotify) }
        listener.time += 50
        listener.hear("A")
        listener.time += 100
        if !isFirst { #expect(listener.ask("Z", .spotify).isElsewhere) }
        #expect(listener.word.playing == 2 && listener.word.play == nil)
        listener.time += 100
        listener.hear("B")
        #expect(listener.whole.isEmpty)
        // One that lies there paused or has nothing on isn't heard.
        listener = Listener()
        listener.ask(isFirst ? "Z" : nil, isPlaying: false, .spotify)
        listener.hear("A")
        listener.time += 200
        listener.hear("B")
        #expect(listener.whole == [200])
    }

    /// The app asks whenever system audio becomes the Source, and the answer can be older than the last notification.
    @Test func anAnswerDoesNotGetInTheWayOfWhatAPlayerSaysByItself() {
        var listener = Listener()
        listener.hear("Before")
        listener.time += 50
        listener.hear("A")
        for title in ["A", "Before", nil] {
            listener.time += 20
            #expect(listener.ask(title) == PlayersWord.News())
            #expect(listener.word.position(at: listener.time) == listener.time - 1_050)
        }
        listener.time = 1_250
        listener.hear("B")
        #expect(listener.whole == [200])
    }

    /// It has been lying there, paused at its start.
    @Test func aTrackThatWaitedAtItsStartCanBePlayedWhole() {
        var listener = Listener()
        listener.hear("A", isPlaying: false, position: 0, from: .spotify)
        listener.time += 500
        #expect(listener.hear("A", position: 0.1, from: .spotify).began != nil)
        listener.time += 200
        listener.hear("B", position: 0, from: .spotify)
        #expect(listener.whole == [200])
    }
}

#endif
