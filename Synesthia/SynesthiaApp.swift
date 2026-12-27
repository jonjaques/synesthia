import AppKit
import SwiftUI

/// App entry point: one window containing `ContentView`, plus the menu-bar
/// commands. The shared `AppState` is injected through the SwiftUI
/// environment so every view (and the menus here) drive the same state.
@main
struct SynesthiaApp: App {
    /// Scene id for the canvas window, so Window ▸ Synesthia can ask for it
    /// by name.
    static let mainWindowID = "canvas"

    @State private var appState = AppState.shared

    init() {
        // Single-window app: disable window tabbing so View ▸ Show Tab Bar /
        // Show All Tabs don't appear in the menu bar.
        NSWindow.allowsAutomaticWindowTabbing = false
        PlayerIntegration.log()
    }

    var body: some Scene {
        // MUST stay the first scene. SwiftUI treats whichever scene is declared
        // first as the app's primary one: it is what launch opens, what a Dock
        // click reopens, and what "open untitled" resolves to. With `Settings`
        // first, an app quit while the canvas window was closed relaunched with
        // *only* the settings window — and clicking the Dock icon opened
        // another settings window rather than the canvas, so there was no way
        // back short of File ▸ New Window. Reproduced on macOS 26.5; see
        // MainWindowGuard below for the second line of defence.
        WindowGroup(id: Self.mainWindowID) {
            ContentView()
                .environment(appState)
        }
        .defaultSize(width: 1100, height: 700)
        // No title bar strip: the visuals run to the very top of the window.
        .windowStyle(.hiddenTitleBar)
        .commands { AppCommands(appState: appState) }

        // Registers the app-menu "Settings…" item and ⌘, automatically. Keep
        // it last: see the note on the WindowGroup above.
        Settings {
            SettingsView()
                .environment(appState)
        }
    }
}
