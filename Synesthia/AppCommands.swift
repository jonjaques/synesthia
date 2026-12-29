import SwiftUI

/// The menu bar. It has every button of the pods and what the gallery does with the visualizer that is on, so this is
/// also where somebody finds the keys. The sliders are only in the options.
struct AppCommands: Commands {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            // Present only in builds that link Sparkle (the direct
            // download); the Mac App Store build has no updater.
            CheckForUpdatesCommand()
        }

        CommandGroup(after: .newItem) { OpenFileCommand(appState: appState, openWindow: openCanvas) }

        CommandMenu("Playback") { PlaybackCommands(appState: appState) }

        CommandMenu("Visualizer") { VisualizerCommands(appState: appState, show: show) }

        #if DEBUG
        CommandMenu("Debug") { SongOverlayToggle() }
        #endif

        // A named way back to the canvas when its window has been closed.
        // Every macOS app that can end up windowless offers one; without
        // it the only route is File ▸ New Window, which reads as "make a
        // second one" rather than "show me the app again".
        CommandGroup(after: .windowList) {
            Button("Synesthia") {
                if let window = appState.frontCanvas?.window {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    openCanvas()
                }
            }
            .keyboardShortcut("0", modifiers: .command)
        }

        // Replaces the default "Synesthia Help" item, which would otherwise
        // point at a help book that doesn't exist. App Store apps are
        // expected to offer a support affordance, and this is where the
        // Support URL belongs.
        CommandGroup(replacing: .help) {
            WelcomeCommand(appState: appState, openWindow: openCanvas)
            Divider()
            Button("Synesthia Website") { openExternal("https://synesthia.app") }
            Button("Synesthia Support") { openExternal("https://synesthia.app/support") }
            Button("Privacy Policy") { openExternal("https://synesthia.app/privacy") }
            Divider()
            // Synesthia is open source (MIT). Both the store and direct
            // builds link out to the repository — the source is the same
            // for either, only the build configuration differs.
            Button("Source Code on GitHub") { openExternal("https://github.com/jonjaques/synesthia") }
            Button("Report an Issue") { openExternal("https://github.com/jonjaques/synesthia/issues/new") }
        }
    }

    /// Over the canvas in front, or over a new one if there is none.
    private func show(_ panel: CanvasChrome.Panel) {
        oncePerPress { if !appState.toggle(panel) { openCanvas() } }
    }

    private func openCanvas() { openWindow(id: SynesthiaApp.mainWindowID) }
}

/// Asks for a file. Whatever comes of it is to be seen, the canvas or why there is no sound, so it opens a window if
/// there is none.
struct OpenFileCommand: View {
    let appState: AppState
    let openWindow: () -> Void

    var body: some View {
        Button("Open Audio File…") {
            Task {
                if await appState.openFile() != .canceled, appState.frontCanvas == nil { openWindow() }
            }
        }
        .keyboardShortcut("o")
        .disabled(appState.firstRunDemoPending)
    }
}

/// Opens the welcome sheet again, with a window for it if there is none.
struct WelcomeCommand: View {
    let appState: AppState
    let openWindow: () -> Void

    var body: some View {
        Button("Welcome to Synesthia") { if !appState.showWelcome() { openWindow() } }
    }
}

/// Does what a menu item is for, and not again while somebody rests on its keys. macOS sends those thirty times a second.
/// That would open and close the gallery, play and pause, or send a Player somewhere else each time.
func oncePerPress(_ action: () -> Void) {
    if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
    action()
}

/// The Playback menu. None of its items is there to be chosen if it can't do anything with the Source that is on.
struct PlaybackCommands: View {
    let appState: AppState

    var body: some View {
        // Nothing plays before the welcome sheet of the first launch is answered, and its button says what will.
        Group { items }.disabled(appState.firstRunDemoPending)
    }

    @ViewBuilder private var items: some View {
        // What the app only listens to can't be played or paused. That is what "Stop Listening" is for.
        let plays = appState.showsTransport || !appState.sourceKind.isListenedTo
        Button(appState.isPlaying && plays ? "Pause" : "Play") { oncePerPress(appState.togglePlay) }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(!plays)
        if appState.showsTransport {
            Button("Next Track") { oncePerPress(appState.nextTrack) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
        }
        Button(appState.showsTransport ? "Previous Track" : "Start Over") {
            oncePerPress(appState.previousTrack)
        }
        .keyboardShortcut(.leftArrow, modifiers: .command)
        .disabled(!appState.canStartOver)

        Divider()

        step("Next Drop", .nextDrop, "d", .command)
        step("Next Section", .next, .rightArrow, [.command, .option])
        step("Previous Section", .previous, .leftArrow, [.command, .option])
        step("Skip Forward 5 Seconds", .forward, .rightArrow, [.command, .shift])
        step("Skip Back 5 Seconds", .back, .leftArrow, [.command, .shift])

        Divider()

        SourceMenuItems(appState: appState, hasShortcuts: true)
    }

    /// Nobody tells the menu where in the song the music is. So one of them can still have nowhere to go, as after the
    /// last Section, and beeps then.
    private func step(
        _ title: LocalizedStringKey, _ step: SongTimeline.Step, _ key: KeyEquivalent,
        _ modifiers: EventModifiers
    ) -> some View {
        Button(title) { oncePerPress { if !appState.go(step) { NSSound.beep() } } }
            .keyboardShortcut(key, modifiers: modifiers)
            .disabled(!appState.canGo(step))
    }
}

struct VisualizerCommands: View {
    let appState: AppState
    let show: (CanvasChrome.Panel) -> Void

    var body: some View {
        let registry = VisualizerRegistry.shared
        let current = registry.descriptor(id: appState.visualizerID)
        let panel = appState.frontCanvas?.panel

        // Not "Hide", which is what the Director is told about a visualizer further down.
        Button(panel == .gallery ? "Close Gallery" : "Show Gallery") { show(.gallery) }
            .keyboardShortcut("g")
        DirectorToggle(appState: appState)
            .keyboardShortcut("a", modifiers: [.command, .shift])

        Divider()

        // A toggle each and no picker, because in a picker the items can't have keys.
        ForEach(registry.all) { descriptor in
            Toggle(
                descriptor.name,
                isOn: Binding(
                    get: { appState.visualizerID == descriptor.id },
                    set: { _ in appState.chooseVisualizer(descriptor.id) })
            )
            .keyboardShortcut(registry.shortcut(for: descriptor.id))
        }

        // About the one in the titles, whatever is on the canvas by the time of the click.
        if let current {
            Divider()

            Button(panel == .options ? "Close Options" : "Show Options") { show(.options) }
                .keyboardShortcut("i")
            Picker("Palette", selection: appState.settings.paletteBinding(current)) {
                let picked = appState.settings.tuning(for: current).palette(for: current)
                ForEach(current.palettes(cover: appState.coverColors, picked: picked), id: \.self) { index in
                    Text(Palettes.names[index]).tag(index)
                }
            }
            Button("Reset \(current.name)") { appState.settings.reset(current) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(appState.settings.isDefault(current))
            Toggle(
                "\(current.name) Is a Favorite",
                isOn: Binding(
                    get: { appState.director.favorites.contains(current.id) },
                    set: { appState.director.setFavorite(current.id, $0) }))
            Toggle(
                "Hide \(current.name)",
                isOn: Binding(
                    get: { appState.director.hidden.contains(current.id) },
                    set: { appState.director.setHidden(current.id, $0) }))
        }
    }
}
