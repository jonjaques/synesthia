import AppKit
import Combine
import SwiftUI
import Testing

@testable import Synesthia

/// When what is over the canvas goes by itself, and what else depends on whether it is there.
struct CanvasChromeTests {
    // MARK: - When it goes

    @Test func thePodsFadeAndTheGalleryCloses() {
        #expect(ChromeIdle(lastTouch: 10).end == .fades(at: 13))
        #expect(ChromeIdle(lastTouch: 10, panel: .gallery).end == .closes(at: 70))
        // Somebody goes through the pods with Tab, and may stop to read.
        #expect(ChromeIdle(lastTouch: 10, hasFocus: true).end == .fades(at: 20))
        // A popover goes with the next click anyway.
        #expect(ChromeIdle(lastTouch: 10, panel: .options).end == .never)
    }

    /// Nothing goes away from somebody who gets around in it without the pointer.
    @Test(arguments: [nil, .gallery, .options] as [CanvasChrome.Panel?])
    func nothingGoesFromUnderVoiceOver(panel: CanvasChrome.Panel?) {
        for isHeld in [false, true] {
            #expect(
                ChromeIdle(lastTouch: 10, isHeld: isHeld, panel: panel, isAssisted: true).end == .never)
        }
        // Whoever uses Switch Control finds nothing that has faded either.
        #expect(ChromeIdle.isAssisted(voiceOver: true, switchControl: false))
        #expect(ChromeIdle.isAssisted(voiceOver: false, switchControl: true))
        #expect(!ChromeIdle.isAssisted(voiceOver: false, switchControl: false))
    }

    /// A Mac on which somebody turns the two on and off.
    private nonisolated final class MadeUpWorkspace: NSWorkspace, @unchecked Sendable {
        var isOn = (voiceOver: false, switchControl: false)
        override var isVoiceOverEnabled: Bool { isOn.voiceOver }
        override var isSwitchControlEnabled: Bool { isOn.switchControl }

        func change(_ key: String, _ body: () -> Void) {
            willChangeValue(forKey: key)
            body()
            didChangeValue(forKey: key)
        }
    }

    /// The window hears of it whichever it is (`pods-gone-for-switch-and-voice-control`).
    @Test func eachOfTheTwoIsHeardOf() {
        let workspace = MadeUpWorkspace()
        var heard: [Bool] = []
        let listening = ChromeIdle.assistance(by: workspace).sink { heard.append($0) }
        defer { listening.cancel() }
        workspace.change("switchControlEnabled") { workspace.isOn.switchControl = true }
        workspace.change("switchControlEnabled") { workspace.isOn.switchControl = false }
        workspace.change("voiceOverEnabled") { workspace.isOn.voiceOver = true }
        #expect(heard == [false, true, false, true])
    }

    @Test func anythingBringsThePodsBack() {
        let chrome = CanvasChrome()
        defer { chrome.close() }
        #expect(chrome.isVisible)
        chrome.toggle(.gallery)
        #expect(chrome.panel == .gallery && chrome.isVisible)
        // One at a time.
        chrome.toggle(.options)
        #expect(chrome.panel == .options)
        chrome.toggle(.options)
        #expect(chrome.panel == nil)
    }

    /// Somebody has clicked a picture and leans back. The pointer is still on the gallery then, and it closes all the same,
    /// or it would hold the Director back all evening (`forgotten-gallery-after-a-click`).
    @Test func aPointerThatIsLeftOnTheGalleryDoesntHoldIt() {
        let chrome = CanvasChrome()
        defer { chrome.close() }
        chrome.panel = .gallery
        chrome.pointer(isOn: .gallery, true)
        #expect(chrome.idle.isHeld && chrome.idle.end == .closes(at: chrome.idle.lastTouch + 60))
        let last = chrome.idle.lastTouch
        chrome.touch()
        #expect(chrome.idle.lastTouch > last && chrome.idle.end == .closes(at: chrome.idle.lastTouch + 60))
    }

    /// The canvas goes full screen under the pointer, whose place in the window is another one then. Nobody says so
    /// until it moves, and the pods go all the same (`pods-held-after-full-screen`).
    @Test func thePodsGoAfterFullScreen() {
        let chrome = CanvasChrome()
        defer { chrome.close() }
        for isOn in [true, false] {
            chrome.pointer(isOn: .picture, true)
            #expect(chrome.idle.end == .never)
            chrome.noteFullScreen(isOn)
            #expect(chrome.isFullScreen == isOn)
            #expect(chrome.idle.end == .fades(at: chrome.idle.lastTouch + 3))
            // macOS says it twice, and somebody may have found the button again in between.
            chrome.pointer(isOn: .picture, true)
            chrome.noteFullScreen(isOn)
            #expect(chrome.idle.end == .never)
            chrome.pointer(isOn: .picture, false)
        }
    }

    /// The pointer rests on a pod, and then it doesn't.
    @Test func whatThePointerRestsOnStays() throws {
        let chrome = CanvasChrome()
        defer { chrome.close() }
        // The two pods are next to one another, and the pointer goes from one to the other.
        for (place, isOn) in [(CanvasChrome.Place.sound, true), (.picture, true), (.sound, false)] {
            chrome.pointer(isOn: place, isOn)
        }
        #expect(chrome.idle.end == .never)
        chrome.pointer(isOn: .picture, false)
        #expect(chrome.idle.end == .fades(at: chrome.idle.lastTouch + 3))
    }

    /// Somebody has forgotten it. It goes for good, and doesn't only fade, because an open one holds the Director back.
    @Test func aForgottenGalleryCloses() async {
        let chrome = CanvasChrome(patience: .init(fades: 600, closes: 0.05))
        defer { chrome.close() }
        chrome.panel = .gallery
        await eventually { chrome.panel == nil }
        #expect(chrome.panel == nil && chrome.isVisible)
    }

    /// The song's timeline draws for as long as the pods are there, and nobody would see it.
    @Test func aClosedWindowDrawsNoTimeline() {
        let chrome = CanvasChrome()
        chrome.panel = .gallery
        chrome.close()
        #expect(chrome.panel == nil && !chrome.isVisible)
        // SwiftUI can bring the same one back.
        chrome.touch()
        #expect(chrome.isVisible)
        chrome.close()
    }

    /// The pods have faded, and there would be nothing for VoiceOver or Switch Control to go to
    /// (`pods-gone-for-switch-and-voice-control`).
    @Test func turningOnVoiceOverBringsThePodsBack() async {
        let chrome = CanvasChrome(patience: .init(fades: 0.05))
        defer { chrome.close() }
        chrome.isAssisted = false
        chrome.touch()
        await eventually { !chrome.isVisible }
        chrome.isAssisted = true
        #expect(chrome.isVisible && chrome.idle.end == .never)
        // They go again when it is off.
        chrome.isAssisted = false
        #expect(chrome.idle.end == .fades(at: chrome.idle.lastTouch + 0.05))
    }

    /// With Reduce Motion nothing travels over the canvas (`banner-slides-with-reduce-motion`).
    @Test func nothingTravelsWithReduceMotion() {
        for edge in [VerticalEdge.top, .bottom] { #expect(Arrival(from: edge, true) == .fades) }
        #expect(Arrival(from: .top, false) == .slides && Arrival(from: .bottom, false) == .rises)
    }

    /// The palette Cover has nothing to show yet, and says where covers come from in this build
    /// (`cover-palette-promises-spotify-covers-in-direct`).
    @Test func thePaletteCoverPromisesNoMoreThanThereIs() {
        func words(_ players: String...) -> String {
            String(localized: PalettePicker.whereCoversComeFrom(players: players))
        }
        #expect(words() == "The colors of the cover in your file")
        #expect(
            words("Music") == "The colors of the cover in your file, or from Music once it is connected")
        #expect(words("Music", "Spotify").hasSuffix("or from Music or Spotify once it is connected"))
        // Spotify's come from the web, and only a local build gets those.
        let store = OwnStore()
        let app = AppState.madeUp(store.defaults)
        #expect(app.playersWithCovers == (PlayerIntegration.isOn ? ["Music", "Spotify"] : ["Music"]))
        app.remote = PlayerRemote(
            observer: app.nowPlayingObserver, line: MadeUpPlayers(), linkedCovers: nil,
            defaults: store.defaults)
        #expect(app.playersWithCovers == ["Music"])
    }

    // MARK: - In the app

    private func app() -> AppState { AppState.madeUp(OwnDefaults(["sourceKind": "demo"])) }

    /// The Director leaves the canvas alone while somebody chooses, in whichever window. The render loop hands it this
    /// before every frame, and `DirectorTests` has what comes of it.
    @Test(arguments: [CanvasChrome.Panel.gallery, .options])
    func theDirectorWaitsWhileSomethingIsOpen(panel: CanvasChrome.Panel) {
        let app = app()
        let lineup = Lineup(find: VisualizerRegistry.shared.descriptor, make: { _, _, _ in nil })
        func isBusy(isInMenu: Bool = false) -> Bool {
            let canvas = app.directorsCanvas(lineup, isInMenu: isInMenu, silence: 3)
            #expect(canvas.current == app.visualizerID && canvas.silence == 3)
            return canvas.isBusy
        }
        let (first, second) = (CanvasChrome(), CanvasChrome())
        app.canvasIsInFront(first)
        app.canvasIsInFront(second)
        #expect(!isBusy() && isBusy(isInMenu: true))
        first.panel = panel
        #expect(isBusy())
        first.panel = nil
        #expect(!isBusy())
        // Its window is closed with the gallery still open.
        second.panel = panel
        app.canvasIsGone(second)
        #expect(!isBusy() && app.frontCanvas === first)
    }

    /// The menu bar and Settings open it over the canvas in front.
    @Test func theMenuIsAboutTheCanvasInFront() {
        let app = app()
        let (first, second) = (CanvasChrome(), CanvasChrome())
        for chrome in [first, second, first] { app.canvasIsInFront(chrome) }
        #expect(app.toggle(.gallery) && first.panel == .gallery && second.panel == nil)
        #expect(app.toggle(.gallery) && first.panel == nil)
        #expect(app.canvases.count == 2)

        // The button in Settings only ever opens it. Whoever clicks there may not see that it is open already.
        for _ in 0..<2 { #expect(app.show(.gallery) && first.panel == .gallery) }
        #expect(app.show(.options) && first.panel == .options)
    }

    /// The last window is closed. The next one opens with the gallery.
    @Test func withoutACanvasTheNextOneShowsIt() {
        let app = app()
        #expect(!app.toggle(.gallery))
        let (first, second) = (CanvasChrome(), CanvasChrome())
        app.canvasIsInFront(first)
        app.canvasIsInFront(second)
        #expect(first.panel == .gallery && second.panel == nil)
        for chrome in [first, second] { app.canvasIsGone(chrome) }
    }

    // MARK: - Settings

    /// Whoever looks in Settings for the checkboxes that 1.4 had finds out there which ones are hidden.
    @Test func settingsNamesTheHiddenOnesAndTheFavorites() {
        let app = app()
        func note() -> String {
            String(localized: VisualizersSection.note(on: app.director, of: VisualizerRegistry.shared.all))
        }
        #expect(note().hasPrefix("Favorites come on twice as often"))
        app.director.setHidden("bars", true)
        #expect(note() == "Hidden: Bars.")
        app.director.setFavorite("nebula", true)
        app.director.setFavorite("aurora", true)
        #expect(
            note().hasPrefix("Favorites: Nebula") && note().contains("Aurora")
                && note().hasSuffix("Hidden: Bars."))
        app.director.setHidden("bars", false)
        #expect(!note().contains("Hidden"))
    }
}

