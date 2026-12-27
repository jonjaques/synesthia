import AVFoundation
import CoreAudio
import Foundation
import Synchronization

/// The places audio can come from. Exactly one is active at a time
/// (`AppState.sourceKind`); all of them end up funneling PCM buffers into the
/// same `AudioAnalyzer`.
///
/// - `demo`: two minutes of music bundled with the app, played by this app itself.
///   The only source that needs **no** permission at all, which is why it is
///   the first-launch default — the visuals are provably alive before any TCC
///   prompt fires (see docs/app-store-launch-plan.md §B4).
/// - `systemAudio`: everything the Mac plays, or only the Players (see
///   `SystemAudioScope`), captured with a Core Audio tap (see
///   `SystemAudioTap`). This is also where now-playing lives:
///   `NowPlayingObserver` recognizes whatever media player is producing that
///   audio and the badge names the track. There is deliberately no separate
///   "Music app" source any more — it was never a distinct *audio* path (Music
///   exposes no stream, so it went through the same capture), and making it a
///   source meant a user had to know which one to pick. See
///   docs/macos-integration.md.
/// - `inputDevice`: a microphone/line-in, tapped with AVAudioEngine.
/// - `audioFile`: a local file played by this app itself.
nonisolated enum AudioSourceKind: String, CaseIterable, Identifiable, Codable {
    case demo
    case systemAudio
    case inputDevice
    case audioFile

    var id: String { rawValue }

    /// The sources offered in the source picker. The demo track is
    /// deliberately not one of them — it lives in the welcome window and the
    /// Help menu, so the picker only lists things a user would genuinely
    /// listen to.
    static var selectable: [AudioSourceKind] {
        allCases.filter { $0 != .demo }
    }

    /// User-facing name in the source menu.
    var label: String {
        switch self {
        case .demo: "Demo Track"
        case .systemAudio: "System Audio"
        case .inputDevice: "Audio Input"
        case .audioFile: "Audio File"
        }
    }

    /// SF Symbol shown next to the label.
    var symbol: String {
        switch self {
        case .demo: "music.quarternote.3"
        case .systemAudio: "speaker.wave.3"
        case .inputDevice: "mic"
        case .audioFile: "waveform"
        }
    }

    /// The macOS privacy permission this source needs before it can produce
    /// sound, or `nil` when it needs none. Drives the first-run explainer.
    var requiredPermission: PrivacyPermission? {
        switch self {
        case .demo, .audioFile: nil
        case .systemAudio: .systemAudio
        case .inputDevice: .microphone
        }
    }
}

/// The privacy permissions a source can need, with the System Settings
/// pane each one lives in. Controlling a player needs one as well, but no source
/// depends on it (see `PlayerRemote`). `x-apple.systempreferences:` URLs open Settings
/// directly at the relevant pane, which is far kinder than describing a path.
enum PrivacyPermission: String, Identifiable, CaseIterable {
    /// Sound only, for `SystemAudioTap`.
    case systemAudio
    case microphone

    var id: String { rawValue }

    /// Names the permission the way System Settings does, so a user hunting
    /// for it in the sidebar sees the same words.
    var title: String {
        switch self {
        case .systemAudio: "System Audio Recording"
        case .microphone: "Microphone"
        }
    }

    /// The imperative form, for the explainer card's heading: `title` names
    /// the permission, this one asks for it.
    var actionTitle: String {
        switch self {
        case .systemAudio: "Allow System Audio Recording"
        case .microphone: "Allow Microphone Access"
        }
    }

    var explanation: String {
        switch self {
        case .systemAudio:
            // It can't say that the permission is missing, because macOS doesn't.
            "Synesthia isn't hearing anything from the other apps on your Mac. If music is playing, turn Synesthia on in System Settings, in the list called System Audio Recording Only. \(Self.whatIsKept(remembersSongs: PlayerIntegration.isOn))"
        case .microphone:
            "Lets Synesthia listen to a microphone, line-in, or instrument interface. It keeps the last 16 seconds in memory to find the beat. The sound is never saved or sent anywhere."
        }
    }

