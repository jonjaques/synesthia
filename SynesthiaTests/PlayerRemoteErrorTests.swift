import Foundation
import Testing

@testable import Synesthia

/// Tests for the meaning of an Apple Event failure.
struct PlayerRemoteErrorTests {
    @Test(
        arguments: [
            (-1743, PlayerRemoteError.notPermitted(.music)),
            (-1744, .needsConsent(.music)),
            (-600, .notRunning(.music)),
            (-609, .notRunning(.music)),
            (-1712, .notAnswering(.music)),
            (-2740, .failed(.music, code: -2740)),
            (nil, .failed(.music, code: nil)),
        ] as [(Int?, PlayerRemoteError)])
    func codesMeanWhatTheyMean(code: Int?, error: PlayerRemoteError) {
        #expect(PlayerRemoteError(code: code, player: .music) == error)
    }

    /// The regression this exists to prevent. A single flag once stood for -1743 and -600
    /// alike, so "Music isn't running" told the user to go turn on a permission they had
    /// already granted.
    @Test func onlyARefusalSendsAnybodyToSystemSettings() {
        for code in [-1743, -1744, -600, -609, -1712, -2740, nil] {
            let error = PlayerRemoteError(code: code, player: .music)
            #expect(error.message.contains("System Settings") == (code == -1743))
        }
    }

    /// A banner that doesn't name the player is useless when two are running.
    @Test func everyMessageNamesThePlayer() {
        for code in [-1743, -1744, -600, -1712, -2740, nil] {
            let error = PlayerRemoteError(code: code, player: .spotify)
            #expect(error.message.contains("Spotify"), "code \(String(describing: code))")
        }
    }
}