/// The pictures in the gallery.
struct ThumbnailsTests {
    /// Each visualizer has one, and a new one doesn't get past this without. `make visualizers ARGS=--thumbnails` writes
    /// it.
    @Test func everyVisualizerHasAPicture() async throws {
        let thumbnails = Thumbnails()
        for id in VisualizerRegistry.shared.all.map(\.id) {
            #expect(thumbnails.cached(id, width: 256) == nil)
            let image = try #require(await thumbnails.image(id, width: 256), "\(id)")
            // It is decoded no larger than it is shown, and stays.
            #expect(image.width == 256 && image.height == 160)
            #expect(thumbnails.cached(id, width: 256) === image && thumbnails.cached(id, width: 384) == nil)
            #expect(try #require(await thumbnails.image(id, width: 640)).width == 640)
        }
    }

    @Test func aPluginWithoutOneHasNone() async {
        #expect(await Thumbnails().image("plugin", width: 256) == nil)
    }

    @Test(arguments: [
        (96.0, 1.0, 128), (96, 2, 256), (200, 2, 512), (220, 2, 512), (400, 2, 640), (0, 2, 128),
    ])
    func itIsAsLargeAsItTakes(points: Double, scale: Double, width: Int) {
        #expect(Thumbnails.width(for: points, scale: scale) == width)
    }
}
