import AppKit
import Synchronization
import Testing

@testable import Synesthia

/// Player Control against made-up Players that refuse, hang, quit and come back.
///
/// The tests run on the main actor, as the canvas does. `nothingWaitsForAPlayerThatHangs`
/// is the one that shows that a hang doesn't stop it. `MadeUpPlayers` fails every test in
/// which a Player is called from the main thread.
///
/// Not in `#if MUSIC_APP_SOURCE`, and `PlayerDialectTests` says why.
// Only so that one which hangs comes to an end. On CI all of them together take most of a minute.
@Suite(.timeLimit(.minutes(5)))
struct PlayerRemoteTests {
    /// Music plays, and Spotify is open but silent.
    private let players = MadeUpPlayers(spotify: MadeUpPlayers.Player(state: "kPSS"))
    private let observer = NowPlayingObserver()

    // MARK: - Connecting

    @Test func connectingAsksOnceAndGetsTheButtons() async throws {
        let defaults = defaults()
        let remote = remote(defaults)
        observer.ingest(.track(Self.song), from: .music)
        #expect(remote.connection(to: .music) == .open)
        #expect(players.sent.isEmpty, "nothing is sent before a click")

        let connecting = Task { await remote.connect(.music) }
        await eventually { players.questions == 1 }
        // The dialog is up, and the main actor is here.
        #expect(remote.connection(to: .music) == .asking)

        players.change(.music) { $0.permission = 0 }
        #expect(await connecting.value.isSuccess)
        #expect(remote.connection(to: .music) == .connected)
        #expect(remote.connection(to: .spotify) == .open, "one consent per Player")
        #expect(await remote.nextTrack(.music).isSuccess)
        #expect(players.sent(to: .music).contains("Next"))
        #expect(players.sent(to: .spotify).isEmpty)

        // The next launch knows, and doesn't ask.
        let later = self.remote(defaults)
        #expect(later.connection(to: .music) == .connected)
        #expect(await later.playPause(.music).isSuccess)
        #expect(players.questions == 1)
    }

    @Test func aRefusalLeavesTheBadgeAlone() async {
        let defaults = defaults()
        let remote = remote(defaults)
        let connecting = Task { await remote.connect(.music) }
        await eventually { players.questions == 1 }
        players.change(.music) { $0.permission = -1743 }

        #expect(await connecting.value.error == .notPermitted(.music))
        #expect(remote.connection(to: .music) == .declined)
        #expect(self.remote(defaults).connection(to: .music) == .declined, "also after a restart")
        #expect(players.sent.isEmpty)

        // Changed their mind in System Settings. macOS doesn't ask again.
        players.change(.music) { $0.permission = 0 }
        #expect(await remote.connect(.music).isSuccess)
        #expect(remote.connection(to: .music) == .connected)
        #expect(players.questions == 1)
    }

    /// Nobody has to answer macOS's dialog. The button comes back, a second click doesn't
    /// put up a second one, and the answer counts whenever it comes.
    @Test func aQuestionNobodyAnswersDoesNotKeepTheBadgeConnecting() async {
        var limits = Self.limits
        limits.question = .milliseconds(20)
        let remote = remote(defaults(), limits: limits)
        let connecting = Task { await remote.connect(.music) }
        await eventually { players.questions == 1 }
        await eventually { remote.connection(to: .music) == .open }

        // The badge says "Connecting…" again, and again not for ever.
        #expect(await remote.connect(.music).isSuccess)
        await eventually { remote.connection(to: .music) == .open }
        #expect(players.questions == 1)

        players.change(.music) { $0.permission = 0 }
        #expect(await connecting.value.isSuccess)
        #expect(remote.connection(to: .music) == .connected)
    }

