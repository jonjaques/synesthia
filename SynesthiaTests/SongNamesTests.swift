import AppKit
import Foundation
import OSLog
import QuartzCore
import ShazamKit
import Synchronization
import Testing

@testable import Synesthia

// In an `#if`, because the code it tests is. `PlayerIntegrationTests` fails if the test target ever loses the
// condition, so these can't vanish without a word.
#if PLAYER_INTEGRATION

/// When Shazam is asked, and what becomes of an answer. Everything here is a value that is told what time it is.
struct NameSearchTests {
    /// Somebody who looks once a second while a song goes on, and has an answer for every question.
    private struct Evening {
        var search = NameSearch()
        var now: NameSearch.Situation
        var time = 1_000.0
        /// When there were questions, in seconds since the song began.
        var asked: [Double] = []
        var answer: (NameSearch.Question) -> NameSearch.Answer? = { _ in .unknown }
        private let start = 1_000.0

        init(_ surroundings: NameSearch.Surroundings = .init(source: .systemAudio)) {
            now = .init(surroundings: surroundings, heard: .init(song: 1, grids: 1, length: 0, silence: 0))
        }

        mutating func go(on seconds: Int) {
            for _ in 0..<seconds {
                time += 1
                // The listener has 16 seconds and no more.
                if now.heard.silence < 1 { now.heard.length = min(now.heard.length + 1, 16) }
                search.see(now, at: time)
                guard let question = search.question(about: 12, at: time) else { continue }
                asked.append(time - start)
                if let answer = answer(question) { search.take(answer, to: question, at: time) }
            }
        }
    }

    private nonisolated static let song = SongName(title: "A", artist: "Somebody", page: nil)
    private nonisolated static let other = SongName(title: "B", artist: "Somebody else", page: nil)
    private nonisolated static let hour = 3_600

    // MARK: - Nothing is asked

    /// Each of them is the one thing that keeps it from asking, and without it there would be questions.
    private nonisolated static let reasons:
        [(name: String, change: @Sendable (inout NameSearch.Situation) -> Void)] = [
            ("the switch is off", { $0.isSwitchedOn = false }),
            ("the flag is off", { $0.playerIntegration = false }),
            ("a Player says that it is playing", { $0.surroundings.playerIsPlaying = true }),
            ("system audio hears only the Players", { $0.surroundings.hearsOnlyPlayers = true }),
            ("the Source is a file", { $0.surroundings.source = .audioFile }),
            ("the Source is the Demo Track", { $0.surroundings.source = .demo }),
            ("it is silent", { $0.heard.silence = 1 }),
            ("nobody can see the badge", { $0.isResting = true }),
        ]

    @Test(arguments: reasons.map(\.name))
    func nothingIsAsked(while reason: String) throws {
        let change = try #require(Self.reasons.first { $0.name == reason }).change
        var evening = Evening()
        change(&evening.now)
        evening.go(on: Self.hour)
        #expect(evening.asked.isEmpty)

        // And it begins again once the reason is gone, with sound from after that.
        evening.now = Evening().now
        evening.go(on: 20)
        #expect(evening.asked == [Double(Self.hour) + 13])
    }

    /// The other way round: somebody is asked about, and then the reason comes along.
    @Test(arguments: reasons.map(\.name))
    func nothingMoreIsAsked(once reason: String) throws {
        var evening = Evening()
        evening.go(on: 20)
        #expect(evening.asked.count == 1)
        try #require(Self.reasons.first { $0.name == reason }).change(&evening.now)
        evening.go(on: Self.hour)
        #expect(evening.asked.count == 1)
    }

    /// Music that a microphone hears can come from this Mac's own speakers, and then the Player knows.
    @Test(arguments: [true, false])
    func aMicrophoneIsForShazamUnlessAPlayerPlays(isPlaying: Bool) {
        var evening = Evening(.init(source: .inputDevice, playerIsPlaying: isPlaying))
        evening.go(on: 20)
        #expect(evening.asked.isEmpty == isPlaying)
    }

    // MARK: - When it is asked

    @Test func itWaitsForEnoughSound() {
        var evening = Evening()
        evening.go(on: 12)
        #expect(evening.asked.isEmpty)
        evening.go(on: 1)
        #expect(evening.asked == [13])
    }

    /// Whatever comes of the first question: Shazam doesn't know the song, it can't be reached, or it never answers.
    /// None of that is asked more often than the others.
    @Test(arguments: [NameSearch.Answer.unknown, .nothing, nil])
    func thereAreThreeTriesAndNoMore(answer: NameSearch.Answer?) {
        var evening = Evening()
        evening.answer = { _ in answer }
        evening.go(on: 5 * Self.hour)
        #expect(evening.asked == [13, 43, 73])
        #expect(evening.search.name == nil)
        // Another song gets three of its own.
        evening.now.heard = .init(song: 2, grids: 1, length: 0, silence: 0)
        evening.asked = []
        evening.go(on: Self.hour)
        #expect(evening.asked == [13, 43, 73].map { $0 + Double(5 * Self.hour) })
    }

