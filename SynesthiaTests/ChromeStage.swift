import AppKit
import SwiftUI
import Testing

@testable import Synesthia

/// What floats over the canvas, in a window that nobody sees and without the canvas. Keys and clicks go to it as they come
/// from macOS, and it is read as VoiceOver reads it. That takes no permission, because the app only looks at itself.
///
/// The window has no title bar. macOS pulls one that has back onto the screen, wherever it is meant to be, and there the
/// real mouse gets at it.
final class ChromeStage {
    let app: AppState
    let chrome: CanvasChrome
    private let window: Window
    private var isPointerInside = false

    /// The app of these tests is hardly ever the one in front, and only a key window hands a click on to a button.
    private final class Window: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// Nothing fades by itself. In the app the pods do after three seconds, and on a busy Mac that can be before a test
    /// has read them.
    private static let lasting = ChromeIdle.Patience(fades: 3_600, fadesFromKeys: 3_600, closes: 3_600)

    /// With `takesKeys` the timeline has the focus from the start, as it would with macOS's keyboard navigation.
    convenience init(
        _ app: AppState, size: CGSize = CGSize(width: 900, height: 600),
        patience: ChromeIdle.Patience = lasting,
        takesKeys: Bool = false
    ) {
        self.init(app, size: size, patience: patience) {
            CanvasControls(chrome: $0, size: size)
                .environment(\.timelineFocus, takesKeys ? .automatic : .activate)
        }
    }

    convenience init(
        _ app: AppState, size: CGSize = CGSize(width: 400, height: 700), showing view: some View
    ) {
        self.init(app, size: size) { _ in view }
    }

    /// The gallery with visualizers that somebody has made up, on what is on the canvas.
    convenience init(_ app: AppState, size: CGSize, gallery descriptors: [VisualizerDescriptor]) {
        self.init(app, size: size) {
            $0.panel = .gallery
            return GalleryView(
                chrome: $0, window: size, descriptors: descriptors, favorites: app.director.favorites,
                current: app.visualizerID)
        }
    }

    private init(
        _ app: AppState, size: CGSize, patience: ChromeIdle.Patience = lasting,
        content: (CanvasChrome) -> some View
    ) {
        (self.app, chrome) = (app, CanvasChrome(patience: patience))
        window = Window(
            contentRect: CGRect(origin: CGPoint(x: -9_000, y: -9_000), size: size), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: content(chrome).environment(app).preferredColorScheme(.dark)
                // While the display is asleep nothing gets on with an animation, and the pictures never scroll.
                .environment(\._accessibilityReduceMotion, true))
        window.orderFrontRegardless()
        app.canvasIsInFront(chrome)
    }

    isolated deinit {
        app.canvasIsGone(chrome)
        // macOS keeps something of a closed window, and the timeline of a song went on drawing itself in every one of
        // them. A Mac without a real GPU had hardly any time left for the other tests.
        window.contentView = nil
        window.close()
    }

    /// Whether anything in the window gets the keys.
    var hasFocus: Bool { window.firstResponder !== window }

    // MARK: - Keys

    enum Key {
        static let (left, right, down, up) = ("\u{F702}", "\u{F703}", "\u{F701}", "\u{F700}")
        static let (enter, escape, tab) = ("\r", "\u{1B}", "\t")
    }

    private static let codes: [String: UInt16] = [
        Key.left: 123, Key.right: 124, Key.down: 125, Key.up: 126, Key.enter: 36, Key.escape: 53, "f": 3,
        "h": 4, Key.tab: 48,
    ]

