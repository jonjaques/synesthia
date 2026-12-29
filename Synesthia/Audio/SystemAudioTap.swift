import AVFAudio
import CoreAudio
import Foundation
import QuartzCore
import Synchronization

/// Hears what the Mac plays, or only the Players, through a Core Audio process tap:
/// sound and nothing else, with no screen in it. Never this app.
///
/// A tap can't be read by itself. It goes into an aggregate device of our own that
/// no other app can see, and that is read like a microphone.
///
/// **macOS never says whether it is allowed.** Without the permission every call
/// here succeeds and the samples are zeros, which is also what a quiet Mac sounds
/// like. The one public call that hints at the answer, writing the tap's
/// description back to it, can freeze the sound of the whole Mac while the
/// permission prompt is up, so it must not be used. What proves the permission is a
/// sample that isn't zero, so `keepWatch` looks out for one.
///
/// For the same reason a tap keeps the apps it was made for. Another `scope` is
/// another tap.
final class SystemAudioTap: AudioSource {
    let intake: SoundIntake
    private let openTap: @Sendable (TapRequest, SoundIntake) throws -> any OpenTap
    private let appsPlaying: @Sendable () -> [String]
    /// Everything that talks to Core Audio runs here, in order. Reading a tap for
    /// the first time brings up the permission prompt, and the call doesn't return
    /// until it is answered, or for a minute and a half if it isn't.
    private let queue = DispatchQueue(label: "synesthia.system-audio.tap")
    private var session: (any OpenTap)?
    private var starting: Task<Void, Error>?
    private var renewal: Task<Void, Never>?
    /// Whether it is meant to listen. The permission prompt can be up for a minute, and somebody can have stopped it by
    /// then.
    private var isWanted = false
    /// Which apps to hear. A change replaces the tap if there is one.
    var scope: SystemAudioScope {
        didSet { if scope != oldValue { Task { await followScope() } } }
    }
    /// What the tap that is open was made to hear, and nil without one. It follows
    /// `scope` a moment later, or after the permission prompt. In between it is nil too,
    /// because the next tap delivers before it is put in place.
    private(set) var hears: TapRequest?
    var isRunning: Bool { session != nil }
    /// Whether there was anything but silence just now. Nobody is told when that changes.
    var hearsSound: Bool {
        guard let feed = session?.feed else { return false }
        return feed.hasHeard && feed.silence < watch.patience
    }
    var onStopped: (() -> Void)?
    /// Called when sound comes in, and when nothing but silence does although there
    /// is something to hear. Not called again until that changes, or until `recheck`.
    var onHearing: ((TapWatch.Finding) -> Void)?
    /// Whether Music or Spotify says that it is playing.
    var playerIsPlaying: () -> Bool = { false }
    private let newWatch: TapWatch
    private var watch: TapWatch
    /// Nobody can see the canvas, so nobody needs to listen (see `rest`).
    private var isResting = false
    private var watching: Task<Void, Never>?

    /// `openTap` and `appsPlaying` are there for the tests, which have no permission for
    /// a real tap and can't have other apps play. The second gives the bundle IDs of the
    /// apps that have the speakers, without this one.
    init(
        intake: SoundIntake, scope: SystemAudioScope, watch: TapWatch = TapWatch(),
        openTap: @escaping @Sendable (TapRequest, SoundIntake) throws -> any OpenTap = {
            RealHardware.reach()
            return try TapSession(request: $0, intake: $1)
        },
        appsPlaying: @escaping @Sendable () -> [String] = {
            RealHardware.reach()
            return AudioObjectID.system.appsPlaying
        }
    ) {
        self.intake = intake
        self.scope = scope
        newWatch = watch
        self.watch = watch
        self.openTap = openTap
        self.appsPlaying = appsPlaying
    }

    /// Comes back when it listens, or when somebody has stopped it in the meantime.
    func start() async throws {
        isWanted = true
        guard session == nil else { return }
        // The play button can be pressed again while the prompt is up. That waits for
        // the same tap, and only the task may put it in place: somebody else could
        // have stopped it by the time the second caller gets its turn.
        let task = starting ?? Task { try await open() }
        starting = task
        try await task.value
    }

    private func open() async throws {
        defer { starting = nil }
        let request = scope.request
        let opened: any OpenTap
        do {
            opened = try await queue.run { [intake, openTap] in try openTap(request, intake) }
        } catch {
            // Nobody has to be told about a tap that they no longer want.
            if isWanted { throw error } else { return }
        }
        guard isWanted else { return close(opened) }
        session = opened
        hears = request
        watch = newWatch
        applyRest()
        if watching == nil { watching = Task { [weak self] in await self?.keepWatch() } }
    }

