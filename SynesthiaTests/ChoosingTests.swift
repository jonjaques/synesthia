import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Synesthia

/// What is over the canvas in a real window: whatever can be clicked works from the keyboard as well, VoiceOver has a
/// name for it, and what somebody has set is still so at the next launch.
@Suite(.serialized)
struct ChoosingTests {
    /// What an app has stored, from one launch to the next.
    private final class Store {
        let defaults = OwnDefaults(["sourceKind": "demo", "hasSeenWelcome": true, "director": true])

        /// The Demo Track is open and paused, and would play into memory.
        func launch() throws -> AppState { try open(AppState.madeUp(defaults)) }

        /// The same with another way in for the sound, or none.
        func open(_ app: AppState) throws -> AppState {
            try #require(app.source(for: .demo) as? FileSource).load(url: #require(DemoTrack.url))
            return app
        }
    }

    private typealias Key = ChromeStage.Key

    private func open(_ panel: CanvasChrome.Panel, on stage: ChromeStage) async throws {
        stage.chrome.panel = panel
        await eventually { stage.hasFocus }
    }

    // MARK: - The gallery

    /// One is hidden and one is marked with the keys, and both are still so after a restart, as is the one that was
    /// picked.
    @Test func whatIsSetInTheGalleryIsThereAfterARestart() async throws {
        let store = Store()
        let ids = VisualizerRegistry.shared.all.map(\.id)
        do {
            let app = try store.launch()
            #expect(app.director.isOn && app.director.favorites.isEmpty && app.director.hidden.isEmpty)
            let stage = ChromeStage(app)
            try await open(.gallery, on: stage)
            for key in [Key.right, "f", Key.right, "h", Key.right, Key.enter] { try await stage.press(key) }
            #expect(app.director.favorites == [ids[1]] && app.director.hidden == [ids[2]])
            // It is on the canvas, stays there, and the gallery is still open for another one.
            #expect(app.visualizerID == ids[3] && !app.director.isOn && stage.chrome.panel == .gallery)
            try await stage.press(Key.enter)
            #expect(stage.chrome.panel == nil && app.visualizerID == ids[3])
        }

        let app = try store.launch()
        #expect(app.director.favorites == [ids[1]] && app.director.hidden == [ids[2]])
        #expect(app.visualizerID == ids[3] && !app.director.isOn)
        // The favorite is in front by now, and what was set can be taken back.
        let stage = ChromeStage(app)
        try await open(.gallery, on: stage)
        #expect(try await stage.pictures().map(\.label).first == name(ids[1]))
        try await stage.press("f")
        #expect(app.director.favorites == [ids[1], ids[3]])
        for key in [Key.left, "H", Key.escape] { try await stage.press(key) }
        #expect(app.director.hidden.isEmpty && stage.chrome.panel == nil)
        #expect(try store.launch().director.hidden.isEmpty)
    }

    /// The Director has brought one on that somebody likes. Return or a click on it in the gallery keeps it, now and at the
    /// next launch, as the menu bar does (`keep-the-one-that-is-on`).
    @Test(arguments: [false, true])
    func theOneThatIsOnCanBeKept(withTheKeys: Bool) async throws {
        let store = Store()
        let app = try store.launch()
        app.directVisualizer("tunnel")
        let stage = ChromeStage(app)
        try await open(.gallery, on: stage)
        #expect(app.director.isOn)
        if withTheKeys {
            try await stage.press(Key.enter)
        } else {
            let picture = try #require(await stage.pictures().first { $0.label == name("tunnel") })
            try await stage.click(at: CGPoint(x: picture.frame.midX, y: picture.frame.midY))
        }
        await eventually { stage.chrome.panel == nil }
        #expect(!app.director.isOn && app.visualizerID == "tunnel")
        #expect(try store.launch().visualizerID == "tunnel")
    }

    private func name(_ id: String) -> String { VisualizerRegistry.shared.descriptor(id: id)!.name }