    @Test func anAnswerIsGoodForThreeMinutes() {
        var evening = Evening()
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 700)
        #expect(evening.asked == [13, 193, 373, 553])
        #expect(evening.search.name == Self.song)
    }

    /// The second try knows it, and the pause goes from there.
    @Test func aLaterTryCounts() {
        var evening = Evening()
        var count = 0
        evening.answer = { _ in
            count += 1
            return count == 1 ? .unknown : .song(Self.song)
        }
        evening.go(on: 300)
        #expect(evening.asked == [13, 43, 223])
    }

    /// Shazam knows nothing about the first song on a record. The next one begins after a gap that is too short to end
    /// it, and the Beat Clock finds another beat.
    @Test func anotherBeatIsWorthOneMore() {
        var evening = Evening()
        evening.go(on: 100)
        #expect(evening.asked == [13, 43, 73])
        // Too soon. A song can have more than one grid before the clock is sure.
        evening.now.heard.grids += 1
        evening.go(on: 152)
        #expect(evening.asked.count == 3)
        evening.go(on: 248)
        #expect(evening.asked == [13, 43, 73, 253])
        // It only asks about what comes after the beat has changed, and then it goes on as after any name.
        evening.now.heard.grids += 1
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 200)
        #expect(evening.asked == [13, 43, 73, 253, 513, 693])
        #expect(evening.search.name == Self.song)
    }

    /// Somebody talks, and there is a beat in that every few minutes. Shazam gets no more questions about it than about
    /// songs it knows, and none for want of a network.
    @Test(arguments: [(NameSearch.Answer.unknown, 20), (.nothing, 3), (nil, 3)])
    func aBeatThatComesAndGoesIsNotWorthMore(answer: NameSearch.Answer?, questions: Int) {
        var evening = Evening()
        evening.answer = { _ in answer }
        for _ in 0..<18 {
            evening.now.heard.grids += 1
            evening.go(on: 200)
        }
        #expect(evening.asked.count == questions, "\(evening.asked)")
        for (last, next) in zip(evening.asked, evening.asked.dropFirst()).dropFirst(2) {
            #expect(next - last >= NameSearch.pause)
        }
    }

    /// An error is the end of it, whether it comes with the third question or with the one after that.
    @Test(arguments: [(60, [13.0, 43, 73]), (100, [13, 43, 73, 253])])
    func anErrorIsNotWorthAnotherQuestion(from cut: Int, questions: [Double]) {
        var evening = Evening()
        evening.go(on: cut)
        evening.answer = { _ in .nothing }
        for _ in 0..<5 {
            evening.now.heard.grids += 1
            evening.go(on: 200)
        }
        #expect(evening.asked == questions)
    }

    /// The radio goes on while the window is hidden, and nobody asks. After three minutes it can be any song.
    @Test(arguments: [(170, true), (190, false), (hour, false)])
    func aNameIsNotKeptThroughALongRest(seconds: Int, stays: Bool) {
        var evening = Evening(.init(source: .inputDevice))
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 20)
        evening.answer = { _ in nil }
        evening.now.isResting = true
        evening.go(on: seconds)
        #expect((evening.search.name == Self.song) == stays)
        evening.now.isResting = false
        evening.go(on: 1)
        #expect((evening.search.name == Self.song) == stays)
        evening.go(on: 12)
        #expect(evening.asked == [13, Double(20 + seconds + 13)])
    }

    /// The same if nobody has looked in the meantime, because macOS lets the timers of hidden apps wait.
    @Test func aLongRestIsNoticedAfterIt() {
        var evening = Evening(.init(source: .inputDevice))
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 20)
        evening.now.isResting = true
        evening.go(on: 1)
        evening.now.isResting = false
        evening.time += 1_000
        evening.go(on: 1)
        #expect(evening.search.name == nil)
    }

    // MARK: - What it is asked about

    /// A Player stops, and a browser goes on right away. What the Player played is still in the listener, and that
    /// isn't what the question is about.
    @Test func whatAPlayerPlayedIsNotAskedAbout() {
        var evening = Evening(.init(source: .systemAudio, playerIsPlaying: true))
        evening.go(on: 100)
        evening.now.surroundings.playerIsPlaying = false
        evening.go(on: 12)
        #expect(evening.asked.isEmpty)
        evening.go(on: 1)
        #expect(evening.asked == [113])
    }

    /// Neither is what lies before a gap, because that may be the song before.
    @Test func aGapIsNotAskedAbout() {
        var evening = Evening()
        evening.go(on: 8)
        evening.now.heard.silence = 2
        evening.go(on: 1)
        evening.now.heard.silence = 0
        evening.go(on: 12)
        #expect(evening.asked.isEmpty)
        evening.go(on: 1)
        #expect(evening.asked == [22])
    }

    // MARK: - What becomes of an answer

    /// Everything that ends a song, or makes somebody else know better. An answer that comes after that is for nobody,
    /// even if everything is as it was by then.
    private nonisolated static let ends:
        [(name: String, change: @Sendable (inout NameSearch.Situation) -> Void)] = [
            ("another song begins", { $0.heard.song += 1 }),
            ("the switch is turned off", { $0.isSwitchedOn = false }),
            ("a Player begins to play", { $0.surroundings.playerIsPlaying = true }),
            ("only the Players are heard", { $0.surroundings.hearsOnlyPlayers = true }),
            ("a file is opened", { $0.surroundings.source = .audioFile }),
        ]

    @Test(arguments: ends.map(\.name), [true, false])
    func anAnswerForTheSongBeforeIsThrownAway(once end: String, isOver: Bool) throws {
        let change = try #require(Self.ends.first { $0.name == end }).change
        var evening = Evening()
        var question: NameSearch.Question?
        evening.answer = {
            question = $0
            return nil
        }
        evening.go(on: 13)
        let before = evening.now
        change(&evening.now)
        evening.go(on: 1)
        if isOver, evening.now.heard.song == before.heard.song { evening.now = before }
        evening.go(on: 1)
        try evening.search.take(.song(Self.song), to: #require(question), at: evening.time)
        #expect(evening.search.name == nil)

        // Without it, the same answer would have counted.
        var quiet = Evening()
        quiet.answer = {
            question = $0
            return nil
        }
        quiet.go(on: 15)
        try quiet.search.take(.song(Self.song), to: #require(question), at: quiet.time)
        #expect(quiet.search.name == Self.song)
    }

    /// On the radio the next song comes without a silence, so nothing ends. The question about the one before hangs, and the
    /// next is answered first.
    @Test(arguments: [NameSearch.Answer.song(song), .unknown, .nothing])
    func anAnswerThatWasOvertakenIsThrownAway(late: NameSearch.Answer) throws {
        var evening = Evening()
        var first: NameSearch.Question?
        evening.answer = {
            first = $0
            return nil
        }
        evening.go(on: 13)
        evening.answer = { _ in .song(Self.other) }
        evening.go(on: 100)
        #expect(evening.asked == [13, 43] && evening.search.name == Self.other)
        try evening.search.take(late, to: #require(first), at: evening.time)
        #expect(evening.search.name == Self.other)
        // It doesn't put off the next question either.
        evening.go(on: 120)
        #expect(evening.asked == [13, 43, 223])
    }

    /// In the order they were asked, both count. And an error says nothing that could overtake anything.
    @Test func aSlowAnswerCountsUntilThereIsALaterOne() {
        var evening = Evening()
        var questions: [NameSearch.Question] = []
        evening.answer = {
            questions.append($0)
            return nil
        }
        evening.go(on: 80)
        #expect(questions.count == 3)
        evening.search.take(.nothing, to: questions[2], at: evening.time)
        evening.search.take(.song(Self.song), to: questions[0], at: evening.time)
        #expect(evening.search.name == Self.song)
        evening.search.take(.song(Self.other), to: questions[1], at: evening.time)
        #expect(evening.search.name == Self.other)
    }

    @Test(arguments: ends.map(\.name))
    func aNameGoes(once end: String) throws {
        var evening = Evening()
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 20)
        #expect(evening.search.name == Self.song)
        try #require(Self.ends.first { $0.name == end }).change(&evening.now)
        evening.go(on: 1)
        #expect(evening.search.name == nil)
    }

    /// The next song can follow without a silence, and then the name is replaced, or goes if nobody knows the new one.
    @Test func aNameGivesWayToWhatIsPlayingNow() {
        var evening = Evening()
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 20)
        evening.answer = { _ in .song(Self.other) }
        evening.go(on: 180)
        #expect(evening.search.name == Self.other)
        evening.answer = { _ in .unknown }
        evening.go(on: 230)
        #expect(evening.search.name == Self.other)
        evening.go(on: 30)
        #expect(evening.search.name == nil)
        #expect(evening.asked == [13, 193, 373, 403, 433])
    }

    /// Without a network nobody has said that it is another song.
    @Test func aNameStaysWhenShazamCannotBeReached() {
        var evening = Evening()
        evening.answer = { _ in .song(Self.song) }
        evening.go(on: 20)
        evening.answer = { _ in .nothing }
        evening.go(on: Self.hour)
        #expect(evening.search.name == Self.song)
        #expect(evening.asked == [13, 193, 223, 253])
    }
}

