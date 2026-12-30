/// Tells a tap that isn't allowed to hear anything from one that has nothing to hear.
///
/// macOS doesn't say, and both deliver zeros. So this goes by what else is known, and
/// first has a silent tap replaced once: taps have been reported to go deaf after
/// sleep and for no reason at all. It doesn't go on trying, because an app can hold the
/// speakers and play silence for days. The next try is up to `lookAgain`.
struct TapWatch {
    /// What silence is held against.
    struct Surroundings: Equatable {
        /// What the tap was made to hear.
        var request: TapRequest
        /// The bundle IDs of the apps that have the speakers, without this one. They may
        /// be playing silence, which macOS doesn't tell apart.
        var appsPlaying: [String]
        /// Whether Music or Spotify says that it is playing.
        var playerIsPlaying: Bool

        /// Whether the tap ought to hear something.
        var hasSomethingToHear: Bool {
            // Only an app that this tap hears counts. What a Player says isn't enough
            // either: its sound may be coming out of a phone or a speaker in the next
            // room, while some other app has the speakers here.
            guard appsPlaying.contains(where: request.expectsSound(from:)) else { return false }
            switch request {
            case .allButThisApp: return true
            case .only: return playerIsPlaying
            }
        }

        /// Whether silence most likely means that the permission is missing. Once
        /// something has been heard it takes a Player that says it is playing, because
        /// then the permission was there, and somebody playing silence is likelier.
        func silenceMeansNoPermission(hasEverHeard: Bool) -> Bool {
            hasSomethingToHear && (playerIsPlaying || !hasEverHeard)
        }
    }

    enum Finding: Equatable {
        case sound
        /// Nothing, although there is something to hear and the tap is a new one.
        case silence(Surroundings)
    }

    enum Step: Equatable {
        case wait
        case replaceTap
        case report(Finding)
    }

    /// How long it is from one look to the next. Handed in so that tests don't take ten
    /// seconds each.
    var interval: Duration = .seconds(2)
    /// How long nothing has to be heard before that means anything. The same goes for
    /// how long a Player has said that it is playing, because it says so before its
    /// sound gets here.
    var patience: Duration { interval * 2 }

    private var isHearing: Bool?
    /// The tap has been replaced because it heard nothing, and hasn't since.
    private var isReplacement = false
    private var playingSince: ContinuousClock.Instant?

    /// Whether silence would still be news.
    var isUndecided: Bool { isHearing != false }

    /// To be told at every look, whatever the tap hears.
    mutating func note(playerIsPlaying: Bool, at now: ContinuousClock.Instant) {
        playingSince = playerIsPlaying ? playingSince ?? now : nil
    }

    mutating func hearsSound() -> Step {
        isReplacement = false
        guard isHearing != true else { return .wait }
        isHearing = true
        return .report(.sound)
    }

    /// The tap has been silent for longer than `patience`.
    mutating func hearsNothing(amid surroundings: Surroundings, at now: ContinuousClock.Instant) -> Step {
        guard isUndecided, surroundings.hasSomethingToHear else { return .wait }
        if let playingSince, playingSince.duration(to: now) < patience { return .wait }
        guard isReplacement else {
            isReplacement = true
            return .replaceTap
        }
        isHearing = false
        return .report(.silence(surroundings))
    }

    /// There is another tap, and what the last one heard says nothing about it.
    mutating func startOnNewTap() { isHearing = nil }

    /// Something has happened that may have changed what a silent tap hears.
    mutating func lookAgain() {
        guard !isUndecided else { return }
        isHearing = nil
        isReplacement = false
    }
}