    /// With `repeats` it is held down for so long that macOS sends it so many times more.
    func press(_ key: String, _ modifier: NSEvent.ModifierFlags = [], repeats: Int = 0) async throws {
        // macOS says of an arrow that these two are down.
        let flags =
            Self.codes[key].map { $0 > 100 } == true ? modifier.union([.function, .numericPad]) : modifier
        for index in 0...repeats + 1 {
            let event = try #require(
                NSEvent.keyEvent(
                    with: index > repeats ? .keyUp : .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil,
                    characters: key, charactersIgnoringModifiers: key,
                    isARepeat: index > 0 && index <= repeats,
                    keyCode: Self.codes[key.lowercased()] ?? 0))
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(20))
    }

    // MARK: - The pointer

    /// The pointer goes to a point of the window, counted from its bottom left. It takes two events, because SwiftUI
    /// says nothing about the first place it hears of. And it comes into the window only once: a second time, SwiftUI
    /// would no longer notice that it leaves something.
    ///
    /// While the screen is locked, SwiftUI says nothing about any pointer, and a test can't find out anything. It is called
    /// off then, which the log says. Keys and clicks arrive all the same.
    func move(to point: CGPoint) async throws {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true {
            try Test.cancel("The screen is locked, so nobody hears about the pointer.")
        }
        if !isPointerInside { try cross(.mouseEntered, at: point) }
        isPointerInside = true
        for x in [point.x - 1, point.x] {
            window.contentView?.mouseMoved(
                with: try mouse(.mouseMoved, at: CGPoint(x: x, y: point.y), clicks: 0))
        }
        try await Task.sleep(for: .milliseconds(20))
    }

    /// And out of it.
    func leave() async throws {
        try cross(.mouseExited, at: CGPoint(x: -20, y: -20))
        isPointerInside = false
        try await Task.sleep(for: .milliseconds(20))
    }

    private func cross(_ type: NSEvent.EventType, at point: CGPoint) throws {
        let view = try #require(window.contentView)
        // SwiftUI only listens to an event that is about its own area, and that goes by this number.
        let area = try #require(view.trackingAreas.first { $0.owner === view })
        let event = try #require(
            NSEvent.enterExitEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0,
                trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil))
        if type == .mouseEntered { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0))
    }

    /// A click at a point of the window, counted from its bottom left. The button stays down for a moment, as under a
    /// finger, because a gesture takes less for something else.
    func click(at point: CGPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouse(type, at: point))
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    /// Somebody scrolls the pictures of the gallery with two fingers, by so many points.
    func scroll(by distance: CGFloat) throws {
        func find(_ view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(find).first
        }
        let pictures = try #require(window.contentView.flatMap(find))
        let place = pictures.contentView.bounds.origin
        pictures.contentView.scroll(to: CGPoint(x: place.x, y: place.y + distance))
        pictures.reflectScrolledClipView(pictures.contentView)
    }

    // MARK: - VoiceOver

    struct Element {
        let label: String
        /// What VoiceOver says after that. For a text it is all there is.
        let value: String
        /// What pressing it does, which VoiceOver says last.
        let hint: String
        let role: NSAccessibility.Role?
        let actions: [NSAccessibilityCustomAction]
        let isSelected: Bool
        /// Whether it can be pressed.
        let isEnabled: Bool
        /// In the window, counted from its bottom left.
        let frame: CGRect
        fileprivate let node: AnyObject

        func press() throws { try #require(node.accessibilityPerformPress?() == true) }
        func step(up: Bool) throws {
            let isDone = up ? node.accessibilityPerformIncrement?() : node.accessibilityPerformDecrement?()
            try #require(isDone == true)
        }
        func act(_ name: String) throws {
            let action = try #require(actions.first { $0.name == name })
            try #require(action.handler?() == true)
        }
    }

    /// The pictures in the gallery. They come in one after another, so this waits until so many are there, or all of
    /// them. In a window as small as 480 points not all of them are, because those that are scrolled away don't exist.
    func pictures(atLeast count: Int = VisualizerRegistry.shared.all.count) async throws -> [Element] {
        let names = Set(VisualizerRegistry.shared.all.map(\.name))
        var pictures: [Element] = []
        for _ in 0..<50 where pictures.count < count {
            pictures = try await elements().filter { $0.role == .button && names.contains($0.label) }
        }
        try #require(pictures.count >= count)
        return pictures
    }

    /// How many tests are reading. SwiftUI makes no elements until somebody asks for them like this, which VoiceOver does.
    /// It is one switch for the whole app, so a test that is done mustn't turn it off under another.
    private static var readers = 0 {
        didSet {
            guard (readers > 0) != (oldValue > 0) else { return }
            // The method is deprecated in Swift, and there is no other for this attribute.
            NSApp.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: (readers > 0) as NSNumber,
                with: "AXEnhancedUserInterface")
        }
    }

    /// Everything that VoiceOver could stop at, from the first to the last.
    func elements() async throws -> [Element] {
        Self.readers += 1
        defer { Self.readers -= 1 }
        // Until nothing comes or moves any more, however long this Mac takes for that. The window itself is there first,
        // and has no name.
        var found: [Element] = []
        for _ in 0..<50 {
            let before = found
            try await Task.sleep(for: .milliseconds(100))
            found = everything()
            if found.contains(where: { !$0.label.isEmpty }), found.map(\.label) == before.map(\.label),
                found.map(\.frame) == before.map(\.frame)
            {
                break
            }
        }
        return found
    }

    private func everything() -> [Element] {
        var found: [Element] = []
        func walk(_ node: AnyObject, depth: Int) {
            // AppKit makes the scroll bars, and nobody else gives their parts names.
            guard depth < 60, (node.accessibilityRole?() ?? nil) != .scrollBar else { return }
            if node.isAccessibilityElement?() == true { found.append(Self.element(node, in: window)) }
            for child in (node.accessibilityChildren?() ?? nil) ?? [] {
                walk(child as AnyObject, depth: depth + 1)
            }
        }
        if let view = window.contentView { walk(view, depth: 0) }
        return found
    }

    private static func element(_ node: AnyObject, in window: NSWindow) -> Element {
        // A control's name can be its label, its title, or another element that has it.
        let title = (node.accessibilityTitleUIElement?() ?? nil).map { $0 as AnyObject }
        let names = [
            ask(node, #selector(NSAccessibilityProtocol.accessibilityLabel)),
            ask(node, #selector(NSAccessibilityProtocol.accessibilityTitle)),
            title.map { ask($0, #selector(NSAccessibilityProtocol.accessibilityValue)) } ?? "",
        ]
        let values = [
            ask(node, #selector(NSAccessibilityProtocol.accessibilityValueDescription)),
            ask(node, #selector(NSAccessibilityProtocol.accessibilityValue)),
        ]
        return Element(
            label: names.first { !$0.isEmpty } ?? "", value: values.first { !$0.isEmpty } ?? "",
            hint: ask(node, #selector(NSAccessibilityProtocol.accessibilityHelp)),
            role: node.accessibilityRole?() ?? nil,
            actions: (node.accessibilityCustomActions?() ?? nil) ?? [],
            isSelected: node.isAccessibilitySelected?() ?? false,
            isEnabled: node.isAccessibilityEnabled?() ?? true,
            frame: node.accessibilityFrame.map { window.convertFromScreen($0()) } ?? .null, node: node)
    }

    /// Most of them aren't `NSAccessibilityProtocol`, but have all of its methods. Some answer with an attributed string
    /// or a number where Swift is promised a string. That is an exception that AppKit swallows, and the test would stand
    /// still for good. So whatever comes back is looked at first.
    private static func ask(_ node: AnyObject, _ method: Selector) -> String {
        guard node.responds?(to: method) == true else { return "" }
        return switch node.perform?(method)?.takeUnretainedValue() {
        case let text as String: text
        case let text as NSAttributedString: text.string
        case let number as NSNumber: number.stringValue
        default: ""
        }
    }
}