    /// Nothing gets into the intake any more when this comes back. The tap itself goes a moment later. Nobody waits for
    /// that, because it never happens if Core Audio has stopped answering, and somebody may want to hear another Source.
    func stop() {
        isWanted = false
        watching?.cancel()
        watching = nil
        guard let session else { return }
        self.session = nil
        hears = nil
        close(session)
    }

    private func close(_ tap: any OpenTap) {
        tap.feed.close()
        queue.async { tap.close() }
    }

    /// Puts the tap down while nobody can see what is made of it, and takes it up
    /// again after. The Source stays Live all along.
    func rest(_ rests: Bool) {
        guard rests != isResting else { return }
        isResting = rests
        applyRest()
        if !rests { recheck() }
    }

    /// Has a tap that heard nothing looked at once more. For moments when that may
    /// have changed: somebody is back, or a Player has started.
    func recheck() { watch.lookAgain() }

    private func applyRest() {
        guard let session else { return }
        let rests = isResting
        queue.async { session.rest(rests) }
    }

    /// A new tap in place of the one there is. A permission granted in System
    /// Settings only counts for a tap made after that.
    ///
    /// One after another. Of two at the same time, the first to finish would stay,
    /// and that can be the one with the old scope.
    func renew() async { await renew(onlyForScope: false) }

    private func renew(onlyForScope: Bool) async {
        let earlier = renewal
        let task = Task {
            await earlier?.value
            await replace(onlyForScope: onlyForScope)
        }
        renewal = task
        await task.value
    }

    private func replace(onlyForScope: Bool) async {
        guard let old = session else { return }
        let request = scope.request
        // The renewal before this one may have brought the scope along already.
        if onlyForScope, old.request == request { return }
        hears = nil
        let new = try? await queue.run { [intake, openTap] in
            old.close()
            return try openTap(request, intake)
        }
        // Stopped in the meantime.
        guard session === old else {
            if let new { close(new) }
            return
        }
        session = new
        hears = new?.request
        if request == old.request { watch.startOnNewTap() } else { watch = newWatch }
        applyRest()
        if new == nil {
            watching?.cancel()
            watching = nil
            onStopped?()
        }
    }

    /// Making a tap can take as long as the prompt is up, and the scope may change
    /// meanwhile. So this waits for whatever is under way, and replaces the tap that
    /// came of it only if that isn't the right one.
    private func followScope() async {
        try? await starting?.value
        await renew(onlyForScope: true)
    }

    /// Every other second, sees whether the tap still hears anything. What that means
    /// is up to `TapWatch`.
    private func keepWatch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: watch.interval, tolerance: watch.interval / 2)
            guard !Task.isCancelled, let session, !isResting else { continue }
            let plays = playerIsPlaying()
            watch.note(playerIsPlaying: plays, at: .now)
            let step: TapWatch.Step
            if hearsSound {
                step = watch.hearsSound()
            } else if session.feed.silence > watch.patience, watch.isUndecided {
                let apps = await queue.run { [appsPlaying] in appsPlaying() }
                // Another tap has just begun or is about to, and this is about the last one.
                guard !Task.isCancelled, self.session === session, session.request == scope.request
                else { continue }
                step = watch.hearsNothing(
                    amid: .init(request: session.request, appsPlaying: apps, playerIsPlaying: plays),
                    at: .now)
            } else {
                continue
            }
            switch step {
            case .wait: break
            case .replaceTap: await renew()
            case .report(let finding): onHearing?(finding)
            }
        }
    }
}

/// A tap that is being read, for one request from the first call to the last.
/// `TapSession` is the real one.
nonisolated protocol OpenTap: AnyObject, Sendable {
    var request: TapRequest { get }
    var feed: TapFeed { get }
    func rest(_ rests: Bool)
    func close()
}

extension DispatchQueue {
    /// Runs `body` on the queue and waits for it without holding up the caller's
    /// thread.
    nonisolated func run<T: Sendable, E: Error>(
        _ body: @escaping @Sendable () throws(E) -> T
    ) async throws(E) -> T {
        let result: Result<T, E> = await withCheckedContinuation { continuation in
            async { continuation.resume(returning: Result(catching: body)) }
        }
        return try result.get()
    }

