import AVFAudio
import CoreAudio
import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// What the app makes of Core Audio's answers, and of those that don't come.
struct SoundHardwareTests {
    /// A Core Audio with a few devices. Every property is written down by its object, selector and scope.
    private nonisolated final class MadeUpObjects: AudioObjects {
        struct Property: Hashable {
            var object: AudioObjectID
            var selector: AudioObjectPropertySelector
            var scope = kAudioObjectPropertyScopeGlobal
        }
        private struct Listener {
            var property: Property
            var proc: AudioObjectPropertyListenerProc
            var context: UInt
        }
        private struct State {
            var values: [Property: any Sendable] = [:]
            /// How often each of these isn't answered any more.
            var silent: [Property: Int] = [:]
            var refusals = 0
            var listeners: [Listener] = []
        }
        private let state = Mutex(State())

        subscript(
            object: AudioObjectID, selector: AudioObjectPropertySelector,
            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
        ) -> any Sendable {
            get {
                state.withLock { $0.values[Property(object: object, selector: selector, scope: scope)] ?? 0 }
            }
            set {
                let property = Property(object: object, selector: selector, scope: scope)
                state.withLock { $0.values[property] = newValue }
                call(property)
            }
        }

        /// It doesn't answer this question the next few times that somebody asks. Nobody hears of that.
        func silence(_ property: Property, times: Int = .max) {
            state.withLock { $0.silent[property] = times }
        }

        /// The next few who want to listen can't.
        func refuse(_ times: Int) { state.withLock { $0.refusals = times } }

        /// What somebody listens to.
        var heard: [Property] { state.withLock { $0.listeners.map(\.property) } }

        /// It has crashed and is back. That is the last thing that those hear who were listening.
        func restart() {
            let listeners = state.withLock { state in
                defer { state.listeners = [] }
                return state.listeners
            }
            call(Property(object: .system, selector: kAudioHardwarePropertyServiceRestarted), listeners)
        }

        private func call(_ property: Property, _ listeners: [Listener]? = nil) {
            var address = AudioObjectPropertyAddress(property.selector, scope: property.scope)
            let listeners = listeners ?? state.withLock { $0.listeners }
            for listener in listeners where listener.property == property {
                _ = listener.proc(
                    property.object, 1, &address, UnsafeMutableRawPointer(bitPattern: listener.context))
            }
        }

        private func answer<T>(_ property: Property) -> T? {
            state.withLock { state in
                guard let left = state.silent[property], left > 0 else { return state.values[property] as? T }
                state.silent[property] = left - 1
                return nil
            }
        }

        func value<T: BitwiseCopyable>(
            _ address: AudioObjectPropertyAddress, of object: AudioObjectID, startingWith initial: T
        ) -> T? { answer(Property(object: object, selector: address.mSelector, scope: address.mScope)) }

        func text(_ selector: AudioObjectPropertySelector, of object: AudioObjectID) -> String? {
            answer(Property(object: object, selector: selector))
        }

        func list(
            _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope, of object: AudioObjectID
        ) -> [AudioObjectID]? { answer(Property(object: object, selector: selector, scope: scope)) }

        func add(
            _ listener: AudioObjectPropertyListenerProc, to object: AudioObjectID,
            _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer
        ) -> Bool {
            let property = Property(object: object, selector: address.mSelector, scope: address.mScope)
            return state.withLock { state in
                guard state.refusals == 0 else {
                    state.refusals -= 1
                    return false
                }
                state.listeners.append(
                    Listener(property: property, proc: listener, context: UInt(bitPattern: context)))
                return true
            }
        }

        func remove(
            _ listener: AudioObjectPropertyListenerProc, from object: AudioObjectID,
            _ address: AudioObjectPropertyAddress, context: UnsafeMutableRawPointer
        ) {
            let property = Property(object: object, selector: address.mSelector, scope: address.mScope)
            state.withLock { $0.listeners.removeAll { $0.property == property } }
        }

        /// Adds a device with a stream in every scope that it has something in.
        func add(
            _ device: AudioObjectID, _ name: String, uid: String? = nil, output: AudioObjectID? = nil,
            input: AudioObjectID? = nil, latency: UInt32 = 0, streamLatency: UInt32 = 0
        ) {
            self[device, kAudioDevicePropertyDeviceUID] = uid ?? name
            self[device, kAudioObjectPropertyName] = name
            self[device, kAudioDevicePropertyNominalSampleRate] = 48_000.0
            self[device, kAudioDevicePropertyTransportType] = kAudioDeviceTransportTypeUSB
            self[device, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput] = latency
            for (scope, stream) in [
                (kAudioObjectPropertyScopeOutput, output), (kAudioObjectPropertyScopeInput, input),
            ] {
                self[device, kAudioDevicePropertyStreams, scope] = stream.map { [$0] } ?? [AudioObjectID]()
                if let stream { self[stream, kAudioStreamPropertyLatency] = streamLatency }
            }
        }
    }