    @Test func aPlayerThatQuitsDuringTheQuestionLeavesNothingBehind() async {
        var limits = Self.limits
        limits.question = .milliseconds(20)
        let remote = remote(defaults(), limits: limits)
        let connecting = Task { await remote.connect(.music) }
        await eventually { players.questions == 1 }

        players.change(.music) { $0.isRunning = false }
        remote.look()
        #expect(remote.connection(to: .music) == .open)

        // It comes back, and somebody clicks once more.
        players.change(.music) { $0.isRunning = true }
        #expect(await remote.connect(.music).isSuccess)
        await eventually { remote.connection(to: .music) == .open }
        players.change(.music) { $0.isRunning = false }
        remote.look()

        // The dialog is still up, and they click "Allow". The Player is gone, the
        // permission is not.
        players.change(.music) { $0.permission = 0 }
        #expect(await connecting.value.error == .notRunning(.music))
        #expect(remote.connection(to: .music) == .connected)
    }

    @Test func aPlayerThatIsNotRunningIsNotAskedAbout() async {
        players.change(.music) { $0.isRunning = false }
        let remote = remote(defaults())
        #expect(await remote.connect(.music).error == .notRunning(.music))
        #expect(remote.connection(to: .music) == .open)
        #expect(players.questions == 0)
    }

    /// With access groups, a Player can turn an event down although the user has allowed
    /// it. Sending them to System Settings would be no help.
    @Test func aPermissionThatDoesNotWorkIsNotTheUsersNo() async {
        players.change(.music) { $0.permission = 0 }
        let remote = PlayerRemote(
            observer: observer, line: Refusing(players: players), linkedCovers: nil, defaults: defaults(),
            limits: Self.limits, isRunning: { [players] in players.isRunning($0) })
        #expect(await remote.connect(.music).error == .failed(.music, code: -1743))
        #expect(remote.connection(to: .music) == .open)
    }

    // MARK: - Hanging, quitting and coming back

    /// Neither the main thread nor the other Player. The limits are far longer than this
    /// takes. So Music only succeeds if the test gets on during the hang and ends it, and
    /// Spotify, which has one try, only if it has a queue of its own.
    @Test func nothingWaitsForAPlayerThatHangs() async {
        let remote = await connectedRemote()
        players.change(.music) { $0.hangs = true }
        let hanging = Task { await remote.nextTrack(.music) }
        await eventually { players.arrived(at: .music).contains("Next") }

        #expect(await remote.nextTrack(.spotify).isSuccess)
        #expect(!players.sent(to: .music).contains("Next"))
        players.change(.music) { $0.hangs = false }
        #expect(await hanging.value.isSuccess)
    }

    @Test func aButtonGivesUpOnAPlayerThatHangs() async {
        let remote = await connectedRemote(limits: Self.impatient)
        players.change(.music) { $0.hangs = true }

        async let first = remote.nextTrack(.music)
        async let second = remote.nextTrack(.music)
        async let third = remote.playPause(.music)
        #expect(await first.error == .notAnswering(.music))
        #expect(await second.error == .notAnswering(.music))
        #expect(await third.error == .notAnswering(.music))
        #expect(remote.connection(to: .music) == .connected, "it hasn't said no")

        players.change(.music) { $0.hangs = false }
        await eventually { await remote.previousTrack(.music).isSuccess }
    }

    /// Music hangs over a question, for longer than anybody waits for a button. When it wakes
    /// up it mustn't skip two songs.
    @Test func whatWasClickedDuringAHangIsNotSentAfterIt() async {
        var limits = Self.impatient
        limits.read = .seconds(50)
        let remote = await connectedRemote(limits: limits)
        players.change(.music) { $0.hangs = true }
        let before = arrivals(of: "get pPlS")
        remote.askConnectedPlayers()
        await eventually { arrivals(of: "get pPlS") > before }
        #expect(await remote.nextTrack(.music).error == .notAnswering(.music))
        #expect(await remote.nextTrack(.music).error == .notAnswering(.music))
        #expect(await remote.playPause(.music).error == .notAnswering(.music))

        players.change(.music) { $0.hangs = false }
        await eventually { await remote.previousTrack(.music).isSuccess }
        #expect(!players.sent(to: .music).contains { $0 == "Next" || $0 == "PlPs" })
    }