    /// The same for calls that may never come back, which any to Core Audio can be. After `limit` nobody waits for it
    /// any more. If it does come back later, `late` gets what came of it, on the queue.
    nonisolated func run<T: Sendable>(
        within limit: Duration, _ body: @escaping @Sendable () throws -> T,
        late: @escaping @Sendable (T) -> Void = { _ in }
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let caller = Caller(continuation)
            async {
                let result = Result(catching: body)
                if !caller.answer(result), case .success(let value) = result { late(value) }
            }
            let (seconds, attoseconds) = limit.components
            let end = DispatchTime.now() + Double(seconds) + Double(attoseconds) / 1e18
            // Not on this queue, because that is the one that may be stuck.
            DispatchQueue.global().asyncAfter(deadline: end) {
                caller.answer(.failure(AudioSourceError.notAnswering))
            }
        }
    }
}

/// Somebody who is waiting, and gets one answer.
private nonisolated final class Caller<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T, any Error>?>

    init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = Mutex(continuation) }

    /// Says whether there was still somebody.
    @discardableResult
    func answer(_ result: Result<T, any Error>) -> Bool {
        let waiting = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(with: result)
        return waiting != nil
    }
}

/// Lets the Mac go to sleep for as long as this app does nothing with Core Audio but listen, to a tap or to a microphone.
///
/// A device that is being read keeps the whole Mac awake, although nobody may be there. Listening is no reason for that:
/// whoever plays the sound has one of their own, and so has a canvas with something to watch (see `AppState`). A file
/// that this app plays should go on, so the Mac may only sleep while something is being read.
///
/// macOS has one switch for the whole process. A tap can still be on its way down when the microphone is open already,
/// so this counts who is reading.
nonisolated final class DevicesBeingRead: Sendable {
    static let shared = DevicesBeingRead { AudioObjectID.system.setSleepingIsAllowed($0) }

    private let count = Mutex(0)
    private let letSleep: @Sendable (Bool) -> Void

    init(letSleep: @escaping @Sendable (Bool) -> Void) { self.letSleep = letSleep }

    /// Whoever reads a device begins before it starts, and lets go of the answer when it has stopped or didn't start.
    func begin() -> Reading {
        change(by: 1)
        return Reading(self)
    }

    private func change(by step: Int) {
        // Under the lock, or of two at once the first could have the last word.
        count.withLock { count in
            count += step
            // The first one has come, or the last one gone.
            if count == (step > 0 ? 1 : 0) { letSleep(step > 0) }
        }
    }

    final class Reading: Sendable {
        private let all: DevicesBeingRead
        fileprivate init(_ all: DevicesBeingRead) { self.all = all }
        deinit { all.change(by: -1) }
    }
}

/// One tap with its aggregate device, from the first call to the last. Used on
/// `SystemAudioTap`'s queue only.
nonisolated final class TapSession: OpenTap, @unchecked Sendable {
    /// What the aggregate's UID starts with. Private hides it from other apps, but
    /// not from this one's list of input devices.
    static let deviceUIDPrefix = "com.jonjaques.Synesthia.tap."

    let request: TapRequest
    let feed: TapFeed
    /// Core Audio holds on to the feed for as long as it may call back.
    private let context: Unmanaged<TapFeed>
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var reader: AudioDeviceIOProcID?
    private var reading: DevicesBeingRead.Reading?
    private var isClosed = false

    init(request: TapRequest, intake: SoundIntake) throws {
        self.request = request
        feed = TapFeed(intake: intake)
        context = Unmanaged.passRetained(feed)
        do { try open() } catch {
            close()
            throw error
        }
    }

    private func open() throws {
        let description = request.description(thisApp: AudioObjectID.system.process(of: getpid()))
        try check(AudioHardwareCreateProcessTap(description, &tap))

        // The tap goes into the dictionary, because adding it to a finished device
        // is reported to fail. It is alone in there: with the speakers for company, a
        // headset's microphone would come along.
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Synesthia",
            kAudioAggregateDeviceUIDKey: Self.deviceUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            // On, this makes `AudioDeviceStart` wait for somebody to play something.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device))
        try check(device.inputIsFloat ? noErr : kAudioDeviceUnsupportedFormatError)

        // Whatever the speakers run at. The Analyzer works in blocks of samples, and at
        // 96 kHz it would hear only half of the kicks. Read back from the device,
        // because the tap's own format can be wrong about it.
        device.setNominalRate(48_000)
        var rate = AudioObjectPropertyAddress.nominalRate
        try check(AudioObjectAddPropertyListener(device, &rate, tapRateChanged, context.toOpaque()))
        feed.updateRate(from: device)
        // The prompt comes up in here. After a minute without an answer this returns
        // as if there had been one, with a device that never delivers anything.
        let asked = ContinuousClock.now
        try check(AudioDeviceCreateIOProcID(device, readTap, context.toOpaque(), &reader))
        if asked.duration(to: .now) > .seconds(55) { throw AudioSourceError.promptUnanswered }
        reading = DevicesBeingRead.shared.begin()
        try check(AudioDeviceStart(device, reader))
    }

    /// Takes it all down again, or as much of it as came up. Leaving a tap behind
    /// has been reported to upset the sound of the whole Mac.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        var isQuiet = true
        if device != kAudioObjectUnknown {
            var rate = AudioObjectPropertyAddress.nominalRate
            if let reader {
                isQuiet = AudioDeviceStop(device, reader) == noErr
                isQuiet = AudioDeviceDestroyIOProcID(device, reader) == noErr && isQuiet
            }
            AudioObjectRemovePropertyListener(device, &rate, tapRateChanged, context.toOpaque())
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        reading = nil
        (tap, device, reader) = (kAudioObjectUnknown, kAudioObjectUnknown, nil)
        // If it couldn't be stopped it may still call back, and a leak is better
        // than a crash.
        if isQuiet { context.release() }
    }

    func rest(_ rests: Bool) {
        guard !isClosed, let reader else { return }
        if rests {
            AudioDeviceStop(device, reader)
        } else {
            feed.startCounting()
            // Starting one that is running already would take two stops to undo.
            AudioDeviceStop(device, reader)
            AudioDeviceStart(device, reader)
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw AudioSourceError.tapFailed(status) }
    }
}