    /// Speakers that are the output, an interface that does both, and the device that the app's own tap is read from.
    private func makeObjects() -> MadeUpObjects {
        let objects = MadeUpObjects()
        objects.add(10, "Speakers", output: 11, latency: 480, streamLatency: 96)
        objects.add(20, "Interface", output: 21, input: 22, latency: 1_000)
        objects.add(30, "Synesthia", uid: TapSession.deviceUIDPrefix + "1", input: 31)
        objects[.system, kAudioHardwarePropertyDevices] = [10, 20, 30] as [AudioObjectID]
        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(10)
        return objects
    }

    /// What it has said last, up to now.
    private final class Listener {
        private(set) var devices: SoundDevices?
        private(set) var answers = 0
        private var task: Task<Void, Never>?

        init(_ objects: any AudioObjects, pause: Double = 0.05) {
            let stream = CoreAudioHardware(objects: objects, pause: pause).devices()
            task = Task { [weak self] in
                for await devices in stream {
                    self?.devices = devices
                    self?.answers += 1
                }
            }
        }
        deinit { task?.cancel() }

        func settle(until condition: (SoundDevices) -> Bool) async {
            func isDone() -> Bool { devices.map(condition) ?? false }
            for _ in 0..<2_000 where !isDone() { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(isDone())
        }
    }

    private let speakers = OutputDevice(
        uid: "Speakers", name: "Speakers", rate: 48_000, latency: 480, streamLatency: 96)
    private let interface = AudioInputDevice(id: 20, name: "Interface")

    @Test func itSaysWhatThereIsAndWhatHasChanged() async {
        let objects = makeObjects()
        let listener = Listener(objects)
        await listener.settle { $0.output != nil }
        #expect(listener.devices == SoundDevices(output: speakers, inputs: [interface]))

        objects[10, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput] = UInt32(4_800)
        await listener.settle { $0.output?.latency == 4_800 }
        objects[11, kAudioStreamPropertyLatency] = UInt32(48)
        await listener.settle { $0.output?.streamLatency == 48 }
        objects[10, kAudioDevicePropertyNominalSampleRate] = 96_000.0
        await listener.settle { $0.output?.rate == 96_000 }

        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(20)
        await listener.settle { $0.output?.uid == "Interface" && $0.output?.latency == 1_000 }
        // Nobody listens to the speakers any more.
        #expect(!objects.heard.contains { $0.object == 10 || $0.object == 11 })
        #expect(Set(objects.heard).count == objects.heard.count)

        // A Mac with nothing to play to, and nothing to record with.
        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(kAudioObjectUnknown)
        objects[.system, kAudioHardwarePropertyDevices] = [AudioObjectID]()
        await listener.settle { $0 == SoundDevices() }
    }

    /// While devices come and go, some of the questions fail. That says nothing about a device, and least of all that it
    /// is gone.
    @Test func aQuestionThatFailsTakesNothingAway() async {
        let objects = makeObjects()
        let listener = Listener(objects)
        await listener.settle { $0.output != nil }
        let all = MadeUpObjects.Property(object: .system, selector: kAudioHardwarePropertyDevices)
        let output = MadeUpObjects.Property(
            object: .system, selector: kAudioHardwarePropertyDefaultOutputDevice)
        let name = MadeUpObjects.Property(object: 20, selector: kAudioObjectPropertyName)
        let rate = MadeUpObjects.Property(object: 10, selector: kAudioDevicePropertyNominalSampleRate)
        for silent in [all, output, name, rate] {
            objects.silence(silent)
            let before = listener.answers
            // Something else changes, and so it looks.
            objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(10)
            await listener.settle { _ in listener.answers > before }
            #expect(listener.devices == SoundDevices(output: speakers, inputs: [interface]))
            objects.silence(silent, times: 0)
        }

        // It asks again by itself, and then has the new one.
        objects.silence(MadeUpObjects.Property(object: 20, selector: kAudioDevicePropertyDeviceUID), times: 3)
        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(20)
        await listener.settle { $0.output?.uid == "Interface" }
        #expect(listener.devices?.inputs == [interface])
    }