    @Test func aPlayerThatHangsWhileConnectingIsConnected() async {
        players.change(.music) {
            $0.hangs = true
            $0.permission = 0
        }
        let remote = remote(defaults(), limits: Self.impatient)
        #expect(await remote.connect(.music).error == .notAnswering(.music))
        #expect(remote.connection(to: .music) == .connected, "macOS has said yes")
    }

    @Test func aPlayerThatQuitsAndComesBackIsStillConnected() async {
        let remote = await connectedRemote()
        players.change(.music) { $0.isRunning = false }
        remote.look()
        #expect(!remote.running.contains(MediaPlayer.music.id))
        #expect(await remote.playPause(.music).error == .notRunning(.music))

        players.change(.music) { $0.isRunning = true }
        remote.look()
        #expect(remote.running.contains(MediaPlayer.music.id))
        #expect(remote.connection(to: .music) == .connected)
        #expect(await remote.playPause(.music).isSuccess)
        #expect(players.questions == 0)
    }

    @Test func aPermissionThatIsTakenAwayEndsTheConnection() async {
        let remote = await connectedRemote()
        players.change(.music) { $0.permission = -1743 }
        #expect(await remote.nextTrack(.music).error == .notPermitted(.music))
        #expect(remote.connection(to: .music) == .declined)

        // macOS has forgotten the answer. That is not a no, so the badge offers it again,
        // and the dialog waits until somebody clicks there.
        players.change(.spotify) { $0.permission = -1744 }
        #expect(await remote.nextTrack(.spotify).error == .needsConsent(.spotify))
        #expect(remote.connection(to: .spotify) == .open)
        #expect(players.questions == 0)
    }

    @Test func turningItOffEndsIt() async {
        let defaults = defaults()
        let remote = await connectedRemote(defaults)
        remote.disconnect(.music)
        #expect(remote.connection(to: .music) == .declined)
        let toMusic = players.sent(to: .music).count
        let toSpotify = players.sent(to: .spotify).count
        #expect(!(await remote.nextTrack(.music).isSuccess))
        remote.askConnectedPlayers()
        #expect(self.remote(defaults).connection(to: .music) == .declined)
        await eventually { players.sent(to: .spotify).count > toSpotify }
        #expect(players.sent(to: .music).count == toMusic)
    }

    // MARK: - From 1.4

    /// Its one switch was on, and one Player starts an hour after the update.
    @Test func theOldSwitchConnectsWhoeverMacOSAllowsWhenTheyAreFirstSeen() async {
        players.change(.music) { $0.permission = 0 }
        players.change(.spotify) {
            $0.isRunning = false
            $0.permission = 0
        }
        let defaults = defaults(["playerControlEnabled": true])
        let remote = remote(defaults)
        remote.look()
        await eventually { remote.connection(to: .music) == .connected }
        #expect(remote.connection(to: .spotify) == .open)

        // An hour in which other apps come and go.
        for _ in 0..<5 { remote.look() }
        #expect(remote.connection(to: .spotify) == .open)

        players.change(.spotify) { $0.isRunning = true }
        remote.look()
        await eventually { remote.connection(to: .spotify) == .connected }
        #expect(self.remote(defaults).connection(to: .spotify) == .connected)
        #expect(players.questions == 0, "an update asks nobody anything")
    }

    /// It was on, but macOS has a no for Music, and nobody ever connected Spotify.
    @Test func theOldSwitchConnectsNobodyElse() async {
        players.change(.music) { $0.permission = -1743 }
        let remote = remote(defaults(["playerControlEnabled": true]))
        remote.look()
        await eventually { remote.connection(to: .music) == .declined }
        remote.look()
        #expect(remote.connection(to: .spotify) == .open)
        #expect(players.sent.isEmpty)
        #expect(players.questions == 0)
    }

