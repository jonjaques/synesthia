import Foundation
import Observation

/// How long it takes until somebody hears what the Mac plays, for the picture to wait as long.
///
/// Every device says how long it takes. Speakers in the Mac do so quite exactly, and most others don't: many
/// headphones, nearly every USB device and whatever hangs on a receiver leave something out, and a television also
/// takes its time with the picture. So the user can add something, or take something away, and every device gets its
/// own back.
@Observable
final class WayToTheEar {
    /// What the picture can be moved by, in milliseconds.
    static let reach = -500.0...500.0
    /// Over AirPlay a speaker can be two seconds behind, and nobody knows what it says about that.
    static let airPlayReach = -2_500.0...2_500.0
    /// In steps of so many milliseconds. Less makes no difference that anybody can see.
    static let step = 10.0

    private static let key = "pictureDelays"

    /// What the Mac plays to. Nil without anything, and as long as Core Audio hasn't answered.
    private(set) var device: OutputDevice?
    /// In milliseconds, for every device by its UID that has got one.
    private var delays: [String: Double]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        delays = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
    }

    /// The Mac plays to another device, or something about this one has changed.
    func follow(_ device: OutputDevice?) {
        if device != self.device { self.device = device }
    }

    var reach: ClosedRange<Double> { device?.isAirPlay == true ? Self.airPlayReach : Self.reach }

    /// What the user has added for the device there is, in milliseconds. With more than 0 the picture comes later.
    var delay: Double {
        get { device.flatMap { delays[$0.uid] } ?? 0 }
        set {
            guard let device else { return }
            let value =
                (min(max(newValue, reach.lowerBound), reach.upperBound) / Self.step).rounded() * Self.step
            delays[device.uid] = value == 0 ? nil : value
            defaults.set(delays, forKey: Self.key)
        }
    }

    /// What the device says and what the user has added, in seconds, for the sound of one Source.
    ///
    /// A microphone has no way to the ear. Whoever plays in the room is heard at once.
    func seconds(for source: AudioSourceKind) -> Double {
        guard source != .inputDevice, let device else { return 0 }
        // Beyond that nobody remembers any more what there was to hear, whatever a device says.
        let most = FrameMoment.memory
        return min(min(max(device.way, 0), most) + delay / 1_000, most)
    }
}