    /// Of what system audio brings in, in an app that can remember songs or in one that can't.
    static func whatIsKept(remembersSongs: Bool) -> String {
        #if PLAYER_INTEGRATION
        if remembersSongs { return SongMemory.permissionNote }
        #endif
        return "The sound stays in memory on your Mac. It is never saved or sent anywhere."
    }

    var symbol: String {
        switch self {
        case .systemAudio: "speaker.wave.3"
        case .microphone: "mic"
        }
    }

    /// Deep link into the exact System Settings pane.
    var settingsURL: URL? {
        let anchor =
            switch self {
            case .systemAudio: "Privacy_AudioCapture"
            case .microphone: "Privacy_Microphone"
            }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}

// MARK: - Bundled demo track

/// The music bundled with the app, which loops and is nobody else's. It comes from
/// `scripts/make_demo_loop.py`. Playing it needs no permission of any kind,
/// so it is what a brand-new user (or an App Review tester) sees first. Its Song
/// Map lies next to it, so its first Drop is known before the first note.
nonisolated enum DemoTrack {
    static let title = "Synesthia Demo Track"
    static let subtitle = "Bundled demo — no permissions needed"

    static var url: URL? {
        Bundle.main.url(forResource: "DemoLoop", withExtension: "m4a")
    }
}

enum AudioSourceError: LocalizedError {
    case noInputDevice
    case microphoneDenied
    case noFileLoaded
    case emptyFile
    case tapFailed(OSStatus)
    case promptUnanswered

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "No audio input device found. Connect a microphone or interface and try again."
        case .microphoneDenied:
            "Microphone access was denied. Enable it in System Settings › Privacy & Security › Microphone."
        case .noFileLoaded: "No audio file chosen yet. Pick one with Open Audio File… (⌘O)."
        case .emptyFile: "The file has no sound in it."
        case .tapFailed(let status): "macOS couldn't set up the capture (error \(status))."
        case .promptUnanswered:
            "macOS asked whether Synesthia may hear your Mac and got no answer. Press ⌘L to be asked again. If that doesn't work, quit Synesthia and reopen it."
        }
    }
}

// MARK: - The source interface

/// One place audio can come from, as the app drives it.
///
/// The engines underneath are genuinely different — a Core Audio tap, an
/// AVAudioEngine input node, an AVAudioPlayerNode graph — but `AppState` only
/// ever needs to start one, stop it, ask whether it is running, and hear about
/// it dying on its own. Before this existed, "is it running" was answered by
/// three booleans on `AppState` that were kept in step by hand at eight call
/// sites, and only one engine could report an external stop at all — so
/// unplugging a USB interface left the app claiming to be listening forever.
protocol AudioSource: AnyObject {
    /// Where its sound goes.
    var intake: SoundIntake { get }
    var isRunning: Bool { get }
    /// Fired when the source stopped without being asked to — an interface
    /// unplugged, a tap that couldn't be replaced. Never for a normal `stop()`.
    var onStopped: (() -> Void)? { get set }

    func start() async throws
    func stop() async
}

/// Sources this app plays itself, which can therefore be sent back to the top.
/// Separate from `AudioSource` because "previous track" means nothing to a
/// microphone.
protocol RestartableSource: AudioSource {
    func restart() throws
}

// MARK: - Audio-thread callbacks

/// Builds the block AVAudioEngine calls with each captured buffer.
///
/// This **must** be created from a `nonisolated` context. The project sets
/// `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, so a closure written inline
/// inside a main-actor method is itself inferred main-actor — and AVFAudio
/// invokes tap blocks on a realtime audio thread. Under Swift 6 the resulting
/// isolation check *traps*: `EXC_BREAKPOINT` inside
/// `swift_task_checkIsolatedSwift`, on the first buffer, every time. Building
/// the block out here, outside any actor, is what keeps it off the main actor.
///
/// Same reasoning as `nonisolated final class AudioAnalyzer` — see CLAUDE.md.
private nonisolated func makeIntakeTap(
    _ intake: SoundIntake, playhead: Playhead? = nil
) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
    { buffer, time in intake.take(buffer, at: time, position: playhead?.position(at: time)) }
}

// MARK: - Input device (mic / line-in)

