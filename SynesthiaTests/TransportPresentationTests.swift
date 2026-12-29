import AVFoundation
import Foundation
import Testing

@testable import Synesthia

/// Tests for the user-facing vocabulary the menu bar and the canvas chrome
/// share.
///
/// This is the first UI-adjacent behaviour in the suite that can be asserted at
/// all, and the reason it can is that `TransportPresentation` is pure. The
/// assertions worth having are the *agreements* — that every place has the same
/// word for listening, that what the welcome sheet calls ready is available — because
/// those are exactly what independent switches could never guarantee.
@MainActor
struct TransportPresentationTests {

    private func presentation(
        _ kind: AudioSourceKind,
        live: Bool = false,
        heard: Bool = true,
        mic: AVAuthorizationStatus = .authorized
    ) -> TransportPresentation {
        TransportPresentation(
            sourceKind: kind,
            isLive: live,
            hasHeardSystemAudio: heard,
            microphoneStatus: mic,
            visualizerID: VisualizerRegistry.shared.all[0].id)
    }

    // MARK: - Wording

    /// Where nothing says what is playing, the pod says what is going on, for every source and whether it is on or not.
    @Test func thePodAlwaysSaysSomething() {
        func words(
            _ kind: AudioSourceKind, _ live: Bool, _ scope: SystemAudioScope = .everything,
            _ device: String? = nil, blocked: PrivacyPermission? = nil, isHeard: Bool = false,
            missing: String? = nil, awaited: String? = nil
        ) -> String {
            String(
                localized: presentation(kind, live: live).situation(
                    scope: scope, device: device, blocked: blocked, isHeard: isHeard, missingFile: missing,
                    awaitedFile: awaited))
        }
        for kind in AudioSourceKind.allCases {
            for live in [true, false] { #expect(!words(kind, live).isEmpty, "\(kind) live=\(live)") }
        }
        #expect(words(.systemAudio, true) == "Play something on your Mac")
        #expect(words(.systemAudio, true, .players) == "Play something in Music or Spotify")
        // A browser says nowhere what it plays, and nobody need be asked for music that the canvas already moves to
        // (`pod-says-play-something-while-it-plays`).
        #expect(words(.systemAudio, true, isHeard: true) == "Listening to your Mac")
        #expect(words(.systemAudio, true, .players, isHeard: true) == "Listening to Music and Spotify")
        #expect(words(.systemAudio, false, isHeard: true) == "Not listening")
        #expect(words(.audioFile, false) == "No file chosen")
        #expect(words(.audioFile, false, missing: "Song.flac") == "Can't find Song.flac")
        // Somebody has chosen the file, or pressed Play, and whatever is on until it is there says nothing about that.
        for kind in AudioSourceKind.allCases {
            #expect(
                words(kind, true, blocked: .microphone, missing: "Song.flac", awaited: "Song.flac")
                    == "Looking for Song.flac…")
        }
        #expect(words(.inputDevice, true, .everything, "Scarlett 2i2") == "Listening to Scarlett 2i2")
        #expect(words(.inputDevice, false, .everything, "Scarlett 2i2") == "Not listening")
        // The card says what to do then, and two things to do at once would be one too many.
        for live in [true, false] {
            #expect(words(.systemAudio, live, .players, blocked: .systemAudio) == "Can't hear your Mac")
            #expect(words(.inputDevice, live, blocked: .microphone) == "No microphone access")
        }
    }

    /// What the app plays itself is played and paused, and what it only hears is listened to. Whoever sees both words
    /// for one thing has to find out whether they mean the same.
    @Test func everySourceIsEitherPlayedOrListenedTo() {
        #expect(AudioSourceKind.allCases.filter(\.isListenedTo) == [.systemAudio, .inputDevice])
        #expect(
            String(localized: presentation(.systemAudio, live: true).captureMenuTitle) == "Stop Listening")
        #expect(String(localized: presentation(.systemAudio).captureMenuTitle) == "Start Listening")
    }

    @Test func anUnknownVisualizerIDStillNamesSomething() {
        let p = TransportPresentation(
            sourceKind: .demo, isLive: false, hasHeardSystemAudio: true,
            microphoneStatus: .authorized, visualizerID: "retired-in-a-past-version")
        #expect(p.visualizerName == "Visualizer")
    }

    // MARK: - Availability

    @Test func aDeniedMicrophoneIsNotAvailable() {
        #expect(!presentation(.systemAudio, mic: .denied).isAvailable(.inputDevice))
        #expect(!presentation(.systemAudio, mic: .restricted).isAvailable(.inputDevice))
    }

    /// Selecting the source is what raises the system prompt.
    @Test func anUndeterminedMicrophoneIsAvailable() {
        #expect(presentation(.systemAudio, mic: .notDetermined).isAvailable(.inputDevice))
    }

    /// The menus offer every source, whatever permission it lacks. One that can't be heard brings up the card that says
    /// what to do, which a disabled row never could. And nothing else says that the Demo Track is one of them.
    @Test func theMenusOfferEverySource() {
        #expect(Set(AudioSourceKind.menuOrder) == Set(AudioSourceKind.allCases))
        #expect(AudioSourceKind.menuOrder.count == AudioSourceKind.allCases.count)
        #expect(!AudioSourceKind.selectable.contains(.demo))
    }

    /// The assertion the three independent derivations could never make: the
    /// welcome sheet never promises a source that can't be heard. The
    /// reverse is fine, see `footnote(for:)` on what is available but not ready.
    @Test func whatIsReadyIsAlsoAvailable() {
        for heard in [true, false] {
            for mic in [AVAuthorizationStatus.authorized, .denied, .notDetermined] {
                let p = presentation(.demo, heard: heard, mic: mic)
                for kind in AudioSourceKind.selectable where p.footnote(for: kind)?.ready == true {
                    #expect(p.isAvailable(kind), "\(kind) heard=\(heard) mic=\(mic)")
                }
            }
        }
    }

    /// Starting the tap is what asks for its permission, so locking the source
    /// would put the permission out of reach. The row says what it will ask for.
    @Test func aTapThatNeverHeardAnythingStaysSelectable() {
        let p = presentation(.demo, heard: false)
        #expect(p.isAvailable(.systemAudio))
        #expect(p.footnote(for: .systemAudio)?.ready == false)
        #expect(p.footnote(for: .systemAudio)?.text == "Asks for System Audio Recording")
    }

    @Test func everySelectableSourceExplainsItsCost() {
        let p = presentation(.demo)
        for kind in AudioSourceKind.selectable {
            let footnote = p.footnote(for: kind)
            #expect(footnote != nil, "\(kind) has no footnote")
            #expect(!(footnote?.text.isEmpty ?? true), "\(kind) has an empty footnote")
        }
        // The Demo Track needs nothing, so it has nothing to disclose.
        #expect(p.footnote(for: .demo) == nil)
    }
}