/// Carries sound from the audio thread to the Analyzer and the SongListener, each
/// block with the time it was played at. It comes from the tap, or from a file that
/// the app plays itself (see `ListeningUnit`).
///
/// The audio thread has a deadline every few milliseconds, and code that misses it
/// loses sound. So it must not allocate or wait for a lock, and those two do both. It
/// only writes into rings here, two of samples and one of blocks, which a queue
/// empties.
nonisolated final class TapFeed: @unchecked Sendable {
    /// A piece of `samples` that came in one call.
    private struct Block {
        /// Samples since the beginning.
        var start = 0
        var count = 0
        /// What the audio thread was told about the time of the first one.
        var stamp = AudioTimeStamp()
        /// The host time at which it came in, in seconds.
        var arrival = 0.0
        var rate = 0.0
    }

    private let intake: SoundIntake
    private let gate = Gate()
    /// Most of a second. A power of two like the next one, so that a position wraps
    /// with a mask.
    private static let capacity = 1 << 15
    /// As many blocks as fit, with 32 samples in each.
    private static let blockCapacity = 1 << 10
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    /// The same sound before it was mixed, the left and the right sample in turns.
    private let stereo = UnsafeMutablePointer<Float>.allocate(capacity: 2 * capacity)
    private let blocks = UnsafeMutablePointer<Block>.allocate(capacity: blockCapacity)
    /// Blocks since the beginning. Only the audio thread moves the first, and only the
    /// queue the second.
    private let written = Atomic(0)
    private let read = Atomic(0)
    /// Samples since the beginning. The audio thread's own.
    private var end = 0
    private let rate = Atomic(48_000.0)
    /// Says where in its file each block is from, if it is from one.
    private let playhead: Playhead?
    /// When the last block came in, in the host time of `intake`, and whether there has been one.
    private let arrival: Atomic<Double>
    private let delivered = Atomic(false)
    /// When there was last a sample that wasn't zero, and whether there ever was.
    private let lastSound = Atomic(DispatchTime.now().uptimeNanoseconds)
    private let heard = Atomic(false)
    private let arrivals: any DispatchSourceUserDataAdd

    init(intake: SoundIntake, playhead: Playhead? = nil) {
        self.intake = intake
        self.playhead = playhead
        arrival = Atomic(intake.now())
        samples.initialize(repeating: 0, count: Self.capacity)
        stereo.initialize(repeating: 0, count: 2 * Self.capacity)
        blocks.initialize(repeating: Block(), count: Self.blockCapacity)
        arrivals = DispatchSource.makeUserDataAddSource(
            queue: DispatchQueue(label: "synesthia.audio.feed", qos: .userInteractive))
        arrivals.setEventHandler { [weak self] in self?.drain() }
        arrivals.activate()
    }

    deinit {
        arrivals.cancel()
        samples.deallocate()
        stereo.deallocate()
        blocks.deallocate()
    }

    /// How many blocks the queue hasn't taken yet.
    var backlog: Int { written.load(ordering: .acquiring) - read.load(ordering: .acquiring) }

    var hasHeard: Bool { heard.load(ordering: .relaxed) }

    /// The engine or the tap has been started just now, and the first block is on its way.
    func startDelivering() {
        arrival.store(intake.now(), ordering: .relaxed)
        delivered.store(false, ordering: .relaxed)
    }

    /// Whether there has been a block since then, silent or not, and when the last one was.
    var hasDelivered: Bool { delivered.load(ordering: .relaxed) }
    var lastArrival: Double { arrival.load(ordering: .relaxed) }

    /// Nothing gets into the intake any more when this comes back, whatever still comes in.
    func close() { gate.close() }

    /// Counts the silence from now on, after a time without listening.
    func startCounting() {
        lastSound.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
    }

    /// How long there has been no sample that wasn't zero.
    var silence: Duration {
        let now = DispatchTime.now().uptimeNanoseconds
        return .nanoseconds(now - min(now, lastSound.load(ordering: .relaxed)))
    }

    func updateRate(from device: AudioObjectID) {
        if let current = device.nominalRate { setRate(current) }
    }

    func setRate(_ current: Double) { rate.store(current, ordering: .relaxed) }

    /// Mixes one block down to mono, whichever way its channels are laid out, and keeps
    /// the left and the right one beside that. Those are the first two in every layout
    /// that has more, and a single one is both. `stamp` is when its first sample was
    /// played. On the audio thread, so without `for`: in a Debug build every turn of one
    /// allocates.
    func write(_ list: UnsafePointer<AudioBufferList>, at stamp: AudioTimeStamp) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        let bufferCount = buffers.count
        var channels = 0
        var frames = Int.max
        var index = 0
        while index < bufferCount {
            let width = Int(buffers[index].mNumberChannels)
            if width > 0 {
                channels += width
                let count = Int(buffers[index].mDataByteSize) / MemoryLayout<Float>.stride / width
                if count < frames { frames = count }
            }
            index += 1
        }
        let number = written.load(ordering: .relaxed)
        let oldest = read.load(ordering: .acquiring)
        let start = end
        let unread = oldest == number ? 0 : start - blocks[oldest & (Self.blockCapacity - 1)].start
        // No room is the queue being far behind. It gets the next block.
        guard channels > 0, frames > 0, unread + frames <= Self.capacity,
            number - oldest < Self.blockCapacity
        else { return }
        let share = 1 / Float(channels)
        let mask = Self.capacity - 1
        var frame = 0
        while frame < frames {
            var (sum, left, right): (Float, Float, Float) = (0, 0, 0)
            var before = 0
            index = 0
            while index < bufferCount {
                let width = Int(buffers[index].mNumberChannels)
                if let samples = buffers[index].mData?.assumingMemoryBound(to: Float.self) {
                    var channel = 0
                    while channel < width {
                        let sample = samples[frame * width + channel]
                        sum += sample
                        if before + channel == 0 { left = sample }
                        if before + channel == 1 { right = sample }
                        channel += 1
                    }
                }
                before += width
                index += 1
            }
            let place = (start + frame) & mask
            samples[place] = sum * share
            stereo[2 * place] = left
            stereo[2 * place + 1] = channels > 1 ? right : left
            frame += 1
        }
        let now = intake.now()
        blocks[number & (Self.blockCapacity - 1)] = Block(
            start: start, count: frames, stamp: stamp, arrival: now, rate: rate.load(ordering: .relaxed))
        arrival.store(now, ordering: .relaxed)
        delivered.store(true, ordering: .relaxed)
        end = start + frames
        written.store(number + 1, ordering: .releasing)
        arrivals.add(data: 1)
    }

    private func drain() {
        let last = written.load(ordering: .acquiring)
        var number = read.load(ordering: .relaxed)
        while number < last {
            let block = blocks[number & (Self.blockCapacity - 1)]
            let time = time(of: block)
            let position = playhead?.position(at: time, for: Double(block.count) / block.rate)
            var done = 0
            while done < block.count {
                let offset = (block.start + done) & (Self.capacity - 1)
                let count = min(block.count - done, Self.capacity - offset)
                if UnsafeBufferPointer(start: samples + offset, count: count).contains(where: { $0 != 0 }) {
                    startCounting()
                    heard.store(true, ordering: .relaxed)
                }
                let passed = Double(done) / block.rate
                gate.pass {
                    intake.take(
                        samples + offset, count: count, sampleRate: block.rate, at: time + passed,
                        position: position.map { $0 + passed }, stereo: stereo + 2 * offset)
                }
                done += count
            }
            number += 1
            read.store(number, ordering: .releasing)
        }
    }

    /// The host time of the first sample. Core Audio says which of a stamp's fields it has filled in. Without this
    /// one, the block ended just when it came in.
    private func time(of block: Block) -> Double {
        var stamp = block.stamp
        return intake.hostTime(AVAudioTime(audioTimeStamp: &stamp, sampleRate: block.rate))
            ?? block.arrival - Double(block.count) / block.rate
    }
}

