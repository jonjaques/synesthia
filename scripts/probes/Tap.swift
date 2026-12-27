import AVFAudio
import CoreAudio
import Synchronization

/// One Core Audio tap with its aggregate device, as `SystemAudioTap.swift` in the
/// app makes it. It is a copy, so that the app can change without breaking the
/// probes. What the comments there warn of holds here too. Above all, writing a
/// description back to a tap can freeze the sound of the whole Mac.
///
/// macOS asks for the permission in `open`, which can block for a minute, so it
/// belongs on a queue of its own.
nonisolated final class Tap: @unchecked Sendable {
    enum Target: Sendable {
        /// All but this app.
        case everything
        /// The apps with these bundle IDs, also when they start later or once more.
        case apps([String])
    }

    /// Where somebody can allow it. A refusal looks like silence, and there is no way to ask.
    static let permission =
        "System Settings, Privacy & Security, Screen & System Audio Recording, \"System Audio Recording Only\""

    let recorder: Recorder
    /// Core Audio holds on to the recorder for as long as it may call back.
    private let context: Unmanaged<Recorder>
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var reader: AudioDeviceIOProcID?
    private var isClosed = false

    /// Keeps the first `seconds` of what it hears, or none of it.
    init(_ target: Target, keeping seconds: Double = 0) throws(Failure) {
        recorder = Recorder(seconds: seconds)
        context = Unmanaged.passRetained(recorder)
        try open(target)
    }

    /// Also when `open` throws, and for a tap that somebody drops. One that is left behind goes on
    /// reading until the app quits.
    deinit { close() }

    struct Failure: Error, Sendable {
        var reason: String
    }

    private func open(_ target: Target) throws(Failure) {
        let description: CATapDescription
        switch target {
        case .everything:
            let own = AudioProcess.all().filter { $0.pid == getpid() }.map(\.id)
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: own)
        case .apps(let bundleIDs):
            description = CATapDescription(stereoMixdownOfProcesses: [])
            description.bundleIDs = bundleIDs
            description.isProcessRestoreEnabled = true
        }
        description.name = "Synesthia Probes"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap))

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Synesthia Probes",
            kAudioAggregateDeviceUIDKey: "com.jonjaques.Synesthia.probes." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device))
        var rate = Recorder.rate
        var address = AudioObjectPropertyAddress(kAudioDevicePropertyNominalSampleRate)
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &rate)
        // It can take a moment, and with speakers at another rate the old one is still there.
        let deadline = ContinuousClock.now + .seconds(2)
        while true {
            let current = device.value(of: address, startingWith: 0.0) ?? 0
            if current == Recorder.rate { break }
            guard .now < deadline else {
                throw Failure(reason: "The tap stays at \(Int(current)) Hz, and the probes need 48,000.")
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        try check(AudioDeviceCreateIOProcID(device, readTap, context.toOpaque(), &reader))
        try check(AudioDeviceStart(device, reader))
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        var isQuiet = true
        if device != kAudioObjectUnknown {
            if let reader {
                isQuiet = AudioDeviceStop(device, reader) == noErr
                isQuiet = AudioDeviceDestroyIOProcID(device, reader) == noErr && isQuiet
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        (tap, device, reader) = (kAudioObjectUnknown, kAudioObjectUnknown, nil)
        // If it couldn't be stopped it may still call back.
        if isQuiet { context.release() }
    }

    private func check(_ status: OSStatus) throws(Failure) {
        guard status == noErr else {
            throw Failure(reason: "Core Audio refused the tap with \(status).")
        }
    }
}

/// What a tap hears, mixed down to mono. The audio thread writes into memory that was
/// set aside before, because it may neither allocate nor wait.
nonisolated final class Recorder: @unchecked Sendable {
    static let rate = 48_000.0
    private let capacity: Int
    private let sound: UnsafeMutablePointer<Float>
    private let written = Atomic(0)
    private let peak = Atomic(UInt32(0))
    private let lastSound = Atomic(UInt64(0))
    private let missing = Atomic(0)
    /// The stamp of the first block, in host time.
    private let began = Atomic(UInt64(0))
    /// Where the next block should begin, by the device's count of samples. Only the
    /// audio thread knows it.
    private var expected = -1.0

    init(seconds: Double) {
        capacity = Int(seconds * Self.rate)
        sound = .allocate(capacity: max(capacity, 1))
        sound.initialize(repeating: 0, count: max(capacity, 1))
    }

    deinit { sound.deallocate() }

    var seconds: Double { Double(written.load(ordering: .acquiring)) / Self.rate }
    var isFull: Bool { written.load(ordering: .acquiring) == capacity }
    /// Samples that never arrived. More than a few, and the beats after them are off.
    var missingSamples: Int { missing.load(ordering: .relaxed) }
    var samples: [Float] {
        Array(UnsafeBufferPointer(start: sound, count: written.load(ordering: .acquiring)))
    }

    /// When a short sound began after a fifth of a second of quiet, in seconds of host time and
    /// by the tap's own stamps.
    var clicks: [CFTimeInterval] {
        let samples = samples
        let threshold = 0.3 * (samples.map(abs).max() ?? 0)
        guard threshold > 0 else { return [] }
        let start = AVAudioTime.seconds(forHostTime: began.load(ordering: .relaxed))
        var clicks: [CFTimeInterval] = []
        var quiet = 0
        for (index, sample) in samples.enumerated() {
            guard abs(sample) > threshold else {
                quiet += 1
                continue
            }
            if quiet > Int(0.2 * Self.rate) { clicks.append(start + Double(index) / Self.rate) }
            quiet = 0
        }
        return clicks
    }

    /// The loudest sample since the last time somebody asked.
    func takePeak() -> Float {
        Float(bitPattern: peak.exchange(0, ordering: .relaxed))
    }

    /// Seconds since there was a sample that wasn't zero, or nil if there never was.
    var silence: Double? {
        let last = lastSound.load(ordering: .relaxed)
        guard last > 0 else { return nil }
        return Double(max(DispatchTime.now().uptimeNanoseconds, last) - last) / 1e9
    }

    func write(_ list: UnsafePointer<AudioBufferList>, at time: AudioTimeStamp) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var channels = 0
        var frames = Int.max
        for buffer in buffers where buffer.mNumberChannels > 0 {
            channels += Int(buffer.mNumberChannels)
            frames = min(
                frames,
                Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / Int(buffer.mNumberChannels))
        }
        guard channels > 0, frames > 0 else { return }
        if expected >= 0, time.mSampleTime > expected {
            missing.add(Int(time.mSampleTime - expected), ordering: .relaxed)
        }
        expected = time.mSampleTime + Double(frames)

        let start = written.load(ordering: .relaxed)
        if start == 0 { began.store(time.mHostTime, ordering: .relaxed) }
        let count = min(frames, capacity - start)
        var loudest: Float = 0
        for frame in 0..<frames {
            var sum: Float = 0
            for buffer in buffers {
                guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let width = Int(buffer.mNumberChannels)
                for channel in 0..<width { sum += samples[frame * width + channel] }
            }
            let sample = sum / Float(channels)
            loudest = max(loudest, abs(sample))
            if frame < count { sound[start + frame] = sample }
        }
        if count > 0 { written.store(start + count, ordering: .releasing) }
        if loudest > 0 {
            lastSound.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
            // Somebody may take the peak in between. Then this block counts for the next one.
            if loudest > Float(bitPattern: peak.load(ordering: .relaxed)) {
                peak.store(loudest.bitPattern, ordering: .relaxed)
            }
        }
    }
}

/// A C function, because a closure would belong to the main actor and trap on the
/// audio thread.
private nonisolated func readTap(
    _ device: AudioObjectID, _ now: UnsafePointer<AudioTimeStamp>,
    _ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ output: UnsafeMutablePointer<AudioBufferList>, _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ recorder: UnsafeMutableRawPointer?
) -> OSStatus {
    if let recorder {
        Unmanaged<Recorder>.fromOpaque(recorder).takeUnretainedValue()
            .write(input, at: inputTime.pointee)
    }
    return noErr
}

/// A process that Core Audio knows. To list them takes no permission.
nonisolated struct AudioProcess: Identifiable, Sendable {
    let id: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let isPlaying: Bool

    static func all() -> [AudioProcess] {
        AudioObjectID(kAudioObjectSystemObject)
            .objects(AudioObjectPropertyAddress(kAudioHardwarePropertyProcessObjectList))
            .map { object in
                AudioProcess(
                    id: object,
                    pid: object.value(of: .init(kAudioProcessPropertyPID), startingWith: pid_t(0)) ?? 0,
                    bundleID: object.text(.init(kAudioProcessPropertyBundleID)) ?? "",
                    isPlaying: object.value(
                        of: .init(kAudioProcessPropertyIsRunningOutput), startingWith: UInt32(0)) == 1)
            }
    }
}

// MARK: - Core Audio's properties

extension AudioObjectPropertyAddress {
    nonisolated init(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) {
        self.init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

extension AudioObjectID {
    nonisolated func value<T: BitwiseCopyable>(
        of address: AudioObjectPropertyAddress, startingWith initial: T
    ) -> T? {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(self, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    nonisolated func text(_ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &text) == noErr else { return nil }
        return text?.takeRetainedValue() as String?
    }

    nonisolated func objects(_ address: AudioObjectPropertyAddress) -> [AudioObjectID] {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr else { return [] }
        var objects = [AudioObjectID](
            repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard AudioObjectGetPropertyData(self, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects.filter { $0 != kAudioObjectUnknown }
    }
}
