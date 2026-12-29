import AppKit
import SwiftUI
import Testing

@testable import Synesthia

/// The menu bar as macOS shows it: nothing in it can be chosen that does nothing. In the review of 2.0 these are
/// `timeline-menu-items-can-only-beep-with-system-audio`, `timeline-commands-that-never-work`,
/// `menu-items-with-nothing-to-do` and `first-run-choice-from-the-menu-bar`.
struct PlaybackMenuTests {
    private static let steps: [(String, SongTimeline.Step)] = [
        ("Next Drop", .nextDrop), ("Next Section", .next), ("Previous Section", .previous),
        ("Skip Forward 5 Seconds", .forward), ("Skip Back 5 Seconds", .back),
    ]
    private static let skips: Set = ["Skip Forward 5 Seconds", "Skip Back 5 Seconds"]
    private static let sections: Set = ["Next Section", "Previous Section"]

    /// The titles of the items that can be chosen, and of those that can't.
    private func items(_ view: some View) -> (on: Set<String>, off: Set<String>) {
        let menu = NSHostingMenu(rootView: view)
        menu.update()
        let items = menu.items.filter { !$0.isSeparatorItem && !$0.title.isEmpty }
        return (
            Set(items.filter(\.isEnabled).map(\.title)), Set(items.filter { !$0.isEnabled }.map(\.title))
        )
    }

    /// Without the Sources, which can always be chosen, and what belongs to them.
    private func playback(_ app: AppState) -> Set<String> {
        let own = Set(Self.steps.map(\.0) + ["Play", "Pause", "Start Over", "Previous Track", "Next Track"])
        let (on, off) = items(PlaybackCommands(appState: app))
        #expect(on.union(off).isSuperset(of: Self.steps.map(\.0)))
        return on.intersection(own)
    }

