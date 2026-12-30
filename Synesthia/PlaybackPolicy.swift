import AVFoundation

/// The decisions `AppState` makes, without the effects it makes them for.
///
/// Everything here is a function of the values passed in — no `UserDefaults`,
/// no TCC query, no AppKit, no engine. `AppState` builds one, asks it, and
/// performs the answer. That split is the whole point: the retry rule, the
/// first-run sequence and the permission gating are the parts that break, and
/// before this they could only be exercised by running the app and revoking a
/// permission by hand. `AppState` was a `private init` singleton, so no test
/// could build a second one to try any of it, and none did.
///
/// The result types are enums rather than closures for one reason: `==` works
/// on them, so a test can say what the answer should be instead of watching
/// for a side effect.
struct PlaybackPolicy {
    let sourceKind: AudioSourceKind
    /// Audio is flowing into the analyzer right now (see CONTEXT.md, "Live").
    let isLive: Bool
    let microphoneStatus: AVAuthorizationStatus
    /// The permission the active source is stuck behind, if it is stuck. Both
    /// an input here and an output of applying the answer — `AppState` owns
    /// it, this only reads it.
    let blockedPermission: PrivacyPermission?
    /// Whether a file has been chosen (or restored from its bookmark).
    let hasFile: Bool
    /// The welcome sheet is up, so nothing may start on its own.
    let showsWelcome: Bool
    /// First run, and the user hasn't chosen a source yet, so the button of the
    /// welcome sheet still means "just show me something".
    let firstRunDemoPending: Bool

    // MARK: - Starting failed

    /// What a failed start earns the user.
    enum StartFailure: Equatable {
        /// A missing permission isn't transient: the explainer card, not a
        /// banner that clears itself.
        case blocked(PrivacyPermission)
        /// Core Audio refused to set up a tap. One more try before anybody is
        /// told.
        case retryQuietly
        case banner(String)
        /// One that doesn't clear itself, because nobody was there to read it.
        case lastingBanner(String)
    }

    /// Reads a start failure. The outcomes are genuinely different — a
    /// card that stays until the permission is granted, a silent second
    /// attempt, and a banner that clears itself — and picking the wrong one is
    /// the difference between "Synesthia is broken" and "here is the switch to
    /// flip".
    func startFailure(for error: Error, isRetry: Bool) -> StartFailure {
        // A denial is a denial whichever source asked for it.
        if case AudioSourceError.microphoneDenied = error { return .blocked(.microphone) }
        // Trying again would bring the prompt back up at once.
        if case AudioSourceError.promptUnanswered = error {
            return .lastingBanner(error.localizedDescription)
        }
        guard sourceKind == .systemAudio else { return .banner(error.localizedDescription) }
        // Never the permission: without it a tap starts all the same and hears
        // nothing.
        if !isRetry { return .retryQuietly }
        return .banner("Couldn't start listening to system audio: \(error.localizedDescription)")
    }

    // MARK: - Files

    /// Why a file can't be played, and what to do about it. What the system says about one it can't read is a code.
    static func words(for error: any Error, about file: String) -> String {
        guard let error = error as? AudioSourceError else {
            return "Synesthia can't play “\(file)”. Choose another file (⌘O)."
        }
        return "Couldn't play “\(file)”: \(error.localizedDescription)"
    }

    /// For one that isn't where it was. It can be on a drive that isn't plugged in, and is found again when that is.
    static func words(forMissing file: String) -> String {
        "“\(file)” isn't where it was. Connect the drive it is on, or choose a file again (⌘O)."
    }

    /// The same words for the welcome sheet, in the row that asks for a file. There the row is what to press, and at the
    /// first launch ⌘O does nothing until the sheet is answered.
    static func inTheSheet(_ words: String) -> String { words.replacing(" (⌘O)", with: "") }

    // MARK: - Coming back to the foreground

    enum ActivationAction: Equatable {
        case retryCapture
        /// The tap runs without the permission and hears nothing, and goes on like
        /// that when the permission comes.
        case renewTap
        case doNothing
    }

    /// The app came back to the foreground, which is the moment a user returns
    /// from System Settings. Retry only when the permission that was in the
    /// way is the one that just arrived: a granted microphone must not make a
    /// system-audio source try again, and a source that is already live has
    /// nothing to retry.
    func activationAction() -> ActivationAction {
        guard let blocked = blockedPermission, sourceKind.requiredPermission == blocked,
            TransportPresentation.isAvailable(sourceKind, microphoneStatus: microphoneStatus)
        else { return .doNothing }
        guard isLive else { return .retryCapture }
        return blocked == .systemAudio ? .renewTap : .doNothing
    }

    // MARK: - Launch

    enum StartupAction: Equatable {
        case start
        /// See whether the file from last time is still there, and leave playing it to the user.
        case findFile
        case waitForWelcome
        case doNothing
    }

    /// What launching should set going.
    ///
    /// `waitForWelcome` is the App Review-critical one: nothing plays on a
    /// fresh install until the sheet is answered, because starting a source
    /// underneath it would raise a system permission prompt before its pitch
    /// has been read — which is the whole reason the sheet exists.
    ///
    /// Of the rest, the demo needs no permission at all, and system audio is what
    /// the user chose to listen to last time. It has its grant already, or hears
    /// nothing and earns the explainer card, or, once per Mac, asks for it.
    /// A microphone that starts listening the moment the app opens, and a file
    /// that starts playing, both wait to be asked.
    ///
    /// A launch is once in the life of the app. `AppState.launch` sees to that, or
    /// every window would start again what somebody has stopped.
    func startupAction() -> StartupAction {
        if showsWelcome { return .waitForWelcome }
        switch sourceKind {
        case .demo, .systemAudio: return .start
        case .audioFile: return hasFile ? .findFile : .doNothing
        case .inputDevice: return .doNothing
        }
    }

    // MARK: - Switching source

    enum BringUpAction: Equatable {
        case start
        case loadAndPlayFile
        case doNothing
    }

    /// What the newly selected source needs before it can make a sound.
    func bringUpAction() -> BringUpAction {
        switch sourceKind {
        // Somebody has just chosen a microphone, so this is the moment for macOS
        // to ask about it.
        case .demo, .systemAudio, .inputDevice: .start
        // Without a file there is nothing to play. The menus ask for one before
        // they switch.
        case .audioFile: hasFile ? .loadAndPlayFile : .doNothing
        }
    }

    // MARK: - First run

    enum WelcomeResolution: Equatable {
        case startDemo
        case switchSource(AudioSourceKind)
        /// The chosen source is already the selected one but nothing is
        /// playing — first run never started it — so it has to be brought up
        /// by hand or the sheet dismisses onto a dead canvas.
        case bringUpCurrent
        case doNothing
    }

    /// How the welcome sheet ends: `chose` is the source row the user clicked,
    /// or nil for the button below them.
    ///
    /// That button without a choice is the App Review path — it grants nothing
    /// and must still show the app working — and the demo is the answer to it.
    /// `docs/app-store-metadata.md` describes that path and depends on this
    /// staying true. The ordering matters just as much: an explicit choice
    /// retires the pending demo, so `AppState.answerWelcome` calls
    /// `selectSource` *before* `completeWelcome`, and the reverse order would
    /// start the demo and immediately tear it down to switch sources.
    func welcomeResolution(chose kind: AudioSourceKind?) -> WelcomeResolution {
        guard let kind else {
            return firstRunDemoPending ? .startDemo : .doNothing
        }
        if kind != sourceKind { return .switchSource(kind) }
        return isLive ? .doNothing : .bringUpCurrent
    }
}
