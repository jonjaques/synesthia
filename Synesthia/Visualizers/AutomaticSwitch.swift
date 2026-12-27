import Foundation
import Observation

/// Decides when the canvas moves on to another visualizer by itself, and to which.
///
/// It goes on a kick, once the visualizer has had both its beats and its seconds.
/// The beats are the kicks the Analyzer hears, one by one, and not yet those of the
/// Beat Clock. A fill or a break makes the count come out a little different from what a
/// drummer would say, and music without a kick stays where it is. How fast they come is
/// only used to guess when to get the next visualizer ready.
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
        /// The next one goes on in about this many seconds. It has to be built, which
        /// can take half a second, and then to draw along for a while (see `Lineup`).
        /// Once said it is said in every frame until then, but the seconds can go up.
        case prepare(String, in: Double)
        case go(String)
    }

    /// How many seconds before the switch that begins: what it takes to draw along, and
    /// some more for building it and for an estimate that is off.
    static let headStart = Lineup.secondsUnseen + Lineup.margin + 2.5

    private var current = ""
    private var beats = 0
    private var seconds = 0.0
    /// Seconds from kick to kick, once there were two, and since the last one.
    private var pace: Double?
    private var sinceBeat = 0.0
    /// Whether the next one has been asked for.
    private var hasAsked = false

    /// Whatever goes beyond that is a break in the music, and says nothing about the
    /// pace after it.
    private static let longestPace = 3.0

    /// One frame, `dt` seconds after the last, with `current` on the canvas. A
    /// different one than last time has its whole time ahead of it, whoever
    /// picked it. `isHit` says whether a kick landed on this frame, on the beat or not.
    mutating func advance(current: String, isHit: Bool, dt: Double, rules: Rules) -> Step {
        guard rules.isOn, let next = rules.next(after: current) else {
            self = AutomaticSwitch()
            return .stay
        }
        if current != self.current {
            self = AutomaticSwitch()
            self.current = current
        }
        seconds += dt
        sinceBeat += dt
        if isHit {
            if beats > 0 {
                let gap = min(sinceBeat, Self.longestPace)
                pace = pace.map { $0 + (gap - $0) * 0.3 } ?? gap
            }
            sinceBeat = 0
            beats += 1
            if beats >= rules.beats, seconds >= rules.seconds { return .go(next) }
        }
        // That isn't taken back when a kick is overdue. In music with few kicks the next
        // one would be thrown away each time, shortly before the kick it was meant for.
        let left = secondsLeft(rules)
        if left <= Self.headStart { hasAsked = true }
        return hasAsked ? .prepare(next, in: left) : .stay
    }

    /// Until the switch, if the kicks go on as they have. That is all there is to go by.
    private func secondsLeft(_ rules: Rules) -> Double {
        // After one kick there may never be another.
        guard let pace else { return .infinity }
        // One that is overdue moves away again, and there is no telling when it comes. So
        // in a break, and when the music is paused, the next visualizer gets to rest.
        let toNext = abs(pace - sinceBeat)
        // A kick that falls right on the last second may count or not. Take it that it
        // does: better a beat of drawing along too many than one too few.
        let kicks = ((rules.seconds - seconds - toNext) / pace - 0.1).rounded(.up)
        let afterThat = max(kicks, Double(rules.beats - beats - 1), 0)
        return toNext + afterThat * pace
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
    var hasEnough: Bool { VisualizerRegistry.shared.all.count { takesPart($0.id) } >= 2 }

    /// Reduce Motion turns it off whatever the setting says: a canvas that changes
    /// completely every half minute, on its own, is what that setting is there to
    /// prevent.
    func rules(reduceMotion: Bool) -> AutomaticSwitch.Rules {
        AutomaticSwitch.Rules(
            isOn: isOn && !reduceMotion, beats: beats, seconds: Double(seconds),
            order: VisualizerRegistry.shared.all.map(\.id), excluded: excluded)
    }
}
