import CoreAudio
import Foundation

/// Which apps system audio hears (see CONTEXT.md, "Scope").
///
/// A choice within one Source and not a Source of its own, because the user would
/// have to know the difference before they had heard anything. See
/// `docs/adr/0002-music-is-not-an-audio-source.md`.
enum SystemAudioScope: String, CaseIterable, Identifiable {
    /// Whatever the Mac plays, except this app.
    case everything
    /// The Players in `MediaPlayer.all` and nobody else, so that the sound of a
    /// message isn't a beat.
    case players

    /// Everything, unless somebody chose otherwise.
    init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .everything
    }

    var id: String { rawValue }

    /// The Players' names are written out, because a sentence put together from parts
    /// can't be translated. A test compares them with the catalog.
    var label: LocalizedStringResource {
        switch self {
        case .everything: "Everything"
        case .players: "Only Music and Spotify"
        }
    }

    var request: TapRequest {
        switch self {
        case .everything: .allButThisApp
        case .players: .only(bundleIDs: MediaPlayer.all.map(\.bundleID))
        }
    }
}

/// What a tap is made to hear, as a value to compare and to look at.
nonisolated enum TapRequest: Equatable, Sendable {
    case allButThisApp
    case only(bundleIDs: [String])

    /// Whether a tap for this hears the app with this bundle ID, so that silence is odd
    /// while that app has the speakers. An app without an ID is "".
    func expectsSound(from bundleID: String) -> Bool {
        switch self {
        // Siri's speech service doesn't count: on some Macs it has the speakers all day
        // and says nothing.
        case .allButThisApp: bundleID != "com.apple.CoreSpeech"
        case .only(let bundleIDs): bundleIDs.contains(bundleID)
        }
    }

    /// What Core Audio gets to see. Only ever for a new tap: changing the description
    /// of one that exists can freeze the sound of the whole Mac.
    func description(thisApp: AudioObjectID?) -> CATapDescription {
        let description: CATapDescription
        switch self {
        case .allButThisApp:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: thisApp.map { [$0] } ?? [])
        case .only(let bundleIDs):
            // No process objects. An app that isn't running has none, and the list
            // can't be changed later.
            description = CATapDescription(stereoMixdownOfProcesses: [])
            description.bundleIDs = bundleIDs
            // Puts an app into the tap when it starts, also for the first time. Without
            // it the tap stays empty.
            description.isProcessRestoreEnabled = true
        }
        description.name = "Synesthia"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }
}