struct AudioInputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
}

/// Enumerates audio *input* devices via the Core Audio HAL — a C API driven
/// by property queries: build an `AudioObjectPropertyAddress` (selector +
/// scope + element) naming the property you want, ask for its size, then
/// fetch the data into a buffer of that size. Every function below is one
/// instance of that pattern.
enum AudioInputDeviceList {
    static func all() -> [AudioInputDevice] {
        // "All audio devices on the system" is a property of the system object.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &address, 0, nil, &size) == noErr
        else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        // The list includes outputs (speakers, displays); keep only devices
        // that actually have input streams, and not the one a `TapSession` reads.
        return ids.compactMap { id in
            guard id.text(kAudioDevicePropertyDeviceUID)?.hasPrefix(TapSession.deviceUIDPrefix) != true,
                hasInputStreams(id), let name = id.text(kAudioObjectPropertyName)
            else { return nil }
            return AudioInputDevice(id: id, name: name)
        }
    }

    private static func hasInputStreams(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr else { return false }
        return size > 0
    }
}

/// Taps an audio input device (microphone, line-in, virtual loopback device…).
///
/// Uses `AVAudioEngine`, Apple's node-graph audio framework: the engine's
/// built-in `inputNode` represents the capture device, and an installed "tap"
/// is a callback handed every buffer flowing through that node. Nothing is
/// connected downstream, so the input is analyzed but never played back
/// (no feedback squeal when using the built-in mic).
final class InputDeviceCapture: AudioSource {
    let intake: SoundIntake
    private var engine: AVAudioEngine?
    private(set) var isRunning = false
    /// Which device to open. Read at `start`; changing it while running has no
    /// effect until the next one, which is why `AppState` restarts the source
    /// rather than assigning and hoping.
    var deviceID: AudioDeviceID?
    var onStopped: (() -> Void)?
    /// Watches for the device disappearing underneath a running engine.
    private var configurationObserver: NSObjectProtocol?

    init(intake: SoundIntake) {
        self.intake = intake
    }

    func start() async throws {
        guard engine == nil else { return }
        // Triggers the microphone-permission prompt (TCC) on first use.
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else { throw AudioSourceError.microphoneDenied }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        // AVAudioEngine always opens the *default* input; picking a specific
        // device means reaching under the hood and pointing the input node's
        // underlying audio unit at that device ID.
        if var deviceID {
            input.withAudioUnit { unit in
                guard let unit else { return }
                AudioUnitSetProperty(
                    unit, kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global, 0, &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size))
            }
        }
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioSourceError.noInputDevice
        }
        // The tap block runs on an audio thread, so it is built by a
        // nonisolated factory (see makeIntakeTap) rather than written inline;
        // it captures only the intake, never `self`.
        try input.installAudioTap(
            onBus: 0, bufferSize: 1024, format: format,
            tapProvider: makeIntakeTap(intake))
        engine.prepare()
        try engine.start()
        self.engine = engine
        isRunning = true
        // The device went away (unplugged, or switched by the system). The
        // engine stays nominally alive but no buffers arrive, so without this
        // the app would go on saying that it listens to a device that is gone
        // — the one failure of the four sources that nothing was watching for.
        //
        // Deliberately unconditional: macOS posts this for route changes that
        // a capture-only engine may well survive, so it can stop a source that
        // was fine. That direction is the cheap one — the banner says what
        // happened and ⌘L starts it again — while the other direction is the
        // silent freeze this exists to end.
        //
        // Delivered on `.main`, but hopped anyway rather than depending on
        // that (same reasoning as `NotificationRelay`).
        //
        // The hop is also why the handler checks *which* engine is running
        // rather than merely that one is: a notification for this engine can
        // still be in flight when a device switch has already replaced it, and
        // acting on it would stop the healthy replacement and report a death
        // that never happened. It travels as an `ObjectIdentifier` because the
        // engine isn't Sendable.
        let started = ObjectIdentifier(engine)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let current = self.engine, ObjectIdentifier(current) == started
                else { return }
                self.stop()
                self.onStopped?()
            }
        }
    }

    func stop() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        isRunning = false
    }
}

