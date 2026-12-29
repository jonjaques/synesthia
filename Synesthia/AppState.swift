import AVFoundation
import AppKit
import CoreAudio
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Track metadata for the on-screen badge, whatever its origin — a media
/// player we detected, the bundled demo, or a file the user opened.
/// Where no title is known it says what to do about that, and `isNamed` is false.
struct NowPlayingInfo {
    var title: String
    var artist: String
    var album: String
    /// Real cover art, from a connected player or from the file itself. Without
    /// any the pod draws a palette tile in its place rather than an empty
    /// square.
    var artwork: NSImage?
    /// The player this came from, when it came from one. Drives whether
    /// transport and click-through-to-the-player are on offer.
    var player: MediaPlayer?
    /// That player's Dock icon, for the corner badge on the artwork tile.
    var playerIcon: NSImage?
    /// False when the reporting player is paused, which dims the badge.
    var isPlaying: Bool
    /// Glyph for the tile when there is neither cover art nor a player icon.
    var symbol: String
    /// Stable string the tile's gradient is derived from. The album where
    /// there is one, so a whole record shares a colour.
    var seed: String
    /// The button that connects the player, as long as the user hasn't said yes or no.
    var offer: PlayerOffer?
    /// Whether this is about a song, and not only about where the sound comes from.
    var isNamed = true
    #if PLAYER_INTEGRATION
    /// Where a click on the badge goes when no player is behind it: the song's page in Apple Music.
    var page: URL?
    #endif
}

/// The offer to control a player, for the badge and the menus.
struct PlayerOffer {
    let player: MediaPlayer
    /// Somebody has clicked it, and macOS or the player hasn't answered yet.
    let isConnecting: Bool
    /// What connecting this player means besides its buttons, where there is more to it.
    let note: LocalizedStringResource?
}

/// Central app state: which audio source is active, which visualizer is
/// selected, and the glue between transport controls and the capture engines.
///
/// This is the app's composition root — it owns the analyzer, the Music
/// controller, the settings store, and one instance of each capture engine,
/// and it is the only place that starts/stops them. It's `@Observable`, so
/// SwiftUI views re-render when the properties they read change; note that
/// the *audio data itself* never flows through here (the render loop pulls
/// it straight from the analyzer) — only control state does.
@Observable
final class AppState {
    static let shared = AppState()

    let analyzer = AudioAnalyzer.shared
    /// Says where the beat is. The render loop asks it, like the analyzer.
    let songClock: SongClock
    /// Passive, permission-free detection of what any known media player is
    /// playing. Runs in every build; see `NowPlayingObserver`.
    let nowPlayingObserver = NowPlayingObserver()
    #if MUSIC_APP_SOURCE
    /// The opt-in Apple Events layer: transport control, position and cover art. Tests put one here whose Players are
    /// made up.
    @ObservationIgnored var remote: PlayerRemote
    #endif
    #if PLAYER_INTEGRATION
    /// Asks Shazam what is playing when no player says so.
    @ObservationIgnored private(set) var songNames: SongNames
    /// Knows songs from Music and Spotify that have been played before.
    @ObservationIgnored private(set) var songMemory: SongMemory
    #endif
    let settings: VisualizerSettings
    let director: DirectorSettings
    /// Picks the next visualizer for all windows. The render loop asks it.
    let sharedDirector = SharedDirector()
    /// How long a sound takes from here to whoever hears it. The render loop asks it too.
    let ear: WayToTheEar
    private let covers = CoverReader()

    private let hardware: any SoundHardware
    /// Tells whoever uses VoiceOver what has come up or what a key has done.
    let announce: (Announcement) -> Void

    private let systemCapture: SystemAudioTap
    private let inputCapture: InputDeviceCapture
    private let fileSource: FileSource
    /// Separate from `fileSource` so switching between the demo and a chosen
    /// file doesn't make them fight over one engine's loaded file.
    private let demoSource: FileSource

    /// The active audio source; persisted, and switching it retargets all
    /// the capture machinery (see `handleSourceChange`).
    var sourceKind: AudioSourceKind {
        didSet {
            guard sourceKind != oldValue else { return }
            defaults.set(sourceKind.rawValue, forKey: Self.sourceKindKey)
            // Whoever has chosen something needn't be shown the Demo Track any more. It would also leave its Song Map
            // behind for the file that they have chosen.
            firstRunDemoPending = false
            choices += 1
            handleSourceChange()
        }
    }
    /// The visualizer on the canvas, by descriptor id, whoever chose it. The
    /// render loop watches this and fades to the new one when it changes.
    private(set) var visualizerID: String
    /// What is over each canvas, one per window, with the one in front last.
    private(set) var canvases: [CanvasChrome] = []
    /// For a window that somebody has asked to show something and that isn't there yet.
    @ObservationIgnored private var panelToOpen: CanvasChrome.Panel?
    /// The system's Reduce Motion setting.
    private(set) var reduceMotion: Bool
    /// Loudness normalization: the analyzer slowly adapts its dB mappings to
    /// the source's program level, so a quiet mic and loud mastered music
    /// both land in the useful visual range without retuning Sensitivity.
    /// Persisted; the analyzer owns the DSP, this just switches it.
    var loudnessNormalizationEnabled: Bool {
        didSet {
            defaults.set(loudnessNormalizationEnabled, forKey: Self.loudnessKey)
            analyzer.setAutoGainEnabled(loudnessNormalizationEnabled)
        }
    }

    /// Which apps system audio is meant to hear; persisted. This is the user's choice, and
    /// the tap follows a moment later, or after the permission prompt. Until then the old
    /// one still delivers, so ask `hearsOnlyPlayers` when it matters whose sound it is.
    var systemAudioScope: SystemAudioScope {
        didSet {
            guard systemAudioScope != oldValue else { return }
            defaults.set(systemAudioScope.rawValue, forKey: Self.systemAudioScopeKey)
            #if PLAYER_INTEGRATION
            // Before the tap hears anything else.
            songMemory.look()
            #endif
            systemCapture.scope = systemAudioScope
            // The card was about the tap that goes now.
            if blockedPermission == .systemAudio { blockedPermission = nil }
        }
    }

    /// Whether system audio is what is being heard, and nothing in it can be from any app
    /// but the Players. SwiftUI isn't told when it changes.
    var hearsOnlyPlayers: Bool {
        sourceKind == .systemAudio && systemCapture.hears == SystemAudioScope.players.request
    }

