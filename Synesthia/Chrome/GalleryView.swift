import SwiftUI

/// All the visualizers at once, along the bottom of the window. It takes the place of the pods, so the canvas above it
/// shows at once what has been picked, and it stays open for the next one. `Gallery` has the keys and `GalleryLayout`
/// says how large everything is.
struct GalleryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chrome: CanvasChrome
    /// Of the window.
    let window: CGSize
    let descriptors: [VisualizerDescriptor]
    @State private var gallery: Gallery
    /// Where the pointer was at the last key. If the pictures scroll away under one that lies still, the cursor stays
    /// where the keys have put it.
    @State private var pointerAtKey: CGPoint?
    /// How much of it is there. All 22 at once, with their buttons and what VoiceOver reads, held up the main thread
    /// for 35 to 60 ms, and the canvas stood still for two or three frames. So the panel comes first, then the switch,
    /// then three pictures at a time. It takes a tenth of a second, while the panel is still fading in.
    @State private var steps = 0
    private static let picturesPerStep = 3
    @FocusState private var isFocused: Bool
    /// The picture that Tab has gone to, with macOS's keyboard navigation.
    @FocusState private var focusedCell: String?

    /// Of the panel.
    private static let corner: CGFloat = 24

    init(
        chrome: CanvasChrome, window: CGSize,
        descriptors: [VisualizerDescriptor] = VisualizerRegistry.shared.all, favorites: Set<String>,
        current: String
    ) {
        (self.chrome, self.window, self.descriptors) = (chrome, window, descriptors)
        _gallery = State(
            initialValue: Gallery(all: descriptors.map(\.id), favorites: favorites, on: current))
    }

    var body: some View {
        let layout = GalleryLayout(count: gallery.ids.count, window: window)
        let grid = layout.grid

        VStack(spacing: 0) {
            header(layout.header).frame(height: layout.header.height, alignment: .top)
            ZStack {
                if steps > 1 { pictures(grid) }
            }
            .frame(height: grid.visibleHeight)
            if layout.header != .withKeys {
                GalleryKeys().frame(height: layout.header.keysHeight, alignment: .bottom)
            }
        }
        .frame(width: layout.width)
        .chromeForeground()
        .padding(GalleryLayout.inset)
        .contentShape(.rect(cornerRadius: Self.corner))
        .chromeGlass(in: .rect(cornerRadius: Self.corner))
        .onHover { chrome.pointer(isOn: .gallery, $0) }
        .onDisappear { chrome.pointer(isOn: .gallery, false) }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat]) {
            press(Self.key(for: $0), isRepeat: $0.phase == .repeat, in: grid)
        }
        .onExitCommand { chrome.panel = nil }
        .onAppear { isFocused = true }
        // Or F and H would be about another one than the ring is around. Whoever gets there with Tab presses no key that
        // this view hears of.
        .onChange(of: focusedCell) {
            guard let focusedCell else { return }
            chrome.touch()
            gallery.select(focusedCell)
        }
        // The other way round, for the arrows and the pointer. Where the pictures scroll, the next one may not be there
        // yet, and when the last one goes, SwiftUI gives the focus to any other. So there the ring goes, and the plate
        // alone says which one the keys are about.
        .onChange(of: gallery.cursor) {
            guard focusedCell != nil, focusedCell != gallery.selected else { return }
            if grid.scrolls { isFocused = true } else { focusedCell = gallery.selected }
        }
        .task { await fill() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Gallery")
    }

    private func isReady(_ id: String) -> Bool {
        (gallery.ids.firstIndex(of: id) ?? 0) < (steps - 2) * Self.picturesPerStep
    }

    private func fill() async {
        while let last = gallery.ids.last, !isReady(last) {
            // The canvas draws a frame in between.
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled else { return }
            steps += 1
        }
    }

    // MARK: - Header

    private var selected: VisualizerDescriptor? { descriptors.first { $0.id == gallery.selected } }

    private func header(_ header: GalleryLayout.Header) -> some View {
        Group {
            if header == .small {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 14) {
                        name
                        Spacer(minLength: 0)
                        if steps > 0 { controls }
                    }
                    .frame(height: 24)
                    note(lines: 2)
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 1) {
                        name
                        note(lines: 1)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 14) {
                        if header == .withKeys {
                            GalleryKeys()
                            PodDivider()
                        }
                        if steps > 0 { controls }
                    }
                    .frame(height: 28)
                }
            }
        }
    }

    // The pictures say both of these themselves.
    private var name: some View {
        Text(selected?.name ?? "").font(.headline).lineLimit(1).accessibilityHidden(true)
    }

    private func note(lines: Int) -> some View {
        Text(selected.map { Gallery.note(on: $0, isHidden: appState.director.hidden.contains($0.id)) } ?? "")
            .font(.subheadline)
            .foregroundStyle(.ink(0.78))
            .lineLimit(lines)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var controls: some View {
        DirectorToggle(appState: appState)
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.callout)
            // A switch that is disabled dims itself, and its name on glass doesn't.
            .foregroundStyle(.ink(appState.reduceMotion ? 0.55 : 1))
            .fixedSize()
        Button {
            chrome.panel = nil
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(ChromeIconButtonStyle(size: 13))
        // The symbol ends where the pictures do, and what lights up around it goes beyond that.
        .padding(.trailing, -10)
        .help("Close (Esc)")
        .accessibilityLabel("Close")
    }

    // MARK: - Pictures

    private func pictures(_ grid: GalleryGrid) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                let columns = Array(
                    repeating: GridItem(.fixed(grid.cell.width), spacing: GalleryGrid.gap),
                    count: grid.columns)
                LazyVGrid(columns: columns, spacing: GalleryGrid.gap) {
                    ForEach(gallery.ids, id: \.self) { id in
                        if isReady(id), let descriptor = descriptors.first(where: { $0.id == id }) {
                            cell(descriptor, grid)
                        } else {
                            Color.clear.frame(
                                width: grid.cell.width, height: grid.cell.height + GalleryGrid.name)
                        }
                    }
                }
                .padding(GalleryCell.plate)
            }
            .scrollDisabled(!grid.scrolls)
            .scrollIndicators(grid.scrolls ? .automatic : .never)
            // Or nobody would know that there are more.
            .scrollIndicatorsFlash(onAppear: grid.scrolls)
            // Whoever scrolls with two fingers moves no pointer.
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y
            } action: { _, _ in
                chrome.touch()
            }
            // The plate behind the one that the keys are about is a little larger than the picture, and would be cut off.
            .frame(height: grid.visibleHeight + 2 * GalleryCell.plate)
            .padding(-GalleryCell.plate)
            .onAppear {
                gallery.columns = grid.columns
                if grid.scrolls, let id = gallery.selected { reader.scrollTo(id, anchor: .center) }
            }
            .onChange(of: grid.columns) { gallery.columns = grid.columns }
            .onChange(of: gallery.cursor) {
                guard grid.scrolls, pointerAtKey != nil, let id = gallery.selected else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { reader.scrollTo(id) }
            }
        }
    }

    private func cell(_ descriptor: VisualizerDescriptor, _ grid: GalleryGrid) -> some View {
        let director = appState.director
        return GalleryCell(
            descriptor: descriptor, size: grid.cell,
            isOn: appState.visualizerID == descriptor.id, isSelected: gallery.selected == descriptor.id,
            isFavorite: director.favorites.contains(descriptor.id),
            isHidden: director.hidden.contains(descriptor.id),
            pick: { act(gallery.pick(descriptor.id, on: appState.visualizerID)) },
            act: act
        )
        .focused($focusedCell, equals: descriptor.id)
        .id(descriptor.id)
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            let pointer = NSEvent.mouseLocation
            guard pointer != pointerAtKey else { return }
            chrome.touch()
            pointerAtKey = nil
            gallery.select(descriptor.id)
        }
    }

    // MARK: - What happens

    private static func key(for press: KeyPress) -> Gallery.Key? {
        // Those belong to the menu bar. Don't ask for no modifiers at all: the arrow keys come with two that nobody
        // has pressed.
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        return switch press.key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        case .home: .first
        case .end: .last
        case .return, KeyEquivalent("\u{3}"): .pick
        case .escape: .close
        default:
            switch press.characters.lowercased() {
            case "f": .favorite
            case "h": .hide
            default: nil
            }
        }
    }

    private func press(_ key: Gallery.Key?, isRepeat: Bool, in grid: GalleryGrid) -> KeyPress.Result {
        guard let key else { return .ignored }
        chrome.touch()
        pointerAtKey = NSEvent.mouseLocation
        gallery.columns = grid.columns
        let before = gallery.cursor
        let action = gallery.press(key, on: appState.visualizerID, isRepeat: isRepeat)
        if let action { act(action) }
        let movesFocus = focusedCell != nil && !grid.scrolls
        if Gallery.hasToSay(moved: gallery.cursor != before, action, movesFocus: movesFocus) {
            announceSelected()
        }
        return .handled
    }

    private func announceSelected() {
        guard let selected else { return }
        let director = appState.director
        appState.announce(
            .passing(
                Gallery.announcement(
                    name: selected.name, isOn: appState.visualizerID == selected.id,
                    isFavorite: director.favorites.contains(selected.id),
                    isHidden: director.hidden.contains(selected.id))))
    }

    private func act(_ action: Gallery.Action) {
        // A click needs no movement before it.
        chrome.touch()
        let director = appState.director
        switch action {
        case .pick(let id): appState.chooseVisualizer(id)
        case .keep(let id):
            appState.chooseVisualizer(id)
            chrome.panel = nil
        case .toggleFavorite(let id): director.setFavorite(id, !director.favorites.contains(id))
        case .toggleHidden(let id): director.setHidden(id, !director.hidden.contains(id))
        case .close: chrome.panel = nil
        }
    }
}