// MARK: - Local file source

/// Plays a local audio file out the default output device while feeding the
/// analyzer from a tap, so the visuals track exactly what you hear. Backs both
/// the audio-file source and the bundled demo track.
///
/// A *Source*, not a Player: Player means an external media app this one can
/// see (see CONTEXT.md). The engine graph is `player → mainMixerNode →
/// (output)`; the analyzer tap sits on the mixer, i.e. post-mix, right before
/// the speakers. The file loops forever: there are always two passes of it in
/// the queue, so that nothing has to be on time where it begins again (see
/// `schedule`).
///
/// It has the Song Map of every file made in the background when it is opened.
/// Until that is there, and for good if there is none, the Beat Clock listens. The
/// Demo Track brings its own, so nobody waits for anything there.
/// A map needs to know where in the song the music is, so every piece of sound
/// comes with its position (see `Playhead`).
final class FileSource {
    let intake: SoundIntake
    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let playhead = Playhead()
    private let mapper: SongMapper
    /// Of the loaded file, once it is made.
    private(set) var map: SongMap?
    private var mapping: Task<Void, Never>?
    private var bearings: Task<Void, Never>?
    private var file: AVAudioFile?
    private var tapInstalled = false
    private(set) var currentURL: URL?
    private(set) var isPlaying = false
    /// Part of the `AudioSource` contract, and never fired: this source stops
    /// only when asked to, and the loop means it never runs out of audio.
    var onStopped: (() -> Void)?
    /// Whether the player still holds scheduled audio. `player.isPlaying` is
    /// false both when *paused* (queue intact) and when *stopped* (queue
    /// cleared); scheduling on resume-from-pause would queue a duplicate pass
    /// of the file on top of the paused one's remainder.
    private var hasQueuedAudio = false
    /// Where in the file the queue began, in seconds.
    private var start = 0.0
    /// The rate at which the player hands over its sound, whatever the file has. See `load`.
    private var rate: Double?
    /// Bumped whenever the queue is cleared (`clearQueue()` / `load()`), so a
    /// loop completion fired by the *old* queue can tell it's stale and must
    /// not schedule into the new one.
    private var generation = 0

    /// The tests bring an engine that needs no speakers and makes no sound, and
    /// a mapper that knows what Music Understanding would say.
    init(intake: SoundIntake, engine: AVAudioEngine = AVAudioEngine(), mapper: SongMapper = SongMapper()) {
        self.intake = intake
        self.engine = engine
        self.mapper = mapper
        engine.attach(player)
    }

    /// An engine that goes away reads whatever is still in the queue to its end first, on the thread that let go of it.
    /// That takes 17 seconds for a day of sound.
    isolated deinit { player.stop() }

