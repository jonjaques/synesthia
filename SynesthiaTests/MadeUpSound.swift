import AVFAudio
import CoreAudio
import Foundation
import Synchronization

@testable import Synesthia

/// A Mac's devices, as the tests want them. No test may ask the real Core Audio for anything: it can stop answering for
/// the whole Mac, and every test that asks then waits until that is restarted.
nonisolated final class MadeUpHardware: SoundHardware {
    private let stream: AsyncStream<SoundDevices>
    private let tell: AsyncStream<SoundDevices>.Continuation

    /// Without `now` it is a Core Audio that doesn't answer.
    init(_ now: SoundDevices? = nil) {
        (stream, tell) = AsyncStream.makeStream()
        if let now { tell.yield(now) }
    }

    func devices() -> AsyncStream<SoundDevices> { stream }

    /// Somebody has plugged something in, or chosen something else.
    func change(to devices: SoundDevices) { tell.yield(devices) }
}

nonisolated extension OutputDevice {
    /// One that a sound takes so many seconds to be heard from.
    static func madeUp(
        _ uid: String, way: Double, rate: Double = 48_000, isAirPlay: Bool = false
    ) -> OutputDevice {
        OutputDevice(
            uid: uid, name: "Made-Up \(uid)", rate: rate, latency: Int((way * rate).rounded()),
            isAirPlay: isAirPlay)
    }
}

/// Has things take a moment, each time another one, as they do on a real Mac. Mostly it is short.
nonisolated final class Slowness: Sendable {
    private let dice: Mutex<Dice>
    /// In milliseconds.
    private let most: Double

    init(_ seed: UInt64, most: Double) {
        dice = Mutex(Dice(seed))
        self.most = most
    }

    private var moment: Double {
        let share = dice.withLock { $0.roll() }
        return share * share * most
    }
    /// For a queue. The main actor waits with `rest`.
    func hold() { Thread.sleep(forTimeInterval: moment / 1_000) }
    func rest() async { try? await Task.sleep(for: .milliseconds(moment)) }
}

/// Microphones that hear nothing.
nonisolated final class MadeUpMicrophones: Sendable {
    struct Broken: Error {}

    final class Ear: OpenEar {
        let device: AudioDeviceID?
        let gate = Gate()
        let change = Signal()
        private let closed = Mutex(false)
        init(_ device: AudioDeviceID?) { self.device = device }
        var isClosed: Bool { closed.withLock { $0 } }
        func close() { closed.withLock { $0 = true } }
    }

    /// Whether every device turns into another one as soon as somebody listens to it.
    private let changesAtOnce: Bool
    /// Those that do so all the same.
    private let restless = Mutex<Set<AudioDeviceID?>>([])
    private let openings: DispatchSemaphore?
    private let slowness: Slowness?
    private let opened = Mutex<[Ear]>([])
    private let asked = Mutex(0)
    private let broken = Mutex<Set<AudioDeviceID?>>([])

    /// With `openings` each takes its time to open, until it is let.
    init(changesAtOnce: Bool = false, openings: DispatchSemaphore? = nil, slowness: Slowness? = nil) {
        (self.changesAtOnce, self.openings, self.slowness) = (changesAtOnce, openings, slowness)
    }

    /// All that have been listened with.
    var ears: [Ear] { opened.withLock { $0 } }
    /// How many somebody has begun to open.
    var begun: Int { asked.withLock { $0 } }
    /// The devices that somebody listens with at the moment.
    var listening: [AudioDeviceID?] { ears.filter { !$0.isClosed }.map(\.device) }

    /// From now on this one can't be opened.
    func fail(_ device: AudioDeviceID?) { broken.withLock { _ = $0.insert(device) } }
    /// From now on this one is another one as soon as somebody listens to it.
    func changeAtOnce(_ device: AudioDeviceID?) { restless.withLock { _ = $0.insert(device) } }

    func open(_ device: AudioDeviceID?, _ intake: SoundIntake) throws -> any OpenEar {
        asked.withLock { $0 += 1 }
        openings?.wait()
        slowness?.hold()
        if broken.withLock({ $0.contains(device) }) { throw Broken() }
        let ear = Ear(device)
        opened.withLock { $0.append(ear) }
        if changesAtOnce || restless.withLock({ $0.contains(device) }) { ear.change.send() }
        return ear
    }
}

