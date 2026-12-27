import CoreAudio
import Foundation

/// The device that the Mac plays to, as far as anybody here wants to know.
nonisolated struct OutputDevice: Sendable, Equatable {
    /// Core Audio's name for it, which is the same every time it is plugged in.
    var uid: String
    /// What the user calls it.
    var name: String
    /// Samples a second. The numbers below are samples too.
    var rate: Double
    /// From the moment for which Core Audio hands over a sound until it can be heard: what the device takes, and what
    /// its stream takes. Over Bluetooth and AirPlay nearly all of the way is in the first.
    var latency = 0
    var streamLatency = 0
    var isAirPlay = false

    /// How long a sound takes to the ear, by what the device says, in seconds.
    ///
    /// Its safety offset and its buffer have nothing to do with that, because the time that comes with a sound has
    /// them in it already (see "Two ways" in docs/audio-pipeline.md).
    var way: Double { rate > 0 ? Double(latency + streamLatency) / rate : 0 }
}

/// The devices of the Mac at one moment.
nonisolated struct SoundDevices: Sendable, Equatable {
    /// Nil on a Mac that has nothing to play to.
    var output: OutputDevice?
    var inputs: [AudioInputDevice] = []
}

/// A microphone, a line-in or anything else that records.
nonisolated struct AudioInputDevice: Identifiable, Hashable, Sendable {
    let id: AudioDeviceID
    let name: String
}

/// The Mac's own speakers, microphones and taps, which no test may ask for anything.
///
/// Core Audio once stopped answering the whole Mac just as the app around the tests opened a real tap, and a test that
/// sits in front of a permission dialog waits for somebody who isn't there. So whatever has a real one for its default
/// calls `reach` first. A test that has forgotten to hand in one that is made up ends there, before it gets any
/// further, and with it the others, so that nobody can miss it.
nonisolated enum RealHardware {
    /// Whether this is the app that hosts the tests.
    static var isOffLimits: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        false
        #endif
    }

    static func reach() {
        guard isOffLimits else { return }
        fatalError(
            "A test has reached for the real sound hardware. MadeUpSound.swift has some that is made up.")
    }
}

/// Whoever knows the Mac's devices. `CoreAudioHardware` is the real one, and the tests make some up.
nonisolated protocol SoundHardware: Sendable {
    /// The devices now, and again whenever something about them changes.
    ///
    /// Nobody may wait for the first of them on the main thread. It never comes if Core Audio has stopped answering,
    /// which it can do for the whole Mac and until that is restarted.
    func devices() -> AsyncStream<SoundDevices>
}