    /// If it throws, whatever was loaded still is, and goes on playing.
    func load(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        // A recording that was broken off can be a header and nothing else. The
        // player throws an exception at that which Swift can't catch.
        guard file.length > 0 else { throw AudioSourceError.emptyFile }
        clearQueue()
        self.file = file
        currentURL = url
        start = 0
        makeMap(of: url)
        // The player converts every file to one rate, that of the mixer when the
        // first one is loaded. If it is connected again at another one, its own
        // time is wrong from then on, by more the longer it has played, and with
        // it every position.
        let own = file.processingFormat
        let mixer = engine.mainMixerNode.outputFormat(forBus: 0).sampleRate
        // A Mac without any output has no rate, and starting the engine will say so.
        let rate = rate ?? (mixer > 0 ? mixer : own.sampleRate)
        self.rate = rate
        let format =
            own.channelLayout.map { AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: $0) }
            ?? AVAudioFormat(standardFormatWithSampleRate: rate, channels: own.channelCount)
        engine.disconnectNodeOutput(player)
        try engine.connectNode(player, to: engine.mainMixerNode, format: format)
    }

    /// Plays `url`, loading it first unless it is already the loaded file.
    /// After a relaunch the bookmark restores the URL but nothing is loaded
    /// yet, and the demo is only ever loaded on first play.
    func play(url: URL) throws {
        if currentURL != url { try load(url: url) }
        try play()
    }

    func play() throws {
        guard let file else { throw AudioSourceError.noFileLoaded }
        // Another file, another go at this one, or the same place after a while. Either
        // way its beats aren't where they were.
        if !isPlaying {
            intake.startOver()
            if let map { intake.know(map) }
        }
        if !engine.isRunning {
            if !tapInstalled {
                try engine.mainMixerNode.installAudioTap(
                    onBus: 0, bufferSize: 1024, format: nil,
                    tapProvider: makeIntakeTap(intake, playhead: playhead))
                tapInstalled = true
            }
            engine.prepare()
            try engine.start()
        }
        if !hasQueuedAudio {
            schedule(file)
            hasQueuedAudio = true
        }
        try player.playAudio()
        isPlaying = true
        findPlayhead()
    }

    func pause() {
        player.pause()
        isPlaying = false
        losePlayhead()
    }

    /// Drops whatever is still scheduled, so the next `play()` begins at `start`.
    ///
    /// Was `stop()`. Renamed when `AudioSource` arrived, because the
    /// interface's `stop()` means "stop producing audio" — which for this
    /// source is `pause()`, keeping the position. Left as `stop()` it would
    /// have become the protocol witness silently, and every source switch
    /// would have started discarding the queue with no compile error and no
    /// test failure.
    private func clearQueue() {
        player.stop()
        generation += 1
        hasQueuedAudio = false
        isPlaying = false
        losePlayhead()
    }

    /// Jump back to the start of the file (used as "previous/next track").
    func restart() throws {
        guard file != nil else { throw AudioSourceError.noFileLoaded }
        clearQueue()
        start = 0
        try play()
    }

    /// Goes on somewhere else in the file, in seconds from its start. A paused one
    /// waits there.
    func jump(to position: Double) throws {
        guard let file else { throw AudioSourceError.noFileLoaded }
        let goesOn = isPlaying
        clearQueue()
        let length = Double(file.length) / file.processingFormat.sampleRate
        start = min(max(position, 0), max(length - 0.1, 0))
        if goesOn { try play() }
    }

    /// Puts the rest of the file into the queue and a whole pass behind it. When
    /// one of them is done, it hops back to the main actor and adds another. So
    /// there is always one to go on with, and the loop has no hole in it. It ends
    /// when the queue is cleared.
    private func schedule(_ file: AVAudioFile) {
        let start = AVAudioFramePosition(start * file.processingFormat.sampleRate)
        // One segment can't have more than 2^32 frames, and a day of sound in one file has.
        let most = Int(AVAudioFrameCount.max)
        for first in stride(from: start, to: file.length, by: most) {
            let count = min(file.length - first, Int64(most))
            let isLast = first + count == file.length
            player.scheduleSegment(
                file, startingFrame: first, frameCount: AVAudioFrameCount(count), at: nil,
                completionHandler: isLast ? loopCompletion(generation: generation) : nil)
        }
        schedulePass(file)
    }

    private func schedulePass(_ file: AVAudioFile) {
        player.scheduleFile(file, at: nil, completionHandler: loopCompletion(generation: generation))
    }

    /// The completion block AVAudioEngine calls when one pass finishes.
    ///
    /// `nonisolated` for the same reason as `makeIntakeTap`: AVFAudio invokes
    /// this from its own queue, and a block created in a main-actor context
    /// would trap on Swift 6's isolation check *before* reaching the `Task`
    /// that hops back. Building it here means the hop actually happens.
    ///
    /// Spelled `@Sendable () -> Void` rather than `AVAudioNodeCompletionHandler`
    /// because that SDK typealias is not itself marked `@Sendable`, which the
    /// concurrency checker flags at the call site.
    private nonisolated func loopCompletion(generation: Int) -> @Sendable () -> Void {
        { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == generation, let file = self.file else { return }
                self.schedulePass(file)
            }
        }
    }

    // MARK: - The map

    /// Takes the map that comes with the app, if there is one, or has the file
    /// analyzed while it plays. Whoever opens another one in the meantime doesn't
    /// need this one any more.
    private func makeMap(of url: URL) {
        mapping?.cancel()
        map = mapper.bundledMap(of: url)
        guard map == nil else { return }
        mapping = Task { [mapper, weak self] in
            let map = await mapper.map(of: url)
            guard !Task.isCancelled, let self, let map else { return }
            self.map = map
            if isPlaying { intake.know(map) }
        }
    }

    // MARK: - The position

    /// Whether the sound says where in the file it is, which it does soon after
    /// every start. Only the tests ask.
    var isPlaced: Bool { playhead.isKnown }

    /// Asks the engine until it knows, which takes a few cycles, and then once a
    /// second whether that is still so.
    private func findPlayhead() {
        losePlayhead()
        bearings = Task { [weak self] in
            while !Task.isCancelled {
                guard let isKnown = self?.takeBearings() else { return }
                try? await Task.sleep(for: isKnown ? .seconds(1) : .milliseconds(20))
            }
        }
    }

    private func losePlayhead() {
        bearings?.cancel()
        playhead.lose()
    }

    /// Notes how far the file is ahead of the mixer, whose time comes with every
    /// buffer of the tap. Says whether that is known.
    ///
    /// Only the main thread may do this. Asking the player takes the engine's
    /// lock, and a tap that waits for it while the engine waits for the tap
    /// stands still for good.
    private func takeBearings() -> Bool {
        // Before the first cycle there are times without anything in them, and the
        // player throws an exception at those that Swift can't catch.
        if let mixer = engine.mainMixerNode.lastRenderTime, mixer.isSampleTimeValid,
            let node = player.lastRenderTime, node.isSampleTimeValid,
            // It counts on from where it was paused, and over all the passes.
            let played = player.playerTime(forNodeTime: node), played.isSampleTimeValid,
            // If a cycle was drawn in between, the two don't belong together.
            engine.mainMixerNode.lastRenderTime?.sampleTime == mixer.sampleTime
        {
            playhead.sight(start + played.sampleSeconds, at: mixer.sampleSeconds)
        }
        return playhead.isKnown
    }
}