/// Core Audio's callback. A C function and not a closure, because a closure would be
/// the main actor's in this project, and would trap on the audio thread (see
/// `makeIntakeTap`).
private nonisolated func readTap(
    _ device: AudioObjectID, _ now: UnsafePointer<AudioTimeStamp>,
    _ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ output: UnsafeMutablePointer<AudioBufferList>, _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ feed: UnsafeMutableRawPointer?
) -> OSStatus {
    if let feed {
        Unmanaged<TapFeed>.fromOpaque(feed).takeUnretainedValue().write(input, at: inputTime.pointee)
    }
    return noErr
}

/// A C function too: a listener block written in Swift can't be removed again.
private nonisolated func tapRateChanged(
    _ device: AudioObjectID, _ count: UInt32, _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ feed: UnsafeMutableRawPointer?
) -> OSStatus {
    if let feed { Unmanaged<TapFeed>.fromOpaque(feed).takeUnretainedValue().updateRate(from: device) }
    return noErr
}

// MARK: - Core Audio's properties

extension AudioObjectPropertyAddress {
    nonisolated static let nominalRate = AudioObjectPropertyAddress(
        kAudioDevicePropertyNominalSampleRate)

    nonisolated init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

extension AudioObjectID {
    nonisolated static let system = AudioObjectID(kAudioObjectSystemObject)

