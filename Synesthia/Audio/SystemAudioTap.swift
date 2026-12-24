import CoreAudio
import Foundation
import Synchronization

/// Hears everything the Mac plays except this app, through a Core Audio process
/// tap: sound and nothing else, with no screen in it.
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
final class SystemAudioTap: AudioSource {
    private let analyzer: AudioAnalyzer
    /// Everything that talks to Core Audio runs here, in order. Reading a tap for
    /// the first time brings up the permission prompt, and the call doesn't return
    /// until it is answered, or for a minute and a half if it isn't.
    private let queue = DispatchQueue(label: "synesthia.system-audio.tap")
    private var session: TapSession?
    private var starting: Task<Void, Error>?
    var isRunning: Bool { session != nil }
    var onStopped: (() -> Void)?
    /// Called with true when sound comes in, and with false when nothing but
    /// silence does while another app has the speakers. (It may be playing silence.
    /// macOS doesn't tell that apart.) Not called again until that changes, or until
    /// `recheck`.
    var onHearing: ((Bool) -> Void)?
    private var isHearing: Bool?
    /// The tap has been replaced because it heard nothing, and hasn't since.
    private var isReplacement = false
    /// Nobody can see the canvas, so nobody needs to listen (see `rest`).
    private var isResting = false
    private var watch: Task<Void, Never>?

    init(analyzer: AudioAnalyzer) {
        self.analyzer = analyzer
    }

    func start() async throws {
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
        session = try await queue.run { [analyzer] in try TapSession(analyzer: analyzer) }
        isHearing = nil
        isReplacement = false
        applyRest()
        if watch == nil { watch = Task { [weak self] in await self?.keepWatch() } }
    }

    func stop() async {
        watch?.cancel()
        watch = nil
        guard let session else { return }
        self.session = nil
        await queue.run { session.close() }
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
    func recheck() {
        guard isHearing == false else { return }
        isHearing = nil
        isReplacement = false
    }

    private func applyRest() {
        guard let session else { return }
        let rests = isResting
        queue.async { session.rest(rests) }
    }

    /// A new tap in place of the one there is. A permission granted in System
    /// Settings only counts for a tap made after that.
    func renew() async {
        guard let old = session else { return }
        let new = try? await queue.run { [analyzer] in
            old.close()
            return try TapSession(analyzer: analyzer)
        }
        // Stopped in the meantime.
        guard session === old else {
            if let new { await queue.run { new.close() } }
            return
        }
        session = new
        isHearing = nil
        applyRest()
        if new == nil {
            watch?.cancel()
            watch = nil
            onStopped?()
        }
    }

    /// Every other second, sees whether the tap still hears anything.
    ///
    /// When it doesn't although somebody is playing, it is replaced once: taps have
    /// been reported to go deaf after sleep and for no reason at all. If the new one
    /// hears nothing either, that is what `onHearing` is for. It doesn't go on trying,
    /// because an app can hold the speakers and play silence for days. The next try
    /// is up to `recheck`.
    private func keepWatch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2), tolerance: .seconds(1))
            guard !Task.isCancelled, let session, !isResting else { continue }
            if session.feed.hasHeard, session.feed.silence < 4 {
                isReplacement = false
                report(true)
            } else if session.feed.silence > 4, isHearing != false,
                await queue.run({ AudioObjectID.system.isPlayingForOthers }), !Task.isCancelled
            {
                if isReplacement {
                    report(false)
                } else {
                    isReplacement = true
                    await renew()
                }
            }
        }
    }

    private func report(_ hears: Bool) {
        guard hears != isHearing else { return }
        isHearing = hears
        onHearing?(hears)
    }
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
}

/// One tap with its aggregate device, from the first call to the last. Used on
/// `SystemAudioTap`'s queue only.
nonisolated final class TapSession: @unchecked Sendable {
    /// What the aggregate's UID starts with. Private hides it from other apps, but
    /// not from this one's list of input devices.
    static let deviceUIDPrefix = "com.jonjaques.Synesthia.tap."

    let feed: TapFeed
    /// Core Audio holds on to the feed for as long as it may call back.
    private let context: Unmanaged<TapFeed>
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var reader: AudioDeviceIOProcID?
    private var isClosed = false

    init(analyzer: AudioAnalyzer) throws {
        feed = TapFeed(analyzer: analyzer)
        context = Unmanaged.passRetained(feed)
        do { try open() } catch {
            close()
            throw error
        }
    }

    private func open() throws {
        let ownProcess = AudioObjectID.system.process(of: getpid())
        let description = CATapDescription(
            stereoGlobalTapButExcludeProcesses: ownProcess.map { [$0] } ?? [])
        description.name = "Synesthia"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap))

        // The tap goes into the dictionary, because adding it to a finished device
        // is reported to fail on macOS 26. It is alone in there: with the speakers
        // for company, a headset's microphone would come along.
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

        // What ScreenCaptureKit delivers too, whatever the speakers run at. The
        // Analyzer works in blocks of samples, and at 96 kHz it would hear only half
        // of the kicks. Read back from the device, because the tap's own format can be
        // wrong about it.
        device.setNominalRate(48_000)
        var rate = AudioObjectPropertyAddress.nominalRate
        try check(AudioObjectAddPropertyListener(device, &rate, tapRateChanged, context.toOpaque()))
        feed.updateRate(from: device)
        // The prompt comes up in here. After a minute without an answer this returns
        // as if there had been one, with a device that never delivers anything.
        let asked = ContinuousClock.now
        try check(AudioDeviceCreateIOProcID(device, readTap, context.toOpaque(), &reader))
        if asked.duration(to: .now) > .seconds(55) { throw AudioSourceError.promptUnanswered }
        // A device that is being read keeps the whole Mac awake. Listening is no
        // reason for that; whoever is playing the sound has their own.
        AudioObjectID.system.setSleepingIsAllowed(true)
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
        // File playback should keep the Mac awake.
        AudioObjectID.system.setSleepingIsAllowed(false)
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