/// Where in its file a `FileSource` is, for the thread that its tap is on.
nonisolated final class Playhead: Sendable {
    private struct Bearing {
        /// How far the file is ahead of the mixer, in seconds.
        var ahead: Double
        var mixer: Double
    }
    private struct State {
        var last: Bearing?
        var ahead: Double?
    }
    private let state = Mutex(State())

    var isKnown: Bool { state.withLock { $0.ahead != nil } }

    func lose() { state.withLock { $0 = State() } }

    /// The file was at `position` when the mixer's time was `mixer`. It takes two that agree, with time between them,
    /// because in the first cycle after a start the times can be from before it.
    func sight(_ position: Double, at mixer: Double) {
        let bearing = Bearing(ahead: position - mixer, mixer: mixer)
        state.withLock { state in
            if let last = state.last, last.mixer < mixer, abs(last.ahead - bearing.ahead) < 0.002 {
                state.ahead = bearing.ahead
            }
            state.last = bearing
        }
    }

    /// The position of the sound that the mixer had at `time`, in seconds from the start of the file. It counts on when
    /// the file begins again.
    func position(at time: AVAudioTime) -> Double? {
        guard time.isSampleTimeValid else { return nil }
        return state.withLock { $0.ahead }.map { $0 + time.sampleSeconds }
    }
}

nonisolated extension AVAudioTime {
    fileprivate var sampleSeconds: Double { Double(sampleTime) / sampleRate }
}

extension FileSource: RestartableSource {
    var isRunning: Bool { isPlaying }

    func start() async throws { try play() }

    /// `pause()`, not `clearQueue()`: stopping this source means silencing it,
    /// and switching away and back should resume where it left off.
    ///
    /// The engine is paused as well as the player. A running engine keeps
    /// rendering — silence, once the player is paused — and the analyzer tap
    /// on the mixer fires on every render, so a "stopped" demo would go on
    /// appending zeros to the shared `AudioAnalyzer` in between the new
    /// source's buffers. Pausing (unlike stopping) keeps the prepared graph and
    /// the player's position, and `play()` restarts any engine that isn't
    /// running.
    func stop() async {
        pause()
        if engine.isRunning { engine.pause() }
    }
}
