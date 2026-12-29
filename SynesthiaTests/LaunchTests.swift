import AVFAudio
import AppKit
import CoreAudio
import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import Synesthia

/// What the app does with its Source when it opens, and that it does it only once. The names in parentheses are those of the
/// findings in the review of 2.0.
struct LaunchTests {
    // MARK: - Every window (`every-window-is-a-launch`)

    /// Somebody has stopped the Source, or has left it on, and opens another window, closes the first one, closes both and
    /// clicks the Dock icon. Every one of those windows says that it is there, and none of them changes anything.
    @Test(arguments: AudioSourceKind.allCases, [false, true])
    func anotherWindowStartsNothing(kind: AudioSourceKind, leavesItOn: Bool) async throws {
        let store = OwnStore(kind)
        if kind == .audioFile { LastFile(defaults: store.defaults).keep(try store.file()) }
        let stage = AppStage(store)
        let app = stage.app
        let first = stage.openWindow()
        // Those that begin by themselves, and those that somebody has to start.
        if kind == .demo || kind == .systemAudio {
            await eventually { stage.isOn(kind) }
        } else {
            await stage.settle()
            #expect(!app.isLive)
            app.toggleSource()
            await eventually { stage.isOn(kind) }
        }
        if !leavesItOn {
            app.toggleSource()
            await eventually { !app.isLive }
        }

        let before = stage.openings
        let second = stage.openWindow()
        stage.closeWindow(first)
        stage.closeWindow(second)
        #expect(app.canvases.isEmpty)
        stage.openWindow()
        await stage.settle()
        #expect(app.isLive == leavesItOn && app.source(for: kind).isRunning == leavesItOn)
        #expect(stage.openings == before && app.sourceKind == kind)
        #expect(stage.questions == 0 && stage.said.isEmpty && app.statusMessage == nil)
    }

    /// The second window is the first one that somebody sees after they have refused the microphone. The card stays the way
    /// it is, and macOS isn't asked again.
    @Test func anotherWindowAsksNobodyAgain() async {
        let stage = AppStage(OwnStore(.inputDevice), allowsMicrophones: false)
        stage.openWindow()
        stage.app.toggleSource()
        await eventually { stage.app.blockedPermission == .microphone }
        let said = stage.said
        stage.openWindow()
        await stage.settle()
        #expect(stage.app.blockedPermission == .microphone && stage.said == said && !stage.app.isLive)
    }

    // MARK: - The welcome sheet

    /// Over one window, wherever the focus goes, and over the next one if that window goes away. It would count as an answer
    /// if it came down (`welcome-from-help-and-windows`).
    @Test func theWelcomeSheetIsOverOneWindow() async {
        let stage = AppStage(OwnStore(.demo, ["hasSeenWelcome": false]))
        let app = stage.app
        let first = stage.openWindow()
        #expect(app.showsWelcome && app.welcomeCanvas === first)
        let second = stage.openWindow()
        app.canvasIsInFront(second)
        #expect(app.frontCanvas === second && app.welcomeCanvas === first)
        stage.closeWindow(first)
        app.canvasIsInFront(second)
        #expect(app.showsWelcome && app.welcomeCanvas === second)
        // Quit before it was answered, or all windows closed: nothing plays, and the next one has it.
        stage.closeWindow(second)
        let third = stage.openWindow()
        #expect(app.welcomeCanvas === third)
        await stage.settle()
        #expect(!app.isLive && stage.openings == [0, 0, 0, 0])

        app.completeWelcome()
        #expect(!app.showsWelcome && app.welcomeCanvas == nil)
        await eventually { stage.isOn(.demo) }
    }

    /// The other windows have no sheet, and their pods do nothing before it is answered. It asks what somebody wants to
    /// hear, and macOS's question about a permission would come before they have read what it is for.
    @Test func thePodsOfAnotherWindowWaitForTheSheet() async throws {
        let stage = AppStage(OwnStore(.demo, ["hasSeenWelcome": false]))
        let app = stage.app
        stage.openWindow()
        let other = ChromeStage(app)
        #expect(app.frontCanvas === other.chrome && app.welcomeCanvas !== other.chrome)
        func element(_ label: String) async throws -> ChromeStage.Element {
            try #require(await other.elements().first { $0.label == label })
        }
        let (play, source) = (try await element("Play"), try await element("Source"))
        #expect(!play.isEnabled && !source.isEnabled)
        try await other.click(at: CGPoint(x: play.frame.midX, y: play.frame.midY))
        await stage.settle()
        #expect(!app.isLive && app.firstRunDemoPending && stage.openings == [0, 0, 0, 0])

        app.completeWelcome()
        await eventually { stage.isOn(.demo) }
        #expect(try await element("Source").isEnabled)
        try await element("Pause").press()
        await eventually { !app.isLive }
    }

