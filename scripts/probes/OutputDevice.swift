import CoreAudio
import Foundation

/// What Core Audio reports about a device that plays sound. Reading it takes no
/// permission. Its name stays out of the file, because people name their headphones
/// after themselves.
nonisolated struct OutputDevice: Codable, Sendable {
    var transport: String
    var isDefault: Bool
    var rate: Double
    /// All in frames, as Core Audio counts them.
    var deviceLatency: Int
    var streamLatency: Int
    var safetyOffset: Int
    var bufferSize: Int

    /// From the moment that an app gives a sound to play until one can hear it, because
    /// the device allows for the other two by itself. Whether a tap's stamps do so too is what
    /// "Ask the Tap" finds out.
    var wayToTheEar: Double { Double(deviceLatency + streamLatency) / rate }
    /// Everything it reports.
    var wholeWay: Double { Double(deviceLatency + streamLatency + safetyOffset + bufferSize) / rate }

    init?(_ device: AudioObjectID, isDefault: Bool) {
        let output = kAudioObjectPropertyScopeOutput
        func frames(_ selector: AudioObjectPropertySelector) -> Int {
            Int(device.value(of: .init(selector, scope: output), startingWith: UInt32(0)) ?? 0)
        }
        let streams = device.objects(.init(kAudioDevicePropertyStreams, scope: output))
        guard let stream = streams.first,
            let rate = device.value(of: .init(kAudioDevicePropertyNominalSampleRate), startingWith: 0.0),
            rate > 0
        else { return nil }
        let code = device.value(of: .init(kAudioDevicePropertyTransportType), startingWith: UInt32(0)) ?? 0
        transport = Self.names[code] ?? fourCharacters(code)
        self.isDefault = isDefault
        self.rate = rate
        deviceLatency = frames(kAudioDevicePropertyLatency)
        streamLatency = Int(
            stream.value(of: .init(kAudioStreamPropertyLatency), startingWith: UInt32(0)) ?? 0)
        safetyOffset = frames(kAudioDevicePropertySafetyOffset)
        bufferSize = frames(kAudioDevicePropertyBufferFrameSize)
    }

    private static let names = [
        kAudioDeviceTransportTypeBuiltIn: "built in", kAudioDeviceTransportTypeUSB: "USB",
        kAudioDeviceTransportTypeBluetooth: "Bluetooth", kAudioDeviceTransportTypeBluetoothLE: "Bluetooth LE",
        kAudioDeviceTransportTypeAirPlay: "AirPlay", kAudioDeviceTransportTypeHDMI: "HDMI",
        kAudioDeviceTransportTypeDisplayPort: "DisplayPort", kAudioDeviceTransportTypeVirtual: "virtual",
        kAudioDeviceTransportTypeAggregate: "aggregate",
    ]

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static var defaultID: AudioObjectID? {
        system.value(
            of: .init(kAudioHardwarePropertyDefaultOutputDevice),
            startingWith: AudioObjectID(kAudioObjectUnknown))
    }

    static func current() -> OutputDevice? {
        defaultID.flatMap { OutputDevice($0, isDefault: true) }
    }

    /// For the screen only.
    static func currentName() -> String? {
        defaultID?.text(.init(kAudioObjectPropertyName))
    }

    static func all() -> [OutputDevice] {
        let current = defaultID
        return system.objects(.init(kAudioHardwarePropertyDevices)).compactMap {
            OutputDevice($0, isDefault: $0 == current)
        }
    }
}

/// `1884318803` and `pPlS` are the same thing to macOS.
nonisolated func fourCharacters(_ code: UInt32) -> String {
    String(
        decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
}

nonisolated func code(_ characters: String) -> UInt32 {
    characters.utf8.reduce(0) { $0 << 8 | UInt32($1) }
}
