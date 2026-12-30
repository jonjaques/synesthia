import AppKit
import SwiftUI

/// Strips the host window down to a pane of glass: the visuals run edge to edge
/// with no title bar strip at all, leaving only the traffic lights floating on
/// top. Those go and come with the rest of what is over the canvas. The window
/// title still names the track in Window ▸ / Mission Control.
struct ChromelessWindow: NSViewRepresentable {
    let chrome: CanvasChrome
    let showsButtons: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The view isn't in a window yet at make time.
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            adopt(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        adopt(window)
    }

    private func adopt(_ window: NSWindow) {
        Self.configure(window)
        chrome.window = window
        // The view that all three of them are in. In full screen macOS shows them by itself, with the menu bar.
        guard let buttons = window.standardWindowButton(.closeButton)?.superview else { return }
        let alpha: CGFloat = showsButtons || window.styleMask.contains(.fullScreen) ? 1 : 0
        guard buttons.alphaValue != alpha else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.35
            buttons.animator().alphaValue = alpha
        }
    }

    private static func configure(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        // Hiding the title text is what removes the opaque strip; the traffic
        // lights stay, floating over the canvas.
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // The title bar is gone, so dragging has to work from the canvas.
        window.isMovableByWindowBackground = true
        window.backgroundColor = .black
        // Below this the bottom chrome can't lay out without clipping.
        window.contentMinSize = minimumContentSize
    }
}
