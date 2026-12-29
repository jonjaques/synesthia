import CoreAudio
import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// Which tap system audio asks for, when it gets another, and how the user's choice gets
/// there. A real tap needs a permission, so these write down what would have been done.
@MainActor
struct SystemAudioTapTests {

    // MARK: - What each scope asks for

    /// For telling a silent tap from one that has nothing to hear.
    @Test func eachScopeKnowsWhoseSoundItMisses() {
        let (everything, players) = (SystemAudioScope.everything.request, SystemAudioScope.players.request)
        for player in MediaPlayer.all {
            #expect(everything.expectsSound(from: player.bundleID))
            #expect(players.expectsSound(from: player.bundleID))
        }
        // Not everything that plays has a bundle ID.
        for other in ["com.google.Chrome", ""] {
            #expect(everything.expectsSound(from: other))
            #expect(!players.expectsSound(from: other))
        }
        #expect(!everything.expectsSound(from: "com.apple.CoreSpeech"))
    }

    @Test func everythingLeavesOutThisAppAlone() {
        #expect(SystemAudioScope.everything.request == .allButThisApp)
        let description = SystemAudioScope.everything.request.description(thisApp: 42)
        #expect(description.isExclusive)
        #expect(description.processes == [42])
        #expect(description.bundleIDs.isEmpty)
    }

    /// Named by bundle ID, so that a Player which isn't running yet is in it as well.
    @Test func onlyThePlayersNamesBothAndNobodyElse() {
        let bundleIDs = ["com.apple.Music", "com.spotify.client"]
        #expect(SystemAudioScope.players.request == .only(bundleIDs: bundleIDs))
        let description = SystemAudioScope.players.request.description(thisApp: 42)
        // The other way round it would hear everybody but the two.
        #expect(!description.isExclusive)
        #expect(description.processes.isEmpty)
        #expect(description.bundleIDs == bundleIDs)
        #expect(description.isProcessRestoreEnabled)
    }

    @Test(arguments: SystemAudioScope.allCases)
    func everyTapIsPrivateStereoAndLeavesTheSpeakersAlone(scope: SystemAudioScope) {
        let description = scope.request.description(thisApp: nil)
        #expect(description.isPrivate)
        #expect(description.isMixdown)
        #expect(!description.isMono)
        #expect(description.muteBehavior == .unmuted)
    }

    @Test func itIsEverythingUntilSomebodyChooses() {
        #expect(SystemAudioScope(stored: nil) == .everything)
        #expect(SystemAudioScope(stored: "a scope that is gone") == .everything)
        for scope in SystemAudioScope.allCases {
            #expect(SystemAudioScope(stored: scope.rawValue) == scope)
        }
    }

