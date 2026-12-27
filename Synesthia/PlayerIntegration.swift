import Foundation
import os

/// Whether this app may do what only local builds do with the Players: hear the
/// beat in system audio, remember songs, ask Shazam for their names, and fetch
/// Spotify's covers. `docs/adr/0005-player-integration-in-local-builds.md` says why
/// others don't get that yet.
///
/// `PLAYER_INTEGRATION` is defined in `Debug` alone, and nothing but this file asks
/// for it, except around code that must not be in a shipped app at all. Whatever
/// only decides something takes the answer as a value, so that tests can try both.
nonisolated enum PlayerIntegration {
    #if PLAYER_INTEGRATION
    static let isBuiltIn = true
    #else
    static let isBuiltIn = false
    #endif

    /// `-playerIntegration NO` on the command line makes a local build behave like
    /// a shipped one. It can't do the reverse.
    private static let key = "playerIntegration"

    static let isOn = isOn(builtIn: isBuiltIn, defaults: .standard)

    static func isOn(builtIn: Bool, defaults: UserDefaults) -> Bool {
        builtIn && (defaults.object(forKey: key) == nil || defaults.bool(forKey: key))
    }

    /// Says at launch how it stands, where there is something to say.
    static func log() {
        #if PLAYER_INTEGRATION
        // `scripts/check-build.sh` looks for this sentence to tell whether the flag
        // is in an app, so reword both. A string of 15 bytes or fewer would not do:
        // Swift keeps those in the instructions, where `strings` doesn't look.
        Logger(subsystem: "com.jonjaques.Synesthia", category: "player-integration")
            .notice("PLAYER_INTEGRATION is built in and \(isOn ? "on" : "off", privacy: .public)")
        #endif
    }
}