    /// What there is to record with. Core Audio says so whenever that changes.
    private(set) var inputDevices: [AudioInputDevice] = []
    /// Changing the device while already listening retargets the capture
    /// engine immediately — the engine itself only reads the ID at start.
    var selectedInputDeviceID: AudioDeviceID? {
        didSet {
            // The engine reads its device id at `start` only, so keeping the
            // two in step here is what makes "restart the source" enough.
            inputCapture.deviceID = selectedInputDeviceID
            guard selectedInputDeviceID != oldValue, sourceKind == .inputDevice else { return }
            // Before the clock starts over, or the last sound of the old one begins the new song.
            inputCapture.stop()
            // A change of the Source that is still under way opens this one by itself.
            guard !isChangingSource else { return }
            songClock.change(to: .inputDevice)
            guard isWanted else { return }
            // At once, or somebody could press Stop Listening before it has begun, and it would begin after that.
            Task.immediate { await startCapture() }
        }
    }
    private(set) var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            readTags()
        }
    }
    /// What the file is called that was chosen last, if it isn't where it was (see `LastFile`).
    private(set) var missingFile: String?
    /// The one from before the last launch. Nobody looks for it until somebody wants it.
    private let lastFile: LastFile
    @ObservationIgnored private var findingFile: Task<URL?, Never>?
    /// What the file is called that somebody waits for while the app looks for it or opens it, once that takes longer than
    /// `looksQuietly`. Most are there at once, and one on a server that doesn't answer isn't for ten seconds.
    private(set) var awaitedFile: String?
    private let looksQuietly: Duration
    /// Asks the user for a file. Nil if they cancel.
    @ObservationIgnored private let pickFile: () async -> URL?
    @ObservationIgnored private var isPickingFile = false
    /// What the file says about itself, a moment after it was chosen.
    private var fileTags: FileTags?
    @ObservationIgnored private var fileCover: NSImage?
    @ObservationIgnored private var readingTags: Task<Void, Never>?
    /// Whether audio is flowing into the analyzer right now — true both for the
    /// sources the app plays itself and the ones it listens to (see CONTEXT.md,
    /// "Live"). Mirrors `activeSource.isRunning` for SwiftUI: the engines are
    /// not `@Observable`, so the single fact the UI needs is republished here,
    /// from one place instead of three properties synced at eight call sites.
    private(set) var isLive = false { didSet { refreshPowerAssertion() } }
    /// Transient user-facing error/hint, shown as a banner and mostly auto-cleared.
    private(set) var statusMessage: String?
    private let bannerStays: Duration
    /// Whether the first-run explainer is up, over `welcomeCanvas`.
    private(set) var showsWelcome = false { didSet { if !showsWelcome { welcomeCanvas = nil } } }
    /// The one canvas that has the sheet, or nil if the next one that opens gets it. Not simply the one in front: a click
    /// on another window would take the sheet away then, which counts as an answer to it.
    private(set) weak var welcomeCanvas: CanvasChrome?
    /// True while the *first-run* welcome sheet is up and the user hasn't
    /// picked a source yet — i.e. while the button still means "just show me
    /// something". Nothing plays on first launch until that is answered, so
    /// this is also what tells `completeWelcome` to start the demo. Cleared by
    /// the first explicit choice, and never set when the sheet is reopened
    /// later from the Help menu.
    private(set) var firstRunDemoPending = false
    /// Cached privacy-permission state, for the welcome rows' footnotes and for
    /// what coming back to the app does. Refreshed on app activation
    /// and around every capture attempt — macOS has no TCC change
    /// notification to subscribe to.
    ///
    /// For system audio that is whether a tap has ever heard something, because
    /// macOS says nothing about its permission (see `SystemAudioTap`).
    private(set) var hasHeardSystemAudio = false
    private(set) var microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    /// The permission the active source can't hear anything without (see
    /// CONTEXT.md, "Blocked"). A microphone doesn't start. System audio is live
    /// and silent. Rendered as a centered explainer card over the canvas rather
    /// than a status banner.
    private(set) var blockedPermission: PrivacyPermission? {
        didSet {
            guard let blockedPermission, blockedPermission != oldValue else { return }
            announce(.matters(blockedPermission.announcement))
        }
    }

    private var statusClearTask: Task<Void, Never>?
    /// Whether this app has gone through its launch.
    @ObservationIgnored private var hasLaunched = false
    /// How often the source has changed.
    @ObservationIgnored private var sourceChanges = 0
    /// While the old one falls silent, which can take a moment.
    @ObservationIgnored private var isChangingSource = false
    /// Whether somebody wants to hear the Source that is chosen: it was started, and nobody has stopped it since.
    /// `isLive` doesn't say so. The old Source may still have to fall silent, macOS asks about a permission, and a device
    /// takes seconds to open. If it can't be opened at all, that is no reason to want it less, and another device is the
    /// next try.
    @ObservationIgnored private var isWanted = false
    /// How often somebody has wanted to hear a microphone or the Mac.
    @ObservationIgnored private var captures = 0
    /// How often the user has chosen a source or a file. Looking for the last file can take seconds, and they can have
    /// changed their mind. So whoever waits for it asks whether theirs is still the last choice.
    @ObservationIgnored private var choices = 0 { didSet { awaitedFile = nil } }
    /// Goes up whenever a file is opened and when its Song Map is there. The Sources aren't `@Observable`, so this is how
    /// the menus hear of that.
    private var mapChanges = 0
    /// What goes on because of the last one. Only the tests wait for it.
    @ObservationIgnored private(set) var sourceChange: Task<Void, Never>?
    /// Held while there is something to watch, so the display doesn't sleep
    /// mid-song.
    private var powerAssertion: NSObjectProtocol?
    /// The canvases with something to watch: in view, and not silent for minutes.
    @ObservationIgnored private var watchedCanvases: Set<ObjectIdentifier> = []
    /// The canvases somebody can see.
    @ObservationIgnored private var visibleCanvases: Set<ObjectIdentifier> = []
    @ObservationIgnored private var restTask: Task<Void, Never>?
    /// Of Reduce Motion, and of drives that come.
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// Where every persisted preference above is read and written. Handed in
    /// rather than reached for globally so the store has a test surface; the
    /// app always gets `.standard`, which is also the only domain
    /// `NSArgumentDomain` injection reaches (`CLAUDE.md` §Screenshots).
    private let defaults: UserDefaults

    private static let sourceKindKey = "sourceKind"
    private static let welcomeKey = "hasSeenWelcome"
    private static let loudnessKey = "loudnessNormalization"
    private static let heardSystemAudioKey = "hasHeardSystemAudio"
    private static let systemAudioScopeKey = "systemAudioScope"

    /// For `shared`, and for tests, which bring a store, a clock, devices, a tap, microphones and files of their own,
    /// answer the open panel, read what VoiceOver would say, have a banner stay until they have read it and say after how
    /// long the app tells that it looks for a file. They also don't go by whether their Mac reduces motion. GitHub's does.
    /// The app has no second one.
    init(
        defaults: UserDefaults = .standard,
        hardware: any SoundHardware = CoreAudioHardware(),
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        reducesMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
        announce: @escaping (Announcement) -> Void = { $0.post() },
        bannerStays: Duration = .seconds(8),
        looksQuietly: Duration = .milliseconds(400),
        pickFile: @escaping () async -> URL? = AppState.askForFile,
        lastFile makeLastFile: (UserDefaults) -> LastFile = { LastFile(defaults: $0) },
        songClock makeSongClock: (AudioSourceKind) -> SongClock = { SongClock(source: $0) },
        systemCapture makeSystemCapture: (SystemAudioScope, SoundIntake) -> SystemAudioTap = {
            SystemAudioTap(intake: $1, scope: $0)
        },
        inputCapture makeInputCapture: (SoundIntake) -> InputDeviceCapture = {
            InputDeviceCapture(intake: $0)
        },
        fileSource makeFileSource: (SoundIntake) -> FileSource = { FileSource(intake: $0) }
    ) {
        self.defaults = defaults
        self.hardware = hardware
        reduceMotion = reducesMotion()
        self.announce = announce
        self.bannerStays = bannerStays
        self.looksQuietly = looksQuietly
        self.pickFile = pickFile
        lastFile = makeLastFile(defaults)
        ear = WayToTheEar(defaults: defaults)
        // In this order. The first launch of 2.0 is the one before the Director's settings have written anything down.
        settings = VisualizerSettings(
            defaults: defaults, isFirstLaunch: DirectorSettings.isFirstLaunch(with: defaults))
        director = DirectorSettings(defaults: defaults)
        let scope = SystemAudioScope(stored: defaults.string(forKey: Self.systemAudioScopeKey))
        systemAudioScope = scope
        // First launch defaults to the bundled demo: it needs no permission,
        // so the canvas is alive before anything can be denied.
        let stored = defaults.string(forKey: Self.sourceKindKey) ?? ""
        let kind = AudioSourceKind(rawValue: Self.migrated(stored)) ?? .demo
        sourceKind = kind
        let clock = makeSongClock(kind)
        songClock = clock
        func intake(_ kind: AudioSourceKind) -> SoundIntake {
            clock.intake(for: kind, analyzer: .shared)
        }
        systemCapture = makeSystemCapture(scope, intake(.systemAudio))
        inputCapture = makeInputCapture(intake(.inputDevice))
        fileSource = makeFileSource(intake(.audioFile))
        demoSource = makeFileSource(intake(.demo))
        #if PLAYER_INTEGRATION
        songNames = SongNames(listener: clock.listener, defaults: defaults)
        songMemory = SongMemory(
            listener: clock.listener, recorder: clock.recorder, store: SongStore(folder: Self.songFolder),
            defaults: defaults)
        #endif
        #if MUSIC_APP_SOURCE
        remote = PlayerRemote(
            observer: nowPlayingObserver, linkedCovers: .spotify(isOn: PlayerIntegration.isOn),
            defaults: defaults)
        #endif
        // Not written down: nobody has picked it, unless it is the one that is stored already.
        visualizerID = director.opening()
        // Default on; read via `bool(forKey:)` (not a plain object cast) so
        // the screenshots-style `-loudnessNormalization NO` argument-domain
        // injection keeps working.
        loudnessNormalizationEnabled =
            defaults.object(forKey: Self.loudnessKey) == nil
            ? true
            : defaults.bool(forKey: Self.loudnessKey)
        showsWelcome = !defaults.bool(forKey: Self.welcomeKey)
        // Reads two stored properties, so it can only run once they all are.
        firstRunDemoPending = showsWelcome && sourceKind == .demo
        for kind in AudioSourceKind.allCases {
            source(for: kind).onStopped = { [weak self] in self?.handleSourceStopped(kind) }
        }
        for source in [demoSource, fileSource] { source.onMap = { [weak self] in self?.mapChanges += 1 } }
        lastFile.onLateFind = { [weak self] in self?.fileIsThere($0) }
        systemCapture.onHearing = { [weak self] in self?.handleHearing($0) }
        systemCapture.playerIsPlaying = { [weak self] in self?.detectedTrack?.isPlaying == true }
        #if PLAYER_INTEGRATION
        nameSongs(with: songNames)
        rememberSongs(with: songMemory)
        #endif
        refreshPermissions()
        // didSet doesn't fire during init, so push the stored values once.
        analyzer.setAutoGainEnabled(loudnessNormalizationEnabled)
        defaults.set(sourceKind.rawValue, forKey: Self.sourceKindKey)
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (AppState) -> Void) {
            observers.append(
                workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { body(self) } }
                })
        }
        observe(NSWorkspace.accessibilityDisplayOptionsDidChangeNotification) {
            $0.reduceMotion = reducesMotion()
        }
        observe(NSWorkspace.didMountNotification) { $0.lookAgainForFile() }
    }

    /// Rewrites a stored source kind that no longer exists.
    ///
    /// `musicApp` was retired: now-playing is a layer over system audio rather
    /// than a source of its own, and system audio is what that source was
    /// really listening to all along (Music.app exposes no audio stream, so it
    /// went through the same capture). Anyone whose last session used it lands
    /// on the source that still behaves identically.
    ///
    /// Internal rather than private only so it can be tested: it is the one
    /// piece of this class that runs before anything else exists, and it runs
    /// exactly once per install.
    static func migrated(_ stored: String) -> String {
        stored == "musicApp" ? AudioSourceKind.systemAudio.rawValue : stored
    }

    /// The decisions this class makes, as a value that can be asked about them
    /// without performing any of them. Rebuilt on every read — it is a
    /// snapshot of right now, and a stale one would be a bug.
    private var policy: PlaybackPolicy {
        PlaybackPolicy(
            sourceKind: sourceKind,
            isLive: isLive,
            microphoneStatus: microphoneStatus,
            blockedPermission: blockedPermission,
            hasFile: hasFile,
            showsWelcome: showsWelcome,
            firstRunDemoPending: firstRunDemoPending)
    }

    // MARK: - The visualizer

    /// The user's own pick, which is also what the next launch opens with. It stays: the
    /// Director is off from here on, until somebody turns it back on.
    func chooseVisualizer(_ id: String) {
        visualizerID = id
        director.pick(id)
    }

    /// The switch "Change with the Music". Whoever turns it off keeps what is on, as if they had picked it.
    func letDirectorChoose(_ isOn: Bool) {
        if isOn { director.isOn = true } else { chooseVisualizer(visualizerID) }
    }

    /// The Director's pick. It isn't remembered: nobody chose it, and that would write to
    /// disk every half minute for as long as music plays.
    func directVisualizer(_ id: String) {
        visualizerID = id
    }

    // MARK: - The four sources

    /// The one remaining place the source taxonomy is spelled out. Not private, so
    /// that a test can ask each of them where it puts its sound.
    func source(for kind: AudioSourceKind) -> any AudioSource {
        switch kind {
        case .demo: demoSource
        case .systemAudio: systemCapture
        case .inputDevice: inputCapture
        case .audioFile: fileSource
        }
    }

    private var activeSource: any AudioSource { source(for: sourceKind) }

    private var allSources: [any AudioSource] { AudioSourceKind.allCases.map(source(for:)) }

    /// Republishes the active source's own answer for SwiftUI. Every start and
    /// stop is followed by one of these; nothing else writes `isLive`.
    private func syncLiveState() {
        isLive = activeSource.isRunning
    }

    /// A source died without us stopping it: an input device unplugged, or a
    /// tap that couldn't be replaced. Without this the app would go on saying
    /// that it is listening.
    ///
    /// A source that isn't the active one has nothing to resync — it was
    /// already stopped when the source changed. One that wasn't live yet has:
    /// a headset can go away in the moment in which its microphone opens, and
    /// whoever has chosen it should hear why nothing listens.
    private func handleSourceStopped(_ kind: AudioSourceKind) {
        guard kind == sourceKind else { return }
        isWanted = false
        syncLiveState()
        refreshPermissions()
        if let permission = kind.requiredPermission, !transport.isAvailable(kind) {
            blockedPermission = permission
        } else if kind == .demo || kind == .audioFile {
            setStatus("The sound output went away. Choose another one, then press Play to go on.")
        } else {
            // Lower-cased source label, so this reads "…to system audio." and
            // "…to audio input." off the same vocabulary the menu uses.
            setStatus("Stopped listening to \(kind.label.lowercased()). Press ⌘L to start again.")
        }
    }

    /// Every window that opens calls this, and only the first one is the launch.
    func onAppear() {
        guard !Self.hostsTests, launch() else { return }
        prepareModels()
        followPlayers()
        // Detection runs regardless of source and costs nothing — no
        // permission, no polling, one callback per track change.
        nowPlayingObserver.start()
        #if MUSIC_APP_SOURCE
        remote.start()
        remote.askConnectedPlayers()
        // `-logPosition YES` puts the Player's position in the log once a second, to compare
        // with the Player itself (docs/macos-integration.md, "Player Control").
        if defaults.bool(forKey: "logPosition") { Task { await remote.followPosition() } }
        #endif
        #if PLAYER_INTEGRATION
        songNames.start()
        songMemory.start()
        #endif
    }

    /// What a launch does with the Source, once for as long as the app runs. Another window, or one that comes back by
    /// the Dock, must not start what somebody has stopped. Says whether this was the launch. The tests call it, because
    /// `onAppear` leaves the Mac alone around them.
    @discardableResult
    func launch() -> Bool {
        guard !hasLaunched else { return false }
        hasLaunched = true
        followHardware()
        // First run: the canvas stays quiet until the welcome sheet is
        // answered (`.waitForWelcome`). `completeWelcome` and `selectSource`
        // pick this up again.
        switch policy.startupAction() {
        case .start: Task { await startActiveSource() }
        case .findFile:
            // Whoever has gone on to another Source since doesn't have to hear that this one's file is gone.
            Task {
                if await findFile() == nil, sourceKind == .audioFile, let missingFile {
                    sayOnce(PlaybackPolicy.words(forMissing: missingFile))
                }
            }
        case .waitForWelcome, .doNothing: break
        }
        return true
    }

    /// Whether this is the app that hosts the tests. It draws its canvas and leaves the rest of the Mac alone.
    ///
    /// It used to go on with whatever Source a Debug build had played last. So every `make test` opened a real
    /// system-audio tap, and Core Audio once stopped answering the whole Mac just as one came up. Tests that need a
    /// Source make an `AppState` of their own, with a tap that hears nothing.
    static var hostsTests: Bool { RealHardware.isOffLimits }

    /// What happens when a Player reports a Track, or that it was paused or goes on. Player Control sees to the cover
    /// and the position, the clock starts over with a new song, and a tap that has heard nothing so far is looked at
    /// again.
    func followPlayers() {
        nowPlayingObserver.onTrackChange = { [weak self] _, track in
            #if MUSIC_APP_SOURCE
            self?.remote.trackChanged()
            #endif
            self?.songClock.playerReports(track)
            if track.isPlaying { self?.systemCapture.recheck() }
        }
        #if PLAYER_INTEGRATION
        nowPlayingObserver.onReport = { [weak self] player, report in
            self?.songMemory.hear(report, from: player)
        }
        #endif
    }

    /// Gets Music Understanding ready for the first question about the beat.
    func prepareModels() {
        if let url = DemoTrack.url { songClock.listener.prepare(with: url) }
    }

    #if PLAYER_INTEGRATION
    // MARK: - Songs that no player names

    /// Tells `names` what is being heard, and shows what it finds out. Tests bring one with a catalog of their own.
    func nameSongs(with names: SongNames) {
        songNames = names
        names.surroundings = { [weak self] in
            guard let self else { return .init(source: .demo) }
            return .init(
                // The one that the listener has the sound of. `sourceKind` is a moment ahead of it.
                source: songClock.source,
                // The tap follows the choice a moment later, in both directions.
                hearsOnlyPlayers: systemAudioScope == .players || hearsOnlyPlayers,
                playerIsPlaying: nowPlayingObserver.current?.track.isPlaying == true)
        }
    }

    /// The song that Shazam has recognized. A player that is playing knows better, and at once. One that is paused
    /// doesn't, because that isn't what is heard.
    private var namedSong: SongName? {
        // The name comes first. SwiftUI isn't told when the clock changes its Source, so a view that asked in between
        // and never got as far as the name wouldn't hear of it either.
        guard let name = songNames.name, sourceKind == songClock.source,
            nowPlayingObserver.current?.track.isPlaying != true
        else { return nil }
        return name
    }

    // MARK: - Songs that have been played before

    /// Tells `memory` what is being heard and where a connected player is. Tests bring one with a folder of their own.
    func rememberSongs(with memory: SongMemory) {
        songMemory = memory
        memory.surroundings = { [weak self] in
            guard let self else { return .init() }
            return .init(
                chosen: sourceKind, heard: songClock.source, isLive: isLive, scope: systemAudioScope,
                tap: systemCapture.hears,
                place: remote.position.flatMap {
                    $0.isPlaying ? SongPlace(position: $0.seconds, time: $0.readAt) : nil
                })
        }
        memory.whenTurnedOn = { [weak self] in self?.systemAudioScope = .players }
        memory.followPosition = { [weak self] in await self?.remote.followPosition() }
    }

    /// The app around the tests must not touch anybody's songs.
    private static var songFolder: URL {
        hostsTests ? .temporaryDirectory.appending(path: UUID().uuidString) : SongStore.folder
    }
    #endif

    // MARK: - Derived UI state

    /// Transport state — only meaningful for sources we can actually drive.
    ///
    /// Two senses used to be tangled together in a four-case switch. Now there
    /// is exactly one place they differ: wherever transport is on screen this
    /// is the *Player's* state, and everywhere else it is ours.
    var isPlaying: Bool {
        // Once transport is on screen the buttons drive the *Player*, so they
        // have to show the Player's state, not ours.
        if sourceKind == .systemAudio, showsTransport { return detectedTrack?.isPlaying ?? false }
        return isLive
    }

    /// Whether the app hears what its Source brings, and not only plays it. Without
    /// the permission it doesn't, although system audio has started then.
    var isHearing: Bool { sourceKind.isListenedTo && isLive && blockedPermission == nil }

    /// Everything the menu bar and the canvas chrome need to *say* about the
    /// current source and which sources are offerable, in one pure value.
    ///
    /// Built fresh on every read rather than stored: reading it from inside a
    /// view `body` touches `sourceKind`, `isLive` and the permission flags
    /// through the `@Observable` accessors, so SwiftUI registers exactly the
    /// dependencies the old scattered switches did. A cached copy would freeze
    /// them.
    var transport: TransportPresentation {
        TransportPresentation(
            sourceKind: sourceKind,
            isLive: isLive,
            hasHeardSystemAudio: hasHeardSystemAudio,
            microphoneStatus: microphoneStatus,
            visualizerID: visualizerID)
    }

    /// The player Synesthia can see, if any. Scoped to the system-audio source
    /// on purpose: that is the only source that is actually *hearing* the
    /// player, and a Spotify badge over a live microphone feed would be a lie.
    var detectedPlayer: MediaPlayer? {
        guard sourceKind == .systemAudio else { return nil }
        return nowPlayingObserver.current?.player
    }

    private var detectedTrack: NowPlayingTrack? {
        guard sourceKind == .systemAudio else { return nil }
        return nowPlayingObserver.current?.track
    }

    /// Whether prev/play/next are on offer — i.e. the user has connected the player
    /// in the badge.
    var showsTransport: Bool {
        #if MUSIC_APP_SOURCE
        detectedPlayer.map { remote.connection(to: $0) == .connected } ?? false
        #else
        false
        #endif
    }

    /// The offer to connect the player in the badge, for the menus. Those go on making it
    /// after a no. Nil in the App Store build, which sends no Apple Events at all.
    var playerOffer: PlayerOffer? {
        #if MUSIC_APP_SOURCE
        guard let player = detectedPlayer, player.isScriptable else { return nil }
        let connection = remote.connection(to: player)
        guard connection != .connected else { return nil }
        return PlayerOffer(
            player: player, isConnecting: connection == .asking, note: remote.note(for: player))
        #else
        return nil
        #endif
    }

    /// The same for the badge, which stops once the user has said no. It is over the
    /// picture whenever the pointer moves, and would be nagging.
    private var badgeOffer: PlayerOffer? {
        #if MUSIC_APP_SOURCE
        guard let offer = playerOffer, remote.connection(to: offer.player) != .declined else { return nil }
        return offer
        #else
        return nil
        #endif
    }

    var windowTitle: String {
        #if PLAYER_INTEGRATION
        // Not the name. macOS may write down what a window is called, to bring it back, and nothing about a song
        // that Shazam has named goes to disk.
        if namedSong != nil { return "Synesthia" }
        #endif
        if let track = detectedTrack, !track.title.isEmpty {
            return track.artist.isEmpty ? track.title : "\(track.title) — \(track.artist)"
        }
        if sourceKind == .demo {
            return DemoTrack.title
        }
        if sourceKind == .audioFile, let info = nowPlaying {
            return info.artist.isEmpty ? info.title : "\(info.title) — \(info.artist)"
        }
        return "Synesthia"
    }

    /// Track metadata, only when we genuinely have some.
    var nowPlaying: NowPlayingInfo? {
        #if PLAYER_INTEGRATION
        if let song = namedSong {
            return NowPlayingInfo(
                title: song.title, artist: song.artist, album: "",
                artwork: nil, player: nil, playerIcon: nil,
                isPlaying: isLive, symbol: "shazam.logo.fill",
                seed: "\(song.artist)|\(song.title)", page: song.page)
        }
        #endif
        if let player = detectedPlayer, let track = detectedTrack {
            return NowPlayingInfo(
                title: track.title, artist: track.artist, album: track.album,
                artwork: artwork(for: track), player: player,
                playerIcon: nowPlayingObserver.playerIcon,
                isPlaying: track.isPlaying, symbol: "music.note",
                seed: track.paletteSeed, offer: badgeOffer)
        }
        if sourceKind == .demo {
            return NowPlayingInfo(
                title: DemoTrack.title, artist: "", album: "",
                artwork: nil, player: nil, playerIcon: nil,
                isPlaying: isLive, symbol: "music.note",
                seed: DemoTrack.title)
        }
        // The one from before the last launch has its name before anybody has found it.
        if sourceKind == .audioFile, hasFile, let file = fileURL?.lastPathComponent ?? lastFile.name {
            let (tags, name) = (fileTags, (file as NSString).deletingPathExtension)
            return NowPlayingInfo(
                title: tags.flatMap { $0.title.isEmpty ? nil : $0.title } ?? name,
                artist: tags?.artist ?? "", album: tags?.album ?? "",
                artwork: tags == nil ? nil : fileCover, player: nil, playerIcon: nil,
                isPlaying: isLive, symbol: "music.note",
                seed: tags.flatMap { $0.album.isEmpty ? nil : $0.album } ?? name)
        }
        return nil
    }

    /// The same, and where nothing says what is playing, what to do about it and where the sound comes from. Its symbol
    /// is never that of the Source, which is in the same pod.
    var heard: NowPlayingInfo {
        if awaitedFile == nil, let nowPlaying { return nowPlaying }
        let device = inputDevices.first { $0.id == selectedInputDeviceID }?.name
        return NowPlayingInfo(
            title: String(
                localized: transport.situation(
                    scope: systemAudioScope, device: device, blocked: blockedPermission,
                    isHeard: systemCapture.hearsSound, missingFile: missingFile, awaitedFile: awaitedFile)),
            artist: sourceKind.label, album: "", artwork: nil, player: nil, playerIcon: nil,
            isPlaying: isLive, symbol: sourceKind == .inputDevice ? "waveform" : "music.note",
            seed: sourceKind.label, isNamed: false)
    }

    private func readTags() {
        readingTags?.cancel()
        (fileTags, fileCover) = (nil, nil)
        guard let fileURL else { return }
        readingTags = Task { [weak self] in
            let tags = await FileTags.read(fileURL)
            guard !Task.isCancelled, let self else { return }
            // One image for as long as the file is open, or the palette Cover would be worked out again and again.
            fileCover = tags.cover.map { NSImage(cgImage: $0, size: .zero) }
            fileTags = tags
        }
    }

    // MARK: - The timeline

    /// The song that the timeline shows at the host time `time`: its map, where in it the music is that is heard then,
    /// and whether a click can take it anywhere else. Nil where there is no map.
    struct SongOnTimeline {
        let map: SongMap
        let position: Double
        let canJump: Bool
    }

    func songOnTimeline(at time: Double) -> SongOnTimeline? {
        // Like the canvas. Otherwise the line would pass a Drop two seconds before anybody hears it over AirPlay.
        let way = ear.seconds(for: sourceKind)
        if let file = source(for: sourceKind) as? FileSource {
            return file.map.map {
                SongOnTimeline(map: $0, position: file.position(at: time - way), canJump: true)
            }
        }
        #if PLAYER_INTEGRATION
        guard sourceKind == .systemAudio, let player = detectedPlayer else { return nil }
        // One that isn't connected can't be told to go anywhere, so its timeline is only there to look at.
        let isConnected = remote.connection(to: player) == .connected
        let song = songMemory.songOnTimeline(
            at: time, track: detectedTrack, asked: isConnected ? remote.position : nil, way: way)
        return song.map { SongOnTimeline(map: $0.map, position: $0.position, canJump: isConnected) }
        #else
        return nil
        #endif
    }

    /// Goes to a place in the song that is on the timeline, in seconds from its start.
    func jump(to position: Double) {
        // Whoever has pressed a key for it sees where it went.
        frontCanvas?.touch()
        Task { await jump(to: position) }
    }

    /// Returns when the music is there.
    func jump(to position: Double) async {
        if let file = source(for: sourceKind) as? FileSource {
            do { try await file.jump(to: position) } catch { setStatus(error.localizedDescription) }
            return syncLiveState()
        }
        #if PLAYER_INTEGRATION
        guard sourceKind == .systemAudio, showsTransport else { return }
        guard let player = detectedPlayer else { return }
        let bearings = songMemory.bearings
        let result = await remote.jump(to: position)
        if case .success(let place?) = result {
            songMemory.playerHasJumped(player, to: place, with: bearings)
        }
        report(result.map { _ in })
        #endif
    }

    /// Where a step along the timeline goes. Nil if there is no timeline to go along, or nothing on it in that direction.
    /// A few seconds on or back is possible in every file, also in one that has no map yet or is too long for one.
    func place(_ step: SongTimeline.Step) -> Double? {
        let now = CACurrentMediaTime()
        if let song = songOnTimeline(at: now) {
            return song.canJump ? SongTimeline(song.map).place(step, from: song.position) : nil
        }
        guard let file = activeSource as? FileSource, let length = file.length else { return nil }
        return SongTimeline.skip(
            step, from: file.position(at: now - ear.seconds(for: sourceKind)), in: length)
    }

    /// Whether a step along the timeline can go anywhere, as far as a menu can know. It isn't told where the music is.
    func canGo(_ step: SongTimeline.Step) -> Bool {
        _ = mapChanges
        let file = activeSource as? FileSource
        #if PLAYER_INTEGRATION
        let remembersSongs = songMemory.remembers
        #else
        let remembersSongs = false
        #endif
        return transport.canGo(
            step, in: file?.map.map { .mapped($0) } ?? (file?.length == nil ? .closed : .open),
            remembersSongs: remembersSongs, isConnected: showsTransport)
    }

    /// Says whether there was anywhere to go.
    func go(_ step: SongTimeline.Step) -> Bool {
        guard let place = place(step) else { return false }
        jump(to: place)
        return true
    }

    /// Cover art for a track, when the opt-in Apple Events layer managed to
    /// fetch some *and* it belongs to this track rather than the last one.
    private func artwork(for track: NowPlayingTrack) -> NSImage? {
        #if MUSIC_APP_SOURCE
        return remote.artwork(for: track)
        #else
        return nil
        #endif
    }

    /// The players whose covers this build gets, by name.
    var playersWithCovers: [String] {
        #if MUSIC_APP_SOURCE
        MediaPlayer.all.filter(remote.hasCovers).map(\.name)
        #else
        []
        #endif
    }

    /// The colors of the cover that is showing, for the palette Cover. Nil without one.
    var coverColors: CoverColors? { covers.colors }

    /// The same for the frame loop, which is what keeps them up to date.
    func coverColors(at now: Double) -> CoverColors? {
        covers.look(at: sourceKind == .audioFile ? fileCover : detectedTrack.flatMap(artwork(for:)), now: now)
        return covers.colors
    }

    // MARK: - The canvases

    /// Whether somebody is choosing a visualizer or moving its sliders. The Director waits then.
    var isTuning: Bool { canvases.contains { $0.panel != nil } }

    /// What the Director goes by on a canvas that `lineup` draws. Nothing switches under the hand of somebody in the
    /// gallery, in the options or in a menu, whose Reset and Palette are about the visualizer on the canvas.
    func directorsCanvas(_ lineup: Lineup, isInMenu: Bool, silence: Double) -> Director.Canvas {
        lineup.canvas(selected: visualizerID, isBusy: isTuning || isInMenu, silence: silence)
    }

    /// The one that the menu bar is about.
    var frontCanvas: CanvasChrome? { canvases.last }

    func canvasIsInFront(_ canvas: CanvasChrome) {
        if frontCanvas !== canvas { canvases = canvases.filter { $0 !== canvas } + [canvas] }
        if let panelToOpen { (canvas.panel, self.panelToOpen) = (panelToOpen, nil) }
        if showsWelcome, welcomeCanvas == nil { welcomeCanvas = canvas }
    }

    func canvasIsGone(_ canvas: CanvasChrome) {
        canvas.close()
        canvases.removeAll { $0 === canvas }
        if welcomeCanvas === canvas { welcomeCanvas = nil }
    }

    /// Opens the gallery or the options over the canvas in front, whether or not something is open there. Says whether
    /// there is a canvas. If there is none, the next one opens with them.
    func show(_ panel: CanvasChrome.Panel) -> Bool {
        guard let frontCanvas else {
            panelToOpen = panel
            return false
        }
        frontCanvas.window?.makeKeyAndOrderFront(nil)
        frontCanvas.panel = panel
        return true
    }

    /// The same, and if they are open already it closes them, for the menu bar.
    func toggle(_ panel: CanvasChrome.Panel) -> Bool {
        guard let frontCanvas, frontCanvas.panel == panel else { return show(panel) }
        frontCanvas.panel = nil
        return true
    }

    // MARK: - Transport

    /// Play/pause the *source*. Only drivable sources respond; for live
    /// sources this is the same thing as toggling capture.
    func togglePlay() {
        // What the button says now is what was meant, and a moment later it can say something else. So the first step comes
        // before this returns.
        Task.immediate { await handlePlay() }
    }

    private func handlePlay() async {
        #if MUSIC_APP_SOURCE
        if showsTransport, let player = detectedPlayer {
            // Starting playback with no capture attached would leave the canvas
            // dead, so latch on as well. Not before: a start can wait a minute for
            // the answer to a permission prompt, and a toggle sent after that
            // pauses what the user has started in the meantime. `immediate` sends it
            // now, and the start doesn't have to wait for the Player's answer.
            let attaches = !(detectedTrack?.isPlaying ?? false) && !isLive
            let toggle = Task.immediate { await remote.playPause(player) }
            if attaches { await startActiveSource() }
            // Last, because a start that succeeds clears the banner.
            report(await toggle.value)
            return
        }
        #endif
        await handleSourceToggle()
    }

    /// Start/stop the audio feeding the analyzer, independent of transport.
    func toggleSource() {
        // As in `togglePlay`. A microphone can open between the press and a later turn, and would be stopped by somebody
        // who wanted to listen.
        Task.immediate { await handleSourceToggle() }
    }

    /// Stopping is the same act for every source, so it goes through the
    /// interface. Starting still isn't — each one has its own preparation and
    /// its own way of failing.
    private func handleSourceToggle() async {
        // `isLive` is what the button goes by that somebody has just pressed, and `isRunning` isn't always the same. A file
        // on its way to another place, or a microphone that gives way to another, isn't running for a moment, and the
        // button still says Pause or Stop. A microphone that has just come up is, and the button still says Listen.
        guard !isLive else {
            isWanted = false
            await activeSource.stop()
            syncLiveState()
            // Or coming back to the app would start it again (`activationAction`).
            blockedPermission = nil
            return
        }
        await startActiveSource()
    }

    /// Brings the active source up, whichever it is, for somebody who wants to hear it. Whatever they press goes through
    /// here and to none of the starts below: during a change of the Source everything is stopped once more, and what goes
    /// on after that is up to `isWanted`.
    private func startActiveSource() async {
        isWanted = true
        switch sourceKind {
        case .demo: await startDemo()
        case .systemAudio, .inputDevice: await startCapture()
        case .audioFile: await startFileSource()
        }
    }

    func nextTrack() {
        #if MUSIC_APP_SOURCE
        if showsTransport, let player = detectedPlayer {
            Task { report(await remote.nextTrack(player)) }
            return
        }
        #endif
        restartCurrentSource()
    }

    func previousTrack() {
        #if MUSIC_APP_SOURCE
        if showsTransport, let player = detectedPlayer {
            Task { report(await remote.previousTrack(player)) }
            return
        }
        #endif
        restartCurrentSource()
    }

    /// Sends the active source back to the top, when it is the kind of source
    /// that has a top. A microphone isn't.
    private func restartCurrentSource() {
        guard let source = activeSource as? any RestartableSource else { return }
        isWanted = true
        // At once, as in `togglePlay`: a press on Pause right after it is meant to have the last word.
        Task.immediate {
            do { try await source.restart() } catch AudioSourceError.noFileLoaded {
                // After a relaunch, before it has played for the first time.
                await startActiveSource()
            } catch { setStatus(error.localizedDescription) }
            syncLiveState()
        }
    }

    /// Whether there is a song to start over, or a connected player to go to the one before.
    var canStartOver: Bool { showsTransport || sourceKind == .demo || sourceKind == .audioFile && hasFile }

    // MARK: - Player control (opt-in Apple Events)

    /// Connects a player, because the user clicked on it. Nothing else leads here, and
    /// nothing else brings up macOS's question: one that was asked for a click earlier is
    /// a very different experience from one that ambushes somebody at launch. Up to here
    /// title, artist, album and play state already worked without any permission.
    func connect(_ player: MediaPlayer) {
        #if MUSIC_APP_SOURCE
        Task { report(await remote.connect(player)) }
        #endif
    }

    #if MUSIC_APP_SOURCE
    /// Surfaces a failed Apple Event once, as a banner. Deliberately *not* a
    /// `blockedPermission` card: control is an enhancement, and the canvas is
    /// still perfectly alive without it. What it means for the connection
    /// `PlayerRemote` has already settled.
    private func report(_ result: Result<Void, PlayerRemoteError>) {
        if case .failure(let error) = result { setStatus(error.message) }
    }
    #endif

    // MARK: - First run

    /// Switches to a source from the welcome sheet. Call this *before*
    /// `completeWelcome` — an explicit choice is what retires the demo that
    /// it would otherwise start.
    func selectSource(_ kind: AudioSourceKind) {
        let resolution = policy.welcomeResolution(chose: kind)
        firstRunDemoPending = false
        apply(resolution)
    }

    /// Dismisses the welcome sheet for good. On first run, reaching here with
    /// no source chosen means the user clicked "Play the Demo Track" without granting
    /// anything — the demo is the answer to that, and the only thing that
    /// starts audio on a fresh install.
    func completeWelcome() {
        defaults.set(true, forKey: Self.welcomeKey)
        showsWelcome = false
        let resolution = policy.welcomeResolution(chose: nil)
        firstRunDemoPending = false
        apply(resolution)
    }

    private func apply(_ resolution: PlaybackPolicy.WelcomeResolution) {
        switch resolution {
        case .startDemo:
            // The Demo Track is the Source then.
            Task.immediate { await startActiveSource() }
        case .switchSource(let kind):
            sourceKind = kind
        case .bringUpCurrent:
            // On first run nothing was ever started (see `onAppear`), so
            // `sourceKind`'s `didSet` won't fire and the sheet would dismiss
            // onto a dead canvas.
            handleSourceChange()
        case .doNothing:
            break
        }
    }

    /// Choosing a source from the welcome sheet. Whoever wants a file is asked for one before anything changes: if they
    /// cancel, the sheet stays and so does whatever was playing.
    ///
    /// Says what is wrong if there is no file to play, because the sheet lies over the banner.
    @discardableResult
    func answerWelcome(with kind: AudioSourceKind) async -> String? {
        choices += 1
        guard kind == .audioFile else {
            selectSource(kind)
            completeWelcome()
            return nil
        }
        let fetched = await fileToPlay(inTheSheet: true)
        // They may also have put the sheet away by now.
        guard showsWelcome else { return nil }
        let trouble: String?
        switch fetched {
        case .unwanted: return nil
        case .ready:
            selectSource(kind)
            completeWelcome()
            return nil
        case .gone(let words): trouble = words
        case .broken(let words): trouble = words
        }
        switch await chooseFile() {
        case .opened:
            completeWelcome()
            return nil
        case .canceled: return trouble.map(sayInTheSheet)
        case .failed(let words): return sayInTheSheet(words)
        }
    }

    private func sayInTheSheet(_ words: String) -> String {
        let words = PlaybackPolicy.inTheSheet(words)
        announce(.matters(words))
        return words
    }

    /// Reopens the explainer from the Help menu, over the canvas in front. Says whether there is one. If not, the next
    /// one opens with it.
    func showWelcome() -> Bool {
        if welcomeCanvas == nil { welcomeCanvas = frontCanvas }
        showsWelcome = true
        welcomeCanvas?.window?.makeKeyAndOrderFront(nil)
        return welcomeCanvas != nil
    }

    func openPermissionSettings(_ permission: PrivacyPermission) {
        openExternal(permission.settingsURL)
    }

    // MARK: - Permissions

    func refreshPermissions() {
        hasHeardSystemAudio = defaults.bool(forKey: Self.heardSystemAudioKey)
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// The app came back to the foreground — which is the moment a user
    /// returns from System Settings. Re-read TCC state and, if the active
    /// source was blocked and is now allowed, retry capture unprompted.
    func handleAppActivation() {
        refreshPermissions()
        switch policy.activationAction() {
        case .retryCapture: toggleSource()
        case .renewTap: renewTap()
        case .doNothing: systemCapture.recheck()
        }
        lookAgainForFile()
    }

    /// "Try Again" on the permission card.
    func retryBlockedSource() {
        refreshPermissions()
        guard blockedPermission != nil else { return }
        if isLive { renewTap() } else { toggleSource() }
    }

    private func renewTap() {
        Task { await systemCapture.renew() }
    }

    /// The tap hears something, or doesn't although there is something to hear. The
    /// first settles that the permission is there.
    private func handleHearing(_ finding: TapWatch.Finding) {
        switch finding {
        case .sound:
            if !hasHeardSystemAudio {
                defaults.set(true, forKey: Self.heardSystemAudioKey)
                refreshPermissions()
            }
            if blockedPermission == .systemAudio { blockedPermission = nil }
        case .silence(let surroundings):
            if sourceKind == .systemAudio, isLive,
                surroundings.silenceMeansNoPermission(hasEverHeard: hasHeardSystemAudio)
            {
                blockedPermission = .systemAudio
            }
        }
    }

    // MARK: - Bringing a source up

    private func startDemo() async {
        guard let url = DemoTrack.url else {
            setStatus("The Demo Track is missing. Download Synesthia again.")
            return
        }
        await play(url, with: demoSource, as: .demo) {
            "Couldn't play the Demo Track: \($0.localizedDescription)"
        }
    }

    /// Has one of the two sources play that the app plays itself. It can take seconds until the speakers are ready, and
    /// the user can have chosen another source by then.
    private func play(
        _ url: URL, with source: FileSource, as kind: AudioSourceKind, failure: (any Error) -> String
    ) async {
        defer { syncLiveState() }
        do {
            try await source.play(url: url)
            guard sourceKind == kind else { return await source.stop() }
            statusMessage = nil
        } catch {
            guard sourceKind == kind else { return }
            setStatus(failure(error))
        }
    }

    /// Starts one of the two sources the app *listens* to. How a failure is
    /// read — a permission the user has to grant, one worth a second attempt,
    /// anything else — lives in `PlaybackPolicy`, and this performs it.
    ///
    /// The source is bound once, on entry. Every `await` below — the start
    /// itself, the retry's 350 ms nap — is a window in which the user can
    /// switch sources, and re-reading `activeSource` after one would act on
    /// whichever source is current *then*: a system-audio retry turning into
    /// a microphone prompt nobody asked for, or a "no file chosen" banner.
    private func startCapture(isRetry: Bool = false) async {
        let kind = sourceKind
        let source = activeSource
        defer { syncLiveState() }
        guard !source.isRunning else { return }
        captures += 1
        let own = captures
        do {
            try await source.start()
            // Switched away mid-start. `handleSourceChange` stops them one
            // after another and may not have got to this one, which would
            // feed the analyzer under the new source until then.
            guard sourceKind == kind else {
                await source.stop()
                return
            }
            // Somebody has stopped it, or it has gone away in this very moment
            // and `handleSourceStopped` has just said so.
            guard source.isRunning else { return }
            statusMessage = nil
            blockedPermission = nil
            refreshPermissions()
        } catch {
            // The failure belongs to a source that is no longer selected;
            // the new one has its own bring-up and its own way of failing.
            // And of several who wait for the same start, one is enough to say
            // how it went.
            guard sourceKind == kind, own == captures else { return }
            // A microphone that was just refused has to be known as refused, or
            // coming back to the app would try it again.
            refreshPermissions()
            switch policy.startFailure(for: error, isRetry: isRetry) {
            case .blocked(let permission):
                blockedPermission = permission
            case .retryQuietly:
                try? await Task.sleep(for: .milliseconds(350))
                guard sourceKind == kind, own == captures else { return }
                await startCapture(isRetry: true)
            case .banner(let message):
                setStatus(message)
            case .lastingBanner(let message):
                setStatus(message, clearsItself: false)
            }
        }
    }

    /// Plays the chosen file, or asks for one if there is none or it has gone.
    private func startFileSource() async {
        switch await fileToPlay() {
        case .ready(let file):
            await play(file, with: fileSource, as: .audioFile) {
                PlaybackPolicy.words(for: $0, about: file.lastPathComponent)
            }
        case .gone(let words):
            if let words { sayOnce(words) }
            openFilePanel()
        case .broken(let words): setStatus(words)
        case .unwanted: break
        }
    }

    // MARK: - File source

    /// Whether there is a file to play, as far as anybody knows before looking for it.
    var hasFile: Bool { fileURL != nil || missingFile == nil && lastFile.name != nil }

    /// What becomes of the file when somebody wants to hear it.
    private enum FileToPlay {
        /// Nothing is left that could be wrong with it.
        case ready(URL)
        /// Not where it was, and what to say about that. Or there never was one.
        case gone(String?)
        case broken(String)
        /// They have chosen something else while they waited. Now they want neither the file nor to be asked for another,
        /// and nobody has to tell them what is wrong with this one.
        case unwanted
    }

    /// Finds the file and opens it, for somebody who wants to hear it now. That can take as long as a server does that
    /// doesn't answer. The pod says so meanwhile, unless they are looking at the welcome sheet, whose row does.
    private func fileToPlay(inTheSheet isInTheSheet: Bool = false) async -> FileToPlay {
        let own = choices
        let tells = Task {
            try await Task.sleep(for: looksQuietly)
            guard own == choices, let name = fileURL?.lastPathComponent ?? lastFile.name else { return }
            if !isInTheSheet { awaitedFile = name }
            announce(.passing(String(localized: TransportPresentation.looking(for: name))))
        }
        let fetched = await fetchFile()
        tells.cancel()
        guard own == choices else { return .unwanted }
        awaitedFile = nil
        return fetched
    }

    /// The file was there at the launch. By the first Play it can have another name, or its drive can be gone. So one that
    /// can't be opened is looked for once more.
    private func fetchFile(isAgain: Bool = false) async -> FileToPlay {
        guard let file = await findFile() else {
            return .gone(missingFile.map(PlaybackPolicy.words(forMissing:)))
        }
        do {
            return try await fileSource.fetch(file) ? .ready(file) : .unwanted
        } catch {
            let silent = error is FileSource.NoAnswer
            guard silent || !isAgain else {
                return .broken(PlaybackPolicy.words(for: error, about: file.lastPathComponent))
            }
            // Somebody who has pressed Play twice may have found it already.
            if fileURL == file { fileURL = nil }
            guard silent else { return await fetchFile(isAgain: true) }
            // To look for it would take as long again.
            missingFile = file.lastPathComponent
            return .gone(PlaybackPolicy.words(forMissing: file.lastPathComponent))
        }
    }

    /// Where the file is: the one that is open, or the one that was chosen last if it is still there. If it isn't, it is up
    /// to the caller whether anybody wants to know.
    @discardableResult
    private func findFile() async -> URL? {
        if let fileURL { return fileURL }
        // The launch may be looking already when somebody presses Play.
        let task = findingFile ?? Task { await lookForFile() }
        findingFile = task
        return await task.value
    }

    private func lookForFile() async -> URL? {
        defer { findingFile = nil }
        switch await lastFile.find() {
        case .found(let url): fileIsThere(url)
        case .missing(let name): if fileURL == nil { missingFile = name }
        // Another one has been chosen in the meantime, or there never was one.
        case .none: break
        }
        return fileURL
    }

    private func fileIsThere(_ url: URL) {
        // The message may still say that it isn't.
        if let missingFile, statusMessage == PlaybackPolicy.words(forMissing: missingFile) {
            statusMessage = nil
        }
        (fileURL, missingFile) = (url, nil)
    }

    /// The launch may just have said that the file is gone to somebody who has pressed Play in the meantime.
    private func sayOnce(_ words: String) { if statusMessage != words { setStatus(words) } }

    /// The user was told to connect a drive. When one comes, or when they come back to the app, the file may be there, and
    /// the pod should say so and have a button that plays it.
    private func lookAgainForFile() {
        if sourceKind == .audioFile, missingFile != nil { Task { await findFile() } }
    }

    /// What came of asking for a file.
    enum FileChoice: Equatable {
        case opened, canceled
        /// It can't be played, and this says why.
        case failed(String)
    }

    func openFilePanel() {
        Task { await openFile() }
    }

    /// Asks for a file and plays it. If nobody chooses one, or it can't be opened, whatever was playing goes on.
    @discardableResult
    func openFile() async -> FileChoice {
        let choice = await chooseFile()
        if case .failed(let words) = choice { setStatus(words) }
        return choice
    }

    /// The same, but it leaves it to the caller to say what went wrong.
    private func chooseFile() async -> FileChoice {
        // Whatever else somebody has chosen and is still waiting for, this is what they want now.
        choices += 1
        // One question at a time.
        guard !isPickingFile else { return .canceled }
        isPickingFile = true
        let picked = await pickFile()
        isPickingFile = false
        guard let url = picked else { return .canceled }
        do {
            try fileSource.load(url: url)
        } catch {
            return .failed(PlaybackPolicy.words(for: error, about: url.lastPathComponent))
        }
        lastFile.keep(url)
        (fileURL, missingFile) = (url, nil)
        // Coming from another source, that is what plays it.
        guard sourceKind == .audioFile else {
            sourceKind = .audioFile
            return .opened
        }
        syncLiveState()
        Task.immediate { await startActiveSource() }
        return .opened
    }

    /// The open panel. It has a run loop of its own while it is up, which is started from the app's own one: from a task
    /// it would hold up all the others until somebody has answered.
    static func askForFile() async -> URL? {
        await withCheckedContinuation { answer in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.audio]
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    panel.message = "Choose an audio file to visualize"
                    answer.resume(returning: panel.runModal() == .OK ? panel.url : nil)
                }
            }
        }
    }

    /// What the source menus do. The only source that can't simply be switched to is a file that isn't open yet: whatever
    /// is playing goes on until it is, and also if it can't be and somebody cancels the panel that asks for another.
    func chooseSource(_ kind: AudioSourceKind) {
        choices += 1
        guard kind == .audioFile, fileURL == nil || fileSource.currentURL != fileURL else {
            sourceKind = kind
            return
        }
        let wasMissing = missingFile != nil
        // At once, or it would count as chosen later than whatever comes right after it.
        Task.immediate {
            switch await fileToPlay() {
            case .ready:
                if sourceKind != .audioFile {
                    sourceKind = .audioFile
                } else if wasMissing {
                    // It was the Source all the time, so there is no change that would play it.
                    await startActiveSource()
                }
            case .gone(let words):
                if let words { sayOnce(words) }
                await openFile()
            case .broken(let words):
                setStatus(words)
                await openFile()
            case .unwanted: break
            }
        }
    }

    // MARK: - Source plumbing

    /// Tears everything down (all sources stopped, analyzer cleared so the
    /// old source's tail doesn't linger) and brings up whatever the new
    /// source needs. Stopping every source unconditionally is still simpler
    /// than tracking which one was running, and now it is one line.
    ///
    /// Stopping can take a while, and the user can have chosen another one by then. Then only the last change goes on, and
    /// it needn't be the last to get anywhere. An older one that came after it would stop the source that it has started,
    /// or take away the song that has begun.
    private func handleSourceChange() {
        sourceChanges += 1
        let own = sourceChanges
        // What was wrong with the old one. Whatever comes up from here on is about the new one, and stays.
        statusMessage = nil
        blockedPermission = nil
        (isChangingSource, isWanted) = (true, true)
        #if PLAYER_INTEGRATION
        songMemory.look()
        #endif
        sourceChange = Task {
            for source in allSources {
                await source.stop()
                guard own == sourceChanges else { return }
            }
            isChangingSource = false
            syncLiveState()
            analyzer.reset()
            songClock.change(to: sourceKind)
            #if PLAYER_INTEGRATION
            songNames.look()
            #endif
            // Somebody has pressed Stop or Pause while the old one was still falling silent, and meant the new one.
            guard isWanted else { return }

            switch policy.bringUpAction() {
            case .start:
                #if MUSIC_APP_SOURCE
                if sourceKind == .systemAudio {
                    // Detection keeps running across source changes, but a
                    // Player that has been sitting paused since before the
                    // switch will not re-announce itself, so ask. Scoped to
                    // this source because asking means an Apple Event.
                    remote.askConnectedPlayers()
                }
                #endif
                await startActiveSource()
            case .loadAndPlayFile:
                await startFileSource()
            case .doNothing:
                break
            }
        }
    }

    // MARK: - The Mac's devices

    /// Hears about the devices for as long as the app runs. Core Audio can have stopped answering, and nothing on this
    /// Mac has any sound then. The user should know that it isn't this app.
    func followHardware(patience: Duration = .seconds(6)) {
        let words = AudioSourceError.notAnswering.localizedDescription
        let warning = Task { [weak self] in
            try? await Task.sleep(for: patience)
            if !Task.isCancelled { self?.setStatus(words, clearsItself: false) }
        }
        Task { [weak self, devices = hardware.devices()] in
            for await now in devices {
                warning.cancel()
                guard let self else { return }
                if statusMessage == words { statusMessage = nil }
                take(now)
            }
        }
    }

    /// Lets go of a selected input device that is no longer there. Otherwise an unplugged interface stays in the
    /// picker, and starting it again hands Core Audio a dead device ID —
    /// which `AudioUnitSetProperty` refuses without a word, so the engine
    /// opens the default input while the picker still names the old one.
    private func take(_ devices: SoundDevices) {
        let isAnother = devices.output?.uid != ear.device?.uid
        ear.follow(devices.output)
        // The first answer isn't a change, but then nothing is playing yet that could mind.
        if isAnother { for source in [demoSource, fileSource] { source.outputChanged() } }
        if inputDevices != devices.inputs { inputDevices = devices.inputs }
        guard let selected = selectedInputDeviceID, !inputDevices.contains(where: { $0.id == selected })
        else {
            return
        }
        // Its engine says so too, and this can be sooner. Whoever lets go of a device that somebody wants to hear starts
        // the default one, and nobody has asked for that microphone. So for a moment nobody wants to hear anything.
        let isMissed = sourceKind == .inputDevice && isWanted
        let isUp = isLive || inputCapture.isRunning || inputCapture.isOpening || isChangingSource
        if isMissed { isWanted = false }
        if isMissed, isUp {
            inputCapture.stop()
            handleSourceStopped(.inputDevice)
        }
        selectedInputDeviceID = nil
        // One that couldn't be opened was never up, and the user was told to choose another.
        if isMissed, !isUp { isWanted = true }
    }

    // MARK: - Power

    /// A canvas has come into view or gone out of it.
    ///
    /// While none is in view the tap rests: nobody sees what the sound would do, and
    /// macOS shows its recording indicator for as long as it runs. The other sources
    /// go on, but nobody works out the beat in them. A file is there to be heard. A
    /// microphone would lose its first second whenever a window comes back, a headset
    /// would switch to its other profile and back each time, and macOS's orange dot
    /// would go on and off. It keeps nobody awake, though (see `DevicesBeingRead`).
    func setCanvas(_ canvas: ObjectIdentifier, isVisible: Bool) {
        if isVisible { visibleCanvases.insert(canvas) } else { visibleCanvases.remove(canvas) }
        restTask?.cancel()
        guard visibleCanvases.isEmpty else { return rest(false) }
        // Mission Control and Spaces cover a window for a moment.
        restTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { rest(true) }
        }
    }

    private func rest(_ rests: Bool) {
        systemCapture.rest(rests)
        songClock.listener.rest(rests)
        #if PLAYER_INTEGRATION
        songMemory.look()
        #endif
    }

    /// A canvas has got something to watch, or no longer has (see
    /// `CanvasPower.keepsDisplayAwake`).
    func setCanvas(_ canvas: ObjectIdentifier, isWatched: Bool) {
        if isWatched { watchedCanvases.insert(canvas) } else { watchedCanvases.remove(canvas) }
        refreshPowerAssertion()
    }

    /// Holds an activity assertion while there is something to watch, so a
    /// fullscreen visualizer doesn't get interrupted by the display going to
    /// sleep — and, just as importantly, releases it when there isn't.
    ///
    /// Being Live is not enough. Listening to the Mac's sound goes on when the
    /// music has stopped and when the window is minimized, and either way the
    /// display would stay lit all night for nobody.
    private func refreshPowerAssertion() {
        let shouldHold = isLive && !watchedCanvases.isEmpty
        if shouldHold, powerAssertion == nil {
            powerAssertion = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated],
                reason: "Rendering an audio visualizer")
        } else if !shouldHold, let assertion = powerAssertion {
            ProcessInfo.processInfo.endActivity(assertion)
            powerAssertion = nil
        }
    }

    /// Shows a banner message and schedules its disappearance; a newer
    /// message cancels the older one's clear timer.
    private func setStatus(_ message: String, clearsItself: Bool = true) {
        statusMessage = message
        announce(.matters(message))
        statusClearTask?.cancel()
        guard clearsItself else { return }
        statusClearTask = Task { [weak self, bannerStays] in
            try? await Task.sleep(for: bannerStays)
            if !Task.isCancelled { self?.statusMessage = nil }
        }
    }
}

#if DEBUG
/// A failed expectation prints whatever is in the values it names. For an app that takes half a minute on the main actor,
/// and by then others have failed because of it.
extension AppState: nonisolated CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}
#endif

/// Hands a URL to the system — a web page from the Help menu, or an
/// `x-apple.systempreferences:` deep link into the pane a permission lives in.
///
/// One wrapper because there were two: `AppState.openPermissionSettings` and a
/// private `SynesthiaApp.open(_:)` that did the same thing for the Help menu's
/// five links.
func openExternal(_ url: URL?) {
    guard let url else { return }
    NSWorkspace.shared.open(url)
}

func openExternal(_ urlString: String) {
    openExternal(URL(string: urlString))
}