/// What `CoreAudioHardware` asks Core Audio. The real one can stop answering, so the tests bring another.
nonisolated protocol AudioObjects: Sendable {
    /// Nil if it doesn't say, like all of these.
    func value<T: BitwiseCopyable>(
        _ address: AudioObjectPropertyAddress, of object: AudioObjectID, startingWith initial: T
    ) -> T?
    func text(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String?
    func list(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, of object: AudioObjectID
    ) -> [AudioObjectID]?
    /// Has `listener` called whenever the property changes, with `context`. Says whether that worked.
    func add(
        _ listener: AudioObjectPropertyListenerProc, to object: AudioObjectID,
        _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer
    ) -> Bool
    func remove(
        _ listener: AudioObjectPropertyListenerProc, from object: AudioObjectID,
        _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer)
}

nonisolated struct CoreAudioObjects: AudioObjects {
    func value<T: BitwiseCopyable>(
        _ address: AudioObjectPropertyAddress, of object: AudioObjectID, startingWith initial: T
    ) -> T? {
        RealHardware.reach()
        return object.value(of: address, startingWith: initial)
    }

    func text(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        RealHardware.reach()
        return object.text(selector)
    }

    func list(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, of object: AudioObjectID
    ) -> [AudioObjectID]? {
        RealHardware.reach()
        return object.objects(selector, scope: scope)
    }

    func add(
        _ listener: AudioObjectPropertyListenerProc, to object: AudioObjectID,
        _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer
    ) -> Bool {
        RealHardware.reach()
        var address = address
        return AudioObjectAddPropertyListener(object, &address, listener, context) == noErr
    }

    func remove(
        _ listener: AudioObjectPropertyListenerProc, from object: AudioObjectID,
        _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer
    ) {
        var address = address
        AudioObjectRemovePropertyListener(object, &address, listener, context)
    }
}

/// Asks Core Audio, on a queue of its own.
///
/// Devices come and go while it asks, and then some of the questions fail. What it knew before still counts for those,
/// because a microphone that is only slow to answer isn't gone. It asks again a second later, and a few times more. As
/// long as it knows nothing at all, it doesn't give up.
nonisolated final class CoreAudioHardware: SoundHardware, @unchecked Sendable {
    /// Something that Core Audio calls back about.
    private struct Subject: Equatable {
        let object: AudioObjectID
        let address: AudioObjectPropertyAddress

        static func == (a: Subject, b: Subject) -> Bool {
            a.object == b.object && a.address.mSelector == b.address.mSelector
                && a.address.mScope == b.address.mScope
        }
    }

    /// How often it asks again if not all of its questions were answered. The pause gets twice as long every time.
    private static let attempts = 5

    private let queue = DispatchQueue(label: "synesthia.sound-hardware", qos: .userInitiated)
    private let objects: any AudioObjects
    /// The first of those pauses, in seconds. Several changes that come within a tenth of it are looked at together.
    private let pause: Double

    // Only on the queue.
    private var tell: ((SoundDevices) -> Void)?
    /// Nil until Core Audio has said what the Mac plays to and which devices there are.
    private var known: SoundDevices?
    private var watched: [Subject] = []
    private var isDue = false
    private var looks = 0
    private var failures = 0

    init(objects: any AudioObjects = CoreAudioObjects(), pause: Double = 1) {
        self.objects = objects
        self.pause = pause
    }

    func devices() -> AsyncStream<SoundDevices> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            queue.async { [self] in
                // Core Audio may call back for as long as the app runs. There is only one of these.
                if tell == nil { _ = Unmanaged.passRetained(self) }
                tell = { continuation.yield($0) }
                look()
            }
        }
    }

    /// Another device brings half a dozen changes with it. They are all looked at together.
    fileprivate func somethingChanged(isRestart: Bool) {
        queue.async { [self] in
            // Whoever comes back after a restart knows nothing of anybody who was listening.
            if isRestart { watched = [] }
            failures = 0
            guard !isDue else { return }
            isDue = true
            queue.asyncAfter(deadline: .now() + pause / 10) { [self] in
                isDue = false
                look()
            }
        }
    }

    private func look() {
        looks += 1
        var inquiry = Inquiry(objects: objects)
        let output = inquiry.value(
            AudioObjectPropertyAddress(kAudioHardwarePropertyDefaultOutputDevice), of: .system,
            startingWith: AudioObjectID(kAudioObjectUnknown))
        let device = output.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
        let stream = device.flatMap {
            inquiry.list(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, of: $0)?.first
        }
        // First, so that nothing can change unnoticed while it is being read.
        if !watch(device, stream) { inquiry.isAnswered = false }
        let all = inquiry.list(kAudioHardwarePropertyDevices, of: .system)
        if output != nil, all != nil, known == nil { known = SoundDevices() }
        if output != nil {
            let before = known?.output
            known?.output = device.flatMap { OutputDevice($0, stream: stream, by: &inquiry) ?? before }
        }
        if let all {
            let before = known?.inputs ?? []
            known?.inputs = all.compactMap { device in
                var question = Inquiry(objects: objects)
                let input = AudioInputDevice(device, by: &question)
                guard !question.isAnswered else { return input }
                inquiry.isAnswered = false
                return before.first { $0.id == device }
            }
        }
        if let known { tell?(known) }

        guard !inquiry.isAnswered, known == nil || failures < Self.attempts else { return }
        let (own, wait) = (looks, pause * pow(2, Double(min(failures, Self.attempts - 1))))
        failures += 1
        queue.asyncAfter(deadline: .now() + wait) { [self] in
            // Unless something has changed in the meantime and it has looked since.
            if looks == own { look() }
        }
    }

    /// Everything that the way to the ear and the list of inputs depend on. Says whether Core Audio will call back about
    /// all of it.
    private func watch(_ device: AudioObjectID?, _ stream: AudioObjectID?) -> Bool {
        var wanted = [
            kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyServiceRestarted,
        ].map { Subject(object: .system, address: AudioObjectPropertyAddress($0)) }
        if let device {
            wanted += [
                .nominalRate, .output(kAudioDevicePropertyLatency), .output(kAudioDevicePropertyStreams),
                // Headphones in the jack of a display can be the same device as its speakers.
                .output(kAudioDevicePropertyDataSource),
            ].map { Subject(object: device, address: $0) }
        }
        if let stream {
            wanted.append(
                Subject(object: stream, address: AudioObjectPropertyAddress(kAudioStreamPropertyLatency)))
        }
        for subject in watched where !wanted.contains(subject) {
            objects.remove(hardwareChanged, from: subject.object, subject.address, context: context)
        }
        watched = wanted.filter { subject in
            watched.contains(subject)
                || objects.add(hardwareChanged, to: subject.object, subject.address, context: context)
        }
        return watched.count == wanted.count
    }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
}

