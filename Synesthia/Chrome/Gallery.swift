import Foundation

/// The gallery without its looks: who is in it and in what order, and what every key does.
///
/// There is one cursor. The arrow keys move it, and so does the pointer, so whatever works by key is about the same
/// visualizer as the buttons that appear under the pointer.
nonisolated struct Gallery: Equatable, Sendable {
    /// The favorites first, and apart from that as in the menu. It stays like this until the gallery is closed: if one
    /// moved to the front with the click that makes it a favorite, the next click would be on another one.
    let ids: [String]
    /// Which of them the keys are about.
    private(set) var cursor: Int
    /// How many there are in a row. Whoever draws it says so.
    var columns = 1

    init(all: [String], favorites: Set<String>, on current: String) {
        ids = all.filter(favorites.contains) + all.filter { !favorites.contains($0) }
        cursor = ids.firstIndex(of: current) ?? 0
    }

    /// Nil only if there are none at all.
    var selected: String? { ids.indices.contains(cursor) ? ids[cursor] : nil }

    mutating func select(_ id: String) {
        if let index = ids.firstIndex(of: id) { cursor = index }
    }

    // MARK: - Keys

    enum Key: Sendable {
        case left, right, up, down
        case first, last
        case pick, favorite, hide, close

        /// Whether it goes on for as long as somebody holds it down. The others would undo what they have just done, and
        /// Return would pick a visualizer and close the gallery with one press.
        var repeats: Bool {
            switch self {
            case .left, .right, .up, .down, .first, .last: true
            case .pick, .favorite, .hide, .close: false
            }
        }
    }

    enum Action: Equatable, Sendable {
        /// Put this one on the canvas. The gallery stays, so that somebody can try one after the other.
        case pick(String)
        /// This one is on already, and is to stay. The gallery goes.
        case keep(String)
        case toggleFavorite(String)
        case toggleHidden(String)
        case close

        /// Whether the gallery is still there after it and says something else about a picture.
        var changesPicture: Bool {
            switch self {
            case .pick, .toggleFavorite, .toggleHidden: true
            case .keep, .close: false
            }
        }
    }

    /// What a key does. `current` is the visualizer on the canvas, and with `isRepeat` the key has been down for a while.
    /// Nil if it has only moved the cursor.
    mutating func press(_ key: Key, on current: String, isRepeat: Bool = false) -> Action? {
        guard !isRepeat || key.repeats else { return nil }
        switch key {
        case .left: cursor = max(cursor - 1, 0)
        // From the end of a row to the start of the next, as in a text.
        case .right: cursor = min(cursor + 1, ids.count - 1)
        case .up: if cursor >= columns { cursor -= columns }
        case .down:
            // The last row can be short, and is there to be reached all the same.
            let isInLastRow = cursor / columns == (ids.count - 1) / columns
            if !isInLastRow { cursor = min(cursor + columns, ids.count - 1) }
        case .first: cursor = 0
        case .last: cursor = max(ids.count - 1, 0)
        case .pick: return selected.map { pick($0, on: current) }
        case .favorite: return selected.map(Action.toggleFavorite)
        case .hide: return selected.map(Action.toggleHidden)
        case .close: return .close
        }
        return nil
    }

    /// Return or a click. The one that is on already is what somebody wanted, so the gallery goes. That makes Return
    /// twice, or a double click, the way to pick one and be done. It is a pick all the same: the Director may have
    /// brought it on, and would take it away again.
    func pick(_ id: String, on current: String) -> Action { id == current ? .keep(id) : .pick(id) }

    // MARK: - In words

    /// Whether a key has done something that VoiceOver wouldn't say by itself. Its own cursor stays where it is when the
    /// keys move this one, unless macOS's keyboard navigation is on. Then the focus is on a picture and goes along with the
    /// keys (`movesFocus`), and VoiceOver reads whatever gets it.
    static func hasToSay(moved: Bool, _ action: Action?, movesFocus: Bool) -> Bool {
        action?.changesPicture == true || moved && !movesFocus
    }

    /// What VoiceOver says after the name of one of them. Empty if there is nothing to say.
    static func words(isOn: Bool, isFavorite: Bool, isHidden: Bool) -> String {
        [
            isOn ? String(localized: "On") : nil, isFavorite ? String(localized: "Favorite") : nil,
            isHidden ? String(localized: "Hidden") : nil,
        ].compactMap(\.self).joined(separator: ", ")
    }

    /// The same with the name, for when a key has moved the cursor there or changed something about it.
    static func announcement(name: String, isOn: Bool, isFavorite: Bool, isHidden: Bool) -> String {
        [name, words(isOn: isOn, isFavorite: isFavorite, isHidden: isHidden)].filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// What a visualizer is, and what is special about it at the moment. For the header, where it has one line.
    static func note(
        on descriptor: VisualizerDescriptor, isHidden: Bool, locale: Locale = .autoupdatingCurrent
    ) -> String {
        if isHidden {
            return String(localized: "Hidden. It never comes on by itself, only when you pick it.")
        }
        guard let month = descriptor.month else { return descriptor.tagline }
        // A calendar that somebody makes has no locale of its own and calls December M12.
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let name = calendar.standaloneMonthSymbols[month - 1]
        return String(localized: "\(descriptor.tagline). Comes on in \(name).")
    }
}

/// How the pictures of the gallery are laid out: as large as possible with all of them on the screen and most of the
/// canvas still in view, and where that would make them too small to tell apart, a few to a row that scroll.
nonisolated struct GalleryGrid: Equatable, Sendable {
    let columns: Int
    let rows: Int
    /// Of one picture. The name is below it.
    let cell: CGSize
    /// Whether they don't all fit.
    let scrolls: Bool
    /// How much of them there is to see at once.
    let visibleHeight: Double

    /// Of the pictures, as they are in the bundle.
    static let ratio = 1.6
    static let gap = 10.0
    /// The name and what is between it and the picture.
    static let name = 20.0
    /// Below this one can't tell them apart, so then they scroll. Above `largest` they needn't get any larger.
    private static let smallest = 96.0
    private static let largest = 220.0
    /// They give a little of that for a row less, down to this much of the largest that would fit. From `good` on they
    /// give more, because every row covers up to a fifth of the canvas.
    private static let enough = 0.8
    private static let good = 130.0

    /// For so many pictures in so much room. As few rows as possible, and as few in a row as it takes for that, because
    /// five and one alone below them look like a mistake. But not at the price of pictures that are much smaller.
    init(count: Int, width: Double, height: Double) {
        func grid(_ columns: Int, isAsHighAsItLikes: Bool = false) -> (columns: Int, rows: Int, cell: CGSize)
        {
            let rows = (max(count, 1) - 1) / columns + 1
            var picture = min((width - Self.gap * Double(columns - 1)) / Double(columns), Self.largest)
            if !isAsHighAsItLikes {
                let row = (height - Self.gap * Double(rows - 1)) / Double(rows)
                picture = min(picture, (row - Self.name).rounded(.down) * Self.ratio)
            }
            picture = picture.rounded(.down)
            return (columns, rows, CGSize(width: picture, height: (picture / Self.ratio).rounded()))
        }
        let fitting = (1...max(count, 1)).map { grid($0) }.filter { $0.cell.width >= Self.smallest }
        let widest = fitting.map(\.cell.width).max() ?? 0
        let best = fitting.filter { $0.cell.width >= min(Self.enough * widest, Self.good) }
            .min { ($0.rows, -$0.cell.width) < ($1.rows, -$1.cell.width) }
        scrolls = best == nil
        let columns = max(Int((width + Self.gap) / (Self.smallest + Self.gap)), 1)
        (self.columns, rows, cell) = best ?? grid(min(columns, max(count, 1)), isAsHighAsItLikes: true)

        // The last row that is in sight is cut through the middle of its pictures. If it ended with a name, or below the
        // pictures, nobody would know that there are more.
        let step = cell.height + Self.name + Self.gap
        let whole = ((height - cell.height / 2) / step).rounded(.down)
        visibleHeight =
            scrolls
            ? whole < 1 ? height : whole * step + cell.height / 2
            : Double(rows) * step - Self.gap
    }

    /// Of all the pictures with their names, whether that fits or not.
    var size: CGSize {
        CGSize(
            width: Double(columns) * cell.width + Self.gap * Double(columns - 1),
            height: Double(rows) * (cell.height + Self.name) + Self.gap * Double(rows - 1))
    }
}

/// How the whole gallery is laid out in a window. What the header has room for goes by how wide the pictures make it, and
/// how large they can be by how high the header is, so it takes the first that agrees with itself.
nonisolated struct GalleryLayout: Equatable, Sendable {
    enum Header: CaseIterable, Sendable {
        /// The name and the sentence, the keys, and the controls, next to one another.
        case withKeys
        /// The keys have a line of their own below the pictures.
        case withoutKeys
        /// The sentence has two lines of its own as well, or there would be no room for it next to the controls.
        case small

        var height: CGFloat { self == .small ? 58 : 40 }
        var keysHeight: CGFloat { self == .withKeys ? 0 : 24 }
        /// How wide the gallery has to be for it.
        var width: CGFloat {
            switch self {
            case .withKeys: GalleryLayout.sentence + GalleryLayout.controls + GalleryLayout.keys
            case .withoutKeys: GalleryLayout.sentence + GalleryLayout.controls
            case .small: 0
            }
        }
    }

    let header: Header
    let grid: GalleryGrid
    /// Of the header and the pictures.
    let width: CGFloat

    /// Between its edge and what is in it.
    static let inset: CGFloat = 14
    /// How much of the window it takes at most, so that there is always some canvas to judge a pick by.
    private static let share = 0.64
    /// The longest sentence about a visualizer. A test measures them all.
    static let sentence: CGFloat = 460
    /// The switch and the button that closes it, with what is between them and the sentence.
    private static let controls: CGFloat = 220
    /// The keys and the line next to them.
    private static let keys: CGFloat = 340
    /// The name and the controls need so much. If the pictures are narrower than that they are in the middle.
    static let narrowest: CGFloat = 340

    init(count: Int, window: CGSize) {
        let room = max(window.width - 2 * chromeMargin - 2 * Self.inset, 100)
        func layout(_ header: Header) -> (header: Header, grid: GalleryGrid, width: CGFloat) {
            let grid = GalleryGrid(
                count: count, width: room,
                height: max(
                    window.height * Self.share - header.height - header.keysHeight - 2 * Self.inset, 60))
            return (header, grid, min(max(grid.size.width, Self.narrowest), room))
        }
        let layouts = Header.allCases.lazy.map(layout)
        (header, grid, width) = layouts.first { $0.width >= $0.header.width } ?? layout(.small)
    }

    /// Of all of it, with its edges.
    var size: CGSize {
        CGSize(
            width: width + 2 * Self.inset,
            height: header.height + grid.visibleHeight + header.keysHeight + 2 * Self.inset)
    }
}
