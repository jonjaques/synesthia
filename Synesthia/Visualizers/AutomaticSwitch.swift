import Foundation
import Observation

/// Decides when the canvas moves on to another visualizer by itself, and to which.
///
/// It goes on a kick, once the visualizer has had both its beats and its seconds.
/// The beats are the kicks the Analyzer hears, not a tempo: there is no tempo
/// anywhere in the app, and a fill or a break makes the count come out a little
/// different from what a drummer would say. Music without a kick stays where it is.
///
/// A plain value that is told about each frame, so the tests can run a song past it.
struct AutomaticSwitch {
    /// What the user has set, and what there is to switch between.
    struct Rules: Equatable {
        var isOn: Bool
        /// Kicks and seconds each visualizer gets, at the least.
        var beats: Int
        var seconds: Double
        /// Every visualizer's id in menu order, and the ones that don't take part.
        var order: [String]
        var excluded: Set<String>

        /// The next one in menu order that takes part. Counting starts from the
        /// one on the canvas even if that doesn't take part itself, as when
        /// somebody has picked it by hand.
        func next(after id: String) -> String? {
            let start = order.firstIndex(of: id).map { $0 + 1 } ?? 0
            return (order[start...] + order[..<start]).first { $0 != id && !excluded.contains($0) }
        }
    }

    enum Step: Equatable {
        case stay
        /// It won't be long, so the next one had better be built: that can take
        /// half a second, and the switch has to land on a beat.
        case prepare(String)
        case go(String)
    }

    /// How long before the switch that is.
    static let headStart = (beats: 8, seconds: 5.0)

    private var current = ""
    private var beats = 0
    private var seconds = 0.0

    /// One frame, `dt` seconds after the last, with `current` on the canvas. A
    /// different one than last time has its whole time ahead of it, whoever
    /// picked it.
    mutating func advance(current: String, hasBeatHit: Bool, dt: Double, rules: Rules) -> Step {
        guard rules.isOn, let next = rules.next(after: current) else {
            self = AutomaticSwitch()
            return .stay
        }
        if current != self.current {
            self = AutomaticSwitch()
            self.current = current
        }
        seconds += dt
        if hasBeatHit { beats += 1 }
        if hasBeatHit, beats >= rules.beats, seconds >= rules.seconds { return .go(next) }
        let isSoon =
            beats + Self.headStart.beats >= rules.beats && seconds + Self.headStart.seconds >= rules.seconds
        return isSoon ? .prepare(next) : .stay
    }
}

/// The user's settings for `AutomaticSwitch`, kept in `UserDefaults`.
@Observable
final class AutomaticSwitchSettings {
    /// What the pop-up menus offer. Beats come in the lengths that phrases do.
    static let beatChoices = [8, 16, 32, 64, 128]
    static let secondChoices = [10, 15, 30, 60, 120, 300]

    /// Off until somebody turns it on.
    var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.isOnKey) } }
    var beats: Int { didSet { defaults.set(beats, forKey: Self.beatsKey) } }
    var seconds: Int { didSet { defaults.set(seconds, forKey: Self.secondsKey) } }
    /// The ones that don't take part, rather than the ones that do, so that a
    /// visualizer added by an update isn't left out.
    private(set) var excluded: Set<String> {
        didSet { defaults.set(excluded.sorted(), forKey: Self.excludedKey) }
    }

    private let defaults: UserDefaults
    private static let isOnKey = "automaticSwitch"
    private static let beatsKey = "automaticSwitchBeats"
    private static let secondsKey = "automaticSwitchSeconds"
    private static let excludedKey = "automaticSwitchExcluded"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isOn = defaults.bool(forKey: Self.isOnKey)
        // A number that isn't on the menu would leave its picker blank.
        func stored(_ key: String, in choices: [Int], otherwise standard: Int) -> Int {
            let value = defaults.integer(forKey: key)
            return choices.contains(value) ? value : standard
        }
        beats = stored(Self.beatsKey, in: Self.beatChoices, otherwise: 32)
        seconds = stored(Self.secondsKey, in: Self.secondChoices, otherwise: 30)
        excluded = Set(defaults.stringArray(forKey: Self.excludedKey) ?? [])
    }

    func takesPart(_ id: String) -> Bool { !excluded.contains(id) }

    func setTakesPart(_ id: String, _ takesPart: Bool) {
        if takesPart { excluded.remove(id) } else { excluded.insert(id) }
    }

    /// Whether there are two to switch between.
    var hasEnough: Bool { VisualizerRegistry.all.count { takesPart($0.id) } >= 2 }

    /// Reduce Motion turns it off whatever the setting says: a canvas that changes
    /// completely every half minute, on its own, is what that setting is there to
    /// prevent.
    func rules(reduceMotion: Bool) -> AutomaticSwitch.Rules {
        AutomaticSwitch.Rules(
            isOn: isOn && !reduceMotion, beats: beats, seconds: Double(seconds),
            order: VisualizerRegistry.all.map(\.id), excluded: excluded)
    }
}