    /// With a modifier they belong to the menu bar.
    @Test func keysWithCommandAreNotForTheGallery() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app)
        try await open(.gallery, on: stage)
        for modifier: NSEvent.ModifierFlags in [.command, .option, .control] {
            for key in ["f", "h", Key.enter] { try await stage.press(key, modifier) }
        }
        #expect(
            app.director.favorites.isEmpty && app.director.hidden.isEmpty && stage.chrome.panel == .gallery)
    }

    /// VoiceOver finds all of them, with what is special about each, and can do all that the keys can.
    @Test func voiceOverReadsTheGallery() async throws {
        let app = try Store().launch()
        app.director.setFavorite("aurora", true)
        app.director.setHidden("bars", true)
        let stage = ChromeStage(app)
        try await open(.gallery, on: stage)
        let pictures = try await stage.pictures()
        #expect(Set(pictures.map(\.label)) == Set(VisualizerRegistry.shared.all.map(\.name)))
        func picture(_ id: String) throws -> ChromeStage.Element {
            try #require(pictures.first { $0.label == name(id) })
        }
        let on = try picture(app.visualizerID)
        #expect(on.isSelected && on.value == "On" && pictures.filter(\.isSelected).count == 1)
        #expect(try picture("aurora").value == "Favorite" && picture("bars").value == "Hidden")
        #expect(try Set(picture("aurora").actions.map(\.name)) == ["Remove from Favorites", "Hide"])
        #expect(try Set(picture("bars").actions.map(\.name)) == ["Favorite", "Don't Hide"])

        try picture("bars").act("Don't Hide")
        try picture("holidays").act("Favorite")
        try picture("holidays").press()
        #expect(app.director.hidden.isEmpty && app.director.favorites == ["aurora", "holidays"])
        #expect(app.visualizerID == "holidays")
    }

    /// F, H and Return do what they do once, however long somebody rests on the key. An arrow goes on.
    @Test func aKeyThatIsHeldDownDoesOneThing() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app)
        let ids = VisualizerRegistry.shared.all.map(\.id)
        try await open(.gallery, on: stage)
        try await stage.press(Key.right, repeats: 2)
        for repeats in [1, 4] {
            for key in ["f", "h"] { try await stage.press(key, repeats: repeats) }
            let set: Set = repeats == 1 ? [ids[3]] : []
            #expect(app.director.favorites == set && app.director.hidden == set)
        }
        // The first press picks it, and one more would close the gallery.
        try await stage.press(Key.enter, repeats: 3)
        #expect(app.visualizerID == ids[3] && stage.chrome.panel == .gallery)
    }

    /// Every key counts as a movement, and so does a click or scrolling under a pointer that lies still. Without any the
    /// gallery closes after a minute, which `CanvasChromeTests` has.
    @Test func theGalleryKnowsThatSomebodyUsesIt() async throws {
        // So small that the pictures scroll.
        let stage = try ChromeStage(Store().launch(), size: CGSize(width: 480, height: 480))
        try await open(.gallery, on: stage)
        let picture = try #require(await stage.pictures(atLeast: 4).dropFirst().first).frame
        let deeds: [() async throws -> Void] = [
            { try await stage.press(Key.right) }, { try await stage.press("f") },
            { try await stage.click(at: CGPoint(x: picture.midX, y: picture.midY)) },
            { try stage.scroll(by: 40) },
        ]
        for deed in deeds {
            let last = stage.chrome.idle.lastTouch
            try await deed()
            await eventually { stage.chrome.idle.lastTouch > last }
        }
        #expect(stage.chrome.panel == .gallery && !stage.app.director.isOn)
    }

    /// The pointer over the pictures and beside them. That it doesn't hold the gallery is up to `ChromeIdle`.
    @Test func theGalleryKnowsWhereThePointerIs() async throws {
        let stage = try ChromeStage(Store().launch())
        try await open(.gallery, on: stage)
        let picture = try #require(await stage.pictures().first).frame
        #expect(!stage.chrome.idle.isHeld)
        try await stage.move(to: CGPoint(x: picture.midX, y: picture.midY))
        await eventually { stage.chrome.idle.isHeld }
        // Above it is the canvas, and beyond that another window.
        try await stage.move(to: CGPoint(x: picture.midX, y: 500))
        await eventually { !stage.chrome.idle.isHeld }
        try await stage.move(to: CGPoint(x: picture.midX, y: picture.midY))
        await eventually { stage.chrome.idle.isHeld }
        try await stage.leave()
        await eventually { !stage.chrome.idle.isHeld }
        #expect(stage.chrome.panel == .gallery)
    }

    /// As many as there will be, in the real view. They are where the keys say they are: a row further down is right below,
    /// and every one that the keys are on is on the screen, also where the pictures scroll.
    @Test(arguments: [CGSize(width: 480, height: 480), CGSize(width: 900, height: 600)])
    func theKeysGoWhereThePicturesAre(size: CGSize) async throws {
        let app = try Store().launch()
        let real = VisualizerRegistry.shared.all
        let many = (1...22).map { number in
            let like = real[number % real.count]
            return VisualizerDescriptor(
                id: "v\(number)", name: "Number \(number)", tagline: like.tagline, palette: like.palette,
                ownColors: like.ownColors, energy: like.energy, isBright: like.isBright, options: [],
                make: like.make)
        }
        let stage = ChromeStage(app, size: size, gallery: many)
        await eventually { stage.hasFocus }
        func pictures() async throws -> [ChromeStage.Element] {
            try await stage.elements().filter { $0.role == .button && $0.label.hasPrefix("Number") }
        }
        // They come in three at a time. Where they scroll, only those that can be seen exist.
        var all = try await pictures()
        for _ in 0..<50 where all.count < (size.width < 500 ? 8 : 22) { all = try await pictures() }
        let first = try #require(all.first { $0.label == "Number 1" })
        let columns = all.filter { abs($0.frame.minY - first.frame.minY) < 1 }.count
        #expect(columns > 1 && columns < 22)

        /// Marks the one that the keys are on, which is how a test finds out which one that is.
        func here() async throws -> (number: Int, frame: CGRect) {
            let before = app.director.favorites
            try await stage.press("f")
            let id = try #require(app.director.favorites.symmetricDifference(before).first)
            // It may have to scroll there, and one that is far away doesn't exist before that.
            var picture: ChromeStage.Element?
            for _ in 0..<50 {
                picture = try await pictures().first { $0.label == "Number \(id.dropFirst())" }
                if let picture, CGRect(origin: .zero, size: size).contains(picture.frame) { break }
            }
            return (try #require(Int(id.dropFirst())), try #require(picture, "\(id)").frame)
        }
        var last = try await here()
        #expect(last.number == 1)
        for (key, step) in [
            (Key.right, 1), (Key.down, columns), (Key.left, -1), (Key.down, columns), (Key.up, -columns),
        ] {
            try await stage.press(key)
            let now = try await here()
            #expect(now.number == last.number + step, "from \(last.number) to \(now.number)")
            #expect(CGRect(origin: .zero, size: size).contains(now.frame))
            if size.width > 500, abs(step) > 1 {
                #expect(abs(now.frame.midX - last.frame.midX) < 1 && now.frame.midY != last.frame.midY)
            }
            last = now
        }
    }

    /// The eye is where it is whether or not the pointer or the keys are on the picture. If the heart took its place, a
    /// click on the eye would make a favorite of a visualizer that somebody wants back.
    @Test(arguments: [false, true])
    func aClickOnTheEyeIsAboutTheEye(isSelected: Bool) async throws {
        let app = try Store().launch()
        app.director.setHidden("tunnel", true)
        app.director.setFavorite("aurora", true)
        let stage = ChromeStage(app)
        try await open(.gallery, on: stage)
        // Aurora is in front, then Nebula, which is on, and then the Tunnel.
        if isSelected { try await stage.press(Key.right) }
        let pictures = try await stage.pictures()
        #expect(pictures.prefix(3).map(\.label) == ["aurora", "nebula", "tunnel"].map(name))
        try await stage.click(at: CGPoint(x: pictures[2].frame.minX + 17, y: pictures[2].frame.maxY - 17))
        await eventually { app.director.hidden.isEmpty }
        #expect(app.director.favorites == ["aurora"])
        try await stage.click(at: CGPoint(x: pictures[0].frame.maxX - 17, y: pictures[0].frame.maxY - 17))
        await eventually { app.director.favorites.isEmpty }
        #expect(app.director.hidden.isEmpty && app.visualizerID == "nebula")
        // And one between the two picks it.
        try await stage.click(at: CGPoint(x: pictures[2].frame.midX, y: pictures[2].frame.midY))
        await eventually { app.visualizerID == "tunnel" }
        #expect(stage.chrome.panel == .gallery)
    }

    // MARK: - Names

    /// In a small window and in a large one, with the gallery and without.
    @Test(arguments: [480.0, 900, 1440], [false, true])
    func everythingHasAName(width: Double, isOpen: Bool) async throws {
        let stage = try ChromeStage(Store().launch(), size: CGSize(width: width, height: 0.7 * width))
        if isOpen {
            try await open(.gallery, on: stage)
            _ = try await stage.pictures(atLeast: 1)
        }
        let elements = try await stage.elements()
        let controls = elements.filter { ![.group, .scrollArea, .staticText, nil].contains($0.role) }
        // SwiftUI has a group of its own inside of the scroll view.
        let unnamed = controls.filter { $0.label.isEmpty && $0.role?.rawValue != "AXOpaqueProviderGroup" }
        #expect(unnamed.isEmpty, "\(unnamed)")
        let names = Set(controls.map(\.label))
        if isOpen {
            #expect(names.isSuperset(of: ["Close", "Change with the Music"]))
        } else {
            #expect(names == ["Timeline", "Play", "Source", "Visualizer", "Options", "Enter full screen"])
        }
    }

    @Test func everySliderOfTheOptionsHasAName() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app, showing: OptionsPanel())
        let elements = try await stage.elements()
        let descriptor = try #require(VisualizerRegistry.shared.descriptor(id: app.visualizerID))
        let sliders = elements.filter { $0.role == .slider }
        #expect(sliders.map(\.label) == ["Sensitivity", "Speed"] + descriptor.options.map(\.name))
        #expect(elements.filter { $0.role == .button && $0.label.isEmpty }.isEmpty)
        let palette = "\(Palettes.names[descriptor.palette]) palette"
        #expect(elements.contains { $0.label == palette && $0.isSelected })
    }

    // MARK: - In small windows

    /// The card for a missing permission has all of its words and both of its buttons, and no pod lies on top of it. It goes
    /// while the gallery is open.
    @Test(
        arguments: PrivacyPermission.allCases,
        [CGSize(width: 460, height: 380), CGSize(width: 480, height: 480), CGSize(width: 900, height: 600)])
    func nothingLiesOnTheCard(permission: PrivacyPermission, size: CGSize) async throws {
        let store = Store()
        let isTap = permission == .systemAudio
        store.defaults.set(
            (isTap ? AudioSourceKind.systemAudio : .inputDevice).rawValue, forKey: "sourceKind")
        let app = try store.open(
            .madeUp(store.defaults, allowsMicrophones: { false }, openTap: { QuietTap($0, $1) }))
        app.toggleSource()
        if isTap {
            await eventually { app.isLive }
            let tap = try #require(app.source(for: .systemAudio) as? SystemAudioTap)
            tap.onHearing?(
                .silence(
                    .init(
                        request: .allButThisApp, appsPlaying: ["com.apple.Music"], playerIsPlaying: true)))
        }
        await eventually { app.blockedPermission == permission }
        let stage = ChromeStage(app, size: size)
        let elements = try await stage.elements()
        func frame(_ label: String) throws -> CGRect {
            try #require(elements.first { $0.label == label || $0.value == label }, "\(label)").frame
        }
        let card = try [
            permission.actionTitle, permission.explanation, "Open System Settings…", "Try Again",
        ].map(frame)
        // The pod says why, and what to do is in the card and nowhere else.
        let why = isTap ? "Can't hear your Mac" : "No microphone access"
        #expect(elements.contains { ($0.label + $0.value).hasPrefix(why) }, "\(elements)")
        #expect(!elements.contains { $0.label == "Listen" } && !app.isHearing)
        let pods = try ["Source", "Visualizer", "Options"].map(frame)
        for part in card {
            #expect(CGRect(origin: .zero, size: size).insetBy(dx: 16, dy: 12).contains(part), "\(part)")
            #expect(part.minY > pods.map(\.maxY).max()! + 12, "\(part) and \(pods)")
        }
        try await open(.gallery, on: stage)
        #expect(try await stage.elements().contains { $0.label == "Try Again" } == false)
    }

    /// On top of one another both pods are as wide as the window lets them be.
    @Test(arguments: [460.0, 700])
    func bothPodsAreEquallyWide(width: Double) async throws {
        let stage = try ChromeStage(Store().launch(), size: CGSize(width: width, height: 480))
        let elements = try await stage.elements()
        func frame(_ label: String) throws -> CGRect {
            try #require(elements.first { $0.label == label }).frame
        }
        let ends = try (frame("Source").maxX, frame("Enter full screen").maxX)
        #expect(abs(ends.0 - ends.1) < 12, "\(ends)")
        let starts = try (frame("Timeline").minX, frame("Visualizer").minX)
        #expect(starts.0 - starts.1 > 40 && starts.0 - starts.1 < 70, "\(starts)")
        #expect(try frame("Source").minX > frame("Timeline").maxX)
    }

    /// Where nobody knows what is playing, the pod says what to do before it says where the sound comes from. VoiceOver
    /// always hears both. That a wide pod writes the Source only once, at the button for it, takes a look at it.
    @Test(arguments: [460.0, 900])
    func thePodSaysWhatToDoFirst(width: Double) async throws {
        let store = Store()
        store.defaults.set("systemAudio", forKey: "sourceKind")
        let stage = try ChromeStage(store.launch(), size: CGSize(width: width, height: 600))
        let elements = try await stage.elements()
        #expect(elements.contains { ($0.label + $0.value).hasPrefix("Not listening") }, "\(elements)")
        #expect(elements.contains { $0.label == "Listen" && $0.role == .button })
        #expect(stage.app.heard.symbol != stage.app.sourceKind.symbol)
    }

    /// A browser plays, and says nowhere what. The pod asks for music as long as it is quiet, and not while the canvas moves
    /// to some. Nobody tells it when that changes (`pod-says-play-something-while-it-plays`).
    @Test func thePodSaysThatItHearsSomething() async throws {
        // Not for the first time. That one changes something that the pod is told about.
        let stage = AppStage(OwnStore(.systemAudio, ["hasHeardSystemAudio": true]))
        let app = stage.app
        app.toggleSource()
        await eventually { stage.isOn(.systemAudio) }
        // Without the rest of the chrome, which is drawn again whenever the pods come and go.
        let song = HeardSong(
            given: app.heard, palette: PaletteSwatch(palette: Palettes.prism), showsAlbum: true,
            showsSource: true, timelineWidth: 200, isVisible: true)
        let chrome = ChromeStage(
            app,
            showing: VStack {
                song
                // `elements` waits for something with a name.
                Button("A button") {}
            })
        func says(_ words: String) async throws -> Bool {
            try await chrome.elements().contains { ($0.label + $0.value).hasPrefix(words) }
        }
        #expect(try await says("Play something on your Mac"))
        // It goes on, or it would be quiet again after four seconds. A tap that was silent for long is another one.
        let music = Task { [taps = stage.taps] in
            while !Task.isCancelled {
                taps.opened.last?.feed.write(
                    [Float](repeating: 0.5, count: 4_096), channels: 1, at: 1_000)
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { music.cancel() }
        await eventually { (try? await says("Listening to your Mac")) == true }
        #expect(app.heard.title == "Listening to your Mac" && !app.heard.isNamed)
    }

    /// As soon as the two pods are next to one another there is room for the longest sentence that says what to do, and it
    /// isn't cut off in the middle of what to play it in.
    @Test func theLongestSentenceFitsNextToThePicture() async throws {
        let store = Store()
        store.defaults.set("systemAudio", forKey: "sourceKind")
        store.defaults.set(SystemAudioScope.players.rawValue, forKey: "systemAudioScope")
        let app = try store.open(.madeUp(store.defaults, openTap: { QuietTap($0, $1) }))
        app.toggleSource()
        await eventually { app.isLive }
        try #require(app.isLive && app.isHearing)
        var widths: [CGFloat] = []
        for width in [CanvasControls.oneRow, 1_600] {
            let stage = ChromeStage(app, size: CGSize(width: width, height: 600))
            let elements = try await stage.elements()
            let sentence = try #require(
                elements.first { ($0.label + $0.value).hasPrefix("Play something in Music or Spotify") })
            widths.append(sentence.frame.width)
            let isInARow = try #require(elements.first { $0.label == "Visualizer" }).frame.minX
            #expect(isInARow > sentence.frame.maxX)
        }
        #expect(widths[0] == widths[1], "\(widths)")
    }

    /// The output has gone while the Demo Track played. A file is played and not listened to, so what helps is Play.
    @Test func aFileThatStopsSaysWhatToPress() async throws {
        let app = try Store().launch()
        app.togglePlay()
        await eventually { app.isLive }
        let source = try #require(app.source(for: .demo) as? FileSource)
        await source.stop()
        source.onStopped?()
        #expect(app.statusMessage?.contains("press Play") == true)
        #expect(app.statusMessage?.contains("⌘L") == false && !app.isLive)
    }

    // MARK: - The timeline

    /// Real clicks on the marks of the line as it is drawn, in windows from the smallest to a large one, and then one
    /// between two marks. Each window has every other mark, so every mark has its turn below and above 860 points, where
    /// the pods change places.
    @Test(arguments: [(480.0, 0), (800, 1), (900, 0), (2560, 1)])
    func aClickOnTheLineGoesThere(width: Double, first: Int) async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app, size: CGSize(width: width, height: 0.65 * width))
        let map = try #require(app.songOnTimeline(at: 0)).map
        let timeline = SongTimeline(map)
        let whole = try #require(await stage.elements().first { $0.label == "Timeline" }).frame
        let line = SongTimelineView.lineWidth(in: whole.width, length: map.length)
        #expect(line > 100 && line < 520, "\(whole)")
        func click(on position: Double, beside points: Double) async throws {
            let x = whole.minX + timeline.fraction(of: position) * line + points
            try await stage.click(
                at: CGPoint(x: min(max(x, whole.minX + 1), whole.minX + line - 1), y: whole.midY))
        }
        /// Ends the test if it doesn't, because every other click would wait as long as this one.
        func arrives(at position: Double, within seconds: Double) async throws {
            func isThere() -> Bool {
                app.songOnTimeline(at: 0).map { abs($0.position - position) < seconds } ?? false
            }
            await eventually { isThere() }
            try #require(isThere())
        }
        for (index, mark) in timeline.marks.enumerated().reversed() where index % 2 == first {
            try await click(on: mark.position, beside: index % 4 < 2 ? 2 : -2)
            try await arrives(at: mark.position, within: 0.1)
        }
        // The widest gap has room for a place that no mark is near.
        let gap = try #require(
            zip(timeline.marks, timeline.marks.dropFirst()).max {
                $0.1.position - $0.0.position < $1.1.position - $1.0.position
            })
        let place = (gap.0.position + gap.1.position) / 2
        try await click(on: place, beside: 0)
        try await arrives(at: place, within: 1)
        #expect(stage.chrome.panel == nil)
    }

    /// The Demo Track needs no permission, and its timeline is a slider that steps from mark to mark.
    @Test func voiceOverGoesAlongTheTimeline() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app)
        func position() throws -> Double { try #require(app.songOnTimeline(at: 0)).position }
        func timeline() async throws -> ChromeStage.Element {
            try #require(await stage.elements().first { $0.label == "Timeline" })
        }
        let marks = SongTimeline(try #require(app.songOnTimeline(at: 0)).map).marks
        let first = try await timeline()
        #expect(first.role == .slider && first.value == "0:00 of 2:01, Section 1 of 9")
        #expect(first.actions.map(\.name) == marks.map { String(localized: SongTimeline.action(for: $0)) })

        // VoiceOver stays on it all the time.
        for mark in marks.dropFirst() {
            try first.step(up: true)
            await eventually { (try? position()) == mark.position }
        }
        try first.step(up: false)
        await eventually { (try? position()) == marks[marks.count - 2].position }
        let drop = try #require(marks.first { $0.kind == .drop })
        try await timeline().act(String(localized: SongTimeline.action(for: drop)))
        await eventually { (try? position()) == drop.position }
        #expect(try await timeline().value.hasPrefix("0:30 of 2:01"))
    }

    /// Somebody goes through the pods with the keys and moves no pointer. Whatever has faded comes back with the first
    /// one, wherever in the pods it is, or the music would go somewhere with nothing to be seen.
    @Test func aKeyInThePodsBringsThemBack() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app, takesKeys: true)
        let marks = SongTimeline(try #require(app.songOnTimeline(at: 0)).map).marks.map(\.position)
        await eventually { stage.chrome.idle.hasFocus }
        let keys: [(String, NSEvent.ModifierFlags, Double)] = [
            (Key.tab, [], 0), (Key.right, [], marks[1]), (Key.right, .shift, marks[1] + 5),
            (Key.left, .shift, marks[1]), (Key.left, [], 0),
        ]
        for (key, modifier, place) in keys {
            try await fade(stage)
            try await stage.press(key, modifier)
            #expect(stage.chrome.isVisible)
            await eventually { app.songOnTimeline(at: 0).map { abs($0.position - place) < 0.001 } ?? false }
        }
    }

    /// The music goes on while the pods are away and nobody draws the line. A step begins where it is by then.
    @Test func aKeyGoesOnFromWhereTheMusicIsNow() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app, takesKeys: true)
        let marks = SongTimeline(try #require(app.songOnTimeline(at: 0)).map).marks.map(\.position)
        await eventually { stage.chrome.idle.hasFocus }
        try await fade(stage)
        await app.jump(to: marks[4] + 3)
        #expect(!stage.chrome.isVisible)
        try await stage.press(Key.right)
        await eventually { app.songOnTimeline(at: 0).map { abs($0.position - marks[5]) < 0.001 } ?? false }
    }

    /// Lets the pods fade, as they do when nobody does anything, and gives them all the time in the world after that.
    private func fade(_ stage: ChromeStage) async throws {
        stage.chrome.patience = .init(fades: 0.01, fadesFromKeys: 0.01)
        stage.chrome.touch()
        await eventually { !stage.chrome.isVisible }
        try #require(!stage.chrome.isVisible)
        stage.chrome.patience = .init(fades: 600, fadesFromKeys: 600)
    }

    /// What the Playback menu does with its keys, wherever the focus is. The pods come up for it, so that somebody sees
    /// where the music went.
    @Test func theMenuBarGoesAlongTheTimeline() async throws {
        let app = try Store().launch()
        let stage = ChromeStage(app)
        let map = try #require(app.songOnTimeline(at: 0)).map
        func go(_ step: SongTimeline.Step, to place: Double) async throws {
            #expect(abs(try #require(app.place(step)) - place) < 0.001)
            try await fade(stage)
            #expect(app.go(step))
            #expect(stage.chrome.isVisible)
            await eventually { app.songOnTimeline(at: 0).map { abs($0.position - place) < 0.001 } ?? false }
        }
        for drop in map.drops { try await go(.nextDrop, to: drop) }
        // And from the last one to the first.
        try await go(.nextDrop, to: map.drops[0])
        let marks = SongTimeline(map).marks.map(\.position)
        let first = try #require(marks.firstIndex(of: map.drops[0]))
        try await go(.next, to: marks[first + 1])
        try await go(.previous, to: marks[first])
        try await go(.forward, to: marks[first] + 5)
        try await go(.back, to: marks[first])
    }

    #if PLAYER_INTEGRATION
    /// The fullest that the two pods can be: a Player with its buttons, and a song with a timeline. In the narrowest window
    /// that has them next to one another neither is cut off, and without a timeline all of the title is there.
    @Test func bothPodsFitNextToOneAnother() async throws {
        let song = try StageSong(TestSong(name: "house"))
        let stage = await MemoryStage(connected: [.music])
        try stage.remember(song, TestSong(name: "house").map())
        func elements(_ width: CGFloat) async throws -> [ChromeStage.Element] {
            try await ChromeStage(stage.app, size: CGSize(width: width, height: 600)).elements()
        }
        func frame(_ name: String, in elements: [ChromeStage.Element]) throws -> CGRect {
            try #require(elements.first { $0.label.hasPrefix(name) }, "\(name)").frame
        }
        stage.begin(song)
        let title = "The title of house"
        let narrow = try await frame(title, in: elements(CanvasControls.oneRow)).width
        let wide = try await frame(title, in: elements(1_600)).width
        #expect(abs(narrow - wide) <= 1, "\(narrow) and \(wide)")

        await stage.go(on: 14)
        stage.pause(song)
        await stage.go(on: 1)
        let row = try await elements(CanvasControls.oneRow)
        let names = [
            title, "Timeline", "Previous track", "Play", "Next track", "Source", "Visualizer", "Options",
        ]
        let frames = try (names + ["Enter full screen"]).map { try frame($0, in: row) }
        for (one, next) in zip(frames.dropFirst(), frames.dropFirst(2)) { #expect(one.maxX <= next.minX) }
        #expect(frames.map(\.minX).min()! >= chromeMargin)
        #expect(frames.map(\.maxX).max()! <= CanvasControls.oneRow - chromeMargin)
        #expect(frames[1].width >= 120)
    }
    #endif

    // MARK: - The menu bar

    /// Whoever rests on ⌘G doesn't want the gallery to open and close thirty times a second. The app around these tests
    /// has the real menu, and it gets its keys as macOS sends them.
    @Test func aMenuKeyThatIsHeldDownDoesOneThing() async throws {
        await eventually { AppState.shared.frontCanvas != nil }
        let canvas = try #require(AppState.shared.frontCanvas)
        defer { canvas.panel = nil }
        func press(isRepeat: Bool) async throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                    characters: "g", charactersIgnoringModifiers: "g", isARepeat: isRepeat, keyCode: 5))
            NSApp.postEvent(event, atStart: false)
            // One of our own behind it says when it is done.
            let last = try #require(
                NSEvent.otherEvent(
                    with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, subtype: 0, data1: 1_507, data2: 0))
            var isDone = false
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) {
                if $0.data1 == 1_507 { isDone = true }
                return $0
            }
            defer { monitor.map(NSEvent.removeMonitor) }
            NSApp.postEvent(last, atStart: false)
            await eventually { isDone }
        }
        #expect(canvas.panel == nil)
        for (isRepeat, panel) in [
            (true, nil), (false, .gallery), (true, .gallery), (true, .gallery), (false, nil), (true, nil),
        ] as [(Bool, CanvasChrome.Panel?)] {
            try await press(isRepeat: isRepeat)
            #expect(canvas.panel == panel)
        }
    }
}
