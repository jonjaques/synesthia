import AppKit
import Testing

@testable import Synesthia

/// Who is in the gallery, what its keys do and how large its pictures are, for up to 22 visualizers, which is all
/// there are. `ChoosingTests` has the real thing in a window.
nonisolated struct GalleryTests {
    private static let ids = (1...22).map { "v\($0)" }

    private static func gallery(
        columns: Int = 8, favorites: Set<String> = [], on current: String = "v1"
    ) -> Gallery {
        var gallery = Gallery(all: ids, favorites: favorites, on: current)
        gallery.columns = columns
        return gallery
    }

    // MARK: - The order

    @Test func favoritesAreInFront() {
        let gallery = Self.gallery(favorites: ["v20", "v3", "gone"], on: "v5")
        #expect(gallery.ids.prefix(4) == ["v3", "v20", "v1", "v2"] && Set(gallery.ids) == Set(Self.ids))
        // It begins with the one that is on.
        #expect(gallery.selected == "v5")
    }

    @Test func oneThatIsNotThereIsNoProblem() {
        var gallery = Self.gallery(on: "gone")
        #expect(gallery.selected == "v1")
        gallery.select("gone")
        #expect(gallery.selected == "v1")
        var empty = Gallery(all: [], favorites: [], on: "v1")
        #expect(empty.selected == nil)
        for key in [Gallery.Key.left, .right, .up, .down, .first, .last, .pick, .favorite, .hide] {
            #expect(empty.press(key, on: "v1") == nil && empty.selected == nil)
        }
        #expect(empty.press(.close, on: "v1") == .close)
    }

    // MARK: - Keys

    @Test func theArrowsMoveInTwoDirections() {
        var gallery = Self.gallery()
        func press(_ keys: Gallery.Key...) -> String? {
            for key in keys { #expect(gallery.press(key, on: "v1") == nil) }
            return gallery.selected
        }
        #expect(press(.right, .right) == "v3" && press(.down) == "v11" && press(.left) == "v10")
        // From the end of a row into the next, and back.
        #expect(press(.up, .last, .first) == "v1" && press(.left) == "v1")
        for _ in 0..<7 { _ = press(.right) }
        #expect(gallery.selected == "v8" && press(.right) == "v9" && press(.left) == "v8")
        // The last row only has six.
        #expect(press(.down) == "v16" && press(.down) == "v22" && press(.down) == "v22")
        #expect(press(.right) == "v22" && press(.up) == "v14")
    }

    /// Everybody can be reached with the arrows alone, however many there are in a row.
    @Test(arguments: 1...22)
    func everybodyCanBeReached(columns: Int) {
        for id in Self.ids {
            var gallery = Self.gallery(columns: columns)
            for _ in 0..<22 where gallery.cursor + columns <= Self.ids.firstIndex(of: id)! {
                _ = gallery.press(.down, on: "v1")
            }
            for _ in 0..<22 where gallery.selected != id { _ = gallery.press(.right, on: "v1") }
            #expect(gallery.selected == id)
        }
    }

    @Test func everyOtherKeyIsAboutTheOneInFocus() {
        var gallery = Self.gallery(on: "v2")
        // The Director may have brought it on, so the app has to hear that somebody wants to keep it.
        #expect(gallery.press(.pick, on: "v2") == .keep("v2"))
        _ = gallery.press(.right, on: "v2")
        #expect(gallery.press(.pick, on: "v2") == .pick("v3"))
        // Once more, and it goes.
        #expect(gallery.press(.pick, on: "v3") == .keep("v3"))
        #expect(gallery.press(.favorite, on: "v3") == .toggleFavorite("v3"))
        #expect(gallery.press(.hide, on: "v3") == .toggleHidden("v3"))
        #expect(gallery.press(.close, on: "v3") == .close)
        // The pointer has moved it.
        gallery.select("v9")
        #expect(gallery.press(.hide, on: "v3") == .toggleHidden("v9"))
        #expect(gallery.pick("v9", on: "v3") == .pick("v9") && gallery.pick("v3", on: "v3") == .keep("v3"))
    }

    /// An arrow key goes on for as long as it is held down. The others would do the opposite of what they have just done.
    @Test func onlyTheArrowsRepeat() {
        var gallery = Self.gallery(on: "v2")
        for key in [Gallery.Key.pick, .favorite, .hide, .close] {
            #expect(gallery.press(key, on: "v1", isRepeat: true) == nil && gallery.selected == "v2")
        }
        for (key, id) in [(Gallery.Key.right, "v3"), (.down, "v11"), (.left, "v10"), (.up, "v2")] {
            #expect(gallery.press(key, on: "v1", isRepeat: true) == nil && gallery.selected == id)
        }
    }

    // MARK: - The layout

    private static let windows = [(900, 600), (1_280, 720), (1_440, 900), (2_560, 1_440)].map(CGSize.init)

    /// Every window from the smallest there can be, in steps of a finger's width.
    private static let allWindows = stride(from: 460.0, through: 2_560, by: 20).flatMap { width in
        stride(from: 380.0, through: 1_440, by: 20).map { CGSize(width: width, height: $0) }
    }

    /// Nobody sits alone in the last row as long as there is another way, because that looks like a mistake.
    @Test(arguments: windows)
    func nobodySitsAlone(window: CGSize) {
        for count in 2...22 {
            let grid = GalleryLayout(count: count, window: window).grid
            let last = count - grid.columns * (grid.rows - 1)
            #expect(grid.rows == 1 || last > 1, "\(count) in \(window): \(grid)")
        }
    }

    /// The six of today never lie as five and one, unless they scroll. Two rows of three with smaller pictures fit
    /// wherever that would.
    @Test func everyRowOfTheSixIsFull() {
        for window in Self.allWindows {
            let grid = GalleryLayout(count: 6, window: window).grid
            #expect(grid.scrolls || 6 % grid.columns == 0, "\(window): \(grid)")
            // They only scroll where even that would make them too small.
            if grid.scrolls { #expect(window.height < 460, "\(window)") }
        }
    }

    /// From 900 points of width on they are in one row, although two would be larger, because that covers twice as much
    /// of the canvas.
    @Test(arguments: [
        (900, 600, 131), (1_000, 700, 148), (1_100, 700, 165), (1_440, 900, 220), (2_560, 1_440, 220),
    ])
    func sixAreInOneRow(width: CGFloat, height: CGFloat, picture: CGFloat) {
        let layout = GalleryLayout(count: 6, window: CGSize(width: width, height: height))
        #expect(layout.grid.rows == 1 && layout.grid.columns == 6 && layout.grid.cell.width == picture)
        #expect(layout.size.height < 0.33 * height)
    }

    @Test(arguments: windows)
    func allOfThemAreOnTheScreen(window: CGSize) {
        for count in 1...22 {
            let layout = GalleryLayout(count: count, window: window)
            let grid = layout.grid
            #expect(
                !grid.scrolls && grid.columns * grid.rows >= count && grid.columns * (grid.rows - 1) < count)
            #expect(grid.visibleHeight == grid.size.height && grid.size.width <= layout.width)
            // To tell them apart they have to be about as large as an icon in the Finder at least.
            #expect(grid.cell.width >= 96 && grid.cell.width <= 220)
            #expect(abs(grid.cell.width / grid.cell.height - 1.6) < 0.02)
        }
    }

    /// There is always some canvas to judge a pick by, and the header has the room that it says it has.
    @Test(arguments: [6, 22])
    func itLeavesRoomForTheCanvas(count: Int) {
        for window in Self.allWindows {
            let layout = GalleryLayout(count: count, window: window)
            #expect(layout.size.width <= window.width - 32, "\(window): \(layout)")
            #expect(layout.size.height <= 0.64 * window.height + 0.001, "\(window): \(layout)")
            #expect(layout.width >= layout.header.width)
            // The name begins where the pictures do, unless they are too narrow for it and the switch.
            #expect(
                layout.width == max(layout.grid.size.width, GalleryLayout.narrowest), "\(window): \(layout)")
        }
    }

    /// Five in the same windows are as large as is any good.
    @Test func fewAreLarger() {
        let window = CGSize(width: 1_440, height: 900)
        let (few, many) = (GalleryLayout(count: 5, window: window), GalleryLayout(count: 22, window: window))
        #expect(few.grid.rows == 1 && few.grid.cell.width >= 200)
        #expect(many.grid.cell.width < few.grid.cell.width)
    }

    /// Where they scroll, the last row in sight is cut through its pictures, so that everybody sees that there are more.
    @Test(arguments: [6, 22])
    func whereTheyScrollTheyShowIt(count: Int) {
        var scrolled = 0
        for window in Self.allWindows {
            let grid = GalleryLayout(count: count, window: window).grid
            guard grid.scrolls else { continue }
            scrolled += 1
            #expect(grid.cell.width >= 96 && grid.visibleHeight < grid.size.height)
            let row = grid.cell.height + GalleryGrid.name + GalleryGrid.gap
            let last = grid.visibleHeight.truncatingRemainder(dividingBy: row) / grid.cell.height
            #expect(grid.visibleHeight > row && last > 0.25 && last < 0.75, "\(window): \(grid)")
        }
        #expect(scrolled > 0)
    }

    // MARK: - The header

    /// What there is to say about a visualizer is to be read as a whole: on one line, or on two in a small window.
    @MainActor @Test func everySentenceFits() {
        let font = NSFont.preferredFont(forTextStyle: .subheadline)
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        for descriptor in VisualizerRegistry.shared.all {
            for isHidden in [false, true] {
                let sentence = Gallery.note(
                    on: descriptor, isHidden: isHidden, locale: Locale(identifier: "en_US"))
                #expect(width(sentence) <= GalleryLayout.sentence, "\(sentence)")
            }
        }
        #expect(GalleryLayout(count: 6, window: CGSize(width: 1_100, height: 700)).header == .withKeys)
        #expect(GalleryLayout(count: 6, window: CGSize(width: 900, height: 600)).header == .withoutKeys)
        let small = GalleryLayout(count: 6, window: CGSize(width: 460, height: 380))
        #expect(small.header == .small && 2 * small.width > 1.5 * GalleryLayout.sentence)
    }

    /// Holidays comes on in one month only, and says which.
    @MainActor @Test func theMonthHasItsName() throws {
        let holidays = try #require(VisualizerRegistry.shared.descriptor(id: "holidays"))
        func note(_ locale: String) -> String {
            Gallery.note(on: holidays, isHidden: false, locale: Locale(identifier: locale))
        }
        #expect(note("en_US") == "\(holidays.tagline). Comes on in December.")
        #expect(note("de_DE").contains("Dezember"))
        // And in the language of whoever runs this.
        #expect(!Gallery.note(on: holidays, isHidden: false).contains("M12"))
        #expect(Gallery.note(on: holidays, isHidden: true).hasPrefix("Hidden."))
    }

    // MARK: - In words

    @Test func voiceOverSaysHowTheyAre() {
        #expect(Gallery.words(isOn: false, isFavorite: false, isHidden: false) == "")
        #expect(Gallery.words(isOn: true, isFavorite: false, isHidden: false) == "On")
        #expect(Gallery.words(isOn: true, isFavorite: true, isHidden: true) == "On, Favorite, Hidden")
        #expect(Gallery.words(isOn: false, isFavorite: true, isHidden: false) == "Favorite")
    }

    /// With macOS's keyboard navigation the focus goes along with the arrows, and VoiceOver reads the picture that gets it.
    /// Nobody has to hear every name twice. What F, H and Return do only the app can say.
    @Test func voiceOverSaysEverythingOnce() {
        for movesFocus in [false, true] {
            #expect(Gallery.hasToSay(moved: true, nil, movesFocus: movesFocus) == !movesFocus)
            #expect(!Gallery.hasToSay(moved: false, nil, movesFocus: movesFocus))
            for action in [Gallery.Action.pick("v1"), .toggleFavorite("v1"), .toggleHidden("v1")] {
                #expect(Gallery.hasToSay(moved: false, action, movesFocus: movesFocus))
            }
            // The gallery goes with these two, and VoiceOver says where it is then.
            #expect(!Gallery.hasToSay(moved: false, .keep("v1"), movesFocus: movesFocus))
            #expect(!Gallery.hasToSay(moved: false, .close, movesFocus: movesFocus))
        }
    }
}