    @Test func withoutTheOldSwitchNothingHappens() async throws {
        players.change(.music) { $0.permission = 0 }
        players.change(.spotify) { $0.permission = 0 }
        for stored in [[:], ["playerControlEnabled": false]] {
            let remote = remote(defaults(stored))
            remote.look()
            remote.askConnectedPlayers()
            observer.ingest(.track(Self.song), from: .music)
            remote.trackChanged()
            try await Task.sleep(for: .milliseconds(50))
            #expect(remote.connection(to: .music) == .open)
            #expect(remote.connection(to: .spotify) == .open)
            #expect(players.sent.isEmpty)
        }
    }

    /// Turned off in 2.0, with the old switch still there.
    @Test func aNewAnswerCountsForMoreThanTheOldSwitch() async throws {
        players.change(.music) { $0.permission = 0 }
        let remote = remote(defaults(["playerControlEnabled": true, "playerControl.music": false]))
        remote.look()
        try await Task.sleep(for: .milliseconds(50))
        #expect(remote.connection(to: .music) == .declined)
        #expect(players.sent(to: .music).isEmpty)
    }

    /// The way `take-screenshots.sh` passes it. A value from the command line is a string.
    @Test func theCommandLineCanConnect() {
        let remote = remote(defaults(["playerControl.music": "YES", "playerControl.spotify": "NO"]))
        #expect(remote.connection(to: .music) == .connected)
        #expect(remote.connection(to: .spotify) == .declined)
    }

    // MARK: - What is playing

    /// Synesthia starts while music plays, and the Player only broadcasts at the next song.
    @Test func aConnectedPlayerSaysWhatIsPlayingAtLaunch() async {
        _ = await connectedRemote()
        observer.evict(bundleID: MediaPlayer.music.bundleID)
        observer.evict(bundleID: MediaPlayer.spotify.bundleID)

        let remote = remote(defaults(["playerControl.music": true, "playerControl.spotify": true]))
        remote.askConnectedPlayers()
        await eventually { observer.current != nil }
        #expect(observer.current?.player == .music)
        #expect(observer.current?.track == Self.song, "as the broadcast would have said it")
    }

    /// It says what the title is and then nothing more. Half a song mustn't take the place of
    /// the whole one that its broadcast gave, neither after a click on "Connect" nor at launch.
    @Test(arguments: ["get pnam", "get pArt", "get pAlb", "get pPIS"], [false, true])
    func halfAnAnswerDoesNotReplaceTheBadge(silentFrom event: String, itQuits: Bool) async {
        players.change(.music) {
            $0.permission = 0
            if itQuits { $0.quitsOn = event } else { $0.hangsOn = [event] }
        }
        observer.ingest(.track(Self.song), from: .music)
        let silence = itQuits ? PlayerRemoteError.notRunning(.music) : .notAnswering(.music)
        let defaults = defaults([:], "silence.\(event).\(itQuits)")
        #expect(await remote(defaults, limits: Self.impatient).connect(.music).error == silence)
        #expect(observer.current?.track == Self.song)

        players.change(.music) { $0.isRunning = true }
        let before = arrivals(of: event)
        let later = remote(defaults, limits: Self.impatient)
        #expect(later.connection(to: .music) == .connected)
        later.askConnectedPlayers()
        await eventually { arrivals(of: event) > before }
        // This waits in the same queue, so by now the answer has come, whatever it was.
        await eventually { await later.playPause(.music).isSuccess != itQuits }
        #expect(observer.current?.track == Self.song)
    }

    // MARK: - Covers