    /// As long as it doesn't say what there is, the app doesn't take that for a Mac without devices.
    @Test func noAnswerIsNotAnEmptyMac() async {
        let objects = makeObjects()
        // More often than it would ask again if it knew anything.
        objects.silence(
            MadeUpObjects.Property(object: .system, selector: kAudioHardwarePropertyDevices), times: 7)
        let listener = Listener(objects, pause: 0.01)
        await listener.settle { $0.output != nil }
        #expect(listener.answers == 1)
        #expect(listener.devices == SoundDevices(output: speakers, inputs: [interface]))
    }

    /// Core Audio crashes, or the user restarts it because it has stopped answering. It has forgotten by then who was
    /// listening, and this has to say so again.
    @Test func itListensAgainAfterARestart() async {
        let objects = makeObjects()
        let listener = Listener(objects)
        await listener.settle { $0.output != nil }
        let before = Set(objects.heard)
        // The default output, the devices and the restart, four things about the device and one about its stream.
        #expect(before.count == 8)
        objects.restart()
        for _ in 0..<2_000 where Set(objects.heard) != before { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(Set(objects.heard) == before)
        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(20)
        await listener.settle { $0.output?.uid == "Interface" }
    }

    /// If Core Audio doesn't take somebody on to listen, that is tried again.
    @Test func itTriesAgainToListen() async {
        let objects = makeObjects()
        // All eight the first time, and half of them the second.
        objects.refuse(12)
        let listener = Listener(objects)
        for _ in 0..<2_000 where objects.heard.count < 8 { try? await Task.sleep(for: .milliseconds(5)) }
        objects[.system, kAudioHardwarePropertyDefaultOutputDevice] = AudioObjectID(20)
        await listener.settle { $0.output?.uid == "Interface" }
    }
}

/// The app's own audio unit, asked for sound in the ways in which that can be done.
struct ListeningUnitTests {
    /// Whoever asks may leave it to the unit where the sound goes. What it is pulled from may not.
    @Test(arguments: [true, false])
    func itBringsItsOwnMemory(hasMemory: Bool) async throws {
        let analyzer = AudioAnalyzer()
        let feed = TapFeed(intake: SoundIntake(analyzer: analyzer))
        let node = ListeningUnit.node(for: feed)
        let unit = node.withAUAudioUnit { $0 }
        try unit.allocateRenderResources()
        defer { unit.deallocateRenderResources() }
        let render = unit.renderBlock
        let sound = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(sound.unsafeMutablePointer) }
        let memory = (0..<2).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: 512) }
        defer { for side in memory { side.deallocate() } }

        func ask(for frames: AUAudioFrameCount, at time: Double) -> (status: AUAudioUnitStatus, last: Float?)
        {
            for side in 0..<2 {
                sound[side] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: hasMemory ? frames * 4 : 0,
                    mData: hasMemory ? UnsafeMutableRawPointer(memory[side]) : nil)
            }
            var stamp = AudioTimeStamp()
            stamp.mHostTime = AVAudioTime.hostTime(forSeconds: time)
            stamp.mFlags = [.hostTimeValid, .sampleTimeValid]
            stamp.mSampleTime = time * 48_000
            var flags = AudioUnitRenderActionFlags()
            let status = render(&flags, &stamp, frames, 0, sound.unsafeMutablePointer) {
                _, _, frames, _, wanted in
                for buffer in UnsafeMutableAudioBufferListPointer(wanted) {
                    guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self),
                        buffer.mDataByteSize == frames * 4
                    else { return kAudio_ParamError }
                    for index in 0..<Int(frames) { samples[index] = 0.25 }
                }
                return noErr
            }
            let last = sound[1].mData?.assumingMemoryBound(to: Float.self)[Int(frames) - 1]
            return (status, last)
        }
        for block in 0..<8 {
            let (status, last) = ask(for: 512, at: 1_000 + Double(block * 512) / 48_000)
            #expect(status == noErr && last == 0.25)
            await feed.settle()
        }
        #expect(analyzer.latest(at: 1_000.1).waveform.allSatisfy { $0 == 0.25 })
        if !hasMemory { #expect(ask(for: unit.maximumFramesToRender + 1, at: 1_001).status != noErr) }
    }
}