    @Test func theMenuNamesEveryPlayer() {
        let label = String(localized: SystemAudioScope.players.label)
        for player in MediaPlayer.all { #expect(label.contains(player.name)) }
    }

    // MARK: - Another scope is another tap

    /// Stands in for Core Audio, with taps that hear nothing. `isPrompting` holds up
    /// whoever wants one, as the permission prompt does.
    private nonisolated final class FakeAudio: Sendable {
        enum Event: Equatable {
            case opened(TapRequest)
            case closed(TapRequest)
        }
        let events = Mutex<[Event]>([])
        /// Where the last tap puts its sound.
        let feed = Mutex<TapFeed?>(nil)
        let isPrompting = Atomic(false)
        /// Whether somebody is being held up.
        let isAsking = Atomic(false)
        /// The apps that have the speakers.
        let playing = Mutex<[String]>([])
        /// How often that has been asked, and the time that doesn't get its answer.
        let looks = Atomic(0)
        let heldLook = Atomic(0)

        final class Tap: OpenTap {
            let request: TapRequest
            let feed: TapFeed
            let audio: FakeAudio
            let isClosed = Atomic(false)

            init(_ request: TapRequest, _ intake: SoundIntake, _ audio: FakeAudio) {
                self.request = request
                self.audio = audio
                feed = TapFeed(intake: intake)
                audio.feed.withLock { $0 = feed }
                audio.events.withLock { $0.append(.opened(request)) }
            }

            func rest(_ rests: Bool) {}

            func close() {
                if isClosed.exchange(true, ordering: .relaxed) { return }
                audio.events.withLock { $0.append(.closed(request)) }
            }
        }

        func open(_ request: TapRequest, _ intake: SoundIntake) -> any OpenTap {
            while isPrompting.load(ordering: .relaxed) {
                isAsking.store(true, ordering: .relaxed)
                usleep(1000)
            }
            return Tap(request, intake, self)
        }

        func appsPlaying() -> [String] {
            let look = looks.add(1, ordering: .relaxed).newValue
            while heldLook.load(ordering: .relaxed) == look { usleep(1000) }
            return playing.withLock { $0 }
        }

        func play(_ bundleIDs: String...) { playing.withLock { $0 = bundleIDs } }

        var log: [Event] { events.withLock { $0 } }
    }

    /// Looks a hundred times a second whether it hears anything, and not every other
    /// second.
    private func tap(
        _ scope: SystemAudioScope, with audio: FakeAudio, for analyzer: AudioAnalyzer = AudioAnalyzer()
    ) -> SystemAudioTap {
        SystemAudioTap(
            intake: SoundIntake(analyzer: analyzer), scope: scope,
            watch: TapWatch(interval: .milliseconds(10)),
            openTap: { audio.open($0, $1) }, appsPlaying: { audio.appsPlaying() })
    }

    /// Long enough for a silent tap to be replaced and reported, if that is what comes
    /// of it.
    private func waitForLooks(at audio: FakeAudio) async {
        let enough = audio.looks.load(ordering: .relaxed) + 10
        await eventually { audio.looks.load(ordering: .relaxed) >= enough }
    }

    private let everything = SystemAudioScope.everything.request
    private let players = SystemAudioScope.players.request

    @Test func aNewScopeReplacesTheTap() async throws {
        let audio = FakeAudio()
        let tap = tap(.everything, with: audio)
        try await tap.start()
        tap.scope = .everything
        tap.scope = .players
        await eventually { audio.log.count == 3 }
        #expect(audio.log == [.opened(everything), .closed(everything), .opened(players)])
        #expect(tap.isRunning)
        // If the new tap has been made but not yet put in place, it is taken down a
        // moment after `stop` returns.
        tap.stop()
        await eventually { audio.log.last == .closed(players) }
        #expect(audio.log.last == .closed(players))
    }

    /// Nobody waits until a tap is closed, so it can go on for a while after that. None of its sound gets into the
    /// picture of whatever has taken its place.
    @Test func aTapThatHasStoppedIsNotHeardAnyMore() async throws {
        let (audio, analyzer) = (FakeAudio(), AudioAnalyzer())
        let tap = tap(.everything, with: audio, for: analyzer)
        try await tap.start()
        let feed = try #require(audio.feed.withLock { $0 })
        func play() async -> Float {
            analyzer.reset()
            feed.write([Float](repeating: 0.5, count: 4_096), channels: 1, at: 1_000)
            await feed.settle()
            return analyzer.latest(at: 1_000.1).waveform[0]
        }
        #expect(await play() == 0.5)
        tap.stop()
        #expect(await play() == 0)
    }

    @Test func aScopeChosenWhileNothingRunsWaitsForTheStart() async throws {
        let audio = FakeAudio()
        let tap = tap(.everything, with: audio)
        tap.scope = .players
        try await Task.sleep(for: .milliseconds(50))
        #expect(audio.log.isEmpty)
        try await tap.start()
        #expect(audio.log == [.opened(players)])
        tap.stop()
    }

    /// The prompt can be up for a minute, and the tap that comes of it is for the scope
    /// that was chosen before.
    @Test func aScopeChosenWhileThePromptIsUpStillCounts() async throws {
        let audio = FakeAudio()
        let tap = tap(.everything, with: audio)
        audio.isPrompting.store(true, ordering: .relaxed)
        let start = Task { try await tap.start() }
        await eventually { audio.isAsking.load(ordering: .relaxed) }
        tap.scope = .players
        try await Task.sleep(for: .milliseconds(50))
        audio.isPrompting.store(false, ordering: .relaxed)
        try await start.value
        await eventually { audio.log.last == .opened(players) }
        #expect(audio.log == [.opened(everything), .closed(everything), .opened(players)])
        tap.stop()
    }

    /// Somebody has stopped it before they have answered the prompt. The tap that comes of it then is only for whoever has
    /// started it once more. In the app, one that had been opened for the Source before last came up after a press on Stop.
    @Test(arguments: [false, true])
    func aStopWhileThePromptIsUpStillCounts(startsAgain: Bool) async throws {
        let audio = FakeAudio()
        let tap = tap(.everything, with: audio)
        audio.isPrompting.store(true, ordering: .relaxed)
        let start = Task { try await tap.start() }
        await eventually { audio.isAsking.load(ordering: .relaxed) }
        tap.stop()
        let again = startsAgain ? Task.immediate { try await tap.start() } : nil
        audio.isPrompting.store(false, ordering: .relaxed)
        try await start.value
        try await again?.value
        #expect(tap.isRunning == startsAgain)
        if startsAgain { tap.stop() }
        await eventually { audio.log == [.opened(everything), .closed(everything)] }
    }

    /// The last choice wins, also while the tap is being replaced for another reason.
    /// There are never two taps, and none is made that nobody asked for any more: each is
    /// a gap in the sound.
    @Test func whicheverScopeWasChosenLastIsTheOneThatIsHeard() async throws {
        let audio = FakeAudio()
        let tap = tap(.everything, with: audio)
        try await tap.start()
        audio.isPrompting.store(true, ordering: .relaxed)
        let renewal = Task { await tap.renew() }
        await eventually { audio.isAsking.load(ordering: .relaxed) }
        for scope in [SystemAudioScope.players, .everything, .players] {
            tap.scope = scope
            try await Task.sleep(for: .milliseconds(10))
        }
        audio.isPrompting.store(false, ordering: .relaxed)
        await renewal.value
        await eventually { audio.log.last == .opened(players) }
        // Nothing comes after it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(
            audio.log == [
                .opened(everything), .closed(everything), .opened(everything), .closed(everything),
                .opened(players),
            ])
        tap.stop()
    }