/// The same with a listener, a clock and an app around it, and a catalog that answers when a test says so.
struct SongNamesTests {
    /// Shazam's part, played by a test.
    private nonisolated final class MadeUpCatalog: SongCatalog {
        let longest: Double
        private struct State {
            var asked: [SoundWindow] = []
            var answer: Result<SongName?, any Error>
            var isHeld = false
            var waiting: [CheckedContinuation<Void, Never>] = []
        }
        private let state: Mutex<State>

        init(_ answer: Result<SongName?, any Error>, longest: Double = 12) {
            state = Mutex(State(answer: answer))
            self.longest = longest
        }

        var asked: [SoundWindow] { state.withLock { $0.asked } }
        var isWaiting: Bool { state.withLock { !$0.waiting.isEmpty } }
        func answer(_ answer: Result<SongName?, any Error>) { state.withLock { $0.answer = answer } }
        /// From now on it takes its time.
        func hold() { state.withLock { $0.isHeld = true } }
        /// From now on it doesn't, but whoever is waiting goes on doing so.
        func holdNoMore() { state.withLock { $0.isHeld = false } }
        func letGo() {
            let waiting = state.withLock { state in
                defer { (state.isHeld, state.waiting) = (false, []) }
                return state.waiting
            }
            for go in waiting { go.resume() }
        }

        func name(of sound: SoundWindow) async throws -> SongName? {
            let answer = state.withLock { state in
                state.asked.append(sound)
                return state.answer
            }
            await withCheckedContinuation { go in
                let goesOn = state.withLock { state in
                    if state.isHeld { state.waiting.append(go) }
                    return !state.isHeld
                }
                if goesOn { go.resume() }
            }
            return try answer.get()
        }
    }

