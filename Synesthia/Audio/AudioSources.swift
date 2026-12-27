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

    /// The sources that somebody has of their own, which the welcome sheet explains. The Demo Track is what it
    /// offers to those who don't want to decide yet.
    static let selectable: [AudioSourceKind] = [.systemAudio, .inputDevice, .audioFile]
    /// All of them, in the order of the menus.
    static let menuOrder = selectable + [.demo]

    /// Whether the app hears this one and doesn't play it. Those are listened to and stopped, and the others are
    /// played and paused.
    var isListenedTo: Bool { self == .systemAudio || self == .inputDevice }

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

    static var url: URL? {
        Bundle.main.url(forResource: "DemoLoop", withExtension: "m4a")
    }
}

enum AudioSourceError: LocalizedError {
    case noInputDevice
    case microphoneDenied
    case noFileLoaded
    case emptyFile
    case noOutput
    case tapFailed(OSStatus)
    case promptUnanswered
    case notAnswering

    var errorDescription: String? {
        switch self {
        case .noInputDevice: "No audio input device found. Connect a microphone or interface and try again."
        case .microphoneDenied:
            "Microphone access was denied. Enable it in System Settings › Privacy & Security › Microphone."
        case .noFileLoaded: "No audio file chosen yet. Pick one with Open Audio File… (⌘O)."
        case .emptyFile: "The file has no sound in it."
        case .noOutput:
            "This Mac has nothing to play to at the moment. Choose an output in System Settings › Sound and try again."
        case .tapFailed(let status): "macOS couldn't set up the capture (error \(status))."
        case .promptUnanswered:
            "macOS asked whether Synesthia may hear your Mac and got no answer. Press ⌘L to be asked again. If that doesn't work, quit Synesthia and reopen it."
        case .notAnswering:
            "The sound of this Mac isn't answering. Try again in a moment. If nothing else plays either, restart your Mac."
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
    func restart() async throws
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
    _ intake: SoundIntake, through gate: Gate
) -> @Sendable (AVReadOnlyAudioPCMBuffer, AVAudioTime) -> Void {
    { buffer, time in gate.pass { intake.take(buffer, at: time) } }
}

// MARK: - Input device (mic / line-in)

/// Taps an audio input device (microphone, line-in, virtual loopback device…).
///
/// Uses `AVAudioEngine`, Apple's node-graph audio framework: the engine's
/// built-in `inputNode` represents the capture device, and an installed "tap"
/// is a callback handed every buffer flowing through that node. Nothing is
/// connected downstream, so the input is analyzed but never played back
/// (no feedback squeal when using the built-in mic).
///
/// Setting up that engine asks Core Audio for the device, which can take a while and, if it has stopped answering,
/// forever. So that is done on a queue.
final class InputDeviceCapture: AudioSource {
    let intake: SoundIntake
    private let isAllowed: () async -> Bool
    private let openEar: @Sendable (AudioDeviceID?, SoundIntake) throws -> any OpenEar
    private let limit: Duration
    private let queue = DispatchQueue(label: "synesthia.input-device", qos: .userInitiated)
    private var ear: (any OpenEar)?
    private var starting: Task<Void, any Error>?
    /// Whether it is meant to listen. A headset takes seconds to open its microphone, and somebody can have stopped it by
    /// then.
    private var isWanted = false
    var isRunning: Bool { ear != nil }
    /// Which device to open. Read at `start`; changing it while running has no
    /// effect until the next one, which is why `AppState` restarts the source
    /// rather than assigning and hoping.
    var deviceID: AudioDeviceID?
    var onStopped: (() -> Void)?

    /// `isAllowed` brings up the microphone-permission prompt (TCC) on first use. The tests have neither that nor a
    /// microphone, and bring their own. After `limit` nobody waits for the microphone any longer.
    init(
        intake: SoundIntake, limit: Duration = .seconds(10),
        isAllowed: @escaping () async -> Bool = {
            RealHardware.reach()
            return await AVCaptureDevice.requestAccess(for: .audio)
        },
        openEar: @escaping @Sendable (AudioDeviceID?, SoundIntake) throws -> any OpenEar = {
            RealHardware.reach()
            return try InputEar(device: $0, intake: $1)
        }
    ) {
        (self.intake, self.limit, self.isAllowed, self.openEar) = (intake, limit, isAllowed, openEar)
    }

    /// Comes back when it listens, or when somebody has stopped it in the meantime.
    func start() async throws {
        isWanted = true
        guard ear == nil else { return }
        // Somebody can press the button again before it has started. That waits for the same start.
        let task = starting ?? Task { try await open() }
        starting = task
        try await task.value
    }

    private func open() async throws {
        defer { starting = nil }
        guard await isAllowed() else {
            // Nobody has to be told about a microphone that they no longer want.
            if isWanted { throw AudioSourceError.microphoneDenied } else { return }
        }
        var opened: (any OpenEar)?
        while isWanted, opened == nil {
            let device = deviceID
            do {
                opened = try await queue.run(within: limit) { [intake, openEar] in
                    try openEar(device, intake)
                } late: {
                    $0.close()
                }
            } catch {
                if isWanted { throw error }
            }
            // Another one was chosen in the meantime, or none at all.
            if let ear = opened, !isWanted || device != deviceID {
                close(ear)
                opened = nil
            }
        }
        guard let ear = opened else { return }
        self.ear = ear
        // The hop is also why this checks *which* engine it is about rather than
        // merely that one is running: a notification can still be in flight when a
        // device switch has already replaced the engine, and acting on it would stop
        // the healthy replacement and report a death that never happened.
        ear.change.onceHere { [weak self, weak ear] in
            Task { @MainActor in
                guard let self, let ear, self.ear === ear else { return }
                self.stop()
                self.onStopped?()
            }
        }
    }

    /// Nothing gets into the intake any more when this comes back, although the engine may still be on its way down.
    func stop() {
        isWanted = false
        guard let ear else { return }
        self.ear = nil
        close(ear)
    }

    private func close(_ ear: any OpenEar) {
        ear.gate.close()
        queue.async { ear.close() }
    }
}

/// Something that listens to one device, from the first call to the last. `InputEar` is the real one.
nonisolated protocol OpenEar: AnyObject, Sendable {
    /// All of its sound goes through here.
    var gate: Gate { get }
    /// Comes when the device has gone away or is another one now.
    var change: Signal { get }
    func close()
}

/// One engine that listens to one device. Used on `InputDeviceCapture`'s queue only.
private nonisolated final class InputEar: OpenEar, @unchecked Sendable {
    let gate = Gate()
    let change = Signal()
    private let engine = AVAudioEngine()
    private var observer: (any NSObjectProtocol)?

    init(device: AudioDeviceID?, intake: SoundIntake) throws {
        let input = engine.inputNode
        // AVAudioEngine always opens the *default* input; picking a specific
        // device means reaching under the hood and pointing the input node's
        // underlying audio unit at that device ID.
        if var device {
            input.withAudioUnit { unit in
                guard let unit else { return }
                AudioUnitSetProperty(
                    unit, kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global, 0, &device,
                    UInt32(MemoryLayout<AudioDeviceID>.size))
            }
        }
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioSourceError.noInputDevice
        }
        try input.installAudioTap(
            onBus: 0, bufferSize: 1024, format: format,
            tapProvider: makeIntakeTap(intake, through: gate))
        engine.prepare()
        try engine.start()
        // The device went away (unplugged, or switched by the system). The
        // engine stays nominally alive but no buffers arrive, so without this
        // the app would go on saying that it listens to a device that is gone.
        //
        // Deliberately unconditional: macOS posts this for route changes that
        // a capture-only engine may well survive, so it can stop a source that
        // was fine. That direction is the cheap one — the banner says what
        // happened and ⌘L starts it again — while the other direction is the
        // silent freeze this exists to end.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [change] _ in change.send() }
    }

    func close() {
        gate.close()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Something that somebody wants to know about. It can come before they have said so: a headset that is asked for its
/// microphone goes over to another profile, and the engine that has just been started stops again.
nonisolated final class Signal: Sendable {
    private let state = Mutex((isHere: false, body: (@Sendable () -> Void)?.none))

    func send() {
        let body = state.withLock { state in
            state.isHere = true
            return state.body
        }
        body?()
    }

    /// Calls `body`, on whatever thread it comes in on, whenever it comes. If it is here already, that is now.
    func onceHere(_ body: @escaping @Sendable () -> Void) {
        let isHere = state.withLock { state in
            state.body = body
            return state.isHere
        }
        if isHere { body() }
    }
}

// MARK: - Local file source

/// Plays a local audio file out the default output device while feeding the
/// analyzer what the speakers get, so the visuals track exactly what you hear. Backs both
/// the audio-file source and the bundled demo track.
///
/// A *Source*, not a Player: Player means an external media app this one can
/// see (see CONTEXT.md). This class knows which file it is, its Song Map and whether it
/// is meant to play. A `FileDeck` does the playing, off the main thread. The file
/// loops forever.
///
/// It has the Song Map of every file made in the background when it is opened.
/// Until that is there, and for good if there is none, the Beat Clock listens. The
/// Demo Track brings its own, so nobody waits for anything there.
/// A map needs to know where in the song the music is, so every piece of sound
/// comes with its position (see `Playhead`).
final class FileSource {
    let intake: SoundIntake
    private let deck: FileDeck
    private let mapper: SongMapper
    /// Of the loaded file, once it is made.
    private(set) var map: SongMap?
    private var mapping: Task<Void, Never>?
    private var tape: FileDeck.Tape?
    private(set) var currentURL: URL?
    private(set) var isPlaying = false
    /// Whether it is meant to play. Speakers take up to five seconds to wake up, and that long it is although nobody
    /// hears anything.
    private var isWanted = false
    /// The output is gone and there is no other one, or none that works.
    var onStopped: (() -> Void)?
    /// Goes up with everything that anybody wants. Playing can take seconds to begin, and in between they may have
    /// wanted something else.
    private var wish = 0

    /// The tests bring an engine that needs no speakers and makes no sound, and
    /// a mapper that knows what Music Understanding would say. After `limit` nobody
    /// waits for the speakers any longer. Headphones that are asleep take five seconds.
    init(
        intake: SoundIntake, mapper: SongMapper = SongMapper(), limit: Duration = .seconds(12),
        makeEngine: @escaping @Sendable () -> AVAudioEngine = {
            RealHardware.reach()
            return AVAudioEngine()
        }
    ) {
        self.intake = intake
        self.mapper = mapper
        deck = FileDeck(intake: intake, limit: limit, makeEngine: makeEngine)
        deck.onDeath { [weak self] in Task { @MainActor in self?.died() } }
    }

    deinit { deck.close() }

    /// If it throws, whatever was loaded still is, and goes on playing.
    func load(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        // A recording that was broken off can be a header and nothing else. The
        // player throws an exception at that which Swift can't catch.
        guard file.length > 0 else { throw AudioSourceError.emptyFile }
        isWanted = false
        put(file, at: 0)
        currentURL = url
        makeMap(of: url)
    }

    /// Plays `url`, loading it first unless it is already the loaded file.
    /// After a relaunch the bookmark restores the URL but nothing is loaded
    /// yet, and the demo is only ever loaded on first play.
    func play(url: URL) async throws {
        if currentURL != url { try load(url: url) }
        try await play()
    }

    /// Comes back when it plays, or when somebody has wanted something else in the meantime.
    func play() async throws {
        guard tape != nil else { throw AudioSourceError.noFileLoaded }
        wish += 1
        isWanted = true
        let own = wish
        do { try await deck.play() } catch {
            guard own == wish else { return }
            (isPlaying, isWanted) = (false, false)
            throw error
        }
        if own == wish { isPlaying = true }
    }

    func pause() async {
        wish += 1
        (isPlaying, isWanted) = (false, false)
        await deck.pause()
    }

    /// Jump back to the start of the file (used as "previous/next track").
    func restart() async throws {
        guard let tape else { throw AudioSourceError.noFileLoaded }
        put(tape.file, at: 0)
        try await play()
    }

    /// Goes on somewhere else in the file, in seconds from its start. A paused one
    /// waits there. One that is about to begin, or that has only just been sent somewhere else, doesn't play yet, and
    /// goes on all the same.
    func jump(to position: Double) async throws {
        guard let tape else { throw AudioSourceError.noFileLoaded }
        put(tape.file, at: min(max(position, 0), max(tape.length - 0.1, 0)))
        if isWanted { try await play() }
    }

    /// The Mac plays to another device from now on.
    func outputChanged() { deck.outputChanged() }

    /// Drops whatever is playing. The next `play()` begins at `start`.
    private func put(_ file: AVAudioFile, at start: Double) {
        wish += 1
        isPlaying = false
        let next = FileDeck.Tape(file: file, start: start)
        tape = next
        deck.put(next)
    }

    private func died() {
        guard isPlaying else { return }
        (isPlaying, isWanted) = (false, false)
        onStopped?()
    }

    // MARK: - The map

    /// Takes the map that comes with the app, if there is one, or has the file
    /// analyzed while it plays. Whoever opens another one in the meantime doesn't
    /// need this one any more.
    private func makeMap(of url: URL) {
        mapping?.cancel()
        map = mapper.bundledMap(of: url)
        if let map { return deck.know(map) }
        mapping = Task { [mapper, weak self] in
            let map = await mapper.map(of: url)
            guard !Task.isCancelled, let self, let map else { return }
            self.map = map
            deck.know(map)
        }
    }

    // MARK: - The position

    /// Where in the file the music is at the host time `time`, in seconds from its start, for the timeline. A paused
    /// one stays where it is, and no time is from before the place where it last went on (see `Playhead`).
    func position(at time: Double) -> Double {
        guard let tape else { return 0 }
        return deck.position(at: time).truncatingRemainder(dividingBy: tape.length)
    }

    /// Whether the sound says where in the file it is, which it does soon after
    /// every start. Only the tests ask.
    var isPlaced: Bool { deck.isPlaced }
}

extension FileSource: @MainActor RestartableSource {
    var isRunning: Bool { isPlaying }

    func start() async throws { try await play() }

    /// Silences it and keeps the place: switching away and back should resume
    /// where it left off.
    ///
    /// The engine is paused as well as the player. A running engine keeps
    /// rendering — silence, once the player is paused — so a "stopped" demo would
    /// go on appending zeros to the shared `AudioAnalyzer` in between the new
    /// source's buffers.
    func stop() async {
        wish += 1
        (isPlaying, isWanted) = (false, false)
        await deck.stop()
    }
}