    // MARK: - What silence comes to

    /// Whether another app plays or a Player says that it does, a tap for the Players is
    /// left alone until both are one and the same.
    @Test(arguments: [("com.google.Chrome", true), ("com.spotify.client", false)])
    func aTapForThePlayersIsNotReplacedFor(app: String, playerIsPlaying: Bool) async throws {
        let audio = FakeAudio()
        audio.play(app)
        let tap = tap(.players, with: audio)
        var findings: [TapWatch.Finding] = []
        tap.onHearing = { findings.append($0) }
        tap.playerIsPlaying = { playerIsPlaying }
        try await tap.start()
        await waitForLooks(at: audio)
        #expect(audio.log == [.opened(players)])
        #expect(findings.isEmpty)
        tap.stop()
    }

    @Test func aPlayerThatIsNotHeardCostsOneNewTapAndIsReported() async throws {
        let audio = FakeAudio()
        audio.play("com.google.Chrome", "com.spotify.client")
        let tap = tap(.players, with: audio)
        var findings: [TapWatch.Finding] = []
        tap.onHearing = { findings.append($0) }
        tap.playerIsPlaying = { true }
        try await tap.start()
        await eventually { !findings.isEmpty }
        let surroundings = TapWatch.Surroundings(
            request: players, appsPlaying: ["com.google.Chrome", "com.spotify.client"], playerIsPlaying: true)
        #expect(findings == [.silence(surroundings)])
        #expect(audio.log == [.opened(players), .closed(players), .opened(players)])
        tap.stop()
    }

    /// Otherwise the card would come up for the scope that the user has just left. The
    /// second look is the one that would report it.
    @Test func aTapThatIsAboutToGoIsNotReported() async throws {
        let audio = FakeAudio()
        audio.play("com.google.Chrome")
        audio.heldLook.store(2, ordering: .relaxed)
        let tap = tap(.everything, with: audio)
        var findings: [TapWatch.Finding] = []
        tap.onHearing = { findings.append($0) }
        try await tap.start()
        await eventually { audio.looks.load(ordering: .relaxed) == 2 }
        tap.scope = .players
        audio.heldLook.store(0, ordering: .relaxed)
        await eventually { tap.hears == players }
        #expect(tap.hears == players)
        #expect(findings.isEmpty)
        tap.stop()
    }

    // MARK: - From the menu to the tap

    /// An app that listens to system audio, with a store and taps of its own.
    private func app(_ store: UserDefaults, with audio: FakeAudio) async -> AppState {
        store.set(AudioSourceKind.systemAudio.rawValue, forKey: "sourceKind")
        let app = AppState(defaults: store, systemCapture: { scope, _ in tap(scope, with: audio) })
        app.toggleSource()
        await eventually { app.isLive }
        return app
    }

    private func stop(_ app: AppState) async {
        app.toggleSource()
        await eventually { !app.isLive }
    }

    @Test func theChoiceIsStoredAndReachesTheTap() async {
        let (store, audio) = (OwnDefaults(), FakeAudio())
        let app = await app(store, with: audio)
        #expect(app.systemAudioScope == .everything)
        app.systemAudioScope = .players
        // It has been chosen, and the other tap still delivers.
        #expect(!app.hearsOnlyPlayers)
        await eventually { app.hearsOnlyPlayers }
        #expect(app.hearsOnlyPlayers)
        #expect(audio.log == [.opened(everything), .closed(everything), .opened(players)])
        await stop(app)
        #expect(!app.hearsOnlyPlayers)

        let audioAfterLaunch = FakeAudio()
        let relaunched = await self.app(store, with: audioAfterLaunch)
        #expect(relaunched.systemAudioScope == .players)
        #expect(relaunched.hearsOnlyPlayers)
        #expect(audioAfterLaunch.log == [.opened(players)])
        await stop(relaunched)
    }

