import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// A song that a made-up Player can play, with everything that would be found out about it.
nonisolated struct StageSong: Sendable {
    let name: String
    let length: Double
    /// One channel.
    let sound: [Float]
    let rate: Double
    /// What Music Understanding says about all of it, and about a window of it that ends so many seconds after its start.
    let analysis: SongAnalysis
    let reading: @Sendable (_ window: SoundWindow, _ start: Double) -> Reading?

    /// One of those in `SynesthiaTests/Songs`.
    init(_ song: TestSong) throws {
        let (sound, readings) = try (song.sound(), song.readings())
        (name, self.sound, rate) = (song.name, sound.samples, sound.rate)
        length = Double(sound.samples.count) / sound.rate
        analysis = try song.analysis()
        reading = { readings.reading(of: $0, from: $1) }
    }

    /// A tone, and beats that only the Readings hear.
    init(_ name: String, length: Double = 40, period: Double = 0.5) {
        self.init(name, length: length, beats: Array(stride(from: 0.1, to: length, by: period)))
    }

    init(_ name: String, length: Double, beats: [Double]) {
        (self.name, self.length, rate) = (name, length, SongSound.rate)
        let step = 2 * Float.pi * 220 / Float(SongSound.rate)
        // The same second again and again, and copied as a whole, because in a Debug build anything else would take
        // longer than the test.
        let second = (0..<Int(SongSound.rate)).map { 0.2 * sin(step * Float($0)) }
        let count = Int(length * SongSound.rate)
        var sound: [Float] = []
        sound.reserveCapacity(count)
        while sound.count < count { sound += second.prefix(count - sound.count) }
        self.sound = sound
        analysis = SongAnalysis(
            beats: beats, bars: stride(from: 0, to: beats.count, by: 4).map { beats[$0] }, sections: [0],
            playing: Data(count: 4 * Int(length * SongMap.playingRate)))
        reading = { window, start in
            let heard = beats.map { $0 + start }.filter { $0 >= window.start && $0 <= window.end }
            return Reading(beats: heard, bars: heard.isEmpty ? [] : [heard[0]])
        }
    }
}

/// What an app has stored, from one launch to the next, and gone with the last of them.
final class StageSettings {
    let store: UserDefaults
    private let suite: String