    /// Music can take seconds over the cover of a song that is being streamed. "Next" works all
    /// the same, and so does the position. When it is clicked a few times, nobody asks for the
    /// covers in between.
    @Test func aSlowCoverHoldsUpNoButton() async throws {
        players.change(.music) { $0.cover["get pRaw"] = .picture(Self.picture) }
        let remote = await connectedRemote()
        await eventually { remote.artwork(for: Self.song) != nil }
        let before = arrivals(of: "get pRaw")

        players.change(.music) { $0.hangsOn = ["get pRaw"] }
        var song = Self.nextSong
        for number in 1...4 {
            song.identity = "\(number)"
            observer.ingest(.track(song), from: .music)
            remote.trackChanged()
            // The first one hangs. The others get time to line up behind it.
            await eventually { arrivals(of: "get pRaw") > before }
            try await Task.sleep(for: .milliseconds(20))
            #expect(await remote.nextTrack(.music).isSuccess)
        }
        let timeline = Task { await remote.followPosition() }
        await eventually { remote.position != nil }
        timeline.cancel()

        players.change(.music) { $0.hangsOn = [] }
        await eventually { remote.artwork(for: song) != nil }
        #expect(arrivals(of: "get pRaw") - before == 2, "the first and the last")
    }

    @Test func aCoverThatComesLateIsWaitedFor() async {
        let remote = await connectedRemote()
        observer.ingest(.track(Self.song), from: .music)
        remote.trackChanged()
        await eventually { players.sent(to: .music).filter { $0 == "get pRaw" }.count >= 2 }
        #expect(remote.artwork(for: Self.song) == nil)

        players.change(.music) { $0.cover["get pRaw"] = .picture(Self.picture) }
        await eventually { remote.artwork(for: Self.song) != nil }

        // Pausing it is not another song.
        var paused = Self.song
        paused.isPlaying = false
        observer.ingest(.track(paused), from: .music)
        remote.trackChanged()
        #expect(remote.artwork(for: paused) != nil)

        // The next one doesn't get the cover of the last.
        players.change(.music) { $0.cover = [:] }
        observer.ingest(.track(Self.nextSong), from: .music)
        remote.trackChanged()
        #expect(remote.artwork(for: Self.nextSong) == nil)
    }

    @Test func aCoverWithoutAnOriginalIsTakenAsMusicConvertsIt() async {
        players.change(.music) {
            $0.cover["get pRaw"] = .missingValue
            $0.cover["get pPCT"] = .picture(Self.picture)
        }
        let remote = await connectedRemote()
        observer.ingest(.track(Self.song), from: .music)
        remote.trackChanged()
        await eventually { remote.artwork(for: Self.song) != nil }
    }

    /// Spotify only has a link, and following it is what the button "Connect Spotify" asks
    /// for. So whoever was connected without that button gets none.
    @Test func spotifysCoversWaitForTheClick() async throws {
        players.change(.spotify) {
            $0.permission = 0
            $0.state = "kPSP"
            $0.cover["get aUrl"] = .link("https://i.scdn.co/image/1")
        }
        let fetched = Mutex<[String]>([])
        let covers = LinkedCovers(note: "from the web", howToAllow: "click again") { link in
            fetched.withLock { $0.append(link) }
            return Self.picture
        }
        let defaults = defaults(["playerControlEnabled": true])
        let remote = remote(defaults, covers: covers)
        #expect(remote.note(for: .spotify) == "from the web", "the button says it before anybody clicks")
        #expect(remote.hasCovers(.spotify))
        #expect(remote.note(for: .music) == nil)

        // Connected by what 1.4 remembered.
        remote.look()
        await eventually { remote.connection(to: .spotify) == .connected }
        observer.ingest(.track(Self.spotifySong), from: .spotify)
        remote.trackChanged()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!players.sent(to: .spotify).contains("get aUrl"))
        #expect(fetched.withLock { $0 }.isEmpty)
        // And Settings doesn't promise what isn't there.
        #expect(!remote.hasCovers(.spotify))
        #expect(remote.note(for: .spotify) == "click again")

        remote.disconnect(.spotify)
        #expect(await remote.connect(.spotify).isSuccess)
        #expect(remote.hasCovers(.spotify))
        #expect(remote.note(for: .spotify) == "from the web")
        #expect(self.remote(defaults, covers: covers).hasCovers(.spotify), "also after a restart")
        await eventually { remote.artwork(for: Self.spotifySong) != nil }
        #expect(fetched.withLock { $0 } == ["https://i.scdn.co/image/1"])