    /// The whole way of a missing permission. A Player's word and a Player at the speakers
    /// make the card, and neither does alone, whatever a browser does meanwhile.
    @Test func onlyAPlayerThatPlaysHereBringsUpTheCard() async {
        let (store, audio) = (OwnDefaults(), FakeAudio())
        store.set(SystemAudioScope.players.rawValue, forKey: "systemAudioScope")
        store.set(true, forKey: "hasHeardSystemAudio")
        audio.play("com.google.Chrome", "com.spotify.client")
        let app = await app(store, with: audio)
        await waitForLooks(at: audio)
        #expect(app.blockedPermission == nil)

        // Spotify plays on a phone, and says so here.
        audio.play("com.google.Chrome")
        let track = NowPlayingTrack(title: "Song", artist: "", album: "", identity: "", isPlaying: true)
        app.nowPlayingObserver.ingest(.track(track), from: .spotify)
        await waitForLooks(at: audio)
        #expect(app.blockedPermission == nil)
        #expect(audio.log == [.opened(players)])

        audio.play("com.google.Chrome", "com.spotify.client")
        await eventually { app.blockedPermission != nil }
        #expect(app.blockedPermission == .systemAudio)
        #expect(audio.log == [.opened(players), .closed(players), .opened(players)])

        // The card was about that tap.
        audio.play()
        app.systemAudioScope = .everything
        #expect(app.blockedPermission == nil)
        await stop(app)
    }

    // MARK: - The Mac may sleep (`microphone-keeps-the-mac-awake`)

    /// Whoever reads a device keeps the Mac awake, unless they say that it may sleep. That is said once for the whole app,
    /// so the first one says it, and the last one takes it back.
    @Test func theMacMaySleepWhileAnybodyListens() {
        let said = Mutex<[Bool]>([])
        let devices = DevicesBeingRead { maySleep in said.withLock { $0.append(maySleep) } }
        var tap: DevicesBeingRead.Reading? = devices.begin()
        #expect(said.withLock(\.self) == [true])
        // The microphone comes before the tap has gone, as at a change of the Source.
        var microphone: DevicesBeingRead.Reading? = devices.begin()
        tap = nil
        #expect(said.withLock(\.self) == [true] && tap == nil)
        microphone = nil
        #expect(said.withLock(\.self) == [true, false] && microphone == nil)
        // One that couldn't start lets go of it at once.
        _ = devices.begin()
        #expect(said.withLock(\.self) == [true, false, true, false])
    }

    /// Nobody can ask macOS about it here. So this reads the source: whoever starts to read a device has said so in the
    /// line before, and nobody else says anything about sleeping. The engine that plays files keeps the Mac awake on
    /// purpose.
    @Test func everybodyWhoReadsADeviceLetsTheMacSleep() throws {
        var (places, starts) = (0, [String: Int]())
        for source in try sources() where source.lastPathComponent != "FileDeck.swift" {
            let lines = try String(contentsOf: source, encoding: .utf8).split(separator: "\n").map(
                String.init)
            places += lines.count { $0.contains(".setSleepingIsAllowed(") }
            for (index, line) in lines.enumerated()
            where line.contains("try check(AudioDeviceStart(") || line.contains("try engine.start()") {
                let name = source.lastPathComponent
                starts[name, default: 0] += 1
                #expect(lines[index - 1].contains("DevicesBeingRead.shared.begin()"), "\(name): \(line)")
            }
        }
        #expect(places == 1 && starts == ["SystemAudioTap.swift": 1, "AudioSources.swift": 1])
    }

    /// The app's own.
    private func sources() throws -> [URL] {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia")
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)
        return try #require(files).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    // MARK: - Never written to

    /// Writing a description back to a tap can freeze the sound of the whole Mac, and
    /// nothing at runtime would show that somebody has begun to. So this reads the
    /// source, for both of Core Audio's ways to do it.
    @Test func nothingWritesADescriptionBackToATap() throws {
        var makers: [String] = []
        for source in try sources() {
            let text = try String(contentsOf: source, encoding: .utf8)
            for forbidden in ["kAudioTapPropertyDescription", "setDescription(", "tdsc"] {
                #expect(!text.contains(forbidden), "\(forbidden) in \(source.lastPathComponent)")
            }
            if text.contains("AudioHardwareCreateProcessTap(") { makers.append(source.lastPathComponent) }
        }
        // Or it has been reading the wrong folder.
        #expect(makers == ["SystemAudioTap.swift"])
    }
}
