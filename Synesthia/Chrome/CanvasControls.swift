import SwiftUI

/// Everything over the canvas of one window: a message at the top, the card for a missing permission in the middle, and
/// along the bottom the pod for the sound and the pod for the picture, or the gallery in their place. It is transparent
/// everywhere else, and what the canvas shows is none of its business.
struct CanvasControls: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chrome: CanvasChrome
    /// Of the window.
    let size: CGSize

    /// Narrower than this, the pods lie on top of one another. Next to one another they have room from here on for all
    /// that can be in them: the buttons of a Player and a timeline, or the longest sentence about what to do.
    static let oneRow = 860.0
    private static let gap: CGFloat = 12
    /// Between two of them that lie on top of one another.
    private static let stackGap: CGFloat = 10
    /// Between them and the edge of the window.
    private static let bottom: CGFloat = 20

    private var isStacked: Bool { size.width < Self.oneRow }
    private var podsHeight: CGFloat {
        isStacked ? 2 * chromePodHeight + Self.stackGap : chromePodHeight
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if chrome.panel == .gallery {
                // A click next to the gallery closes it, as with a menu.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { chrome.panel = nil }
                    .accessibilityHidden(true)
            }

            // The canvas can't come alive without the permission. So this is where the picture would be, and stays when
            // the rest fades. It never lies under the pods, which could cover its buttons in a small window.
            if let blocked = appState.blockedPermission, chrome.panel != .gallery {
                PermissionCard(permission: blocked, width: min(size.width - 2 * chromeMargin, 430))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, Self.gap)
                    .padding(.bottom, Self.bottom + podsHeight + Self.gap)
                    .transition(.opacity)
            }

            // Over the card, which it can touch in a small window: it goes by itself, and the card stays.
            VStack {
                if let message = appState.statusMessage {
                    StatusBanner(message: message).transition(Arrival(from: .top, reduceMotion).transition)
                }
                Spacer(minLength: 0)
            }

            Group {
                if chrome.panel == .gallery {
                    GalleryView(
                        chrome: chrome, window: size, favorites: appState.director.favorites,
                        current: appState.visualizerID
                    )
                    .transition(Arrival(from: .bottom, reduceMotion).transition)
                } else {
                    pods
                        .modifier(BroughtBackByKeys(chrome: chrome))
                        .opacity(chrome.isVisible ? 1 : 0)
                        .allowsHitTesting(chrome.isVisible)
                        .animation(.easeInOut(duration: 0.35), value: chrome.isVisible)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, chromeMargin)
            .padding(.bottom, Self.bottom)
        }
        .animation(.easeOut(duration: 0.22), value: chrome.panel == .gallery)
        .animation(.easeInOut(duration: 0.25), value: appState.statusMessage)
        .animation(.easeOut(duration: 0.2), value: appState.blockedPermission)
    }

    // MARK: - The pods

    @ViewBuilder private var pods: some View {
        if isStacked {
            // Both as wide as one another, or they would look like two things that have nothing to do with each other.
            VStack(spacing: Self.stackGap) {
                offer
                sound
                picture
            }
            .frame(maxWidth: 560)
        } else {
            HStack(alignment: .bottom, spacing: Self.gap) {
                VStack(alignment: .leading, spacing: Self.stackGap) {
                    offer
                    sound
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                picture.layoutPriority(1)
            }
        }
    }

    /// As wide as what is in it, up to a point. A song can have any name.
    private var sound: some View {
        SoundPod(
            info: appState.heard, palette: palette, isCompact: isStacked,
            timelineWidth: min(max(0.36 * size.width, 360), 520), isVisible: chrome.isVisible
        )
        // The welcome sheet of the first launch is over one window only, and what to hear is what it asks.
        .disabled(appState.firstRunDemoPending)
        .onHover { chrome.pointer(isOn: .sound, $0) }
        .frame(maxWidth: isStacked ? .infinity : 860, alignment: .leading)
    }

    private var picture: some View {
        PicturePod(chrome: chrome, fills: isStacked)
            .onHover { chrome.pointer(isOn: .picture, $0) }
            // It goes when the gallery opens, and that isn't reported as a hover.
            .onDisappear {
                chrome.pointer(isOn: .picture, false)
                chrome.pointer(isOn: .sound, false)
            }
    }

    /// The offer to remember songs, above what is playing.
    @ViewBuilder private var offer: some View {
        #if PLAYER_INTEGRATION
        if appState.songMemory.isAsking, appState.detectedPlayer != nil {
            SongMemoryOffer { appState.songMemory.answer($0) }
                .onHover { chrome.pointer(isOn: .offer, $0) }
                // It goes with the click that answers it, and that isn't reported either.
                .onDisappear { chrome.pointer(isOn: .offer, false) }
                .onChange(of: chrome.isVisible, initial: true) { _, isVisible in
                    if isVisible { appState.songMemory.offerIsSeen() }
                }
        }
        #endif
    }

    /// The palette on the canvas.
    private var palette: PaletteSwatch {
        guard let descriptor = VisualizerRegistry.shared.descriptor(id: appState.visualizerID) else {
            return PaletteSwatch(palette: Palettes.prism)
        }
        let tuning = appState.settings.tuning(for: descriptor)
        return descriptor.swatch(for: tuning.paletteIndex, cover: appState.coverColors)
    }
}

/// How something comes in over the canvas. With Reduce Motion nothing travels, and it only fades in.
enum Arrival: Equatable {
    case fades
    /// In from the edge of the window.
    case slides
    /// Up by a little, for something large.
    case rises

    init(from edge: VerticalEdge, _ reduceMotion: Bool) {
        self = reduceMotion ? .fades : edge == .top ? .slides : .rises
    }

    var transition: AnyTransition {
        switch self {
        case .fades: .opacity
        case .slides: .move(edge: .top).combined(with: .opacity)
        case .rises: .offset(y: 24).combined(with: .opacity)
        }
    }
}

/// Something went wrong, or somebody has to know something. It goes by itself. It is as wide as its words, and only what
/// doesn't fit on a line has several.
private struct StatusBanner: View {
    let message: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row.fixedSize()
            row
        }
        .frame(maxWidth: 520)
        .padding(.top, 12)
        .padding(.horizontal, chromeMargin)
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .accessibilityHidden(true)
            Text(message)
        }
        .font(.callout)
        .chromeForeground()
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .chromeGlass(in: .rect(cornerRadius: PodShape.corner))
    }
}

/// Whoever goes from button to button with Tab moves no pointer. So every key that reaches a pod counts as one movement,
/// and a key that is about a button never is about one that nobody sees for long.
private struct BroughtBackByKeys: ViewModifier {
    let chrome: CanvasChrome
    @FocusState private var hasFocus: Bool

    func body(content: Content) -> some View {
        content
            .focused($hasFocus)
            .onChange(of: hasFocus) { chrome.hasFocus = hasFocus }
            // The gallery takes their place, and that isn't reported as a change.
            .onDisappear { chrome.hasFocus = false }
            .onKeyPress(phases: [.down, .repeat]) { _ in
                chrome.touch()
                return .ignored
            }
    }
}