        // And turning Spotify off takes that back too.
        remote.disconnect(.spotify)
        #expect(remote.artwork(for: Self.spotifySong) == nil)
        #expect(defaults.object(forKey: "playerCovers.spotify") == nil)
    }

    /// `AppState` hands `PlayerIntegration.isOn` to this and the result to its `PlayerRemote`.
    @Test func spotifysCoversComeWithTheFlag() {
        #expect(LinkedCovers.spotify(isOn: false) == nil)
        #expect(LinkedCovers.spotify(isOn: true) != nil)
    }

    /// What a shipped app does, and a local one with `-playerIntegration NO`.
    @Test func withTheFlagOffNobodyAsksForSpotifysCovers() async throws {
        players.change(.spotify) {
            $0.permission = 0
            $0.state = "kPSP"
            $0.cover["get aUrl"] = .link("https://i.scdn.co/image/1")
        }
        let remote = remote(defaults(), covers: .spotify(isOn: false))
        #expect(remote.note(for: .spotify) == nil)
        #expect(!remote.hasCovers(.spotify))
        #expect(await remote.connect(.spotify).isSuccess)
        observer.ingest(.track(Self.spotifySong), from: .spotify)
        remote.trackChanged()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!players.sent(to: .spotify).contains("get aUrl"))
        #expect(remote.artwork(for: Self.spotifySong) == nil)
    }

    // MARK: - Position

    @Test func thePositionIsReadWhileSomebodyNeedsIt() async {
        let remote = await connectedRemote(limits: Self.impatient)
        observer.ingest(.track(Self.song), from: .music)
        remote.trackChanged()
        #expect(remote.position == nil)
        #expect(!players.sent(to: .music).contains("get pPos"))

        // Two of them, and it goes on until both have left.
        let timeline = Task { await remote.followPosition() }
        let memory = Task { await remote.followPosition() }
        await eventually { remote.position?.seconds == 30 }
        #expect(remote.position?.isPlaying == true)
        timeline.cancel()
        await timeline.value
        players.change(.music) { $0.seconds = 31 }
        await eventually { remote.position?.seconds == 31 }

        // One that hangs, and one that quits, are nowhere.
        players.change(.music) { $0.hangs = true }
        await eventually { remote.position == nil }
        players.change(.music) { $0.hangs = false }
        await eventually { remote.position != nil }
        players.change(.music) { $0.isRunning = false }
        remote.look()
        #expect(remote.position == nil)
        players.change(.music) { $0.isRunning = true }
        remote.look()
        await eventually { remote.position != nil }

        memory.cancel()
        await memory.value
        #expect(remote.position == nil)
    }

    @Test func jumpingIsVisibleAtOnce() async {
        var limits = Self.limits
        // Never again within this test, so what it sees is the jump.
        limits.positionEvery = .seconds(600)
        let remote = await connectedRemote(limits: limits)
        observer.ingest(.track(Self.song), from: .music)
        let timeline = Task { await remote.followPosition() }
        await eventually { remote.position?.seconds == 30 }

        #expect(await remote.jump(to: 61.25).isSuccess)
        #expect(remote.position?.seconds == 61.25)
        #expect(players.sent(to: .music).contains("set pPos"))
        timeline.cancel()
    }

    @Test func aPositionRunsOnBetweenReads() {
        let playing = PlayerPosition(seconds: 30, isPlaying: true, readAt: 100)
        #expect(playing.seconds(at: 100.5) == 30.5)
        let paused = PlayerPosition(seconds: 30, isPlaying: false, readAt: 100)
        #expect(paused.seconds(at: 200) == 30)
    }

    // MARK: - What local builds are signed with

    /// `scripts/check-build.sh` holds the entitlements against the table as it is written.
    /// This holds them against the table as it is compiled.
    @Test func theEntitlementsNameTheScriptablePlayers() throws {
        let task = try #require(SecTaskCreateFromSelf(nil))
        let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.security.scripting-targets" as CFString, nil)
        let targets = try #require(value as? [String: [String]])
        #expect(Set(targets.keys) == Set(MediaPlayer.all.filter(\.isScriptable).map(\.bundleID)))
        #expect(targets["com.apple.Music"] == ["com.apple.Music.playback", "com.apple.Music.library.read"])
        #expect(targets["com.spotify.client"] == ["com.spotify.playback", "com.spotify.library"])
    }

    // MARK: -

    /// Longer than the app waits, because a busy Mac can take its time over a test. Nothing
    /// here measures one.
    private static let limits: PlayerRemote.Limits = {
        var limits = PlayerRemote.Limits()
        limits.command = .seconds(20)
        limits.read = .seconds(20)
        limits.cover = .seconds(20)
        limits.coverTries = Array(repeating: .milliseconds(20), count: 1000)
        limits.positionEvery = .milliseconds(10)
        return limits
    }()

    /// For a Player that hangs, so that it costs the test little. Whatever has to work with
    /// these is tried until it does.
    private static let impatient: PlayerRemote.Limits = {
        var limits = Self.limits
        limits.command = .milliseconds(200)
        limits.read = .milliseconds(200)
        limits.cover = .milliseconds(200)
        return limits
    }()

    /// What the made-up Music plays, as its broadcast says it.
    private static let song = NowPlayingTrack(
        title: "heart pt. 6", artist: "Kendrick Lamar", album: "GNX", identity: "4434885207211638351",
        isPlaying: true)
    private static let nextSong = NowPlayingTrack(
        title: "gnx", artist: "Kendrick Lamar", album: "GNX", identity: "2", isPlaying: true)
    private static let spotifySong = NowPlayingTrack(
        title: "heart pt. 6", artist: "Kendrick Lamar", album: "GNX", identity: "3D8BE099537BFE4F",
        isPlaying: true)

    /// One pixel, as a PNG.
    private nonisolated static let picture = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    private func defaults(_ stored: [String: Any] = [:], _ name: String = #function) -> UserDefaults {
        let suite = "SynesthiaTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite)!
        for (key, value) in stored { defaults.set(value, forKey: key) }
        return defaults
    }

    private func remote(
        _ defaults: UserDefaults, limits: PlayerRemote.Limits = limits, covers: LinkedCovers? = nil
    ) -> PlayerRemote {
        PlayerRemote(
            observer: observer, line: players, linkedCovers: covers, defaults: defaults, limits: limits,
            isRunning: { [players] in players.isRunning($0) })
    }

    /// Both Players allowed and connected.
    private func connectedRemote(
        _ defaults: UserDefaults? = nil, limits: PlayerRemote.Limits = limits, _ name: String = #function
    ) async -> PlayerRemote {
        players.change(.music) { $0.permission = 0 }
        players.change(.spotify) { $0.permission = 0 }
        let remote = remote(defaults ?? self.defaults([:], name), limits: limits)
        await eventually { await remote.connect(.music).isSuccess }
        await eventually { await remote.connect(.spotify).isSuccess }
        return remote
    }

    private func arrivals(of event: String) -> Int {
        players.arrived(at: .music).filter { $0 == event }.count
    }

    /// Waits for something that another thread brings about. The main actor is free in the
    /// meantime.
    private func eventually(
        _ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for _ in 0..<4000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("this never came true", sourceLocation: sourceLocation)
    }
}

/// A Mac that has given the permission, and a Player that takes no events all the same.
private nonisolated struct Refusing: PlayerLine {
    let players: MadeUpPlayers

    func send(
        _ event: NSAppleEventDescriptor, timeout: Duration, mayAsk: Bool
    ) throws(AppleEventError) -> NSAppleEventDescriptor {
        throw AppleEventError(code: -1743)
    }

    func permission(for player: MediaPlayer, mayAsk: Bool) -> Int {
        players.permission(for: player, mayAsk: mayAsk)
    }
}

extension Result {
    fileprivate var isSuccess: Bool { if case .success = self { true } else { false } }
    fileprivate var error: Failure? { if case .failure(let error) = self { error } else { nil } }
}
