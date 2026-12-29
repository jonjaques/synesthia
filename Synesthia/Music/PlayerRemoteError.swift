#if MUSIC_APP_SOURCE

/// Why something asked of a Player didn't work.
nonisolated enum PlayerRemoteError: Error, Equatable {
    /// -1743, `errAEEventNotPermitted`: the user refused, or took the permission
    /// away in System Settings.
    case notPermitted(MediaPlayer)
    /// -1744, `errAEEventWouldRequireUserConsent`: nobody has answered yet, or macOS
    /// has forgotten the answer. Everything but a click on "Connect" is sent in a way
    /// that gets this instead of a dialog.
    case needsConsent(MediaPlayer)
    /// -600, `procNotFound`, or -609, `connectionInvalid`, when it quit before it
    /// answered. Not a permission problem, so nobody is sent to System Settings.
    case notRunning(MediaPlayer)
    /// -1712, `errAETimeout`: it runs and says nothing.
    case notAnswering(MediaPlayer)
    /// Anything else, such as a command it no longer knows.
    case failed(MediaPlayer, code: Int?)

    init(code: Int?, player: MediaPlayer) {
        switch code {
        case -1743: self = .notPermitted(player)
        case -1744: self = .needsConsent(player)
        case -600, -609: self = .notRunning(player)
        case -1712: self = .notAnswering(player)
        case let code: self = .failed(player, code: code)
        }
    }

    var message: String {
        switch self {
        case .notPermitted(let player):
            "Synesthia isn't allowed to control \(player.name). Turn it on in System Settings › Privacy & Security › Automation, then connect it again."
        case .needsConsent(let player):
            "macOS wants to ask again whether Synesthia may control \(player.name). Connect \(player.name) once more."
        case .notRunning(let player):
            "\(player.name) isn't running. Open it and try again."
        case .notAnswering(let player):
            "\(player.name) isn't answering. Try again in a moment, or quit it and reopen it."
        case .failed(let player, _):
            "\(player.name) didn't understand Synesthia. Try again, or quit \(player.name) and reopen it."
        }
    }
}

#endif
