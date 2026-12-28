import AVFoundation

/// Everything the menu bar and the canvas chrome need to *say* about the
/// current source, derived once.
///
/// This exists because there were two of everything: the menu and the chrome each
/// had a switch over `sourceKind` for the same words, adding a source meant finding
/// both, and nothing failed if you found only one.
///
/// Availability was worse: three independent derivations of "can this source
/// produce audio", one of which read the TCC flags directly, so the welcome sheet
/// could promise a source that didn't run.
///
/// Pure on purpose — no `AppState`, no AppKit, no `UserDefaults` — so every
/// string and every availability rule is assertable. `AppState.transport`
/// builds it.
struct TransportPresentation {
    let sourceKind: AudioSourceKind
    /// Whether audio is flowing into the analyzer right now. Fed from
    /// `AppState.isLive`.
    let isLive: Bool
    /// Whether system audio has ever been heard, which is all there is to know
    /// about its permission (see `SystemAudioTap`).
    let hasHeardSystemAudio: Bool
    let microphoneStatus: AVAuthorizationStatus
    /// The selected visualizer's descriptor id.
    let visualizerID: String

    // MARK: - Visualizer

    /// The selected visualizer's display name, for the pod about the picture.
    ///
    /// The fallback matters: `visualizerID` is restored from `UserDefaults`
    /// and can name a visualizer that no longer exists.
    var visualizerName: String {
        VisualizerRegistry.shared.descriptor(id: visualizerID)?.name ?? "Visualizer"
    }

    // MARK: - Listening

    /// For the menus, in Title Case as macOS has it there. Only for what the app listens to: what it plays itself is
    /// played and paused.
    var captureMenuTitle: LocalizedStringResource { isLive ? "Stop Listening" : "Start Listening" }

    /// What is going on where nothing says what is playing, and what to do about it. The pod says it in
    /// place of a title. While the card for a permission is up, that one says what to do, and this only why.
    func situation(
        scope: SystemAudioScope, device: String?, blocked: PrivacyPermission?
    ) -> LocalizedStringResource {
        switch blocked {
        case .systemAudio: return "Can't hear your Mac"
        case .microphone: return "No microphone access"
        case nil: break
        }
        return switch (sourceKind, isLive) {
        case (.systemAudio, true):
            scope == .players ? "Play something in Music or Spotify" : "Play something on your Mac"
        case (.inputDevice, true): device.map { "Listening to \($0)" } ?? "Listening"
        case (.systemAudio, false), (.inputDevice, false): "Not listening"
        case (.audioFile, _): "No file chosen"
        case (.demo, _): "Paused"
        }
    }

    // MARK: - Availability

    /// Whether a source could produce audio right now, permission-wise. The menus offer
    /// one that can't all the same: choosing it brings up the card that says what to do.
    func isAvailable(_ kind: AudioSourceKind) -> Bool {
        Self.isAvailable(kind, microphoneStatus: microphoneStatus)
    }

    /// The same rule, for a caller that holds the permission state but not a
    /// presentation — `PlaybackPolicy`, deciding whether returning from System
    /// Settings should retry the blocked source. It reads this rather than
    /// restating it, because three independent derivations of "can this source
    /// produce audio" is exactly what this type was made to end.
    static func isAvailable(
        _ kind: AudioSourceKind, microphoneStatus: AVAuthorizationStatus
    ) -> Bool {
        switch kind {
        case .demo, .audioFile:
            true
        case .systemAudio:
            // Starting the tap is what asks for its permission, and macOS doesn't
            // say how that went.
            true
        case .inputDevice:
            // .notDetermined stays available: selecting the source is what
            // triggers the system prompt.
            microphoneStatus != .denied && microphoneStatus != .restricted
        }
    }

    /// The permission line under a welcome-sheet source row: the cost before
    /// it's paid, the green seal after.
    ///
    /// `ready` is not the same question as `isAvailable`, and the difference is
    /// load-bearing for the microphone: an undetermined mic is *available*
    /// (choosing it is what raises the prompt) but not *ready* (nothing has
    /// been granted yet), so the row still has to say what it will ask for. System
    /// audio is the same until something has been heard. The reverse can't be, and
    /// `whatIsReadyIsAlsoAvailable` asserts it.
    func footnote(for kind: AudioSourceKind) -> PermissionFootnote? {
        switch kind {
        case .demo:
            nil
        case .systemAudio:
            hasHeardSystemAudio
                ? PermissionFootnote(
                    text: "Ready, access granted", symbol: "checkmark.seal.fill", ready: true)
                : PermissionFootnote(
                    text: "Asks for \(PrivacyPermission.systemAudio.title)",
                    symbol: "lock.fill", ready: false)
        case .inputDevice:
            switch microphoneStatus {
            case .authorized:
                PermissionFootnote(
                    text: "Ready, access granted", symbol: "checkmark.seal.fill", ready: true)
            case .denied, .restricted:
                PermissionFootnote(
                    text: "Microphone access is turned off in System Settings",
                    symbol: "lock.fill", ready: false)
            default:
                PermissionFootnote(
                    text: "Asks for Microphone access", symbol: "lock.fill", ready: false)
            }
        case .audioFile:
            PermissionFootnote(
                text: "No permission needed, because you choose the file",
                symbol: "checkmark.seal.fill", ready: true)
        }
    }
}

/// The permission line under a welcome-sheet source row: the cost before it's
/// paid, the green seal after.
///
/// Lives here rather than in `WelcomeView` so it sits beside the availability
/// rule it has to agree with — the sheet reading TCC on its own is what let
/// the two disagree in the first place.
struct PermissionFootnote {
    let text: String
    let symbol: String
    let ready: Bool
}
