import AppKit
import Combine
import Observation

/// When what is over the canvas goes away by itself. It is told everything, the time as well, and only decides.
nonisolated struct ChromeIdle: Sendable {
    /// How long everything stays, in seconds. The tests are in more of a hurry.
    struct Patience: Sendable {
        /// The pods, after the last movement of the pointer.
        var fades = 3.0
        /// The pods, after the last key, for whoever goes through them with Tab and stops to read. It can't be for good:
        /// with macOS's keyboard navigation the focus is in them from the moment the window opens.
        var fadesFromKeys = 10.0
        /// The gallery, after the last movement, click, scroll or key. It covers half of the canvas and holds the
        /// Director back, so one that somebody has forgotten would be there all evening.
        var closes = 60.0
    }

    var patience = Patience()
    var lastTouch: Double
    /// The pointer rests on one of the pods. That doesn't hold the gallery: after every click on a picture the pointer
    /// is on it, and most people leave it there.
    var isHeld = false
    /// The keys go to something in the pods.
    var hasFocus = false
    var panel: CanvasChrome.Panel?
    /// Somebody gets around without the pointer, whose movement is what would bring anything back.
    var isAssisted = false

    enum End: Equatable, Sendable {
        case never
        /// The pods, at this time.
        case fades(at: Double)
        /// The gallery, at this time.
        case closes(at: Double)
    }

    var end: End {
        guard !isAssisted else { return .never }
        return switch panel {
        case nil where isHeld: .never
        case nil: .fades(at: lastTouch + (hasFocus ? patience.fadesFromKeys : patience.fades))
        case .gallery: .closes(at: lastTouch + patience.closes)
        case .options: .never
        }
    }

    /// Who that is, as far as macOS says. VoiceOver and Switch Control go from one thing in the window to the next, so
    /// what has faded isn't there for them. Voice Control would be another, but no app is told that it is on, and the menu
    /// bar has everything for it.
    static func isAssisted(voiceOver: Bool, switchControl: Bool) -> Bool { voiceOver || switchControl }

    /// The same, now and whenever one of the two is turned on or off. Tests bring a `workspace` of their own.
    static func assistance(by workspace: NSWorkspace) -> some Publisher<Bool, Never> {
        workspace.publisher(for: \.isVoiceOverEnabled)
            .combineLatest(workspace.publisher(for: \.isSwitchControlEnabled))
            .map { isAssisted(voiceOver: $0, switchControl: $1) }
    }
}

/// What is over the canvas of one window: whether the pods are there, and whether the gallery or the options are open.
/// `AppState` knows all of them, so the menu bar and Settings can open the gallery of the window in front.
@Observable
final class CanvasChrome {
    nonisolated enum Panel: Sendable {
        case gallery, options
    }

    /// What the pointer can rest on.
    enum Place: Hashable {
        case sound, picture, offer, gallery
    }

    /// Whether the pods are there or have faded.
    private(set) var isVisible = true
    /// Only one of them can be open.
    var panel: Panel? {
        didSet { if panel != oldValue { touch() } }
    }
    private(set) var isFullScreen = false
    /// Whether VoiceOver or Switch Control is on. Whoever turns one on once the pods have faded would find nothing to go
    /// to, and has no reason to move the pointer.
    @ObservationIgnored var isAssisted = CanvasChrome.isAssistedNow {
        didSet { if isAssisted != oldValue { touch() } }
    }
    static var isAssistedNow: Bool {
        ChromeIdle.isAssisted(
            voiceOver: NSWorkspace.shared.isVoiceOverEnabled,
            switchControl: NSWorkspace.shared.isSwitchControlEnabled)
    }

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var patience: ChromeIdle.Patience
    /// Whether the keys go to something in the pods. With macOS's keyboard navigation that can be any of their buttons.
    @ObservationIgnored var hasFocus = false {
        didSet { if hasFocus != oldValue { touch() } }
    }
    @ObservationIgnored private var held: Set<Place> = []
    @ObservationIgnored private var isPointerInside = false
    @ObservationIgnored private var lastTouch = 0.0
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(patience: ChromeIdle.Patience = .init()) { self.patience = patience }

    /// How things are at the moment.
    var idle: ChromeIdle {
        ChromeIdle(
            patience: patience, lastTouch: lastTouch, isHeld: !held.isEmpty, hasFocus: hasFocus, panel: panel,
            isAssisted: isAssisted)
    }

    func toggle(_ panel: Panel) { self.panel = self.panel == panel ? nil : panel }

    /// Somebody has moved the pointer or pressed a key.
    func touch() {
        lastTouch = CACurrentMediaTime()
        isVisible = true
        wait()
    }

    func pointer(isInside: Bool) {
        isPointerInside = isInside
        if isInside { touch() }
    }

    func pointer(isOn place: Place, _ isOn: Bool) {
        if isOn { held.insert(place) } else { held.remove(place) }
        touch()
    }

    private func wait() {
        waiting?.cancel()
        waiting = Task { [weak self] in
            guard let end = self?.idle.end else { return }
            switch end {
            case .never: break
            case .fades(let time), .closes(let time):
                try? await Task.sleep(for: .seconds(max(time - CACurrentMediaTime(), 0)))
                guard !Task.isCancelled, let self else { return }
                if case .closes = end { panel = nil } else { fade() }
            }
        }
    }

    private func fade() {
        isVisible = false
        // An arrow in the middle of the picture is the last thing that would be left. It comes back with the first
        // movement, and everything else with it.
        if isPointerInside, NSApp.isActive, window?.isKeyWindow == true {
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }

    /// The window is closed. SwiftUI can keep what was in it, and a timeline that is there goes on drawing. Whoever opens
    /// the window again finds the pods, because `ContentView` touches it.
    func close() {
        panel = nil
        waiting?.cancel()
        isVisible = false
    }

    // MARK: - Full screen

    func toggleFullScreen() { window?.toggleFullScreen(nil) }

    func noteFullScreen() { noteFullScreen(window?.styleMask.contains(.fullScreen) ?? false) }

    /// The pods are somewhere else in the window now, and nobody reports that the pointer isn't on them any more until it
    /// moves. They would be over the picture for as long as somebody leans back.
    func noteFullScreen(_ isOn: Bool) {
        guard isOn != isFullScreen else { return }
        isFullScreen = isOn
        held = []
        touch()
    }
}