/// Speakers that make no sound, for whatever plays through an AVAudioEngine. Its engines draw into memory, as much as
/// they are told to, and the time is made up as well.
nonisolated final class MadeUpSpeakers: @unchecked Sendable {
    static let start = 1_000.0

    /// An engine that finds nothing to play to.
    private final class Lost: AVAudioEngine, @unchecked Sendable {
        override func start() throws { throw CancellationError() }
    }

    /// An engine that runs on until it is let off, once for every time that somebody wants it to pause.
    private final class Slow: AVAudioEngine, @unchecked Sendable {
        var pauses: DispatchSemaphore?
        var slowness: Slowness?
        override func pause() {
            pauses?.wait()
            slowness?.hold()
        }
    }

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var picture: AVAudioPCMBuffer?
    /// The host time at which the engine there is had drawn nothing.
    private var base = start
    private var engines = 0
    private var pieces = 0
    private var isDeaf = false
    private var staysDeaf = false
    private var isGone = false
    private var rate = 48_000.0
    private let layout: AVAudioChannelLayout
    private let pauses: DispatchSemaphore?
    private let slowness: Slowness?

    /// Speakers in the front, or all around. With `pauses` or `slowness` they take their time to fall silent.
    init(
        layout: AudioChannelLayoutTag = kAudioChannelLayoutTag_Stereo, pauses: DispatchSemaphore? = nil,
        slowness: Slowness? = nil
    ) {
        self.layout = AVAudioChannelLayout(layoutTag: layout)!
        (self.pauses, self.slowness) = (pauses, slowness)
    }

    /// How many engines there have been.
    var made: Int { lock.withLock { engines } }
    /// How many pieces have been played, 60 to a second.
    var played: Int { lock.withLock { pieces } }
    var now: Double { Self.start + Double(played) / 60 }

    func makeEngine() -> AVAudioEngine {
        lock.withLock {
            let made = isGone ? Lost() : pauses == nil && slowness == nil ? AVAudioEngine() : Slow()
            if let slow = made as? Slow { (slow.pauses, slow.slowness) = (pauses, slowness) }
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
            // Before anything is asked of it, or it goes and looks for the real speakers.
            try! made.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            (engine, isDeaf) = (made, staysDeaf)
            picture = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096)
            base = Self.start + Double(pieces) / 60
            engines += 1
            return made
        }
    }

    /// Everything that goes by the time of these speakers. Every app and every Source that plays to them needs that. By
    /// the real clock an engine that nobody plays is dead after five seconds, and the Source gives up after half a
    /// minute. On a busy Mac a test can take that long to look at it.
    func intake(_ intake: SoundIntake) -> SoundIntake {
        var intake = intake
        intake.now = { [self] in now }
        intake.hostTime = { [self] time in
            lock.withLock { base + Double(time.sampleTime) / time.sampleRate }
        }
        return intake
    }

    /// Plays a sixtieth of a second and says what the last sample of it was. If nobody plays anything, or nobody can,
    /// it only takes that long.
    func play() -> Float? {
        let (engine, picture, isDeaf) = lock.withLock { (engine, picture, isDeaf) }
        defer { lock.withLock { pieces += 1 } }
        guard let engine, let picture, !isDeaf, engine.isRunning else { return nil }
        let rate = engine.manualRenderingFormat.sampleRate
        lock.withLock {
            base = Self.start + Double(pieces) / 60 - Double(engine.manualRenderingSampleTime) / rate
        }
        let count = AVAudioFrameCount(rate / 60)
        // It can be stopped in this very moment.
        guard (try? engine.renderOffline(count, to: picture)) == .success else { return nil }
        return picture.floatChannelData?[0][Int(count) - 1]
    }

    /// Another output, with a rate of its own. The engine stops and says so.
    func change(rate: Double = 48_000) {
        let engine = lock.withLock {
            self.rate = rate
            return self.engine
        }
        engine?.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }

    /// Another output, and the engine goes on as if nothing had happened, but nothing comes out of it. With `forGood`
    /// nothing comes out of any other engine either.
    func goDeaf(forGood: Bool = false) { lock.withLock { (isDeaf, staysDeaf) = (true, forGood) } }

    /// There is nothing to play to any more.
    func vanish() {
        lock.withLock { isGone = true }
        change()
    }

    func comeBack() { lock.withLock { isGone = false } }
}