/// A C function, because a listener block written in Swift can't be removed again.
private nonisolated func hardwareChanged(
    _ object: AudioObjectID, _ count: UInt32, _ addresses: UnsafePointer<AudioObjectPropertyAddress>,
    _ hardware: UnsafeMutableRawPointer?
) -> OSStatus {
    if let hardware {
        let isRestart = UnsafeBufferPointer(start: addresses, count: Int(count)).contains {
            $0.mSelector == kAudioHardwarePropertyServiceRestarted
        }
        Unmanaged<CoreAudioHardware>.fromOpaque(hardware).takeUnretainedValue()
            .somethingChanged(isRestart: isRestart)
    }
    return noErr
}

// MARK: - Reading a device

/// A few questions in a row, and whether all of them were answered.
private nonisolated struct Inquiry {
    let objects: any AudioObjects
    var isAnswered = true

    mutating func value<T: BitwiseCopyable>(
        _ address: AudioObjectPropertyAddress, of object: AudioObjectID, startingWith initial: T
    ) -> T? { note(objects.value(address, of: object, startingWith: initial)) }

    mutating func text(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
        note(objects.text(selector, of: object))
    }

    mutating func list(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of object: AudioObjectID
    ) -> [AudioObjectID]? { note(objects.list(selector, scope: scope, of: object)) }

    private mutating func note<T>(_ answer: T?) -> T? {
        if answer == nil { isAnswered = false }
        return answer
    }
}

nonisolated extension AudioObjectPropertyAddress {
    fileprivate static func output(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(selector, scope: kAudioObjectPropertyScopeOutput)
    }
}

nonisolated extension OutputDevice {
    fileprivate init?(_ device: AudioObjectID, stream: AudioObjectID?, by inquiry: inout Inquiry) {
        guard let uid = inquiry.text(kAudioDevicePropertyDeviceUID, of: device),
            let rate = inquiry.value(.nominalRate, of: device, startingWith: 0.0), rate > 0
        else { return nil }
        let latency = inquiry.value(
            .output(kAudioDevicePropertyLatency), of: device, startingWith: UInt32(0))
        let streamLatency = stream.flatMap {
            inquiry.value(
                AudioObjectPropertyAddress(kAudioStreamPropertyLatency), of: $0, startingWith: UInt32(0))
        }
        let transport = inquiry.value(
            AudioObjectPropertyAddress(kAudioDevicePropertyTransportType), of: device, startingWith: UInt32(0)
        )
        self.init(
            uid: uid, name: inquiry.text(kAudioObjectPropertyName, of: device) ?? uid, rate: rate,
            latency: Int(latency ?? 0), streamLatency: Int(streamLatency ?? 0),
            isAirPlay: transport == kAudioDeviceTransportTypeAirPlay)
    }
}

nonisolated extension AudioInputDevice {
    /// Nil for speakers and displays, which record nothing, and for the device that a `TapSession` reads.
    fileprivate init?(_ device: AudioObjectID, by inquiry: inout Inquiry) {
        let streams = inquiry.list(
            kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput, of: device)
        guard streams?.isEmpty == false,
            inquiry.text(kAudioDevicePropertyDeviceUID, of: device)?.hasPrefix(TapSession.deviceUIDPrefix)
                == false,
            let name = inquiry.text(kAudioObjectPropertyName, of: device)
        else { return nil }
        self.init(id: device, name: name)
    }
}