    /// Another checkout can run the same test right now, and both have the settings of one container.
    init(_ name: String) {
        suite = "SynesthiaTests.memory.\(name).\(UUID().uuidString)"
        store = UserDefaults(suiteName: suite)!
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
}

/// What time it is.
nonisolated final class StageClock: Sendable {
    private let now: Mutex<Double>
    init(_ time: Double) { now = Mutex(time) }
    var time: Double {
        get { now.withLock(\.self) }
        set { now.withLock { $0 = newValue } }
    }
}

/// What is in the air, and since when.
nonisolated final class StageAir: Sendable {
    private struct Stretch {
        let time: Double
        let song: StageSong?
        let position: Double
    }
    private let stretches = Mutex<[Stretch]>([])

    func play(_ song: StageSong?, from position: Double, at time: Double) {
        stretches.withLock { $0.append(Stretch(time: time, song: song, position: position)) }
    }

    /// What is heard right before `time`, and with `next` right after it.
    func place(at time: Double, next: Bool = false) -> (song: StageSong, position: Double)? {
        stretches.withLock { $0.last { $0.time < time || next && $0.time == time } }
            .flatMap { stretch in stretch.song.map { ($0, stretch.position + time - stretch.time) } }
    }

    /// What a `MadeUpFinder` hears that isn't wrong. A recording is of whatever ended last.
    func answer(to time: Double) -> MadeUpFinder.Place? {
        guard time > 1_000 else {
            return stretches.withLock { $0.dropLast().last?.song }.map { ($0.name, time) }
        }
        return place(at: time).map { ($0.song.name, $0.position) }
    }
}

/// Stands in for Music Understanding, for the whole song and for the Readings, and can take its time about it.
nonisolated final class StageAnalyst: SoundReader {
    private struct State {
        var asked = 0
        var isHolding = false
        var held: [CheckedContinuation<Void, Never>] = []
        var cancelled = 0
        var song: StageSong?
        /// The last recording it got. It keeps it, as something would that doesn't let go in time.
        var recording: Recording?
    }
    private let state = Mutex(State())
    private let air: StageAir

    init(_ air: StageAir) { self.air = air }

    /// How many songs it was to analyze, how many of those it was told to give up, and how many wait for `letGo`.
    var asked: Int { state.withLock(\.asked) }
    var cancelled: Int { state.withLock(\.cancelled) }
    var waiting: Int { state.withLock(\.held.count) }
    var recording: Recording? { state.withLock(\.recording) }

    /// From now on an analysis goes on until `letGo`, whoever cancels it.
    func hold() { state.withLock { $0.isHolding = true } }
    func letGo() {
        let held = state.withLock { state in
            defer { (state.isHolding, state.held) = (false, []) }
            return state.held
        }
        for one in held { one.resume() }
    }

    func analyze(_ recording: Recording) async throws -> SongAnalysis {
        let song = air.place(at: recording.start + 1)?.song
        let holds = state.withLock { state in
            state.asked += 1
            (state.song, state.recording) = (song, recording)
            return state.isHolding
        }
        if holds {
            await withTaskCancellationHandler {
                await withCheckedContinuation { go in state.withLock { $0.held.append(go) } }
            } onCancel: {
                state.withLock { $0.cancelled += 1 }
            }
        }
        // As if nobody had told it anything.
        return try #require(song).analysis
    }

    func read(_ window: SoundWindow) async throws -> Reading {
        // A window of a recording has times that start with the song.
        guard window.start > 1_000 else {
            return state.withLock(\.song)?.reading(window, 0) ?? Reading()
        }
        guard let (song, position) = air.place(at: window.end) else { return Reading() }
        return song.reading(window, window.end - position) ?? Reading()
    }
}

/// An app that listens to Music and Spotify, both of them made up, and remembers songs in a folder of its own. Time goes
/// by as fast as a test asks for it.
///
/// With `isReal` it is Music Understanding that learns the songs and ShazamKit that finds them.
final class MemoryStage {
    let app: AppState
    let air = StageAir()
    /// What gets the Apple Events. Whoever is connected answers with what is in the air.
    let players = MadeUpPlayers(music: .init(state: "kPSS"), spotify: .init(state: "kPSS"))
    let finder = MadeUpFinder()
    let analyst: StageAnalyst
    let folder: URL
    let settings: StageSettings
    private let clock: StageClock
    var time: Double { clock.time }
    /// The one of the whole app has nothing to do with this.
    private let analyzer = AudioAnalyzer()
    /// How long `wait` waits before it gives up. By the clock, for the reason that `eventually` has. The real Music
    /// Understanding gets longer, because with two apps asking at once a song can take it more than a minute.
    private let patience: Duration
    private var hasGivenUp = false

    /// Called for every half second that has gone by.
    var onStep: () -> Void = {}
    /// The Source whose way the sound takes into the app.
    var source = AudioSourceKind.systemAudio
    /// Somebody has turned the Player all the way down. It goes on playing.
    var isMuted = false

    private nonisolated final class Tap: OpenTap {
        let request: TapRequest
        let feed: TapFeed
        init(_ request: TapRequest, _ intake: SoundIntake) {
            (self.request, feed) = (request, TapFeed(intake: intake))
        }
        func rest(_ rests: Bool) {}
        func close() {}
    }