/// A tap that is there and hears nothing.
nonisolated final class QuietTap: OpenTap {
    let request: TapRequest
    let feed: TapFeed
    init(_ request: TapRequest, _ intake: SoundIntake) {
        self.request = request
        feed = TapFeed(intake: intake)
    }
    func rest(_ rests: Bool) {}
    func close() {}
}

extension LastFile {
    /// One that waits for the disk as long as that takes. While hundreds of tests begin at once, ten seconds can go by
    /// before a thread has got around to it.
    static func patient(_ defaults: UserDefaults) -> LastFile {
        LastFile(defaults: defaults, limit: .seconds(3_600))
    }
}

extension AppState {
    /// An app on a Mac where nothing is real: no device, no tap, no microphone and no speakers. If it reached for one
    /// anyway, `RealHardware` would stop the test. Nobody analyzes its files, so only the Demo Track has a map. Nobody
    /// hears its announcements either, and whoever asks for a file gets none. A banner stays for as long as a test takes:
    /// after the eight seconds that it has in the app, it can be gone on a busy Mac before anybody has read it. And however
    /// long a file takes there, the app doesn't say that it looks for it.
    static func madeUp(
        _ defaults: UserDefaults, hardware: MadeUpHardware = MadeUpHardware(),
        workspace: NotificationCenter = NotificationCenter(),
        announce: @escaping (Announcement) -> Void = { _ in }, bannerStays: Duration = .seconds(3_600),
        looksQuietly: Duration = .seconds(3_600),
        pickFile: @escaping () async -> URL? = { nil },
        lastFile: (UserDefaults) -> LastFile = { LastFile.patient($0) },
        microphones: MadeUpMicrophones = MadeUpMicrophones(),
        allowsMicrophones: @escaping () async -> Bool = { true },
        openTap: @escaping @Sendable (TapRequest, SoundIntake) throws -> any OpenTap = { _, _ in
            throw CancellationError()
        },
        songClock: (AudioSourceKind) -> SongClock = { SongClock(source: $0) },
        fileSource: (SoundIntake) -> FileSource = {
            let speakers = MadeUpSpeakers()
            return FileSource(
                intake: speakers.intake($0), mapper: SongMapper(analyst: NobodyAsks()),
                limit: .seconds(3_600), makeEngine: speakers.makeEngine)
        }
    ) -> AppState {
        AppState(
            defaults: defaults, hardware: hardware, workspace: workspace, reducesMotion: { false },
            announce: announce, bannerStays: bannerStays, looksQuietly: looksQuietly,
            pickFile: pickFile, lastFile: lastFile, songClock: songClock,
            systemCapture: {
                SystemAudioTap(intake: $1, scope: $0, openTap: openTap, appsPlaying: { [] })
            },
            inputCapture: {
                InputDeviceCapture(
                    intake: $0, limit: .seconds(3_600), isAllowed: allowsMicrophones,
                    openEar: microphones.open)
            },
            fileSource: fileSource)
    }
}