    /// Nobody here cares about the beat.
    private nonisolated struct NoBeat: SoundReader {
        func read(_ window: SoundWindow) async throws -> Reading { Reading() }
    }

    /// Almost nobody. Another beat every 100 seconds.
    private nonisolated struct AnotherBeat: SoundReader {
        func read(_ window: SoundWindow) async throws -> Reading {
            let period = Int(window.end / 100) % 2 == 0 ? 0.5 : 0.4
            let first = (window.start / period).rounded(.up) * period
            return Reading(beats: Array(stride(from: first, to: window.end, by: period)), bars: [])
        }
    }

    /// Time that goes by as fast as a test asks for it. It starts now, because the app says when a song begins.
    private final class MadeUpTime {
        var now = CACurrentMediaTime()
    }

    /// An app that listens to a made-up Source.
    private final class Stage {
        let app: AppState
        let catalog: MadeUpCatalog
        let suite: String
        let store: UserDefaults
        private let clock = MadeUpTime()
        var time: Double { clock.now }

        init(
            _ source: AudioSourceKind = .systemAudio, catalog: MadeUpCatalog, isOn: Bool = true,
            playerIntegration: Bool = true, reader: any SoundReader = NoBeat(), _ name: String = #function
        ) {
            // Another checkout can run the same test right now, and both have the settings of one container.
            suite = "SynesthiaTests.names.\(name).\(UUID().uuidString)"
            store = UserDefaults(suiteName: suite)!
            store.set(source.rawValue, forKey: "sourceKind")
            store.set(isOn, forKey: "asksShazam")
            self.catalog = catalog
            app = AppState(
                defaults: store,
                songClock: {
                    SongClock(source: $0, listener: SongListener(reader: reader), playerIntegration: true)
                },
                systemCapture: {
                    SystemAudioTap(intake: $1, scope: $0, openTap: { _, _ in throw CancellationError() })
                })
            app.nameSongs(
                with: SongNames(
                    listener: app.songClock.listener, catalog: catalog, defaults: store,
                    playerIntegration: playerIntegration, now: { [clock] in clock.now }))
        }

        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

        var names: SongNames { app.songNames }
        var listener: SongListener { app.songClock.listener }

        /// To call once the app has begun a song. It takes the real time for that, which can be later by now, and sound
        /// from before it doesn't count.
        func catchUp() { clock.now = max(clock.now, CACurrentMediaTime()) }

        /// So many seconds of a hum, and nobody looks.
        func hear(_ seconds: Int, loudness: Float = 0.1) {
            for _ in 0..<seconds {
                let block = [Float](repeating: loudness, count: 16_000)
                listener.hear(block, count: block.count, sampleRate: 16_000, at: time)
                clock.now += 1
            }
        }