    init(
        _ kind: AudioSourceKind = .systemAudio, scope: SystemAudioScope = .players, isOn: Bool = true,
        connected: [MediaPlayer] = [], playerIntegration: Bool = true, capacity: Int = 1_000,
        isReal: Bool = false,
        settings: StageSettings? = nil, test name: String = #function
    ) async {
        patience = .seconds(isReal ? 600 : 300)
        self.settings = settings ?? StageSettings(name)
        let store = self.settings.store
        store.set(kind.rawValue, forKey: "sourceKind")
        if settings == nil {
            store.set(scope.rawValue, forKey: "systemAudioScope")
            store.set(isOn, forKey: "remembersSongs")
        }
        // The app itself takes the real time for when a song begins. Whatever is played here is later than that.
        let clock = StageClock(CACurrentMediaTime() + 100_000)
        self.clock = clock
        folder = .temporaryDirectory.appending(path: "MemoryStage-\(UUID().uuidString)/Songs")
        let analyst = StageAnalyst(air)
        self.analyst = analyst
        app = AppState(
            defaults: store,
            songClock: {
                SongClock(source: $0, listener: SongListener(reader: analyst), playerIntegration: true)
            },
            systemCapture: {
                SystemAudioTap(
                    intake: $1, scope: $0, openTap: { Tap($0, $1) }, appsPlaying: { [] })
            })
        self.finder.hear { [air] in air.answer(to: $0) }
        let finder: any SongFinder = isReal ? ShazamFinder() : self.finder
        let memory = SongMemory(
            listener: app.songClock.listener, recorder: app.songClock.recorder,
            store: SongStore(folder: folder, capacity: capacity, finder: finder),
            learner: isReal
                ? SongLearner()
                : SongLearner(analyze: { try await analyst.analyze($0) }, reader: analyst, finder: finder),
            defaults: store, playerIntegration: playerIntegration, now: { clock.time })
        app.rememberSongs(with: memory)
        if kind != .systemAudio {
            memory.surroundings = { [weak self] in
                guard let self else { return .init() }
                // There is no microphone here and nobody plays a file. So this says that one is live, and in the worst
                // case the tap for the Players is still open.
                return .init(
                    chosen: app.sourceKind, heard: app.songClock.source, isLive: true,
                    scope: app.systemAudioScope,
                    tap: SystemAudioScope.players.request)
            }
        }
        // After the app has made its own, which would be connected to the real Players.
        for player in connected {
            store.set(true, forKey: "playerControl.\(player.id)")
            players.change(player) { $0.permission = 0 }
        }
        var limits = PlayerRemote.Limits()
        (limits.read, limits.coverTries) = (.seconds(20), [])
        app.remote = PlayerRemote(
            observer: app.nowPlayingObserver, line: players, linkedCovers: nil, defaults: store,
            limits: limits, isRunning: { [players] in players.isRunning($0) }, now: { clock.time })
        app.nowPlayingObserver.now = { clock.time }
        app.followPlayers()
        if kind == .systemAudio {
            app.toggleSource()
            await wait { app.isLive }
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    var memory: SongMemory { app.songMemory }
    var recorder: TrackRecorder { app.songClock.recorder }
    var listener: SongListener { app.songClock.listener }
    /// The map that the canvas goes by.
    var known: KnownSong? { listener.state(at: time).known }

    var files: [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// Whether the map on the canvas is that of what is playing, and is where the music is.
    var isRight: Bool {
        guard let known, let (song, position) = air.place(at: time) else { return false }
        return abs(known.map.length - song.length) < 0.1 && abs(known.position(at: time) - position) < 0.02
    }

    /// The song has been played here before. That playing it makes this map is what `SongMemoryTests` are about, and it
    /// takes a while.
    func remember(_ song: StageSong, _ map: SongMap) {
        let store = memory.store
        store.add(LearnedSong(map: map, signature: Data(song.name.utf8)), with: store.ticket)
    }

    // MARK: - What a Player does

    /// A Player has a Track on, from `position`, and says so. Whether it says where in it is up to the test.
    func begin(
        _ song: StageSong, from position: Double = 0, by player: MediaPlayer = .music,
        says place: Bool = false
    ) {
        air.play(song, from: position, at: time)
        report(song, by: player, at: place ? position : nil)
    }

    /// The same, and it only says so if somebody asks.
    func beginInSilence(_ song: StageSong, from position: Double, by player: MediaPlayer) {
        air.play(song, from: position, at: time)
        putOn(song, player)
    }

    /// What the Player answers when it is asked.
    private func putOn(_ song: StageSong, isPlaying: Bool = true, _ player: MediaPlayer) {
        players.change(player) {
            $0.state = isPlaying ? "kPSP" : "kPSp"
            ($0.title, $0.artist, $0.album) = ("The title of \(song.name)", "Its artist", "Its album")
            $0.identity = ""
            $0.place = { [air, clock] in air.place(at: clock.time, next: true)?.position }
            $0.goes = { [air, clock] position in
                guard let song = air.place(at: clock.time, next: true)?.song else { return }
                air.play(song, from: position, at: clock.time)
            }
        }
    }

    func report(
        _ song: StageSong, isPlaying: Bool = true, by player: MediaPlayer = .music, at position: Double? = nil
    ) {
        putOn(song, isPlaying: isPlaying, player)
        let track = NowPlayingTrack(
            title: "The title of \(song.name)", artist: "Its artist", album: "Its album", identity: "",
            isPlaying: isPlaying)
        app.nowPlayingObserver.hear(
            PlayerReport(.track(track), length: song.length, position: position, at: time), from: player)
    }

    func pause(_ song: StageSong) {
        if let position = air.place(at: time)?.position { players.change(.music) { $0.seconds = position } }
        air.play(nil, from: 0, at: time)
        report(song, isPlaying: false)
    }

    /// The Player goes somewhere else and says nothing about it.
    func jump(to position: Double) {
        guard let song = air.place(at: time)?.song else { return }
        air.play(song, from: position, at: time)
    }

    /// The Player has come to the end of what it was to play.
    func stop(_ player: MediaPlayer = .music) {
        air.play(nil, from: 0, at: time)
        players.change(player) { $0.state = "kPSS" }
        app.nowPlayingObserver.hear(PlayerReport(.stopped, at: time), from: player)
    }

    /// So many seconds go by, half a second at a time. After each the app looks and gets the answers to its questions.
    func go(on seconds: Double) async {
        let end = time + seconds
        while time < end - 0.001 {
            let next = min(time + 0.5, end)
            await deliver(until: next)
            clock.time = next
            while listener.state.isAsking { await Task.yield() }
            await askThePlayer()
            memory.look()
            await settle()
            onStep()
        }
    }

    /// The app asks a connected Player once a second where it is, which would be far too late here.
    private func askThePlayer() async {
        guard memory.isListening, let player = app.nowPlayingObserver.current?.player,
            app.remote.connection(to: player) == .connected
        else { return }
        app.remote.readPositions()
        await wait { app.remote.position?.readAt == time }
    }

    /// A whole song from its start, and nothing after it.
    func play(_ song: StageSong, by player: MediaPlayer = .music, says place: Bool = false) async {
        begin(song, by: player, says: place)
        await go(on: song.length)
    }

    /// As the tap would.
    private func deliver(until end: Double) async {
        guard let (song, position) = air.place(at: time, next: true) else { return }
        let samples = [position, position + end - time].map {
            min(Int(($0 * song.rate).rounded()), song.sound.count)
        }
        var block = Array(song.sound[samples[0]..<samples[1]])
        guard !block.isEmpty else { return }
        if isMuted { block = [Float](repeating: 0, count: block.count) }
        let intake = app.songClock.intake(for: source, analyzer: analyzer)
        await Self.deliver(block, rate: song.rate, at: time, to: intake)
    }

    /// Never on the main actor, as with any tap. All other tests wait for that one.
    ///
    /// The Analyzer gets nothing. Song memory doesn't ask it, and in a Debug build it would take four fifths of the time.
    @concurrent private nonisolated static func deliver(
        _ block: [Float], rate: Double, at time: Double, to intake: SoundIntake
    ) async {
        intake.listener?.hear(block, count: block.count, sampleRate: rate, at: time)
        intake.recorder?.hear(block, count: block.count, sampleRate: rate, at: time)
    }

    // MARK: - Waiting

    /// Until nothing is under way any more that doesn't wait for the test.
    func settle() async {
        await wait {
            (!memory.isWaiting || finder.waiting > 0) && (!memory.isLearning || analyst.waiting > 0)
        }
    }

    func wait(until condition: () -> Bool) async {
        // The test has failed by then. It needn't say so again for every half second of a song.
        guard !hasGivenUp else { return }
        let limit = ContinuousClock.now + patience
        var looks = 0
        while ContinuousClock.now < limit {
            if condition() { return }
            // Most answers are there in no time.
            looks += 1
            if looks < 50 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(1)) }
        }
        guard !condition() else { return }
        hasGivenUp = true
        Issue.record("this never came true")
    }

    /// Long enough for something to happen that must not.
    func idle() async {
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// A failed expectation prints whatever is in the values it names. That would be the whole app here, sound and all.
extension MemoryStage: nonisolated CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}

#endif
