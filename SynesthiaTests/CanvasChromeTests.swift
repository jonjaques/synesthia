import AppKit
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

    /// Nothing closes under somebody's hand, or while VoiceOver reads it.
    @Test(arguments: [nil, .gallery, .options] as [CanvasChrome.Panel?])
    func nothingGoesWhileItIsInUse(panel: CanvasChrome.Panel?) {
        #expect(ChromeIdle(lastTouch: 10, isHeld: true, panel: panel).end == .never)
        #expect(ChromeIdle(lastTouch: 10, panel: panel, isSpoken: true).end == .never)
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

    /// The pointer rests on the gallery, and then it doesn't.
    @Test func whatThePointerRestsOnStays() throws {
        let chrome = CanvasChrome()
        defer { chrome.close() }
        chrome.panel = .gallery
        chrome.pointer(isOn: .gallery, true)
        #expect(chrome.idle.end == .never)
        chrome.pointer(isOn: .gallery, false)
        #expect(chrome.idle.end == .closes(at: chrome.idle.lastTouch + 60))
        // The two pods are next to one another, and the pointer goes from one to the other.
        chrome.panel = nil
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

    /// The pods have faded, and there would be nothing for VoiceOver to go to.
    @Test func turningOnVoiceOverBringsThePodsBack() async {
        let chrome = CanvasChrome(patience: .init(fades: 0.05))
        defer { chrome.close() }
        chrome.isSpoken = false
        chrome.touch()
        await eventually { !chrome.isVisible }
        chrome.isSpoken = true
        #expect(chrome.isVisible && chrome.idle.end == .never)
        // They go again when it is off.
        chrome.isSpoken = false
        #expect(chrome.idle.end == .fades(at: chrome.idle.lastTouch + 0.05))
    }

    // MARK: - In the app

    private func app() -> (app: AppState, clean: () -> Void) {
        let name = "CanvasChromeTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.set("demo", forKey: "sourceKind")
        return (AppState.madeUp(store), { UserDefaults.standard.removePersistentDomain(forName: name) })
    }

    /// The Director leaves the canvas alone while somebody chooses, in whichever window. The render loop hands it this
    /// before every frame, and `DirectorTests` has what comes of it.
    @Test(arguments: [CanvasChrome.Panel.gallery, .options])
    func theDirectorWaitsWhileSomethingIsOpen(panel: CanvasChrome.Panel) {
        let (app, clean) = app()
        defer { clean() }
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
        let (app, clean) = app()
        defer { clean() }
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
        let (app, clean) = app()
        defer { clean() }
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
        let (app, clean) = app()
        defer { clean() }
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