    /// What somebody presses for the items of a menu and of those in it, as in "⇧⌘A".
    private func keys(_ menu: NSMenu) -> [(title: String, keys: String)] {
        menu.update()
        let modifiers: [(NSEvent.ModifierFlags, String)] = [
            (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"), (.function, "fn "),
        ]
        let names = ["\u{F702}": "←", "\u{F703}": "→", " ": "Space"]
        return menu.items.flatMap { item in
            let inside = item.submenu.map(keys) ?? []
            let key = item.keyEquivalent
            guard !key.isEmpty else { return inside }
            var held = item.keyEquivalentModifierMask
            // One in upper case is another way to say Shift.
            if key != key.lowercased() { held.insert(.shift) }
            let presses = modifiers.filter { held.contains($0.0) }.map(\.1).joined()
            return [(item.title, presses + (names[key] ?? key.uppercased()))] + inside
        }
    }

    /// The keys of both menus. None of them may be anywhere else in the menu bar, because only one of the two items would
    /// ever hear of it. The rest of it, with Open Audio File… and what macOS puts there, is that of the app around the tests.
    private func allKeys(
        _ app: AppState, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [String: String] {
        func others() -> [(title: String, keys: String)] {
            let menus = NSApp.mainMenu?.items.filter { !["Playback", "Visualizer"].contains($0.title) } ?? []
            return menus.compactMap(\.submenu).flatMap(keys)
        }
        await eventually { others().contains { $0.title == "Open Audio File…" } }
        let own =
            keys(NSHostingMenu(rootView: PlaybackCommands(appState: app)))
            + keys(NSHostingMenu(rootView: VisualizerCommands(appState: app) { _ in }))
        let all = Dictionary(grouping: own + others(), by: \.keys)
        for (_, keys) in own {
            let titles = all[keys, default: []].map(\.title)
            #expect(titles.count == 1, "\(keys) is \(titles)", sourceLocation: sourceLocation)
        }
        return Dictionary(own.map { ($0.title, $0.keys) }, uniquingKeysWith: { $1 })
    }

    /// The timeline and the switch in the gallery take keys only with macOS's keyboard navigation. Everybody else has these.
    @Test func everythingHasAKeyOfItsOwn() async throws {
        let app = AppStage(OwnStore()).app
        try #require(app.source(for: .demo) as? FileSource).load(url: #require(DemoTrack.url))
        var expected = [
            "Play": "Space", "Start Over": "⌘←", "Next Drop": "⌘D", "Next Section": "⌥⌘→",
            "Previous Section": "⌥⌘←", "Skip Forward 5 Seconds": "⇧⌘→", "Skip Back 5 Seconds": "⇧⌘←",
            "Show Gallery": "⌘G", "Change with the Music": "⇧⌘A", "Show Options": "⌘I",
            "Reset \(NebulaVisualizer.descriptor.name)": "⇧⌘R",
        ]
        for (index, descriptor) in VisualizerRegistry.shared.all.prefix(9).enumerated() {
            expected[descriptor.name] = "⌘\(index + 1)"
        }
        #expect(await allKeys(app) == expected)
        for kind in [AudioSourceKind.systemAudio, .inputDevice] {
            #expect(await allKeys(AppStage(OwnStore(kind)).app)["Start Listening"] == "⌘L")
        }
    }

    /// Every step that can be chosen goes somewhere from one place in the song at least, and every other one from none.
    private func expectSteps(
        _ app: AppState, _ source: FileSource, sourceLocation: SourceLocation
    ) async throws {
        let on = playback(app)
        let length = source.length ?? 0
        var goes: Set<String> = []
        for place in stride(from: 0.0, to: length, by: length / 7) {
            try await source.jump(to: place)
            for (title, step) in Self.steps where app.place(step) != nil { goes.insert(title) }
        }
        #expect(goes == on.intersection(Self.steps.map(\.0)), sourceLocation: sourceLocation)
    }

    @Test func theDemoTrackHasAllOfThem() async throws {
        let stage = AppStage(OwnStore())
        let demo = try #require(stage.app.source(for: .demo) as? FileSource)
        // Until it has been opened nobody knows where to go in it.
        #expect(playback(stage.app) == ["Play", "Start Over"])
        try demo.load(url: #require(DemoTrack.url))
        #expect(playback(stage.app) == Set(Self.steps.map(\.0) + ["Play", "Start Over"]))
        try await expectSteps(stage.app, demo, sourceLocation: #_sourceLocation)
        stage.app.togglePlay()
        await eventually { stage.isOn(.demo) }
        #expect(playback(stage.app).contains("Pause"))
    }

    enum File: CaseIterable { case none, notOpenedYet, withoutAMap, withoutADrop, withADrop }

    @Test(arguments: File.allCases)
    func aFileHasThoseThatItHasPlacesFor(file: File) async throws {
        let store = OwnStore(.audioFile)
        let map: SongMap? =
            switch file {
            case .withADrop: OwnStore.map(drops: [20])
            case .withoutADrop: OwnStore.map(drops: [])
            default: nil
            }
        if file != .none { LastFile(defaults: store.defaults).keep(try store.file(map: map)) }
        let stage = AppStage(store)
        let app = stage.app
        let source = try #require(app.source(for: .audioFile) as? FileSource)
        guard file != .none else {
            // Play asks for one.
            #expect(playback(app) == ["Play"])
            return
        }
        #expect(playback(app) == ["Play", "Start Over"])
        guard file != .notOpenedYet else {
            // It starts over although nothing has been opened since the launch.
            app.previousTrack()
            await eventually { stage.isOn(.audioFile) }
            #expect(app.statusMessage == nil)
            return
        }
        app.togglePlay()
        await eventually { stage.isOn(.audioFile) }
        let expected: Set<String> =
            switch file {
            case .withADrop: Set(Self.steps.map(\.0))
            case .withoutADrop: Self.skips.union(Self.sections)
            default: Self.skips
            }
        #expect(playback(app) == expected.union(["Pause", "Start Over"]))
        try await expectSteps(app, source, sourceLocation: #_sourceLocation)

        // A DJ set has no timeline, and nobody has to hear all of it to get to its end.
        guard file == .withoutAMap else { return }
        try await source.jump(to: 12)
        #expect(app.go(.forward))
        await eventually { abs(source.position(at: 0) - 17) < 0.01 }
        #expect(app.go(.back) && !app.go(.next) && !app.go(.nextDrop))
        await eventually { abs(source.position(at: 0) - 12) < 0.01 }
    }

    /// What is only listened to can't be played, started over or sent anywhere, unless a connected Player can.
    @Test(arguments: [AudioSourceKind.systemAudio, .inputDevice], [false, true])
    func whatIsOnlyHeardHasNone(kind: AudioSourceKind, isLive: Bool) async {
        let stage = AppStage(OwnStore(kind))
        if isLive {
            stage.app.toggleSource()
            await eventually { stage.isOn(kind) }
        }
        #expect(playback(stage.app).isEmpty)
        let (on, _) = items(PlaybackCommands(appState: stage.app))
        #expect(on.contains(isLive ? "Stop Listening" : "Start Listening"))
        for (_, step) in Self.steps { #expect(stage.app.place(step) == nil) }
    }

    /// The same rule for the builds that these tests don't run in. Only an app that remembers songs knows where in one a
    /// Player is, and no shipped one does.
    @Test func onlyAnAppThatRemembersSongsGoesAlongThem() {
        for kind in AudioSourceKind.allCases {
            let words = TransportPresentation(
                sourceKind: kind, isLive: true, hasHeardSystemAudio: true, microphoneStatus: .authorized,
                visualizerID: "nebula")
            for (_, step) in Self.steps {
                for (remembers, isConnected) in [(false, false), (false, true), (true, false), (true, true)] {
                    let goes = words.canGo(
                        step, in: .mapped(OwnStore.map(drops: [20])), remembersSongs: remembers,
                        isConnected: isConnected)
                    #expect(goes == (kind == .systemAudio ? remembers && isConnected : kind != .inputDevice))
                }
            }
        }
    }

    #if PLAYER_INTEGRATION
    /// Remember Songs is off unless somebody turns it on, and then there never is a timeline to go along.
    @Test func aConnectedPlayerHasThemWhileSongsAreRemembered() async throws {
        let stage = await MemoryStage(isOn: false, connected: [.music])
        stage.begin(try StageSong(TestSong(name: "house")))
        #expect(stage.app.showsTransport)
        let buttons: Set = ["Pause", "Next Track", "Previous Track"]
        #expect(playback(stage.app) == buttons)
        stage.memory.isOn = true
        #expect(playback(stage.app) == buttons.union(Self.steps.map(\.0)))
        let keys = await allKeys(stage.app)
        #expect(keys["Next Track"] == "⌘→" && keys["Previous Track"] == "⌘←")
    }
    #endif

    /// Before the welcome sheet is answered the menu starts nothing behind it.
    @Test func nothingCanBeChosenBesideTheWelcomeSheet() {
        let stage = AppStage(OwnStore(.demo, ["hasSeenWelcome": false]))
        stage.openWindow()
        #expect(items(PlaybackCommands(appState: stage.app)).on.isEmpty)
        #expect(items(OpenFileCommand(appState: stage.app) {}).on.isEmpty)
        stage.app.completeWelcome()
        #expect(playback(stage.app).contains("Start Over"))
        #expect(items(OpenFileCommand(appState: stage.app) {}).on == ["Open Audio File…"])
        // Whoever opens it again from the Help menu has the menu all the same.
        #expect(stage.app.showWelcome())
        #expect(playback(stage.app).contains("Start Over"))
    }

    /// Chooses an item as somebody does with the pointer.
    private func choose(_ title: String, in view: some View) throws {
        let menu = NSHostingMenu(rootView: view)
        menu.update()
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == title }))
    }

    /// With all windows closed, what comes of these two needs one (`welcome-from-help-and-windows`). Whoever wants no file
    /// after all needs none.
    @Test func whatNeedsAWindowOpensOne() async throws {
        let store = OwnStore()
        let stage = AppStage(store, files: [nil, try store.brokenFile(), try store.file()])
        var opened = 0
        for (question, windows) in [(1, 0), (2, 1), (3, 2)] {
            try choose("Open Audio File…", in: OpenFileCommand(appState: stage.app) { opened += 1 })
            await eventually { stage.questions == question && opened == windows }
            await stage.settle()
            #expect(opened == windows)
        }
        try choose("Welcome to Synesthia", in: WelcomeCommand(appState: stage.app) { opened += 1 })
        #expect(opened == 3 && stage.app.showsWelcome)
        let window = stage.openWindow()
        #expect(stage.app.welcomeCanvas === window)
        stage.app.completeWelcome()
        // And with one there is no need for another.
        try choose("Welcome to Synesthia", in: WelcomeCommand(appState: stage.app) { opened += 1 })
        #expect(opened == 3 && stage.app.welcomeCanvas === window)
    }

    /// The Director has brought one on, and whoever turns "Change with the Music" off keeps it, also at the next launch. The
    /// switch in the menu bar is the one of Settings and the gallery.
    @Test func turningTheDirectorOffInTheMenuKeepsWhatIsOn() throws {
        let store = OwnStore(.demo, ["director": true])
        let app = AppStage(store).app
        app.directVisualizer("tunnel")
        func press() throws {
            try choose("Change with the Music", in: VisualizerCommands(appState: app) { _ in })
        }
        try press()
        #expect(!app.director.isOn && app.visualizerID == "tunnel")
        #expect(AppStage(store).app.visualizerID == "tunnel")
        try press()
        #expect(app.director.isOn && app.visualizerID == "tunnel")
    }

    /// Reset can be chosen when there is something to reset, as in the options.
    @Test func resetIsOffWithNothingToReset() throws {
        let app = AppStage(OwnStore()).app
        let nebula = NebulaVisualizer.descriptor
        func isOn() -> Bool {
            items(VisualizerCommands(appState: app) { _ in }).on.contains("Reset \(nebula.name)")
        }
        #expect(app.visualizerID == nebula.id && !isOn())
        app.settings.update(nebula) { $0.speed = 1.5 }
        #expect(isOn())
        app.settings.reset(nebula)
        #expect(!isOn())
    }
}