        /// The same with a look after each of them. Waits for the answers.
        func play(_ seconds: Int, loudness: Float = 0.1) async {
            for _ in 0..<seconds {
                hear(1, loudness: loudness)
                while listener.state.isAsking { await Task.yield() }
                let asked = catalog.asked.count
                names.look()
                await settle { catalog.asked.count > asked }
            }
        }

        /// A question or an answer takes a moment on another thread. Where none comes, that is all it waits.
        func settle(until condition: () -> Bool) async {
            for _ in 0..<20 where !condition() { await Task.yield() }
        }

        func wait(until condition: () -> Bool) async {
            for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    private static let song = SongName(
        title: "Gymnopédie", artist: "Somebody", page: URL(string: "https://music.apple.com/song/1"))

    private static func track(_ title: String, isPlaying: Bool = true) -> NowPlayingTrack {
        NowPlayingTrack(title: title, artist: "Spotify's", album: "", identity: "", isPlaying: isPlaying)
    }

    // MARK: - From the sound to the badge

    @Test(arguments: [AudioSourceKind.systemAudio, .inputDevice])
    func theBadgeShowsWhatShazamSays(source: AudioSourceKind) async throws {
        let stage = Stage(source, catalog: MadeUpCatalog(.success(Self.song)), "\(#function).\(source)")
        #expect(stage.app.nowPlaying == nil)
        await stage.play(16)
        await stage.wait { stage.names.name != nil }
        let info = try #require(stage.app.nowPlaying)
        #expect(info.title == Self.song.title && info.artist == "Somebody" && info.page == Self.song.page)
        #expect(info.player == nil && info.artwork == nil && info.offer == nil)
        #expect(NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil) != nil)
        // macOS may keep that one.
        #expect(stage.app.windowTitle == "Synesthia")
        #expect(stage.catalog.asked.count == 1)
    }

    /// Shazam refuses a question that is too long, and gets the end of what there is. Another catalog may take more than
    /// the listener has.
    @Test(arguments: [(12.0, 12.0), (5.5, 5.5), (60, 16)])
    func aQuestionIsAsLongAsItMayBe(longest: Double, expected: Double) async throws {
        let catalog = MadeUpCatalog(.success(nil), longest: longest)
        let stage = Stage(catalog: catalog, "\(#function).\(longest)")
        await stage.play(4, loudness: 0.5)
        await stage.play(16)
        await stage.wait { !catalog.asked.isEmpty }
        let window = try #require(catalog.asked.first)
        #expect(window.samples.count == Int(expected * SongSound.rate))
        #expect(window.end <= stage.time + 0.001 && window.end > stage.time - 16)
        // The loud beginning is over by the time there are 12 seconds of the rest, which goes for the last sample too.
        #expect(abs(Int(window.samples[window.samples.count - 1]) - 3_277) < 30)
    }

    @Test func aPlayerThatPlaysWinsAtOnce() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)))
        // One that was paused long ago isn't what is heard.
        stage.app.nowPlayingObserver.ingest(.track(Self.track("Old", isPlaying: false)), from: .music)
        #expect(stage.app.nowPlaying?.title == "Old")
        await stage.play(16)
        await stage.wait { stage.names.name != nil }
        #expect(stage.app.nowPlaying?.title == Self.song.title)

        stage.app.nowPlayingObserver.ingest(.track(Self.track("New")), from: .spotify)
        #expect(stage.app.nowPlaying?.title == "New" && stage.app.nowPlaying?.player == .spotify)
        #expect(stage.app.windowTitle == "New — Spotify's")
        // And it doesn't come back when that one is paused.
        await stage.play(1)
        stage.app.nowPlayingObserver.ingest(.track(Self.track("New", isPlaying: false)), from: .spotify)
        #expect(stage.names.name == nil && stage.app.nowPlaying?.title == "New")
        #expect(stage.catalog.asked.count == 1)
    }

    /// `NameSearchTests` has the rules. This is whether the app says what is true.
    @Test(arguments: [
        "a file", "the Demo Track", "only the Players", "a Player is playing", "silence",
        "what nobody watches",
    ])
    func theAppDoesNotAsk(about reason: String) async {
        let source: AudioSourceKind =
            switch reason {
            case "a file": .audioFile
            case "the Demo Track": .demo
            default: .systemAudio
            }
        let stage = Stage(source, catalog: MadeUpCatalog(.success(Self.song)), "\(#function).\(reason)")
        if reason == "only the Players" { stage.app.systemAudioScope = .players }
        if reason == "a Player is playing" {
            stage.app.nowPlayingObserver.ingest(.track(Self.track("Known")), from: .music)
        }
        if reason == "what nobody watches" { stage.listener.rest(true) }
        await stage.play(100, loudness: reason == "silence" ? 0 : 0.1)
        #expect(stage.catalog.asked.isEmpty && stage.names.name == nil)

        // The same app asks as soon as it can.
        guard source == .systemAudio else { return }
        stage.listener.rest(false)
        stage.app.systemAudioScope = .everything
        stage.app.nowPlayingObserver.ingest(.track(Self.track("Known", isPlaying: false)), from: .music)
        await stage.play(14)
        await stage.wait { stage.names.name != nil }
        #expect(stage.catalog.asked.count == 1 && stage.app.nowPlaying?.title == Self.song.title)
    }

    /// The same song goes on, but in another place.
    @Test func theNameGoesWithTheSource() async {
        let stage = Stage(.inputDevice, catalog: MadeUpCatalog(.success(Self.song)))
        await stage.play(16)
        await stage.wait { stage.names.name != nil }
        #expect(stage.app.nowPlaying != nil)
        stage.app.sourceKind = .systemAudio
        #expect(stage.app.nowPlaying == nil)
        await stage.wait { stage.app.songClock.source == .systemAudio }
        #expect(stage.app.nowPlaying == nil && stage.names.name == nil)
    }

    /// A view hears of a change only in what it has read. This one is drawn while the Source changes, when the clock is
    /// still with the last one, and nothing has it drawn again before the name is there.
    @Test func theBadgeHearsOfTheNameAfterAChangeOfSource() async {
        let stage = Stage(.inputDevice, catalog: MadeUpCatalog(.success(Self.song)))
        stage.app.sourceKind = .systemAudio
        #expect(stage.app.songClock.source == .inputDevice)
        let hasChanged = Mutex(false)
        withObservationTracking {
            #expect(stage.app.nowPlaying == nil && stage.app.windowTitle == "Synesthia")
        } onChange: {
            hasChanged.withLock { $0 = true }
        }
        await stage.wait { stage.app.songClock.source == .systemAudio }
        stage.catchUp()
        await stage.play(12)
        #expect(!hasChanged.withLock { $0 })
        await stage.play(2)
        await stage.wait { stage.names.name != nil }
        #expect(hasChanged.withLock { $0 } && stage.app.nowPlaying?.title == Self.song.title)
    }

    @Test func tenSecondsOfSilenceEndTheSongAndItsName() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)))
        await stage.play(16)
        await stage.wait { stage.names.name != nil }
        await stage.play(8, loudness: 0)
        #expect(stage.names.name != nil)
        await stage.play(3, loudness: 0)
        #expect(stage.names.name == nil && stage.app.nowPlaying == nil)
        await stage.play(60, loudness: 0)
        #expect(stage.catalog.asked.count == 1)
    }

    // MARK: - Late answers

    /// The song ends while Shazam is thinking. Whether anybody has looked since makes no difference.
    @Test(arguments: [true, false])
    func aLateAnswerNeverGetsIntoTheBadge(hasLooked: Bool) async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)), "\(#function).\(hasLooked)")
        stage.catalog.hold()
        await stage.play(16)
        await stage.wait { stage.catalog.isWaiting }
        stage.listener.startOver(at: stage.time)
        if hasLooked { await stage.play(2) }
        stage.catalog.letGo()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(5))
            #expect(stage.names.name == nil && stage.app.nowPlaying == nil)
        }
        #expect(stage.catalog.asked.count == 1)
    }

    /// The song before is still being looked up when the next one has its name.
    @Test(arguments: [true, false])
    func anAnswerThatWasOvertakenChangesNothing(isError: Bool) async {
        let late: Result<SongName?, any Error> =
            isError
            ? .failure(URLError(.timedOut)) : .success(SongName(title: "Before", artist: "", page: nil))
        let stage = Stage(catalog: MadeUpCatalog(late), "\(#function).\(isError)")
        stage.catalog.hold()
        await stage.play(16)
        await stage.wait { stage.catalog.isWaiting }
        stage.catalog.answer(.success(Self.song))
        stage.catalog.holdNoMore()
        await stage.play(30)
        await stage.wait { stage.names.name != nil }
        stage.catalog.letGo()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(5))
            #expect(stage.names.name == Self.song && !stage.names.isUnanswered)
        }
        #expect(stage.catalog.asked.count == 2)
    }

    /// Whoever says no means what has already been asked too.
    @Test func turningItOffForgetsWhatWasAsked() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)))
        stage.catalog.hold()
        await stage.play(16)
        await stage.wait { stage.catalog.isWaiting }
        stage.names.isOn = false
        stage.names.isOn = true
        stage.catalog.letGo()
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(5))
            #expect(stage.names.name == nil)
        }
    }

    // MARK: - The switch and the flag

    @Test func itIsOffUntilSomebodyTurnsItOn() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)), isOn: false)
        stage.store.removeObject(forKey: "asksShazam")
        let fresh = SongNames(listener: SongListener(reader: NoBeat()), defaults: stage.store)
        #expect(!fresh.isOn && !fresh.asks && fresh.isOffered)

        await stage.play(100)
        #expect(stage.catalog.asked.isEmpty)
        stage.names.isOn = true
        #expect(stage.store.bool(forKey: "asksShazam"))
        // What was heard before that doesn't count.
        await stage.play(11)
        #expect(stage.catalog.asked.isEmpty)
        await stage.play(2)
        await stage.wait { stage.names.name != nil }
        #expect(stage.catalog.asked.count == 1)
        stage.names.isOn = false
        #expect(stage.names.name == nil && !stage.store.bool(forKey: "asksShazam"))
    }

    /// `-playerIntegration NO`: the switch isn't shown, and one that was on does nothing.
    @Test func withoutTheFlagNothingIsAskedAndNothingOffered() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)), playerIntegration: false)
        #expect(stage.names.isOn && !stage.names.isOffered && !stage.names.asks)
        await stage.play(100)
        #expect(stage.catalog.asked.isEmpty && stage.app.nowPlaying == nil)
    }

    /// The other tests look by hand. In the app nobody does. This one takes a few seconds, because it looks once in each.
    @Test func onceStartedItLooksByItself() async {
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)))
        var looks = 0
        let surroundings = stage.names.surroundings
        stage.names.surroundings = {
            looks += 1
            return surroundings()
        }
        stage.hear(13)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(looks == 0 && !stage.names.isLooking)

        stage.names.start()
        await stage.wait { looks > 0 }
        stage.hear(13)
        await stage.wait { stage.names.name != nil }
        #expect(stage.catalog.asked.count == 1 && stage.app.nowPlaying?.title == Self.song.title)

        stage.names.isOn = false
        #expect(!stage.names.isLooking && stage.app.nowPlaying == nil)
        looks = 0
        stage.hear(200)
        try? await Task.sleep(for: .milliseconds(1_500))
        #expect(looks == 0 && stage.catalog.asked.count == 1)

        stage.names.isOn = true
        await stage.wait { looks > 2 }
        #expect(looks > 2 && stage.names.isLooking)
        stage.names.isOn = false
    }

    /// The app around these tests is the local build that somebody uses, with its settings, and Shazam may be switched on
    /// there. It mustn't ask even then.
    @Test func theAppThatHostsTheTestsNeverLooks() {
        #expect(!AppState.shared.songNames.isLooking)
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)))
        stage.app.onAppear()
        #expect(stage.names.asks && !stage.names.isLooking)
    }

    // MARK: - Without a network

    /// Three tries and no more, although the beat changes all the time. There is no banner and no card, and the log hears
    /// of it once, with the numbers that say what is wrong.
    @Test func withoutANetworkTheBadgeStaysAsItIs() async throws {
        let domain = "SynesthiaTests.\(UUID().uuidString)"
        let missing = NSError(
            domain: domain, code: 202, userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        let stage = Stage(catalog: MadeUpCatalog(.success(Self.song)), reader: AnotherBeat())
        let start = Date()
        await stage.play(16)
        await stage.wait { stage.names.name != nil }
        #expect(!stage.names.isUnanswered)
        stage.catalog.answer(.failure(missing))
        await stage.play(600)
        await stage.wait { stage.names.isUnanswered && stage.catalog.asked.count == 4 }
        #expect(stage.names.isUnanswered && stage.catalog.asked.count == 4)
        #expect(stage.listener.state.clock.grids > 4 && stage.listener.state.song == 0)
        #expect(stage.app.nowPlaying?.title == Self.song.title)
        #expect(stage.app.statusMessage == nil && stage.app.blockedPermission == nil)
        let lines = try await log(since: start).filter { $0.contains(domain) }
        #expect(lines.count == 1 && lines[0].contains("\(domain) 202, NSURLErrorDomain -1009"), "\(lines)")
    }

    /// Everything that the app's own log has had since then, whoever wrote it. That takes seconds, so the main actor
    /// doesn't wait for it.
    @concurrent private func log(since start: Date) async throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        return try store.getEntries(at: store.position(date: start)).map(\.composedMessage)
    }

    // MARK: - Nothing is written down

    /// A song with a name that nothing else can have is found and shown and lost again. At no time does the app's
    /// container have it, and neither do the settings or the log.
    @Test func nothingAboutTheSongIsWrittenDown() async throws {
        let id = UUID().uuidString
        let song = SongName(
            title: "Title \(id)", artist: "Artist \(id)", page: URL(string: "https://a.b/\(id)"))
        let stage = Stage(catalog: MadeUpCatalog(.success(song)))
        let start = Date()
        var settings: [String: Any] { stage.store.persistentDomain(forName: stage.suite) ?? [:] }
        let before = Set(settings.keys)
        #expect(before == ["sourceKind", "asksShazam", "director"])
        func expectNothing(when: Comment) async throws {
            #expect(stage.store.synchronize())
            #expect(Set(settings.keys) == before && !"\(settings)".contains(id), when)
            #expect(!"\(UserDefaults.standard.dictionaryRepresentation())".contains(id), when)
            #expect(try await log(since: start).allSatisfy { !$0.contains(id) }, when)
            #expect(await files(with: id, since: start).isEmpty, when)
        }

        await stage.play(200)
        await stage.wait { stage.names.name == song }
        #expect(stage.app.nowPlaying?.title == song.title && !stage.app.windowTitle.contains(id))
        try await expectNothing(when: "while it is shown")
        stage.names.isOn = false
        #expect(stage.app.nowPlaying == nil)
        try await expectNothing(when: "after that")

        // It would have been found.
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        try song.title.write(to: file, atomically: true, encoding: .utf16LittleEndian)
        #expect(await files(with: id, since: start).map(\.lastPathComponent) == [file.lastPathComponent])
    }

    /// The files in the app's container that have changed since then and have that text in them.
    @concurrent private func files(with text: String, since start: Date) async -> [URL] {
        let home = URL(filePath: NSHomeDirectory())
        #expect(home.path().contains("/Library/Containers/"))
        let texts = [text.data(using: .utf8)!, text.data(using: .utf16LittleEndian)!]
        // What is linked to from the container, such as the desktop, isn't followed.
        let all = FileManager.default.enumerator(
            at: home, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey])
        return (all?.compactMap { $0 as? URL } ?? []).filter { file in
            guard
                let values = try? file.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey,
                ]),
                values.isRegularFile == true, let date = values.contentModificationDate,
                date > start.addingTimeInterval(-1),
                let data = try? Data(contentsOf: file)
            else { return false }
            return texts.contains { data.range(of: $0) != nil }
        }
    }

    // MARK: - ShazamKit itself

    /// With a catalog on this Mac, so nothing goes anywhere. A runner on CI could do it, but the plan leaves out every test
    /// that depends on a framework of macOS which hears.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func shazamKitTakesTheSoundOfTheListener() async throws {
        // Shazam's own, which is asked for its limit and nothing else. The question has to fit exactly.
        #expect(ShazamCatalog().longest == 12)

        func window(_ song: String, from start: Double, for seconds: Double) throws -> SoundWindow {
            let (samples, rate) = try TestSong(name: song).sound()
            var sound = SongSound()
            sound.append(
                Array(samples[Int(start * rate)..<Int((start + 16) * rate)]), count: Int(16 * rate),
                sampleRate: rate, at: 1_000)
            return sound.window(seconds)
        }
        let (samples, rate) = try TestSong(name: "house").sound()
        var whole = SoundWindow(samples: [], start: 0)
        // The listener never has more than 16 seconds, so the whole song is put together from pieces.
        for second in stride(from: 0, to: 64, by: 16) {
            var piece = SongSound()
            let part = Array(samples[Int(Double(second) * rate)..<Int(Double(second + 16) * rate)])
            piece.append(part, count: part.count, sampleRate: rate, at: 1_000)
            whole.samples += piece.window().samples
        }
        let reference = try ShazamCatalog.signature(of: whole)
        let catalog = ShazamCatalog {
            let own = SHCustomCatalog()
            let item = SHMediaItem(properties: [
                .title: "House", .artist: "A script",
                .appleMusicURL: URL(string: "https://music.apple.com/1")!,
            ])
            try? own.addReferenceSignature(reference, representing: [item])
            return SHSession(catalog: own)
        }
        let question = try window("house", from: 34, for: 12)
        #expect(try ShazamCatalog.signature(of: question).duration == 12)
        #expect(
            try await catalog.name(of: question)
                == SongName(
                    title: "House", artist: "A script", page: URL(string: "https://music.apple.com/1")))
        #expect(try await catalog.name(of: window("waltz", from: 34, for: 12)) == nil)
        // One that is too long is an error and not a crash.
        await #expect(throws: SHError.self) { try await catalog.name(of: window("house", from: 34, for: 16)) }
    }
}

#endif