    /// From the Help menu it opens over the window in front. Without any the menu opens one, which has the sheet then.
    @Test func theHelpMenuOpensItAgain() async {
        let stage = AppStage(OwnStore())
        let app = stage.app
        #expect(!app.showWelcome() && app.showsWelcome && app.welcomeCanvas == nil)
        let first = stage.openWindow()
        #expect(app.welcomeCanvas === first)
        app.completeWelcome()
        let second = stage.openWindow()
        #expect(app.welcomeCanvas == nil && !app.showsWelcome)
        #expect(app.showWelcome() && app.welcomeCanvas === second)
        // It isn't the first run any more, so its button starts nothing.
        app.completeWelcome()
        await stage.settle()
        #expect(!app.isLive && stage.openings == [0, 0, 0, 0])
    }

    /// The music goes on while somebody looks for a file, and when they decide against it. The sheet stays, because they
    /// haven't answered it (`welcome-file-cancel-stops-the-music`).
    @Test func whoeverWantsNoFileAfterAllKeepsTheMusic() async throws {
        let store = OwnStore(.systemAudio)
        let stage = AppStage(store, files: [nil, try store.brokenFile(), try store.file()])
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.systemAudio) }
        #expect(app.showWelcome())
        for question in 1...2 {
            let trouble = await app.answerWelcome(with: .audioFile)
            #expect(stage.questions == question && app.showsWelcome)
            #expect(stage.isOn(.systemAudio) && stage.taps.opened.count == 1)
            // The sheet says it, and lies over the place where a banner would be.
            #expect((trouble != nil) == (question == 2) && app.statusMessage == nil)
        }
        #expect(await app.answerWelcome(with: .audioFile) == nil)
        #expect(stage.questions == 3 && !app.showsWelcome)
        await eventually { stage.isOn(.audioFile) }
        #expect(stage.taps.listening.isEmpty && app.statusMessage == nil)
    }

    /// The same with the row that somebody clicks. It says why there is nothing to play, and doesn't name a key that is off
    /// until the sheet is answered. What it is going to do VoiceOver says before that.
    @Test func theRowInTheSheetSaysWhatIsWrong() async throws {
        let store = OwnStore(.demo, ["hasSeenWelcome": false])
        let stage = AppStage(store, files: [nil, try store.brokenFile(), try store.file()])
        let app = stage.app
        stage.openWindow()
        let sheet = ChromeStage(app, size: CGSize(width: 560, height: 700), showing: WelcomeView())
        func row() async throws -> ChromeStage.Element {
            try #require(await sheet.elements().first { ($0.label + $0.value).hasPrefix("Audio File") })
        }
        #expect(try await row().hint == "Asks for a file, plays it and closes the welcome window")
        try await row().press()
        await eventually { stage.questions == 1 }
        await stage.settle()
        #expect(app.showsWelcome && app.firstRunDemoPending && stage.said.isEmpty)

        try await row().press()
        let words = "Synesthia can't play “Broken.mp3”. Choose another file."
        await eventually { stage.said == [.matters(words)] }
        #expect(app.showsWelcome && app.firstRunDemoPending && app.statusMessage == nil)
        let now = try await row()
        #expect((now.label + now.value).contains(words), "\(now)")

        try now.press()
        await eventually { stage.isOn(.audioFile) }
        #expect(!app.showsWelcome && stage.questions == 3 && stage.said.count == 1)
    }

    /// Every window has a sheet that it could show, and only one of them does.
    @Test func theSheetComesUpOnce() async throws {
        let app = AppStage(OwnStore(.systemAudio)).app
        let windows = (0..<2).map { _ in
            let window = NSWindow(
                contentRect: CGRect(x: -9_000, y: -9_000, width: 700, height: 500), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ContentView().environment(app))
            window.orderFrontRegardless()
            return window
        }
        defer {
            for window in windows {
                window.contentView = nil
                window.close()
            }
        }
        await eventually { app.canvases.count == 2 }
        #expect(app.showWelcome())
        await eventually { windows.contains { $0.attachedSheet != nil } }
        // For the other one, if it wants to.
        try await Task.sleep(for: .milliseconds(300))
        #expect(windows.count { $0.attachedSheet != nil } == 1)
        app.completeWelcome()
        await eventually { windows.allSatisfy { $0.attachedSheet == nil } }
    }

    /// The Demo Track is what the sheet of a new user ends with, unless they choose something. It doesn't play for a moment
    /// before that either, and its Song Map isn't there for the file they have chosen (`demo-under-chosen-source`).
    @Test(arguments: AudioSourceKind.allCases)
    func whatANewUserChoosesIsAllThatPlays(kind: AudioSourceKind) async throws {
        let store = OwnStore(.demo, ["hasSeenWelcome": false])
        let stage = AppStage(store, files: [try store.file()])
        stage.openWindow()
        await stage.app.answerWelcome(with: kind)
        await eventually { stage.isOn(kind) }
        await stage.app.sourceChange?.value
        await stage.settle()
        #expect(stage.isOn(kind) && !stage.app.showsWelcome)
        for other in AudioSourceKind.allCases where other != kind {
            #expect(!stage.app.source(for: other).isRunning)
        }
        #expect(stage.demo.made == (kind == .demo ? 1 : 0))
        #expect((stage.app.source(for: .demo) as? FileSource)?.map == nil || kind == .demo)
        #expect(stage.app.songClock.source == kind)
    }

    /// The menu bar is there all the while. Nothing in its Playback menu can be chosen then (`PlaybackMenuTests`), and if a
    /// source changes all the same, the sheet's button doesn't bring on the Demo Track over it
    /// (`first-run-choice-from-the-menu-bar`).
    @Test func aChoiceBesideTheSheetCountsToo() async {
        let stage = AppStage(OwnStore(.demo, ["hasSeenWelcome": false]))
        let app = stage.app
        stage.openWindow()
        #expect(app.firstRunDemoPending)
        app.chooseSource(.systemAudio)
        #expect(!app.firstRunDemoPending)
        await eventually { stage.isOn(.systemAudio) }
        app.completeWelcome()
        await stage.settle()
        #expect(stage.isOn(.systemAudio) && stage.demo.made == 0 && !app.showsWelcome)
    }

    // MARK: - A change of the Source (`source-change-waits-for-the-old-one`)

    /// The old one takes a moment to fall silent. Whoever presses Stop meanwhile means the new one, which then doesn't
    /// begin. Whoever changes their mind once more gets it.
    @Test(arguments: [1, 2])
    func aPressDuringAChangeIsAboutTheNewOne(presses: Int) async {
        let pauses = DispatchSemaphore(value: 0)
        let stage = AppStage(OwnStore(), pauses: pauses)
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.demo) }
        app.chooseSource(.inputDevice)
        // The button still says Stop.
        #expect(app.isLive)
        app.toggleSource()
        await eventually { !app.isLive }
        if presses == 2 { app.toggleSource() }
        for _ in 0..<4 { pauses.signal() }
        await app.sourceChange?.value
        if presses == 2 { await eventually { stage.isOn(.inputDevice) } }
        await stage.settle()
        #expect(app.isLive == (presses == 2) && app.sourceKind == .inputDevice)
        #expect(stage.microphones.listening.count == (presses == 2 ? 1 : 0))
    }

    /// Somebody presses Stop during a change of the Source, and then Play for the Player that is connected. They want to hear
    /// the Mac again, and everything is stopped once more before the change is done.
    @Test func playDuringAChangeListensToo() async throws {
        let (pauses, players) = (DispatchSemaphore(value: 0), MadeUpPlayers(music: .init(state: "kPSp")))
        let store = OwnStore()
        let stage = AppStage(store, pauses: pauses)
        let app = stage.app
        players.change(.music) { $0.permission = 0 }
        app.remote = PlayerRemote(
            observer: app.nowPlayingObserver, line: players, linkedCovers: nil, defaults: store.defaults,
            limits: PlayerRemoteTests.limits, isRunning: { players.isRunning($0) })
        let song = NowPlayingTrack(title: "gnx", artist: "", album: "", identity: "1", isPlaying: false)
        app.nowPlayingObserver.ingest(.track(song), from: .music)
        _ = await app.remote.connect(.music)
        stage.openWindow()
        await eventually { stage.isOn(.demo) }

        app.chooseSource(.systemAudio)
        #expect(app.showsTransport && app.isLive)
        app.toggleSource()
        await eventually { !app.isLive }
        app.togglePlay()
        // This one is stopped with everything else.
        await eventually { stage.taps.listening.count == 1 }
        for _ in 0..<8 { pauses.signal() }
        await app.sourceChange?.value
        await eventually { stage.isOn(.systemAudio) }
        await stage.settle()
        #expect(stage.isOn(.systemAudio) && stage.taps.listening.count == 1)
        await eventually { players.sent(to: .music).contains("PlPs") }
    }

    /// Whoever presses Pause or Stop right after they have started something over or chosen a device has the last word. The
    /// random test found that they hadn't, because the start began a moment after the press. The other way round, a
    /// microphone could open between a press on Listen and its first step, which stopped it then.
    @Test func aPressHasTheLastWord() async throws {
        let stage = AppStage(
            OwnStore(), devices: SoundDevices(inputs: [AudioInputDevice(id: 7, name: "Interface")]))
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.demo) && !app.inputDevices.isEmpty }
        app.previousTrack()
        app.togglePlay()
        await eventually { !app.isLive }
        await stage.settle()
        #expect(!app.isLive && !app.source(for: .demo).isRunning)

        app.chooseSource(.inputDevice)
        await eventually { stage.isOn(.inputDevice) }
        app.selectedInputDeviceID = 7
        app.toggleSource()
        await eventually { !app.isLive }
        await stage.settle()
        #expect(!app.isLive && stage.microphones.listening.isEmpty)
    }

    /// What was wrong with the last one is gone at once, and what comes up about the new one stays.
    @Test func theOldMessageGoesWithItsSource() async throws {
        let store = OwnStore(.inputDevice)
        let stage = AppStage(store, allowsMicrophones: false)
        stage.app.toggleSource()
        await eventually { stage.app.blockedPermission == .microphone }
        stage.app.chooseSource(.demo)
        #expect(stage.app.blockedPermission == nil)
        await eventually { stage.isOn(.demo) }
        stage.app.chooseSource(.inputDevice)
        await eventually { stage.app.blockedPermission == .microphone }
        await stage.app.sourceChange?.value
        #expect(stage.app.blockedPermission == .microphone && !stage.app.isLive)
    }
}

