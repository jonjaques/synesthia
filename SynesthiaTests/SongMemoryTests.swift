import Foundation
import Synchronization
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// Song memory from a Player's word and the sound of the tap to the map on the canvas, with Players that play faster than
/// time goes by. Each of its parts has tests of its own.
///
/// One after the other, because they keep the main thread busy, and other tests need it too.
@Suite(.serialized)
struct SongMemoryTests {
    private static let a = StageSong("a")
    private static let b = StageSong("b", length: 45, period: 0.45)
    /// Long enough to go somewhere else in it.
    private static let long = StageSong("long", length: 110, period: 0.48)
    /// Two that could be `long` by their length. One has beats of its own, and the other is the same recording with another
    /// end.
    private static let twin = StageSong("twin", length: 112, period: 0.45)
    private static let cut = StageSong("cut", length: 112, period: 0.48)

    /// An app that has heard these songs once, and in which nothing plays any more.
    private static func stage(
        knowing songs: [StageSong], connected: [MediaPlayer] = [], _ name: String = #function
    ) async -> MemoryStage {
        let stage = await MemoryStage(connected: connected, test: name)
        for song in songs { await stage.play(song) }
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == songs.count && stage.analyst.asked == songs.count)
        return stage
    }

    // MARK: - The second time around

    /// Music doesn't say where in a Track it is, and Spotify does.
    @Test(arguments: [false, true])
    func aPlaylistIsKnownTheSecondTimeAround(says: Bool) async throws {
        let songs = try TestSong.all.map(StageSong.init)
        let stage = await MemoryStage(test: "\(#function).\(says)")
        stage.onStep = { #expect(stage.known == nil) }
        for song in songs {
            await stage.play(song, says: says)
            #expect(stage.listener.state(at: stage.time).clock.grids > 0)
        }
        for song in songs {
            stage.onStep = {}
            stage.begin(song, says: says)
            #expect(stage.known == nil)
            await stage.settle()
            // Two lookups, and each is about the six seconds before it.
            await stage.go(on: 11.5)
            #expect(stage.known == nil, "\(song.name)")
            await stage.go(on: 1.5)
            let map = try #require(stage.known).map
            #expect(try map.isOfTheSameSong(as: TestSong(name: song.name).map()))
            stage.onStep = { #expect(stage.isRight, "\(song.name)") }
            await stage.go(on: song.length - 13)
            // It is known, so its sound isn't needed.
            #expect(!stage.recorder.isRecording && stage.recorder.held == 0)
        }
        stage.onStep = {}
        stage.stop()
        await stage.settle()
        #expect(stage.known == nil)
        #expect(stage.files.count == 3 && stage.memory.count == 3 && stage.analyst.asked == 3)
    }

    /// The first Track that anybody hears of may have been going on for a while. So it is recognized after four lookups,
    /// and that isn't learned which has no beginning.
    @Test func aTrackThatWasAlreadyPlayingIsRecognizedAsWell() async {
        let stage = await Self.stage(knowing: [Self.long])
        stage.begin(Self.long, from: 30, by: .spotify)
        await stage.go(on: 23.5)
        #expect(stage.known == nil)
        await stage.go(on: 0.5)
        #expect(stage.isRight)
        await stage.go(on: 50)
        #expect(stage.isRight)

        stage.begin(Self.a, by: .spotify)
        await stage.settle()
        #expect(stage.files.count == 1)
    }

    /// The app is started in the middle of a Track. The Player doesn't say anything by itself until the next one, but it
    /// is connected. So it says what it is playing and where it is, and two lookups are enough.
    @Test func aConnectedPlayerThatWasAlreadyPlayingSaysWhereItIs() async {
        let stage = await Self.stage(knowing: [Self.long], connected: [.spotify])
        stage.beginInSilence(Self.long, from: 30, by: .spotify)
        stage.app.remote.askConnectedPlayers()
        await stage.wait { stage.app.nowPlayingObserver.current?.player == .spotify }
        await stage.go(on: 11.5)
        #expect(stage.known == nil)
        await stage.go(on: 1.5)
        #expect(stage.isRight && stage.finder.lookups == 2)
        // The answer comes again, and nothing changes.
        stage.onStep = { #expect(stage.isRight) }
        stage.app.remote.askConnectedPlayers()
        await stage.go(on: 30)
    }

    /// Spotify has been playing since before the app was started and has said nothing by itself. Then somebody starts
    /// Music as well.
    @Test(arguments: ["before", "in the middle of a Track"])
    func nothingIsLearnedWhileTheOtherPlayerPlaysOn(answers: String) async {
        let stage = await MemoryStage(connected: [.spotify], test: "\(#function).\(answers)")
        stage.players.change(.spotify) { $0.state = "kPSP" }
        if answers == "before" {
            stage.app.remote.askConnectedPlayers()
            await stage.wait { stage.app.nowPlayingObserver.current?.player == .spotify }
        }
        stage.begin(Self.a)
        await stage.go(on: 20)
        if answers != "before" {
            #expect(stage.recorder.held > 19)
            stage.app.remote.askConnectedPlayers()
            await stage.wait { stage.app.nowPlayingObserver.current?.player == .spotify }
        }
        #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
        await stage.go(on: Self.a.length - 20)
        for song in [Self.b, Self.a] { await stage.play(song) }
        stage.stop(.spotify)
        #expect(stage.files.isEmpty && stage.analyst.asked == 0)
        // By itself again.
        for song in [Self.b, Self.a] { await stage.play(song) }
        #expect(stage.files.count == 1)
    }

    /// Music is quit in the middle of a Track and has said nothing about it. It isn't the second Player after that.
    @Test func aPlayerThatIsQuitPlaysNoMore() async {
        let stage = await MemoryStage()
        stage.begin(Self.long)
        await stage.go(on: 20)
        #expect(stage.recorder.held > 19)
        stage.air.play(nil, from: 0, at: stage.time)
        stage.app.nowPlayingObserver.evict(bundleID: MediaPlayer.music.bundleID)
        #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
        for song in [Self.b, Self.a] { await stage.play(song, by: .spotify) }
        stage.stop(.spotify)
        await stage.settle()
        #expect(stage.files.count == 2)
    }

    /// With both of them nobody knows what is heard.
    @Test func nothingIsLookedUpWhileBothPlay() async {
        let stage = await Self.stage(knowing: [Self.long])
        stage.begin(Self.long)
        await stage.go(on: 13)
        #expect(stage.isRight)
        stage.report(Self.b, by: .spotify)
        #expect(stage.known == nil)
        let lookups = stage.finder.lookups
        await stage.go(on: 30)
        #expect(stage.finder.lookups == lookups && stage.known == nil)
        stage.report(Self.b, isPlaying: false, by: .spotify)
        await stage.go(on: 13)
        #expect(stage.isRight)
    }

    /// Music says that it is playing what it was playing. That can be the start of the Track again, or nothing at all, and
    /// one that is connected was asked a moment ago.
    @Test func aConnectedPlayerThatRepeatsItselfHasNotJumped() async {
        let stage = await MemoryStage(connected: [.music])
        stage.begin(Self.long)
        await stage.go(on: 60.4)
        stage.report(Self.long)
        #expect(stage.recorder.held > 59)
        await stage.go(on: Self.long.length - 60.4)
        // From its start again, and Music says that twice.
        stage.begin(Self.long)
        stage.report(Self.long)
        await stage.settle()
        #expect(stage.files.count == 1 && stage.recorder.isRecording)
        await stage.go(on: 13)
        #expect(stage.isRight && stage.finder.lookups == 2)
        stage.report(Self.long)
        stage.onStep = { #expect(stage.isRight) }
        await stage.go(on: 30)
        // Somebody has pressed "Previous".
        stage.onStep = {}
        stage.begin(Self.long)
        await stage.go(on: 0.5)
        #expect(stage.known == nil)
        await stage.go(on: 12.5)
        #expect(stage.isRight)
    }

    // MARK: - When nothing is learned

    private nonisolated static let reasons = [
        "nobody has said yes", "the flag is off", "a file plays", "the Demo Track plays",
        "a microphone listens",
        "system audio is stopped", "system audio hears everything", "nobody can see the canvas",
    ]

    /// With a file, the Demo Track and a microphone, that Source is live. `bySystemAudio` lets the sound come in the way of
    /// system audio, whatever the Source is. That should never happen, and nothing may come of it if it does.
    @Test(arguments: reasons, [false, true])
    func nothingIsLearned(while reason: String, bySystemAudio: Bool) async {
        let kind: AudioSourceKind =
            switch reason {
            case "a file plays": .audioFile
            case "the Demo Track plays": .demo
            case "a microphone listens": .inputDevice
            default: .systemAudio
            }
        let stage = await MemoryStage(
            kind, scope: reason == "system audio hears everything" ? .everything : .players,
            isOn: reason != "nobody has said yes", playerIntegration: reason != "the flag is off",
            test: "\(#function).\(reason).\(bySystemAudio)")
        stage.source = bySystemAudio ? .systemAudio : kind
        if reason == "system audio is stopped" {
            stage.app.toggleSource()
            await stage.wait { !stage.app.isLive }
        }
        if reason == "nobody can see the canvas" { stage.listener.rest(true) }
        func expectNothing() {
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording && !stage.memory.isLearning)
            #expect(!FileManager.default.fileExists(atPath: stage.folder.path))
        }
        stage.onStep = expectNothing
        for song in [Self.a, Self.b] { await stage.play(song) }
        stage.stop()
        await stage.settle()
        expectNothing()
        #expect(stage.analyst.asked == 0 && stage.finder.lookups == 0 && stage.memory.count == 0)

        // The same app learns as soon as the reason is gone.
        stage.onStep = {}
        switch reason {
        case "nobody has said yes": stage.memory.isOn = true
        case "system audio is stopped":
            stage.app.toggleSource()
            await stage.wait { stage.app.isLive }
        case "system audio hears everything":
            stage.app.systemAudioScope = .players
            await stage.wait { stage.app.hearsOnlyPlayers }
        case "nobody can see the canvas": stage.listener.rest(false)
        default: return
        }
        stage.memory.look()
        for song in [Self.a, Self.b] { await stage.play(song) }
        #expect(stage.files.count == 1)
    }

    @Test func onlySystemAudioHasARecorderBehindIt() async {
        let app = await MemoryStage().app
        for kind in AudioSourceKind.allCases {
            #expect((app.source(for: kind).intake.recorder != nil) == (kind == .systemAudio), "\(kind)")
        }
        let shipped = SongClock(source: .systemAudio, playerIntegration: false)
        #expect(shipped.intake(for: .systemAudio, analyzer: AudioAnalyzer()).recorder == nil)
    }

    /// Everything that can come between, and none of it lasts.
    private nonisolated static let mishaps = [
        "it is skipped", "it is paused", "both Players play", "somebody jumps",
        "somebody jumps a little, again and again", "a moment of sound is missing",
        "nobody sees the canvas for a moment", "system audio hears everything for a moment",
        "system audio stops for a moment", "somebody chooses another Source for a moment",
        "the Player doesn't say how long it is",
    ]

    @Test(arguments: mishaps)
    func aTrackIsNotLearned(if mishap: String) async {
        let stage = await MemoryStage(
            connected: mishap.hasPrefix("somebody jumps") ? [.music] : [], test: "\(#function).\(mishap)")
        await stage.play(Self.b)
        #expect(stage.files.isEmpty)
        stage.begin(Self.a)
        await stage.settle()
        #expect(stage.files.count == 1 && stage.recorder.isRecording)

        let length = Self.a.length
        await stage.go(on: 15)
        #expect(stage.recorder.held > 14)
        switch mishap {
        case "it is skipped": break
        case "it is paused":
            stage.pause(Self.a)
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
            await stage.go(on: 3)
            stage.begin(Self.a, from: 15)
            await stage.go(on: length - 15)
        case "both Players play":
            stage.report(Self.b, by: .spotify)
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
            await stage.go(on: 10)
            stage.report(Self.b, isPlaying: false, by: .spotify)
            await stage.go(on: length - 25)
        case "somebody jumps":
            // To and fro, so that it takes as long as it is. A connected Player says where it is all the time.
            await stage.go(on: 1)
            stage.jump(to: 26)
            await stage.go(on: 2)
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
            stage.jump(to: 18)
            await stage.go(on: length - 18)
        case "somebody jumps a little, again and again":
            for step in 1...3 {
                #expect(stage.recorder.isRecording)
                stage.jump(to: 15 + 1.4 * Double(step) - 0.5)
                await stage.go(on: 0.5)
            }
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
            await stage.go(on: length - 19.2)
        case "a moment of sound is missing":
            stage.air.play(nil, from: 0, at: stage.time)
            await stage.go(on: 0.5)
            stage.air.play(Self.a, from: 15.5, at: stage.time)
            await stage.go(on: length - 15.5)
        case "nobody sees the canvas for a moment":
            stage.listener.rest(true)
            stage.memory.look()
            #expect(stage.recorder.held == 0)
            stage.listener.rest(false)
            await stage.go(on: length - 15)
        case "system audio hears everything for a moment":
            stage.app.systemAudioScope = .everything
            // At once, and not when the tap has followed.
            #expect(stage.recorder.held == 0)
            stage.app.systemAudioScope = .players
            await stage.wait { stage.app.hearsOnlyPlayers }
            await stage.go(on: length - 15)
        case "system audio stops for a moment":
            stage.app.toggleSource()
            await stage.wait { !stage.app.isLive }
            stage.memory.look()
            #expect(stage.recorder.held == 0)
            stage.app.toggleSource()
            await stage.wait { stage.app.isLive }
            await stage.go(on: length - 15)
        case "somebody chooses another Source for a moment":
            // There is no file, so nothing is played.
            stage.app.sourceKind = .audioFile
            // At once, and not when system audio has stopped.
            #expect(stage.recorder.held == 0 && stage.app.isLive)
            await stage.wait { !stage.app.isLive && stage.app.songClock.source == .audioFile }
            stage.app.sourceKind = .systemAudio
            await stage.wait { stage.app.isLive }
            await stage.go(on: length - 15)
        default:
            // The Player forgets it this time.
            stage.begin(StageSong("c"))
            await stage.settle()
            stage.app.nowPlayingObserver.hear(
                PlayerReport(
                    .track(
                        NowPlayingTrack(title: "?", artist: "", album: "", identity: "", isPlaying: true)),
                    at: stage.time),
                from: .music)
            #expect(!stage.recorder.isRecording)
            await stage.go(on: length)
        }
        let next = StageSong("next", length: 35)
        stage.begin(next)
        await stage.settle()
        #expect(stage.files.count == 1 && stage.analyst.asked == 1)

        // The next one is.
        await stage.go(on: next.length)
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 2 && stage.analyst.asked == 2)
    }

    // MARK: - One at a time

    /// Music Understanding can take for ever. With somebody talking it once did for more than seven minutes.
    @Test func anAnalysisThatTakesTooLongIsGivenUp() async throws {
        let stage = await MemoryStage()
        stage.analyst.hold()
        await stage.play(Self.b)
        stage.begin(Self.long)
        await stage.wait { stage.analyst.waiting == 1 }
        let recording = try #require(stage.analyst.recording)
        await stage.go(on: 59)
        #expect(stage.memory.isLearning && recording.length > 44)
        await stage.go(on: 2)
        #expect(!stage.memory.isLearning && recording.length == 0)
        await stage.wait { stage.analyst.cancelled == 1 }
        stage.analyst.letGo()
        await stage.idle()
        #expect(stage.files.isEmpty)
        // The Track that has begun meanwhile has lost nothing by it.
        await stage.go(on: Self.long.length - 61)
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 1 && stage.analyst.asked == 2)
    }

    /// A short Track is over before the one before it has been analyzed. There are never two that wait for that.
    @Test func theNextTrackPutsAnEndToTheAnalysisOfTheLast() async throws {
        let stage = await MemoryStage()
        stage.analyst.hold()
        await stage.play(Self.b)
        stage.begin(Self.a)
        await stage.wait { stage.analyst.waiting == 1 }
        let first = try #require(stage.analyst.recording)
        await stage.go(on: Self.a.length)
        #expect(first.length > 44 && stage.memory.isLearning)
        stage.stop()
        #expect(first.length == 0)
        await stage.wait { stage.analyst.cancelled == 1 && stage.analyst.waiting == 2 }
        #expect(stage.memory.isLearning && stage.analyst.recording?.length ?? 0 > 39)
        // Only the second one comes to anything, although neither has noticed that it was cancelled.
        stage.analyst.letGo()
        await stage.settle()
        await stage.idle()
        #expect(stage.files.count == 1 && stage.memory.count == 1)
        stage.begin(Self.a)
        await stage.go(on: 13)
        #expect(stage.isRight)
    }

    // MARK: - Wrong answers

    /// The first lookups find something that isn't so. `lies` says what, from what is true.
    private static func lie(
        _ count: Int, to stage: MemoryStage,
        _ lie: @escaping @Sendable (MadeUpFinder.Place) -> MadeUpFinder.Place
    ) {
        let left = Mutex(count)
        let air = stage.air
        stage.finder.hear { time in
            guard let truth = air.answer(to: time) else { return nil }
            let isLying = left.withLock { left in
                left -= 1
                return left >= 0
            }
            return isLying ? lie(truth) : truth
        }
    }

    private nonisolated static let lies:
        [(name: String, tell: @Sendable (MadeUpFinder.Place) -> MadeUpFinder.Place)] = [
            ("the right song at a wrong place", { ($0.name, $0.position + 16) }),
            ("another song at the likely place", { ("a", $0.position) }),
            ("another song at the likely place, and it is as long", { ("twin", $0.position) }),
            // Two in a row would do for this one, as long as nothing is known. Nobody can hear that it is wrong.
            ("another cut of the song at the likely place", { ("cut", $0.position) }),
        ]

    /// The Player says where the music is, or has never been heard of before.
    @Test(arguments: lies.dropLast().map(\.name), [true, false])
    func threeWrongAnswersInARowChangeNothing(_ name: String, playerSays: Bool) async throws {
        let stage = await Self.stage(
            knowing: [Self.a, Self.twin, Self.long], "\(#function).\(name).\(playerSays)")
        try Self.lie(3, to: stage, #require(Self.lies.first { $0.name == name }).tell)
        let start = stage.time
        stage.onStep = {
            guard stage.time - start < 24 else { return }
            #expect(stage.known == nil)
            // The Beat Clock carries on.
            #expect(stage.time - start < 6 || stage.listener.state(at: stage.time).clock.grids > 0)
        }
        stage.begin(Self.long, by: playerSays ? .music : .spotify)
        await stage.go(on: 18)
        #expect(stage.finder.lookups >= 3)
        // And the right ones are taken as if nothing had happened.
        await stage.go(on: playerSays ? 12 : 24)
        #expect(stage.isRight)
    }

    /// The same while the right map goes along.
    @Test(arguments: lies.map(\.name), [true, false])
    func neitherDoTheyWhenTheSongIsKnown(_ name: String, playerSays: Bool) async throws {
        let stage = await Self.stage(
            knowing: [Self.a, Self.twin, Self.cut, Self.long], "\(#function).\(name).\(playerSays)")
        stage.begin(Self.long, by: playerSays ? .music : .spotify)
        await stage.go(on: 25)
        #expect(stage.isRight)
        try Self.lie(3, to: stage, #require(Self.lies.first { $0.name == name }).tell)
        stage.onStep = { #expect(stage.isRight) }
        await stage.go(on: 60)
        #expect(stage.known?.leaps == 0)
    }

    // MARK: - Jumps

    /// How the app hears of a jump, and how many lookups it takes after it.
    private nonisolated static let jumps = [
        ("the Player says where it is now", 2), ("the Player is connected", 2),
        ("the Player only says that it plays", 4),
        ("nobody says anything", 4), ("nobody says anything, and it lands on a beat", 4),
    ]

    @Test(arguments: jumps)
    func afterAJumpTheMapComesBackAtTheRightPlace(when: String, lookups: Int) async throws {
        let stage = await Self.stage(
            knowing: [Self.long], connected: when == "the Player is connected" ? [.music] : [],
            "\(#function).\(when)")
        stage.begin(Self.long)
        await stage.go(on: 20)
        #expect(stage.isRight)

        // 62 beats and a half, so that the Readings notice as well, or 63, and nobody can.
        let landsOnABeat = when.hasSuffix("on a beat")
        let place = 20 + 0.48 * (landsOnABeat ? 63 : 62.5)
        stage.jump(to: place)
        switch when {
        case "the Player says where it is now": stage.report(Self.long, at: place)
        case "the Player only says that it plays": stage.report(Self.long)
        default: break
        }
        let (start, before) = (stage.time, stage.finder.lookups)
        let isSaid = !when.hasPrefix("nobody")
        var isBack: (since: Double, lookups: Int)?
        stage.onStep = {
            let since = stage.time - start
            if isBack == nil, stage.isRight { isBack = (since, stage.finder.lookups - before) }
            // Whoever hasn't been told goes on with the map until the Readings are against it, if they ever are.
            if isBack == nil, isSaid || since > 14 && !landsOnABeat {
                #expect(stage.known == nil, "\(since)")
                #expect(stage.listener.state(at: stage.time).clock.grids > 0)
            }
            if isBack != nil { #expect(stage.isRight) }
        }
        await stage.go(on: 45)
        let (since, took) = try #require(isBack)
        #expect(took == lookups && since < 6 * Double(lookups) + 2)
    }

    /// A lookup is under way when the music goes on somewhere else. Its answer is about what was before that, and would
    /// make it three lookups after that instead of four.
    @Test func anAnswerThatComesAfterAJumpDoesNotCount() async {
        let stage = await Self.stage(knowing: [Self.long])
        stage.begin(Self.long)
        await stage.go(on: 11.5)
        stage.finder.hold()
        await stage.go(on: 0.5)
        #expect(stage.finder.waiting == 1)
        // For all that anybody knows, this is a jump.
        stage.report(Self.long)
        stage.finder.letGo()
        await stage.idle()
        await stage.go(on: 23.5)
        #expect(stage.known == nil)
        await stage.go(on: 0.5)
        #expect(stage.isRight)
    }

    /// Nobody has reported a jump, and the sound has given it away. What the Player said before that is worth nothing now,
    /// so a wrong place that agrees with it doesn't take over after two lookups.
    @Test func whatThePlayerSaidBeforeAJumpCountsNoMore() async {
        let stage = await Self.stage(knowing: [Self.long])
        stage.begin(Self.long)
        await stage.go(on: 13)
        let distance = 0.48 * 63
        stage.jump(to: 13 + distance)
        await stage.go(on: 26)
        #expect(stage.isRight)
        Self.lie(3, to: stage) { ($0.name, $0.position - distance) }
        stage.onStep = { #expect(stage.isRight) }
        await stage.go(on: 25)
    }

    // MARK: - Forgetting

    private nonisolated static let moments = [
        "a Track is being recorded", "one is being analyzed", "a map goes along",
    ]

    /// Off and forgotten means at once, whatever is going on. Then it goes wrong in the worst way: the analysis doesn't
    /// notice that nobody wants it any more, and comes back with a result.
    @Test(arguments: ["the switch", "the button"], moments)
    func forgettingLeavesNothing(by way: String, while moment: String) async throws {
        let stage = await Self.stage(knowing: [Self.long], "\(#function).\(way).\(moment)")
        let isAnalyzing = moment == "one is being analyzed"
        if isAnalyzing { stage.analyst.hold() }
        stage.begin(moment == "a map goes along" ? Self.long : Self.a)
        await stage.go(on: 20)
        switch moment {
        case "a Track is being recorded": #expect(stage.recorder.held > 19)
        case "a map goes along": #expect(stage.isRight)
        default:
            await stage.go(on: 20)
            stage.begin(Self.b)
            await stage.wait { stage.analyst.waiting == 1 }
            #expect(stage.memory.isLearning && stage.analyst.recording!.length > 39)
            await stage.go(on: 5)
        }

        if way == "the switch" { stage.memory.isOn = false } else { stage.memory.forget() }
        func expectNothing() {
            #expect(!FileManager.default.fileExists(atPath: stage.folder.path))
            #expect(stage.recorder.held == 0 && !stage.recorder.isRecording)
            #expect(stage.analyst.recording?.length == 0)
            #expect(!stage.memory.isLearning && stage.memory.count == 0 && stage.known == nil)
        }
        expectNothing()
        if isAnalyzing {
            await stage.wait { stage.analyst.cancelled == 1 }
            stage.analyst.letGo()
        }
        await stage.idle()
        expectNothing()
        #expect(stage.memory.isOn == (way == "the button"))
        #expect(stage.settings.store.bool(forKey: "remembersSongs") == (way == "the button"))

        // Whoever has only forgotten goes on with the next song, and has never heard any of them.
        let asked = stage.analyst.asked
        for song in [Self.long, Self.b] {
            stage.begin(song)
            if way == "the switch" { stage.onStep = expectNothing }
            await stage.go(on: song.length)
        }
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == (way == "the button" ? 2 : 0))
        #expect(stage.analyst.asked == asked + (way == "the button" ? 2 : 0))
    }

    /// The songs stay, and nothing goes on.
    @Test func itRestsWhileNobodyCanSeeTheCanvas() async {
        let stage = await Self.stage(knowing: [Self.long])
        stage.analyst.hold()
        await stage.play(Self.a)
        stage.begin(Self.long)
        await stage.wait { stage.analyst.waiting == 1 }
        await stage.go(on: 13)
        #expect(stage.isRight && stage.memory.isLearning)
        // As when the window goes behind another one, which the app waits three seconds for.
        let canvas = NSObject()
        stage.app.setCanvas(ObjectIdentifier(canvas), isVisible: true)
        stage.app.setCanvas(ObjectIdentifier(canvas), isVisible: false)
        await stage.wait { stage.listener.isResting }
        #expect(!stage.memory.isLearning && stage.analyst.recording?.length == 0 && stage.known == nil)
        #expect(!stage.memory.store.isUpToDate)
        await stage.wait { stage.analyst.cancelled == 1 }
        stage.analyst.letGo()
        let lookups = stage.finder.lookups
        await stage.go(on: 30)
        #expect(stage.finder.lookups == lookups && stage.files.count == 1 && stage.known == nil)

        stage.app.setCanvas(ObjectIdentifier(canvas), isVisible: true)
        await stage.go(on: 13)
        #expect(stage.isRight)
    }

    // MARK: - What is kept

    @Test func thereAreNoNamesAndNoSoundInTheFolder() async throws {
        let stage = await Self.stage(knowing: [Self.long])
        let names = ["The title of", "Its artist", "Its album"].map { Data($0.utf8) }
        #expect(stage.files.map(\.pathExtension) == ["song"])
        for file in stage.files {
            #expect(UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil)
            let data = try Data(contentsOf: file)
            for name in names { #expect(data.firstRange(of: name) == nil) }
            // The shortest sound that anybody would call one takes ten times as much.
            #expect(Double(data.count) < 400 * Self.long.length)
        }
        #expect(!"\(stage.settings.store.dictionaryRepresentation())".contains("The title of"))
        #expect(stage.recorder.held == 0 && stage.analyst.recording?.length == 0)
    }

    /// Its lookups found nothing while it was playing. So it was recorded once more, and its Recording gives it away.
    @Test func aSongThatWasNotRecognizedIsStillNotLearnedTwice() async throws {
        let stage = await Self.stage(knowing: [Self.long])
        let file = try #require(stage.files.first)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        stage.finder.hear { [air = stage.air] in $0 > 1_000 ? nil : air.answer(to: $0) }
        stage.begin(Self.long)
        await stage.go(on: Self.long.length)
        #expect(stage.known == nil && stage.recorder.held > 109)
        stage.stop()
        await stage.settle()
        #expect(stage.files == [file] && stage.analyst.asked == 1)
        // But it has been heard again.
        let after = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        #expect(try #require(after) > #require(before))
    }

    /// Somebody plays the long version of a song that is remembered in a short one. They sound alike, so the short one's
    /// map goes along until the other one has been learned as well.
    @Test func aLongerVersionIsAnotherSong() async {
        let edit = StageSong("edit", length: 60, period: 0.48)
        let stage = await Self.stage(knowing: [edit])
        stage.finder.hear { [air = stage.air] in air.answer(to: $0).map { ("edit", $0.position) } }
        stage.begin(Self.long)
        await stage.go(on: 25)
        #expect(stage.known?.map.length == 60 && stage.recorder.held > 24)
        await stage.go(on: Self.long.length - 25)
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 2 && stage.analyst.asked == 2)
        for song in [Self.long, edit] {
            stage.begin(song)
            await stage.go(on: 13)
            #expect(stage.isRight, "\(song.name)")
        }
    }

    @Test func whatIsTooShortIsNotLearned() async {
        let stage = await MemoryStage()
        for length in [29.0, 31] { await stage.play(StageSong("\(length)", length: length)) }
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 1 && stage.analyst.asked == 1)
        stage.begin(StageSong("31.0", length: 31))
        await stage.go(on: 13)
        #expect(stage.isRight)
    }

    /// Somebody hears the first song again. So the second goes when there is no more room, although it came later.
    @Test func theSongNotHeardForLongestMakesRoom() async {
        let stage = await MemoryStage(capacity: 2)
        for song in [Self.a, Self.b, Self.a, Self.long] {
            await stage.play(song)
            // The files are dated by the day outside.
            try? await Task.sleep(for: .milliseconds(20))
        }
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 2 && stage.memory.count == 2)
        stage.begin(Self.b)
        await stage.go(on: 30)
        #expect(stage.known == nil)
        for song in [Self.a, Self.long] {
            stage.begin(song)
            await stage.go(on: 13)
            #expect(stage.isRight, "\(song.name)")
        }
    }

    /// The place is right and a Drop that the map has promised still doesn't come. Then the map is wrong, and it is made
    /// anew.
    @Test func aMapThatBreaksItsPromiseIsLearnedAgain() async throws {
        let map = try TestSong(name: "house").map()
        let song = StageSong("house", length: map.length, beats: map.beats)
        let stage = await MemoryStage()
        let store = stage.memory.store
        let wrong = store.add(LearnedSong(map: map, signature: Data("house".utf8)), with: store.ticket)
        await stage.play(song)
        #expect(stage.known == nil && stage.memory.count == 0 && stage.files.isEmpty)
        for _ in 0..<2 { await stage.play(song) }
        let drops = try #require(stage.known).map.drops
        #expect(!map.drops.isEmpty && drops.isEmpty && wrong != nil && stage.files.count == 1)
    }

    /// Somebody turns the Player all the way down while the Drop goes by, or right after it has begun. That isn't the map's
    /// fault.
    @Test(arguments: [-2, 0.1])
    func aDropThatNobodyCouldHearBreaksNoPromise(from start: Double) async throws {
        let song = try StageSong(TestSong(name: "house"))
        let stage = await Self.stage(knowing: [song], "\(#function).\(start)")
        let drop = try #require(try TestSong(name: "house").map().drops.first)
        stage.begin(song)
        await stage.go(on: drop + start)
        #expect(stage.isRight)
        stage.onStep = { #expect(stage.isRight) }
        stage.isMuted = true
        await stage.go(on: 6)
        stage.isMuted = false
        await stage.go(on: 20)
        #expect(stage.files.count == 1 && stage.memory.count == 1)
    }

    // MARK: - Consent

    /// Whoever can be asked reads what is kept wherever the app says something about the sound. macOS's dialog says so too,
    /// and `scripts/check-build.sh` looks at that. An app that ships says what is true of it.
    @Test func whatIsKeptIsSaidWhereverSomebodyAsks() {
        for remembers in [true, false] {
            let card = PrivacyPermission.whatIsKept(remembersSongs: remembers)
            let sheet = "\(WelcomeView.whatIsKept(remembersSongs: remembers))"
            for word in ["Remember Songs", "a fingerprint of", "a map of its beats"] {
                #expect(card.contains(word) == remembers && sheet.contains(word) == remembers, "\(word)")
            }
            #expect(card.contains("It is never saved or sent anywhere."))
            #expect(sheet.contains("nothing is saved or uploaded") == !remembers)
            if remembers == PlayerIntegration.isOn {
                #expect(PrivacyPermission.systemAudio.explanation.hasSuffix(card))
            }
        }
    }

    @Test func itIsOfferedOnceAfterTheFirstTrackThatWasPlayedWhole() async {
        let stage = await MemoryStage(scope: .everything, isOn: false)
        stage.begin(Self.a)
        await stage.go(on: 20)
        stage.begin(Self.b)
        await stage.go(on: Self.b.length)
        // The first was skipped, and the second isn't over yet.
        #expect(!stage.memory.isAsking)
        stage.begin(Self.a)
        #expect(stage.memory.isAsking && stage.app.systemAudioScope == .everything)
        await stage.go(on: 20)
        #expect(stage.memory.isAsking && stage.recorder.held == 0 && stage.files.isEmpty)

        stage.memory.answer(true)
        #expect(!stage.memory.isAsking && stage.memory.isOn && stage.app.systemAudioScope == .players)
        await stage.wait { stage.app.hearsOnlyPlayers }
        // Nothing of the Track that is playing, whose beginning nobody has heard with that in mind.
        await stage.go(on: 20)
        #expect(stage.recorder.held == 0)
        for song in [Self.b, Self.a] { await stage.play(song) }
        #expect(stage.files.count == 1 && !stage.memory.isAsking)

        stage.memory.isOn = false
        for song in [Self.b, Self.a] { await stage.play(song) }
        #expect(!stage.memory.isAsking && stage.files.isEmpty)
    }

    @Test func aNoIsFinal() async {
        let stage = await MemoryStage(scope: .everything, isOn: false)
        await stage.play(Self.a)
        stage.begin(Self.b)
        #expect(stage.memory.isAsking)
        stage.memory.answer(false)
        #expect(!stage.memory.isAsking && !stage.memory.isOn && stage.app.systemAudioScope == .everything)
        await stage.go(on: Self.b.length)
        await stage.play(Self.a)
        #expect(!stage.memory.isAsking)

        // Also after the next launch.
        let next = await MemoryStage(settings: stage.settings)
        for song in [Self.a, Self.b, Self.a] { await next.play(song) }
        #expect(!next.memory.isAsking && !next.memory.isOn && next.files.isEmpty)
    }

    /// Whoever sees it and lets it be isn't asked again after the next launch. While the badge is faded out nobody has
    /// seen it.
    @Test(arguments: [true, false])
    func anOfferThatSomebodyHasSeenWasTheOnlyOne(isSeen: Bool) async {
        let stage = await MemoryStage(scope: .everything, isOn: false, test: "\(#function).\(isSeen)")
        // Before there is one, there is nothing to see.
        stage.memory.offerIsSeen()
        await stage.play(Self.a)
        stage.begin(Self.b)
        #expect(stage.memory.isAsking)
        if isSeen { stage.memory.offerIsSeen() }
        // It stays until somebody answers.
        await stage.go(on: Self.b.length)
        await stage.play(Self.a)
        #expect(stage.memory.isAsking)

        let next = await MemoryStage(settings: stage.settings)
        for song in [Self.a, Self.b, Self.a] { await next.play(song) }
        #expect(next.memory.isAsking == !isSeen && !next.memory.isOn)
    }

    /// Whoever has turned it on in Settings has nothing left to be asked.
    @Test func theSwitchIsAnAnswerToo() async {
        let stage = await MemoryStage(scope: .everything, isOn: false)
        stage.memory.isOn = true
        #expect(stage.app.systemAudioScope == .players)
        stage.memory.isOn = false
        for song in [Self.a, Self.b] { await stage.play(song) }
        #expect(!stage.memory.isAsking)
    }

    @Test(arguments: ["the flag is off", "a file plays", "nobody can see the canvas"])
    func nothingIsOffered(while reason: String) async {
        let stage = await MemoryStage(
            reason == "a file plays" ? .audioFile : .systemAudio, scope: .everything, isOn: false,
            playerIntegration: reason != "the flag is off", test: "\(#function).\(reason)")
        if reason == "nobody can see the canvas" { stage.listener.rest(true) }
        for song in [Self.a, Self.b, Self.a] { await stage.play(song) }
        #expect(!stage.memory.isAsking)
    }

    // MARK: - In the app

    /// The app around these tests is the local build that somebody uses, with the songs it remembers.
    @Test func theAppThatHostsTheTestsLeavesTheSongsAlone() {
        #expect(!AppState.shared.songMemory.isLooking)
        #expect(AppState.shared.songMemory.store.folder != SongStore.folder)
    }

    /// The other tests look by hand. In the app nobody does.
    @Test func onceStartedItLooksByItself() async {
        let stage = await MemoryStage()
        var looks = 0
        let surroundings = stage.memory.surroundings
        stage.memory.surroundings = {
            looks += 1
            return surroundings()
        }
        await stage.idle()
        #expect(looks == 0 && !stage.memory.isLooking)
        stage.memory.start()
        await stage.wait { looks > 2 }
        stage.memory.isOn = false
        #expect(!stage.memory.isLooking)
        looks = 0
        try? await Task.sleep(for: .milliseconds(1_200))
        #expect(looks == 0)
        stage.memory.isOn = true
        await stage.wait { looks > 2 }
        stage.memory.isOn = false
    }

    /// The app was stopped in the middle of forgetting, or it has songs from the last time and nobody is playing anything.
    @Test(arguments: [true, false])
    func itComesUpWithTheSongsThatItMayHave(isOn: Bool) async throws {
        let stage = await MemoryStage(scope: .everything, isOn: isOn, test: "\(#function).\(isOn)")
        let before = SongStore(folder: stage.folder, finder: stage.finder)
        let map = try TestSong(name: "house").map()
        for name in ["a", "b"] {
            before.add(LearnedSong(map: map, signature: Data(name.utf8)), with: before.ticket)
        }
        #expect(stage.files.count == 2 && stage.memory.count == 0)
        stage.memory.start()
        await stage.wait {
            isOn
                ? stage.memory.count == 2 : !FileManager.default.fileExists(atPath: stage.folder.path)
        }
        await stage.idle()
        #expect(stage.files.count == (isOn ? 2 : 0) && stage.memory.count == stage.files.count)
        // Or it would go on looking.
        stage.memory.isOn = false
    }

    // MARK: - With the real ones

    /// Music Understanding and ShazamKit instead of the made-up ones. A runner on CI would have to prepare the models
    /// every time.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func theRealOnesKnowThePlaylistToo() async throws {
        let songs = try TestSong.all.map(StageSong.init)
        let stage = await MemoryStage(isReal: true)
        for song in songs { await stage.play(song) }
        stage.stop()
        await stage.settle()
        #expect(stage.files.count == 3)
        for song in songs {
            stage.begin(song)
            await stage.go(on: 30)
            #expect(stage.isRight, "\(song.name)")
            stage.onStep = { #expect(stage.isRight, "\(song.name)") }
            await stage.go(on: song.length - 30)
            stage.onStep = {}
        }
    }
}

#endif