/// Carries the tap's samples from the audio thread to the Analyzer.
///
/// The audio thread has a deadline every few milliseconds, and code that misses it
/// loses sound. So it must not allocate or wait for a lock, and the Analyzer does
/// both. It only writes into a ring here, which a queue empties.
nonisolated final class TapFeed: @unchecked Sendable {
    private let analyzer: AudioAnalyzer
    /// Most of a second. A power of two, so that a position wraps with a mask.
    private static let capacity = 1 << 15
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    /// Samples since the beginning. Only the audio thread moves the first, and only
    /// the queue the second.
    private let written = Atomic(0)
    private let read = Atomic(0)
    private let rate = Atomic(48_000.0)
    /// When there was last a sample that wasn't zero, and whether there ever was.
    private let lastSound = Atomic(DispatchTime.now().uptimeNanoseconds)
    private let heard = Atomic(false)
    private let arrivals: any DispatchSourceUserDataAdd

    init(analyzer: AudioAnalyzer) {
        self.analyzer = analyzer
        ring.initialize(repeating: 0, count: Self.capacity)
        arrivals = DispatchSource.makeUserDataAddSource(
            queue: DispatchQueue(label: "synesthia.system-audio.feed", qos: .userInteractive))
        arrivals.setEventHandler { [weak self] in self?.drain() }
        arrivals.activate()
    }

    deinit {
        arrivals.cancel()
        ring.deallocate()
    }

    var hasHeard: Bool { heard.load(ordering: .relaxed) }

    /// Counts the silence from now on, after a time without listening.
    func startCounting() {
        lastSound.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
    }

    /// Seconds without a sample that wasn't zero.
    var silence: Double {
        let now = DispatchTime.now().uptimeNanoseconds
        return Double(now - min(now, lastSound.load(ordering: .relaxed))) / 1e9
    }

    func updateRate(from device: AudioObjectID) {
        if let current = device.nominalRate { rate.store(current, ordering: .relaxed) }
    }

    /// Mixes one block down to mono, whichever way its channels are laid out. On
    /// the audio thread, so without `for`: in a Debug build every turn of one
    /// allocates.
    func write(_ list: UnsafePointer<AudioBufferList>) {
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
        let start = written.load(ordering: .relaxed)
        // No room is the queue being far behind. It gets the next block.
        guard channels > 0, frames > 0,
            start + frames - read.load(ordering: .acquiring) <= Self.capacity
        else { return }
        let share = 1 / Float(channels)
        let mask = Self.capacity - 1
        var frame = 0
        while frame < frames {
            var sum: Float = 0
            index = 0
            while index < bufferCount {
                if let samples = buffers[index].mData?.assumingMemoryBound(to: Float.self) {
                    let width = Int(buffers[index].mNumberChannels)
                    var channel = 0
                    while channel < width {
                        sum += samples[frame * width + channel]
                        channel += 1
                    }
                }
                index += 1
            }
            ring[(start + frame) & mask] = sum * share
            frame += 1
        }
        written.store(start + frames, ordering: .releasing)
        arrivals.add(data: 1)
    }

    private func drain() {
        let end = written.load(ordering: .acquiring)
        var position = read.load(ordering: .relaxed)
        while position < end {
            let offset = position & (Self.capacity - 1)
            let count = min(end - position, Self.capacity - offset)
            let samples = UnsafeBufferPointer(start: ring + offset, count: count)
            if samples.contains(where: { $0 != 0 }) {
                startCounting()
                heard.store(true, ordering: .relaxed)
            }
            analyzer.append(ring + offset, count: count, sampleRate: rate.load(ordering: .relaxed))
            position += count
        }
        read.store(end, ordering: .releasing)
    }
}

/// Core Audio's callback. A C function and not a closure, because a closure would be
/// the main actor's in this project, and would trap on the audio thread (see
/// `makeAnalyzerTap`).
private nonisolated func readTap(
    _ device: AudioObjectID, _ now: UnsafePointer<AudioTimeStamp>,
    _ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ output: UnsafeMutablePointer<AudioBufferList>, _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ feed: UnsafeMutableRawPointer?
) -> OSStatus {
    if let feed { Unmanaged<TapFeed>.fromOpaque(feed).takeUnretainedValue().write(input) }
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
    fileprivate nonisolated static let nominalRate = AudioObjectPropertyAddress(
        kAudioDevicePropertyNominalSampleRate)

    fileprivate nonisolated init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

extension AudioObjectID {
    fileprivate nonisolated static let system = AudioObjectID(kAudioObjectSystemObject)

    fileprivate nonisolated var nominalRate: Double? {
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

    /// Whether any app but this one has the speakers. Siri's speech service doesn't
    /// count: on some Macs it has them all day and says nothing.
    fileprivate nonisolated var isPlayingForOthers: Bool {
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return false }
        var processes = [AudioObjectID](
            repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &processes) == noErr else {
            return false
        }
        let own = process(of: getpid())
        return processes.contains { other in
            let running = AudioObjectPropertyAddress(kAudioProcessPropertyIsRunningOutput)
            return other != own && other != kAudioObjectUnknown
                && other.value(of: running, startingWith: UInt32(0)) == 1
                && other.text(kAudioProcessPropertyBundleID) != "com.apple.CoreSpeech"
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

    private nonisolated func value<T: BitwiseCopyable>(
        of address: AudioObjectPropertyAddress, startingWith initial: T
    ) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