/// The file that was open last time (`bookmark-on-the-main-thread` and `bookmark-forgotten`).
struct LastFileTests {
    /// Opens a bookmark, or says that nothing is there, whenever the test lets it.
    private nonisolated final class Disk: Sendable {
        struct Gone: Error {}
        let gate: DispatchSemaphore?
        private let state = Mutex((looks: 0, answers: 0, isThere: true, wasOnMain: false))

        init(_ gate: DispatchSemaphore? = nil) { self.gate = gate }

        var looks: Int { state.withLock { $0.looks } }
        /// How many of those have come back.
        var answers: Int { state.withLock { $0.answers } }
        var wasOnMain: Bool { state.withLock { $0.wasOnMain } }
        func plug(_ isThere: Bool) { state.withLock { $0.isThere = isThere } }

        /// Comes back when the test opens the gate.
        func look() {
            state.withLock {
                $0.looks += 1
                if Thread.isMainThread { $0.wasOnMain = true }
            }
            // There nobody would be left to open it.
            if !Thread.isMainThread { gate?.wait() }
        }

        func open(_ bookmark: Data) throws -> LastFile.Opened {
            look()
            defer { state.withLock { $0.answers += 1 } }
            guard state.withLock(\.isThere) else { throw Gone() }
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark, options: LastFile.options, bookmarkDataIsStale: &isStale)
            return .init(url: url)
        }
    }

    private static let key = "audioFileBookmark"

    /// A store with a file in it, as a launch finds it.
    private func store(_ kind: AudioSourceKind = .audioFile) throws -> OwnStore {
        let store = OwnStore(kind)
        LastFile(defaults: store.defaults).keep(try store.file())
        return store
    }

    private func stage(
        _ store: OwnStore, _ disk: Disk, limit: Duration = .seconds(3_600), files: [URL?] = [],
        looksQuietly: Duration = .seconds(3_600), pauses: DispatchSemaphore? = nil
    ) -> AppStage {
        AppStage(
            store, files: files,
            lastFile: { LastFile(defaults: $0, limit: limit, open: { try disk.open($0) }) },
            looksQuietly: looksQuietly, pauses: pauses)
    }

    private static let gone =
        "“Song.caf” isn't where it was. Connect the drive it is on, or choose a file again (⌘O)."

    /// Whoever listens to something else has no use for it, and a drive may have to wake up for it.
    @Test(arguments: [AudioSourceKind.demo, .systemAudio, .inputDevice])
    func nobodyLooksForItBeforeSomebodyWantsIt(kind: AudioSourceKind) async throws {
        let (store, disk) = (try store(kind), Disk())
        let stage = stage(store, disk)
        stage.openWindow()
        await stage.settle()
        #expect(disk.looks == 0 && stage.app.hasFile && stage.app.fileURL == nil)
        stage.app.chooseSource(.audioFile)
        await eventually { stage.isOn(.audioFile) }
        #expect(disk.looks == 1 && !disk.wasOnMain && stage.questions == 0)
        #expect(stage.app.fileURL?.lastPathComponent == "Song.caf")
    }

    /// The server doesn't answer, and the app is there all the same. The pod has the file's name in the meantime.
    @Test func aSlowDriveHoldsNobodyUp() async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        let stage = stage(store, disk)
        stage.openWindow()
        await eventually { disk.looks == 1 }
        #expect(!disk.wasOnMain && stage.app.fileURL == nil)
        #expect(stage.app.heard.title == "Song" && stage.app.heard.isNamed && stage.app.canStartOver)
        // Play waits for the same answer, and doesn't ask for another file meanwhile.
        stage.app.togglePlay()
        await stage.settle()
        #expect(disk.looks == 1 && stage.questions == 0 && !stage.app.isLive)
        gate.signal()
        await eventually { stage.isOn(.audioFile) }
        #expect(disk.looks == 1)
    }

    /// A launch looks for it, so that somebody hears it before they press Play. Nothing plays, nobody is asked, and it
    /// isn't forgotten: the drive may only not be plugged in.
    @Test func aFileThatIsGoneIsKeptInMind() async throws {
        let (store, disk) = (try store(), Disk())
        disk.plug(false)
        let stage = stage(store, disk)
        let app = stage.app
        stage.openWindow()
        await eventually { app.statusMessage != nil }
        #expect(app.statusMessage == Self.gone && stage.said == [.matters(Self.gone)])
        #expect(!app.hasFile && !app.isLive && stage.questions == 0)
        #expect(app.heard.title == "Can't find Song.caf" && !app.heard.isNamed)
        #expect(store.defaults.data(forKey: Self.key) != nil)

        // Whoever presses Play then can choose one at once, and may not want to.
        app.togglePlay()
        await eventually { stage.questions == 1 }
        #expect(!app.isLive)
        // It is plugged in again.
        disk.plug(true)
        app.togglePlay()
        await eventually { stage.isOn(.audioFile) }
        #expect(stage.questions == 1 && app.hasFile && app.heard.title == "Song")
        #expect(app.statusMessage == nil)
    }

    /// How the app hears that the drive is there again, or how somebody finds out who has connected it.
    enum Return: CaseIterable { case driveComes, comesBackToTheApp, pressesTheButton, choosesTheSource }

    /// The message said to connect the drive, and whatever somebody does after that finds the file. If the app has found it
    /// by itself, it doesn't play before they press Play. One that is still gone nobody hears about again.
    @Test(arguments: Return.allCases)
    func theDriveIsConnectedAgain(by way: Return) async throws {
        let (store, disk) = (try store(), Disk())
        disk.plug(false)
        let stage = stage(store, disk)
        let app = stage.app
        stage.openWindow()
        await eventually { app.statusMessage != nil }
        let chrome = ChromeStage(app)
        func go() async throws {
            switch way {
            case .driveComes: stage.workspace.post(name: NSWorkspace.didMountNotification, object: nil)
            case .comesBackToTheApp: app.handleAppActivation()
            case .pressesTheButton:
                try #require(await chrome.elements().first { $0.label == "Choose…" }).press()
            case .choosesTheSource: app.chooseSource(.audioFile)
            }
        }
        // Another drive.
        try await go()
        await eventually { disk.looks == 2 }
        let asks = way == .pressesTheButton || way == .choosesTheSource
        if asks { await eventually { stage.questions == 1 } }
        await stage.settle()
        #expect(!app.hasFile && !app.isLive && stage.said.count == 1 && stage.questions == (asks ? 1 : 0))

        disk.plug(true)
        try await go()
        await eventually { app.fileURL != nil && app.statusMessage == nil }
        if asks { await eventually { stage.isOn(.audioFile) } } else { await stage.settle() }
        #expect(app.isLive == asks && stage.questions == (asks ? 1 : 0) && stage.said.count == 1)
        #expect(app.heard.title == "Song" && app.heard.isNamed && app.canStartOver)
        #expect(try await chrome.elements().contains { $0.label == (asks ? "Pause" : "Play") })
    }

    /// Nobody looks for a file that is there, or for one that somebody else than the user wants.
    @Test func aDriveThatComesIsMostlyNobodysBusiness() async throws {
        for (kind, isThere) in [(AudioSourceKind.audioFile, true), (.demo, false)] {
            let (store, disk) = (try store(kind), Disk())
            disk.plug(isThere)
            let stage = stage(store, disk)
            stage.openWindow()
            if isThere { await eventually { stage.app.fileURL != nil } }
            await stage.settle()
            let looks = disk.looks
            stage.workspace.post(name: NSWorkspace.didMountNotification, object: nil)
            stage.app.handleAppActivation()
            await stage.settle()
            #expect(disk.looks == looks)
        }
    }

    /// Two who want it at the same time hear once that it is gone.
    @Test func itIsSaidOnce() async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        disk.plug(false)
        let stage = stage(store, disk)
        stage.openWindow()
        stage.app.togglePlay()
        await eventually { disk.looks == 1 }
        gate.signal()
        await eventually { stage.questions == 1 }
        await stage.settle()
        #expect(disk.looks == 1 && stage.said.count == 1 && stage.questions == 1)
    }

    /// A server that doesn't answer counts as gone after a while. Whoever presses "Choose…" then is asked for another file,
    /// and doesn't wait for the same silence again. If it answers after all, the file is there.
    @Test func nobodyWaitsForItForever() async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        let stage = stage(store, disk, limit: .milliseconds(20))
        let app = stage.app
        stage.openWindow()
        await eventually { app.statusMessage != nil }
        #expect(!app.hasFile && store.defaults.data(forKey: Self.key) != nil)
        app.togglePlay()
        await eventually { stage.questions == 1 }
        #expect(disk.looks == 1 && stage.said == [.matters(Self.gone)])
        gate.signal()
        await eventually { app.fileURL != nil }
        await stage.settle()
        #expect(disk.looks == 1 && app.statusMessage == nil && !app.isLive && app.heard.title == "Song")
    }

    /// The same without the app, where one can see that nobody waits.
    @Test func nobodyStandsInLineBehindALookThatHangs() async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        let file = LastFile(defaults: store.defaults, limit: .milliseconds(20), open: { try disk.open($0) })
        var late: [String] = []
        file.onLateFind = { late.append($0.lastPathComponent) }
        #expect(await file.find() == .missing("Song.caf"))
        // Without a single turn in between.
        var again: LastFile.Finding?
        Task.immediate { again = await file.find() }
        #expect(again == .missing("Song.caf") && disk.looks == 1)
        gate.signal()
        await eventually { late == ["Song.caf"] }

        // Another one has been chosen before the answer comes. Nobody wants this one any more.
        file.keep(try store.file())
        #expect(await LastFile.patient(store.defaults).find() != .none)
        let slow = LastFile(defaults: store.defaults, limit: .milliseconds(20), open: { try disk.open($0) })
        slow.onLateFind = { late.append($0.lastPathComponent) }
        #expect(await slow.find() == .missing("Song.caf"))
        slow.keep(try store.file("Other.caf"))
        gate.signal()
        await eventually { disk.answers == 2 }
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(late == ["Song.caf"])

        // That look is over, so the next one is a real one again.
        await eventually {
            gate.signal()
            if case .found = await slow.find() { return true }
            return false
        }
    }

    /// Whoever has pressed Play sees that the app looks for the file, and can ask for another one meanwhile. A launch looks
    /// for nobody and says nothing.
    @Test(arguments: [true, false])
    func thePodSaysThatItLooks(theyAskForAnother: Bool) async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        let stage = stage(store, disk, looksQuietly: .milliseconds(1))
        let (app, words) = (stage.app, "Looking for Song.caf…")
        stage.openWindow()
        await eventually { disk.looks == 1 }
        await stage.settle()
        #expect(app.awaitedFile == nil && app.heard.title == "Song" && stage.said.isEmpty)

        app.togglePlay()
        await eventually { app.awaitedFile == "Song.caf" }
        #expect(app.heard.title == words && !app.heard.isNamed)
        await eventually { stage.said == [.passing(words)] }
        let chrome = ChromeStage(app)
        let pod = try await chrome.elements()
        #expect(
            pod.contains { ($0.label + $0.value).hasPrefix(words) } && !pod.contains { $0.label == "Play" })
        guard theyAskForAnother else {
            gate.signal()
            await eventually { stage.isOn(.audioFile) }
            #expect(app.awaitedFile == nil && app.heard.title == "Song" && stage.questions == 0)
            return
        }
        try #require(pod.first { $0.label == "Choose…" }).press()
        await eventually { stage.questions == 1 && app.awaitedFile == nil }
        // They wanted none after all, and with that nobody waits for the first one any more.
        #expect(app.heard.title == "Song")
        gate.signal()
        await eventually { app.fileURL != nil }
        await stage.settle()
        #expect(!app.isLive && stage.questions == 1 && stage.said.count == 1)
        #expect(try await chrome.elements().contains { $0.label == "Play" })
    }

    /// The same from a source menu. What plays goes on until the file is there, or until somebody chooses something else.
    @Test(arguments: [true, false])
    func whatPlaysGoesOnWhileItLooks(changesTheirMind: Bool) async throws {
        let (store, gate) = (try store(.systemAudio), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        let stage = stage(store, disk, looksQuietly: .milliseconds(1))
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.systemAudio) }
        app.chooseSource(.audioFile)
        await eventually { app.awaitedFile == "Song.caf" }
        #expect(app.heard.title == "Looking for Song.caf…" && stage.isOn(.systemAudio))
        if changesTheirMind { app.chooseSource(.demo) }
        #expect((app.awaitedFile == nil) == changesTheirMind)
        gate.signal()
        await eventually { stage.isOn(changesTheirMind ? .demo : .audioFile) }
        await stage.settle()
        #expect(app.awaitedFile == nil && stage.isOn(changesTheirMind ? .demo : .audioFile))
    }

    /// It was there at the launch, which only looks. By the first Play it can have another name or be gone, or its server
    /// doesn't answer any more.
    nonisolated enum Since: CaseIterable { case renamed, removed, silent, broken }

    @Test(arguments: Since.allCases)
    func aLotCanHappenBeforeTheFirstPlay(since: Since) async throws {
        let store = try store()
        let url = store.folder.appending(path: "Song.caf")
        let (speakers, gate) = (MadeUpSpeakers(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        defer { gate.signal() }
        var (said, questions) = ([Announcement](), 0)
        let app = AppState.madeUp(
            store.defaults, hardware: MadeUpHardware(SoundDevices()), announce: { said.append($0) },
            pickFile: {
                questions += 1
                return nil
            },
            fileSource: {
                // The speakers have the same limit, but where the disk answers nobody gets near it.
                FileSource(
                    intake: speakers.intake($0), mapper: SongMapper(analyst: FileSourceTests.Knowledge()),
                    limit: since == .silent ? .milliseconds(20) : .seconds(3_600),
                    makeEngine: speakers.makeEngine,
                    open: {
                        if since == .silent { disk.look() }
                        return try AVAudioFile(forReading: $0)
                    })
            })
        app.launch()
        await eventually { app.fileURL != nil }
        switch since {
        case .renamed:
            try FileManager.default.moveItem(at: url, to: store.folder.appending(path: "Renamed.caf"))
        case .removed: try FileManager.default.removeItem(at: url)
        case .silent: break
        case .broken: try Data("not a song".utf8).write(to: url)
        }
        app.togglePlay()
        if since == .renamed {
            await eventually { app.isLive }
            #expect(app.fileURL?.lastPathComponent == "Renamed.caf" && said.isEmpty && questions == 0)
            #expect(LastFile(defaults: store.defaults).name == "Renamed.caf")
            return
        }
        await eventually { !said.isEmpty }
        if since == .broken {
            #expect(said == [.matters("Synesthia can't play “Song.caf”. Choose another file (⌘O).")])
            #expect(!app.isLive && app.hasFile && questions == 0)
            return
        }
        await eventually { questions == 1 }
        #expect(said == [.matters(Self.gone)] && !app.isLive && !app.hasFile)
        #expect(app.heard.title == "Can't find Song.caf")
        // Whoever has waited once for a server that doesn't answer isn't made to wait again.
        if since == .silent { #expect(disk.looks == 1) }
        // From now on it is looked for as any other that is gone.
        if since == .removed { _ = try store.file() }
        app.handleAppActivation()
        await eventually { app.fileURL != nil && app.statusMessage == nil }
        #expect(!app.isLive && questions == 1)
    }

    /// The file from last time is there and can't be played. Whoever chooses Audio File hears so, is asked for another, and
    /// keeps what plays if they want none. In the welcome sheet the row says it.
    @Test(arguments: [false, true])
    func aBrokenOneTakesNothingAway(inTheSheet: Bool) async throws {
        let store = OwnStore(.systemAudio)
        LastFile(defaults: store.defaults).keep(try store.brokenFile("Song.mp3"))
        let stage = AppStage(store)
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.systemAudio) }
        if inTheSheet {
            #expect(app.showWelcome())
            let words = "Synesthia can't play “Song.mp3”. Choose another file."
            #expect(await app.answerWelcome(with: .audioFile) == words)
            #expect(app.showsWelcome && stage.said == [.matters(words)] && app.statusMessage == nil)
        } else {
            app.chooseSource(.audioFile)
            await eventually { stage.questions == 1 }
            #expect(app.statusMessage == "Synesthia can't play “Song.mp3”. Choose another file (⌘O).")
        }
        await stage.settle()
        #expect(stage.isOn(.systemAudio) && stage.taps.opened.count == 1 && stage.questions == 1)
        #expect(stage.said.count == 1)
    }

    /// Somebody opens another one while macOS still looks for the last. That one is the last from then on, and nobody has to
    /// hear about the other.
    @Test(arguments: [true, false])
    func anotherFileTakesItsPlace(isThere: Bool) async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        disk.plug(isThere)
        let stage = stage(store, disk, files: [try store.file("Other.caf")])
        stage.openWindow()
        await eventually { disk.looks == 1 }
        #expect(await stage.app.openFile() == .opened)
        await eventually { stage.isOn(.audioFile) }
        gate.signal()
        await stage.settle()
        #expect(stage.app.fileURL?.lastPathComponent == "Other.caf" && stage.isOn(.audioFile))
        #expect(stage.said.isEmpty && stage.app.missingFile == nil)
        #expect(LastFile(defaults: store.defaults).name == "Other.caf")
    }

    /// Where somebody has asked for the file, and what they do while the app still looks for it.
    enum Asking: CaseIterable { case launch, menu, sheet }
    enum Change: CaseIterable {
        case anotherSource, theSameSource, closesTheSheet, wantsNoFileAfterAll
    }

    /// Somebody wants the file and thinks better of it before it was found. By then they want neither the file nor a
    /// question about it, nor to hear that it is gone.
    @Test(arguments: Asking.allCases, Change.allCases)
    func aChangeOfMindCounts(asking: Asking, change: Change) async throws {
        for isThere in [true, false] {
            // At a launch it is the Source that somebody goes away from. The others are about one that already plays.
            guard asking != .launch || change == .anotherSource, asking == .sheet || change != .closesTheSheet
            else { continue }
            let (store, gate) = (
                try store(asking == .launch ? .audioFile : .systemAudio), DispatchSemaphore(value: 0)
            )
            let disk = Disk(gate)
            disk.plug(isThere)
            let stage = stage(store, disk)
            let app = stage.app
            stage.openWindow()
            if asking != .launch { await eventually { stage.isOn(.systemAudio) } }
            switch asking {
            case .launch: break
            case .menu: app.chooseSource(.audioFile)
            case .sheet:
                #expect(app.showWelcome())
                Task { await app.answerWelcome(with: .audioFile) }
            }
            await eventually { disk.looks == 1 }

            let last: AudioSourceKind = change == .anotherSource ? .inputDevice : .systemAudio
            switch change {
            case .closesTheSheet: app.completeWelcome()
            // They ask for another one, and then for none.
            case .wantsNoFileAfterAll: #expect(await app.openFile() == .canceled)
            default:
                if asking == .sheet {
                    await app.answerWelcome(with: last)
                    #expect(!app.showsWelcome)
                } else {
                    app.chooseSource(last)
                }
            }
            await eventually { stage.isOn(last) }
            let questions = stage.questions
            gate.signal()
            // Until the app knows, whatever it makes of it.
            await eventually { app.fileURL != nil || app.missingFile != nil }
            await stage.settle()
            await app.sourceChange?.value
            #expect(stage.isOn(last) && stage.questions == questions)
            #expect(stage.said.isEmpty && app.statusMessage == nil)
        }
    }

    /// What somebody does who has pressed Play and waits for the file.
    enum Meanwhile: CaseIterable { case opensAnotherAndPausesIt, wantsNoFileAfterAll, choosesAnotherSource }

    /// Play waits for the file like everybody else, and isn't what they wanted last by the time it is there. The other file
    /// went on by itself although it was paused, and whoever had canceled was asked again.
    @Test(arguments: Meanwhile.allCases, [true, false])
    func playIsNotTheLastWordEither(meanwhile: Meanwhile, isThere: Bool) async throws {
        let (store, gate) = (try store(), DispatchSemaphore(value: 0))
        let disk = Disk(gate)
        disk.plug(isThere)
        let other: URL? = meanwhile == .opensAnotherAndPausesIt ? try store.file("Other.caf") : nil
        let stage = stage(store, disk, files: [other])
        let app = stage.app
        stage.openWindow()
        app.togglePlay()
        await eventually { disk.looks == 1 }
        switch meanwhile {
        case .opensAnotherAndPausesIt:
            #expect(await app.openFile() == .opened)
            await eventually { stage.isOn(.audioFile) }
            app.togglePlay()
            await eventually { !app.isLive }
        case .wantsNoFileAfterAll: #expect(await app.openFile() == .canceled)
        case .choosesAnotherSource:
            app.chooseSource(.inputDevice)
            await eventually { stage.isOn(.inputDevice) }
        }
        let questions = stage.questions
        gate.signal()
        await eventually { disk.answers == 1 }
        // The launch looked for it as well, and says so if it is gone, to whoever still has it for a Source.
        let hearsOfIt = meanwhile == .wantsNoFileAfterAll && !isThere
        if hearsOfIt { await eventually { !stage.said.isEmpty } }
        await stage.settle()
        #expect(stage.questions == questions && stage.said == (hearsOfIt ? [.matters(Self.gone)] : []))
        #expect(app.isLive == (meanwhile == .choosesAnotherSource) && !app.source(for: .audioFile).isRunning)
        if let other { #expect(app.fileURL == other) }
    }

    /// The Source is on its way to the file, and somebody presses Pause while the old one falls silent. If they open another
    /// file then, they want to hear that one.
    @Test func aFileOpenedDuringAChangePlays() async throws {
        let (store, pauses) = (try store(.demo), DispatchSemaphore(value: 0))
        let stage = stage(store, Disk(), files: [try store.file("Other.caf")], pauses: pauses)
        let app = stage.app
        stage.openWindow()
        await eventually { stage.isOn(.demo) }
        app.chooseSource(.audioFile)
        await eventually { app.sourceKind == .audioFile }
        #expect(app.isLive)
        app.togglePlay()
        await eventually { !app.isLive }
        #expect(await app.openFile() == .opened)
        for _ in 0..<8 { pauses.signal() }
        await app.sourceChange?.value
        await eventually { stage.isOn(.audioFile) }
        await stage.settle()
        #expect(stage.isOn(.audioFile) && app.fileURL?.lastPathComponent == "Other.caf")
        #expect(!app.source(for: .demo).isRunning && stage.said.isEmpty)
    }

    /// The real thing, with the bookmark that macOS makes and 1.4 made too. It finds a file that has another name by now,
    /// and brings back neither a server nor a disk image for it.
    @Test func aRealBookmarkFindsTheFile() async throws {
        #expect(LastFile.options == [.withSecurityScope, .withoutMounting, .withoutUI])
        let store = OwnStore()
        #expect(LastFile(defaults: store.defaults).name == nil)
        #expect(await LastFile.patient(store.defaults).find() == .none)
        let url = try store.file()
        store.defaults.set(try url.bookmarkData(options: .withSecurityScope), forKey: Self.key)
        let file = LastFile.patient(store.defaults)
        #expect(file.name == "Song.caf")
        guard case .found(let found) = await file.find() else {
            Issue.record("not found")
            return
        }
        #expect(found.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())

        let other = url.deletingLastPathComponent().appending(path: "Other.caf")
        try FileManager.default.moveItem(at: url, to: other)
        guard case .found(let moved) = await LastFile.patient(store.defaults).find() else {
            Issue.record("not found under its new name")
            return
        }
        #expect(moved.lastPathComponent == "Other.caf")
        try FileManager.default.removeItem(at: other)
        guard case .missing = await LastFile.patient(store.defaults).find() else {
            Issue.record("found although it is gone")
            return
        }
        #expect(store.defaults.data(forKey: Self.key) != nil)
    }
}