    nonisolated var nominalRate: Double? {
        let rate = value(of: .nominalRate, startingWith: 0.0)
        return rate.flatMap { $0 > 0 ? $0 : nil }
    }

    fileprivate nonisolated func setNominalRate(_ rate: Double) {
        var rate = rate
        var address = AudioObjectPropertyAddress.nominalRate
        AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &rate)
    }

    /// Whether what it records is samples as `Float`, which is what taps deliver.
    fileprivate nonisolated var inputIsFloat: Bool {
        let address = AudioObjectPropertyAddress(
            kAudioDevicePropertyStreamFormat, scope: kAudioObjectPropertyScopeInput)
        guard let format = value(of: address, startingWith: AudioStreamBasicDescription()) else {
            return false
        }
        return format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    }

    /// Core Audio's name for a process, or nil if it doesn't know it.
    fileprivate nonisolated func process(of pid: pid_t) -> AudioObjectID? {
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(
            self, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// The bundle IDs of the apps that have the speakers, without this one. An app that
    /// has no ID is "".
    fileprivate nonisolated var appsPlaying: [String] {
        let own = process(of: getpid())
        let running = AudioObjectPropertyAddress(kAudioProcessPropertyIsRunningOutput)
        return (objects(kAudioHardwarePropertyProcessObjectList) ?? []).compactMap { other in
            guard other != own, other != kAudioObjectUnknown,
                other.value(of: running, startingWith: UInt32(0)) == 1
            else { return nil }
            return other.text(kAudioProcessPropertyBundleID) ?? ""
        }
    }

    /// Whether the Mac may go to sleep while this app is reading or playing sound.
    fileprivate nonisolated func setSleepingIsAllowed(_ isAllowed: Bool) {
        var value: UInt32 = isAllowed ? 1 : 0
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertySleepingIsAllowed)
        AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    nonisolated func text(_ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(selector)
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    /// The value of a property that is a list of other objects. Nil isn't an empty list: something went wrong, as it
    /// can while devices come and go.
    nonisolated func objects(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return nil }
        let width = MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](
            repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / width)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &objects) == noErr else { return nil }
        // It can have become shorter in between.
        return Array(objects.prefix(Int(size) / width))
    }

    /// The value of a property that has a fixed size.
    nonisolated func value<T: BitwiseCopyable>(
        of address: AudioObjectPropertyAddress, startingWith initial: T
    ) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
