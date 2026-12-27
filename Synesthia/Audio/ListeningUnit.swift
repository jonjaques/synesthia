import AVFAudio
import AudioToolbox

/// Lets sound through as it is and shows every piece of it to a `TapFeed`, in the graph of an AVAudioEngine.
///
/// AVAudioEngine has taps of its own for that, but they hand over a tenth of a second at a time, whatever they are
/// asked for. A picture that is drawn from those moves ten times a second. This one sees what the speakers get, in the
/// same small pieces and with the same time on them.
nonisolated final class ListeningUnit: AUAudioUnit {
    /// Registered in this app only, and never seen by another one.
    private static let kind: AudioComponentDescription = {
        func code(_ name: StaticString) -> FourCharCode {
            name.withUTF8Buffer { $0.reduce(0) { $0 << 8 | FourCharCode($1) } }
        }
        let kind = AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: code("hear"),
            componentManufacturer: code("Syns"),
            // An app in the sandbox doesn't get one without this, not even its own.
            componentFlags: AudioComponentFlags.sandboxSafe.rawValue, componentFlagsMask: 0)
        registerSubclass(ListeningUnit.self, as: kind, name: "Synesthia: Listening", version: 1)
        return kind
    }()

    /// A node for an engine's graph that shows `feed` whatever goes through it.
    static func node(for feed: TapFeed) -> AVAudioUnit {
        let node = AVAudioUnitEffect(audioComponentDescription: kind)
        node.withAUAudioUnit { ($0 as? ListeningUnit)?.feed = feed }
        return node
    }

    /// Set before the engine starts, because `internalRenderBlock` is asked for once.
    private var feed: TapFeed?
    private let room = Room()
    private var ways: (input: AUAudioUnitBusArray, output: AUAudioUnitBusArray)?

    override init(
        componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []
    ) throws {
        try super.init(componentDescription: componentDescription, options: options)
        // Only until the engine connects it. It takes whatever format the speakers have.
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2) else {
            throw AudioSourceError.noOutput
        }
        let (input, output) = (try AUAudioUnitBus(format: format), try AUAudioUnitBus(format: format))
        for bus in [input, output] { bus.maximumChannelCount = 64 }
        ways = (
            AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input]),
            AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
        )
    }

    override var inputBusses: AUAudioUnitBusArray { ways?.input ?? super.inputBusses }
    override var outputBusses: AUAudioUnitBusArray { ways?.output ?? super.outputBusses }
    override var canProcessInPlace: Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let format = outputBusses[0].format
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFramesToRender) else {
            throw AudioSourceError.noOutput
        }
        room.buffer = buffer
        feed?.setRate(format.sampleRate)
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        room.buffer = nil
    }

    /// On the audio thread, so it neither allocates nor waits. `TapFeed.write` doesn't either.
    override var internalRenderBlock: AUInternalRenderBlock {
        let (feed, room) = (feed, room)
        return { flags, time, frames, _, sound, _, pull in
            guard let pull else { return kAudioUnitErr_NoConnection }
            guard room.furnish(sound, for: frames) else { return kAudioUnitErr_TooManyFramesToProcess }
            let status = pull(flags, time, frames, 0, sound)
            if status == noErr { feed?.write(sound, at: time.pointee) }
            return status
        }
    }
}

/// Where the sound goes if whoever asks for it hasn't said where. An audio unit may be handed a list of buffers with no
/// memory in them, and whoever it pulls from may not. AVAudioEngine has always brought some when it was drawing into
/// memory, but nothing says that it does so with speakers.
private nonisolated final class Room: @unchecked Sendable {
    /// Only changes while nobody renders.
    var buffer: AVAudioPCMBuffer? {
        didSet { list = buffer.map { UnsafeMutableAudioBufferListPointer($0.mutableAudioBufferList) } }
    }
    private var list: UnsafeMutableAudioBufferListPointer?

    /// Sees to it that there is room for so many frames in `sound`. On the audio thread, so without `for`, as in
    /// `TapFeed.write`.
    func furnish(_ sound: UnsafeMutablePointer<AudioBufferList>, for frames: AUAudioFrameCount) -> Bool {
        let wanted = UnsafeMutableAudioBufferListPointer(sound)
        var index = 0
        while index < wanted.count {
            if wanted[index].mData == nil {
                guard let buffer, let list, index < list.count, frames <= buffer.frameCapacity else {
                    return false
                }
                wanted[index].mData = list[index].mData
                wanted[index].mDataByteSize = frames * buffer.format.streamDescription.pointee.mBytesPerFrame
            }
            index += 1
        }
        return true
    }
}
