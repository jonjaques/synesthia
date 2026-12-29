import AppKit
import Combine
import SwiftUI

/// The smallest window in which everything over the canvas has room.
let minimumContentSize = CGSize(width: 460, height: 380)

/// The whole content of a window: the canvas from edge to edge, and what floats over it (see `CanvasControls`). That
/// fades when the pointer has been still for 3 seconds and is back with its first movement, like the controls of a
/// video. `CanvasChrome` decides when.
struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var chrome = CanvasChrome()
    @State private var size = CGSize(width: 1100, height: 700)

    private static let assistance: some Publisher<Bool, Never> = ChromeIdle.assistance(by: .shared)
        .receive(on: DispatchQueue.main)

    var body: some View {
        // Over one window only, whichever comes to the front meanwhile.
        let showsWelcome = Binding(
            get: { appState.showsWelcome && appState.welcomeCanvas === chrome },
            set: { if !$0 { appState.completeWelcome() } })

        ZStack {
            // No Metal device (most plausibly a VM) means no canvas — say so
            // rather than crashing. See MetalRenderContext.
            if let context = MetalRenderContext.shared {
                MetalVisualizerView(appState: appState, context: context)
                    .ignoresSafeArea()
            } else {
                MetalUnavailableView()
                    .ignoresSafeArea()
            }
            #if DEBUG
            SongOverlay(songClock: appState.songClock, ear: appState.ear)
            #endif

            CanvasControls(chrome: chrome, size: size)
        }
        .background(Color.black)
        .background(ChromelessWindow(chrome: chrome, showsButtons: chrome.isVisible))
        .frame(minWidth: minimumContentSize.width, minHeight: minimumContentSize.height)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            size = $0
        }
        .navigationTitle(appState.windowTitle)
        .preferredColorScheme(.dark)
        .onContinuousHover { phase in
            // Only fires on actual pointer movement, so a still cursor lets the
            // idle timer run out.
            if case .active = phase {
                chrome.pointer(isInside: true)
            } else {
                chrome.pointer(isInside: false)
            }
        }
        .onAppear {
            appState.canvasIsInFront(chrome)
            appState.onAppear()
            chrome.touch()
        }
        // Closing the window with the gallery open isn't reported as a change.
        .onDisappear { appState.canvasIsGone(chrome) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard note.object as? NSWindow === chrome.window else { return }
            appState.canvasIsInFront(chrome)
            // Whoever comes here with the keyboard moves no pointer.
            chrome.touch()
        }
        .onReceive(Self.assistance) { chrome.isAssisted = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            chrome.noteFullScreen()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            chrome.noteFullScreen()
        }
        // Re-activation is the moment a user comes back from System Settings,
        // so it's when cached permission state is most likely stale.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in
            appState.handleAppActivation()
        }
        // `showsWelcome` hears of the sheet going away by any route the
        // buttons don't own (Escape). Since first launch leaves the canvas
        // silent until the sheet is answered, a dismissal that skipped
        // `completeWelcome` would leave the app running on nothing at all.
        // The buttons call it themselves, and then nothing is left to do.
        .sheet(isPresented: showsWelcome) {
            WelcomeView()
                .environment(appState)
        }
    }
}