/// One visualizer: its picture and its name, whether it is on, a favorite or hidden, and the two buttons that change
/// that. The buttons are there for the one that the pointer or the keys are on, and what is set stays to be seen.
struct GalleryCell: View {
    let descriptor: VisualizerDescriptor
    let size: CGSize
    let isOn: Bool
    let isSelected: Bool
    let isFavorite: Bool
    let isHidden: Bool
    let pick: () -> Void
    let act: (Gallery.Action) -> Void

    private static let corner: CGFloat = 10
    /// How far the plate behind it goes beyond the picture.
    static let plate: CGFloat = 4

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 0) {
                Thumbnail(descriptor: descriptor, width: size.width)
                    .frame(width: size.width, height: size.height)
                    .opacity(isHidden ? 0.35 : 1)
                    .background(.black)
                    .clipShape(.rect(cornerRadius: Self.corner))
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.corner)
                            .strokeBorder(.ink(isOn ? 1 : 0.16), lineWidth: isOn ? 3 : 1)
                    }
                Text(descriptor.name)
                    .font(.caption.weight(isOn ? .bold : .medium))
                    .foregroundStyle(.ink(isOn || isSelected ? 1 : isHidden ? 0.55 : 0.82))
                    .lineLimit(1)
                    .frame(height: GalleryGrid.name)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressedPictureStyle())
        .background {
            RoundedRectangle(cornerRadius: Self.corner + Self.plate)
                .fill(.wash(isSelected ? 0.2 : 0))
                .padding(.horizontal, -Self.plate)
                .padding(.top, -Self.plate)
        }
        // One in each corner. Next to one another, the heart would be where the eye was as soon as the pointer is there.
        .overlay(alignment: .topLeading) { if isHidden || isSelected { eye.padding(5) } }
        .overlay(alignment: .topTrailing) { if isFavorite || isSelected { heart.padding(5) } }
        .contextMenu { menu }
        .help(
            isOn
                ? "\(descriptor.tagline).\nOn now. Click to keep it and close the gallery."
                : "\(descriptor.tagline).\nClick to show it."
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(descriptor.name)
        .accessibilityValue(Gallery.words(isOn: isOn, isFavorite: isFavorite, isHidden: isHidden))
        .accessibilityHint(descriptor.tagline)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, pick)
        .accessibilityAction(named: favoriteTitle) { act(.toggleFavorite(descriptor.id)) }
        .accessibilityAction(named: hideTitle) { act(.toggleHidden(descriptor.id)) }
    }

    private var favoriteTitle: Text { Text(isFavorite ? "Remove from Favorites" : "Favorite") }
    private var hideTitle: Text { Text(isHidden ? "Don't Hide" : "Hide") }

    @ViewBuilder private var menu: some View {
        Button {
            act(.toggleFavorite(descriptor.id))
        } label: {
            favoriteTitle
        }
        Button {
            act(.toggleHidden(descriptor.id))
        } label: {
            hideTitle
        }
    }

    private var eye: some View {
        mark(
            isHidden ? "eye.slash.fill" : "eye", isSet: isHidden,
            help: isHidden
                ? "Let \(descriptor.name) come on by itself again (H)"
                : "Hide \(descriptor.name), so that it never comes on by itself (H)"
        ) { act(.toggleHidden(descriptor.id)) }
    }

    private var heart: some View {
        mark(
            isFavorite ? "heart.fill" : "heart", isSet: isFavorite,
            help: isFavorite
                ? "Remove \(descriptor.name) from your favorites (F)"
                : "Make \(descriptor.name) a favorite, which comes on twice as often (F)"
        ) { act(.toggleFavorite(descriptor.id)) }
    }

    /// On a dark disc, because the picture under it can be of any color.
    private func mark(
        _ symbol: String, isSet: Bool, help: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.ink(isSet ? 1 : 0.85))
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.55), in: .circle)
                // Up to the corner. A click beside it would put the visualizer on the canvas.
                .contentShape(Rectangle().inset(by: -5))
        }
        .buttonStyle(PressedPictureStyle())
        .help(help)
    }
}

/// Only gives way a little.
private struct PressedPictureStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// What the keys do, where somebody who could use them sees it.
private struct GalleryKeys: View {
    private static let keys: [(key: String, what: LocalizedStringKey)] = [
        ("↑↓←→", "Choose"), ("↩", "Show"), ("F", "Favorite"), ("H", "Hide"), ("esc", "Close"),
    ]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Self.keys, id: \.key) { key, what in
                HStack(spacing: 4) {
                    Text(verbatim: key).fontWeight(.semibold).foregroundStyle(.ink(0.9))
                    Text(what).foregroundStyle(.ink(0.65))
                }
            }
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
        // VoiceOver has the same as actions of every picture.
        .accessibilityHidden(true)
    }
}
