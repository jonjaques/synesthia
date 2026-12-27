import AppKit
import Combine
import CoreAudio
import SwiftUI

/// How long the cursor may sit still before the foreground UI fades away.
private let chromeIdleDelay: Duration = .seconds(3)

/// Smallest window the chrome can lay out in without clipping: the transport pod
/// is the widest indivisible element.
let minimumContentSize = CGSize(width: 460, height: 380)

/// Every pod along the bottom is exactly this tall. The three used to size
/// themselves from their own contents, which left the badge, the transport and
/// the visualizer controls at three unrelated heights — bottom-aligned but
/// visibly ragged in the wide layout, and three different silhouettes when
/// stacked. One height makes them read as a single band. It is set by the
/// badge, the only pod carrying two lines of text next to artwork.
let chromePodHeight: CGFloat = 56

/// How the three bottom pods arrange themselves, chosen from the viewport width.
enum ChromeLayout {
    /// Now playing leading, transport centered, visualizer trailing — one row.
    case wide
    /// Now playing on its own row above transport + visualizer.
    case medium
    /// Every pod on its own centered row.
    case compact

    init(width: CGFloat) {
        // Thresholds are the measured widths of the pods plus breathing room:
        // transport ≈ 360, visualizer ≈ 240, a legible badge ≈ 260.
        if width >= 940 {
            self = .wide
        } else if width >= 680 {
            self = .medium
        } else {
            self = .compact
        }
    }
}

/// The window's entire content: the Metal canvas edge to edge, with floating
/// "chrome" layered on top — a status banner and title capsule at the top,
/// and three glass pods at the bottom (now-playing badge, transport,
/// visualizer controls). The chrome fades out after 3 s of pointer stillness
/// and reappears on movement, like a video player's controls.
struct ContentView: View {
    @Environment(AppState.self) private var appState
    @State private var chromeVisible = true
    @State private var hideChromeTask: Task<Void, Never>?
    @State private var pointerOverControls = false
    @State private var pointerOverVisualizer = false
    @State private var pointerOverOffer = false
    @State private var optionsShown = false
    @State private var viewportWidth: CGFloat = 1100

    private var layout: ChromeLayout { ChromeLayout(width: viewportWidth) }

    /// The chrome can't fade out from under an interaction: pointer resting on
    /// one of the pods or on an offer that somebody is reading, or the options
    /// popover open.
    private var chromePinned: Bool {
        pointerOverControls || pointerOverVisualizer || pointerOverOffer || optionsShown
    }

    var body: some View {
        @Bindable var state = appState

        ZStack(alignment: .bottom) {
            // No Metal device (most plausibly a VM) means no canvas — say so
            // rather than crashing. See MetalRenderContext.
            if let context = MetalRenderContext.shared {
                MetalVisualizerView(appState: appState, context: context)
                    .ignoresSafeArea()
            } else {
                MetalUnavailableView()
                    .ignoresSafeArea()
            }
            #if DEBUG
            SongOverlay(songClock: appState.songClock, ear: appState.ear)
            #endif

            VStack(spacing: 8) {
                if let message = appState.statusMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.yellow)
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.callout)
                    }
                    .chromeForeground()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 520)
                    .chromeGlass(in: .rect(cornerRadius: 18))
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                // The window has no title bar text any more, so sources without
                // a now-playing badge get their name here instead.
                if appState.nowPlaying == nil, appState.windowTitle != "Synesthia" {
                    Text(appState.windowTitle)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .chromeGlass(in: .capsule)
                        .padding(.top, appState.statusMessage == nil ? 12 : 0)
                        .opacity(chromeVisible ? 1 : 0)
                        .animation(.easeInOut(duration: 0.35), value: chromeVisible)
                }
                Spacer()
            }

            // The canvas can't come alive without the permission, so the call
            // to action sits centered where the visuals would be — and stays
            // put while the rest of the chrome fades.
            if let blocked = appState.blockedPermission {
                PermissionCard(permission: blocked)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            bottomChrome
                .opacity(chromeVisible ? 1 : 0)
                .allowsHitTesting(chromeVisible)
                .animation(.easeInOut(duration: 0.35), value: chromeVisible)
        }
        .animation(.easeInOut(duration: 0.25), value: appState.statusMessage)
        .animation(.easeOut(duration: 0.2), value: appState.blockedPermission)
        .background(Color.black)
        .background(ChromelessWindow())
        .frame(minWidth: minimumContentSize.width, minHeight: minimumContentSize.height)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            viewportWidth = $0
        }
        .navigationTitle(appState.windowTitle)
        .preferredColorScheme(.dark)
        .onContinuousHover { phase in
            // Only fires on actual pointer movement, so a still cursor lets the
            // idle timer run out.
            if case .active = phase { showChromeTemporarily() }
        }
        .onChange(of: chromePinned) { _, pinned in
            if pinned {
                hideChromeTask?.cancel()
                chromeVisible = true
            } else {
                showChromeTemporarily()
            }
        }
        .onChange(of: optionsShown) { _, shown in appState.isTuning = shown }
        // Closing the window with the popover open isn't reported as a change.
        .onDisappear { appState.isTuning = false }
        .onAppear {
            appState.onAppear()
            showChromeTemporarily()
        }
        // Re-activation is the moment a user comes back from System Settings,
        // so it's when cached permission state is most likely stale.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in
            appState.handleAppActivation()
        }
        // `onDismiss` catches the sheet going away by any route the buttons
        // don't own (Escape). Since first launch now leaves the canvas silent
        // until the sheet is answered, a dismissal that skipped
        // `completeWelcome` would leave the app running on nothing at all.
        // It's a no-op after the buttons have already called it.
        .sheet(isPresented: $state.showsWelcome) {
            appState.completeWelcome()
        } content: {
            WelcomeView()
                .environment(appState)
        }
    }

    /// Arranges the three pods for the current width: side by side while there is
    /// room, then progressively stacked so they never overlap.
    @ViewBuilder
    private var bottomChrome: some View {
        Group {
            switch layout {
            case .wide:
                // Transport stays optically centered in the window, the other two
                // pods hug the edges around it.
                ZStack(alignment: .bottom) {
                    HStack(alignment: .bottom, spacing: 12) {
                        badge
                        Spacer(minLength: 0)
                        visualizerPod
                    }
                    controlsPod
                }
            case .medium:
                VStack(alignment: .leading, spacing: 10) {
                    badge
                    HStack(alignment: .bottom, spacing: 12) {
                        controlsPod
                        Spacer(minLength: 0)
                        visualizerPod
                    }
                }
            case .compact:
                VStack(spacing: 10) {
                    badge
                    controlsPod
                    visualizerPod
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    /// The palette on the canvas.
    private var swatch: PaletteSwatch {
        guard let descriptor = VisualizerRegistry.shared.descriptor(id: appState.visualizerID) else {
            return PaletteSwatch(palette: Palettes.prism)
        }
        let tuning = appState.settings.tuning(for: descriptor)
        return descriptor.swatch(for: tuning.paletteIndex, cover: appState.coverColors)
    }

    /// With the offer to remember songs above it, while there is one. Without a track there is no badge, and nothing that
    /// takes up room.
    @ViewBuilder
    private var badge: some View {
        if let info = appState.nowPlaying {
            VStack(alignment: layout == .compact ? .center : .leading, spacing: 10) {
                #if PLAYER_INTEGRATION
                if appState.songMemory.isAsking, appState.detectedPlayer != nil {
                    SongMemoryOffer { appState.songMemory.answer($0) }
                        .onHover { pointerOverOffer = $0 }
                        // It goes with the click that answers it, and that isn't reported as a hover.
                        .onDisappear { pointerOverOffer = false }
                        .onChange(of: chromeVisible, initial: true) { _, isVisible in
                            if isVisible { appState.songMemory.offerIsSeen() }
                        }
                }
                #endif
                NowPlayingBadge(
                    info: info,
                    palette: swatch,
                    compact: layout == .compact,
                    connect: { appState.connect($0) }
                )
                .frame(maxWidth: badgeMaxWidth, alignment: layout == .compact ? .center : .leading)
            }
            // A track that arrives mid-session shouldn't just pop into
            // existence next to the other pods.
            .transition(.opacity.combined(with: .move(edge: .leading)))
        }
    }

    private var controlsPod: some View {
        ControlsPod()
            .onHover { pointerOverControls = $0 }
    }

    private var visualizerPod: some View {
        VisualizerPod(optionsShown: $optionsShown)
            .onHover { pointerOverVisualizer = $0 }
    }

    /// Keeps the badge clear of the centered transport pod in the wide layout,
    /// and merely readable in the others. The frame takes all of it, so in the
    /// compact layout the badge has to be centered in there, like the pods below.
    private var badgeMaxWidth: CGFloat {
        switch layout {
        // Without the transport buttons the pod in the middle is 140 points narrower,
        // which the button to connect the player needs.
        case .wide: max(220, (viewportWidth - (appState.showsTransport ? 400 : 260)) / 2 - 28)
        case .medium: 420
        case .compact: max(240, viewportWidth - 40)
        }
    }

    private func showChromeTemporarily() {
        chromeVisible = true
        hideChromeTask?.cancel()
        // Fading the controls out on pointer idle is right for a mouse and
        // actively hostile to anyone driving the app by keyboard or switch —
        // they never generate the pointer movement that brings it back. With
        // VoiceOver running, the chrome simply stays put.
        guard !chromePinned, !NSWorkspace.shared.isVoiceOverEnabled else { return }
        hideChromeTask = Task {
            try? await Task.sleep(for: chromeIdleDelay)
            if !Task.isCancelled && !chromePinned {
                chromeVisible = false
            }
        }
    }
}

// MARK: - Hit targets

extension View {
    /// Grows a control's clickable area without changing what the layout sees:
    /// pad out, claim the padded rect for hit testing, then pad back in by the
    /// same amount. SF Symbols hit-test to their tight glyph box otherwise, so
    /// the icon buttons demand pixel-accurate aim.
    ///
    /// Keep `horizontal` below half the row spacing so neighbours don't overlap.
    func hitTarget(horizontal: CGFloat = 6, vertical: CGFloat = 10) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(.rect)
            .padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
    }
}

// MARK: - Chrome vocabulary

extension View {
    /// The foreground treatment every pod's contents share. The shadow is
    /// invisible against the dark material and does the work when a bright
    /// frame pushes the glass light — white-on-glass over an arbitrary moving
    /// canvas has no guaranteed contrast otherwise. Apply it *inside*
    /// `chromeGlass`, or the shadow lands on the capsule instead of the glyphs.
    func chromeForeground() -> some View {
        foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
    }
}

/// Leading symbol plus name, shared by the source menu and the visualizer menu
/// so the two pods carry identical weight. The symbol is a step dimmer than the
/// name and a step heavier than its default, which reads as more present than
/// the old full-white regular glyph while leaving the word as the emphasis.
private struct PodMenuLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 17)
            Text(title)
                .font(.callout.weight(.semibold))
        }
        .hitTarget(horizontal: 4, vertical: 10)
    }
}

/// The hairline between groups inside a pod. A plain `Divider()` picks up the
/// system separator colour, which over glass reads as a hard dark scratch;
/// this is a soft white rule at the height of the icon buttons beside it.
private struct PodDivider: View {
    var body: some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 2)
    }
}

/// Shared look for the glyph buttons in the bottom pods: a uniform circular hit
/// target, a semibold glyph, and a soft disc on hover and press. The fixed
/// frame is what keeps previous/next, options and fullscreen optically
/// identical across two pods that don't otherwise know about each other — and
/// it replaces `hitTarget`, which grew the tap area without making the buttons
/// look like peers.
///
/// `prominent` is the transport's play/pause: already a filled disc, so it
/// takes no hover backing and stays at full white while its neighbours sit
/// back at 78%.
struct ChromeIconButtonStyle: ButtonStyle {
    var size: CGFloat = 15
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Glyph(configuration: configuration, size: size, prominent: prominent)
    }

    private struct Glyph: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let prominent: Bool
        @State private var hovering = false

        var body: some View {
            let diameter = prominent ? size + 6 : 32

            configuration.label
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(prominent || hovering ? 1 : 0.78))
                .frame(width: diameter, height: diameter)
                .background {
                    if !prominent {
                        Circle()
                            .fill(.white.opacity(configuration.isPressed ? 0.18 : hovering ? 0.1 : 0))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .contentShape(.circle)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// The press-and-hover treatment for a button with words on it. Unlike the glyphs it has a
/// surface at rest, because it is there to be found and not to be remembered.
struct ChromeLabelButtonStyle: ButtonStyle {
    let height: CGFloat
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Surface(configuration: configuration, height: height, shape: .rect(cornerRadius: cornerRadius))
    }

    private struct Surface: View {
        let configuration: ButtonStyleConfiguration
        let height: CGFloat
        let shape: RoundedRectangle
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            let fill = !isEnabled ? 0.08 : configuration.isPressed ? 0.32 : hovering ? 0.24 : 0.16

            configuration.label
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(height: height)
                .background(.white.opacity(fill), in: shape)
                .opacity(isEnabled ? 1 : 0.62)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .contentShape(shape)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

// MARK: - Chrome material

extension View {
    /// The background shared by every floating pod: Liquid Glass, which separates
    /// the chrome from an arbitrary, moving Metal canvas behind it. The one place
    /// that says so, for all of them to stay alike.
    ///
    /// `interactive` is the highlight-on-press variant, used by the two pods that
    /// contain controls.
    func chromeGlass(in shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

// MARK: - Permission card

/// Centered over a canvas that can't come alive because a macOS privacy
/// permission is missing. Replaces what used to be a yellow one-line banner:
/// it names the permission, restates what granting it buys, and offers the
/// fix. `AppState.handleAppActivation` clears it automatically when the user
/// returns from System Settings with the box ticked.
struct PermissionCard: View {
    @Environment(AppState.self) private var appState
    let permission: PrivacyPermission

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: permission.symbol)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.bottom, 6)
                .accessibilityHidden(true)
            Text(permission.actionTitle)
                .font(.title3.weight(.semibold))
            Text(permission.explanation)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Open System Settings…") {
                    appState.openPermissionSettings(permission)
                }
                .buttonStyle(.borderedProminent)
                Button("Try Again") {
                    appState.retryBlockedSource()
                }
            }
            .padding(.top, 12)
        }
        .chromeForeground()
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
        .frame(width: 430)
        .chromeGlass(in: .rect(cornerRadius: 24))
    }
}

// MARK: - Now playing badge

struct NowPlayingBadge: View {
    let info: NowPlayingInfo
    /// What the artwork tile samples — the current visualizer's palette, so
    /// the badge belongs to the same picture as the canvas behind it.
    let palette: PaletteSwatch
    /// Drops the album from the subtitle when horizontal room is tight.
    var compact = false
    /// Connects the player that `info.offer` is about.
    var connect: (MediaPlayer) -> Void = { _ in }

    /// The badge's own corner, and the inset its artwork sits at. The artwork's
    /// radius is the difference between them, so the two curves stay concentric
    /// — the same rule the system uses for anything nested in a rounded window.
    private static let cornerRadius: CGFloat = 16
    private static let inset: CGFloat = 6
    /// The same for the button that connects the player, at the other end.
    private static let buttonInset: CGFloat = 10

    private var artSize: CGFloat { chromePodHeight - Self.inset * 2 }

    var body: some View {
        HStack(spacing: 0) {
            // Clicking through to the player is the shortcut you reach for the
            // moment you want to change what's on — far quicker than hunting for
            // the app in the Dock. Only offered when there's somewhere to go.
            if let player = info.player {
                Button {
                    NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID)
                        .first?
                        .activate()
                } label: {
                    content
                }
                .buttonStyle(.plain)
                .help("Show in \(player.name)")
                .accessibilityLabel("\(info.title) by \(info.artist) in \(player.name)")
                .accessibilityHint("Brings \(player.name) to the front")
            } else {
                #if PLAYER_INTEGRATION
                SongPageButton(info: info) { content }
                #else
                content
                #endif
            }
            if let offer = info.offer {
                ConnectPlayerButton(offer: offer, connect: connect)
                    .buttonStyle(
                        ChromeLabelButtonStyle(
                            height: chromePodHeight - Self.buttonInset * 2,
                            cornerRadius: Self.cornerRadius - Self.buttonInset)
                    )
                    .padding(.trailing, Self.buttonInset)
                    .layoutPriority(1)
            }
        }
        .frame(height: chromePodHeight)
        .chromeGlass(in: .rect(cornerRadius: Self.cornerRadius), interactive: leadsSomewhere)
    }

    /// Whether a click on it goes anywhere.
    private var leadsSomewhere: Bool {
        #if PLAYER_INTEGRATION
        if info.page != nil { return true }
        #endif
        return info.player != nil
    }

    private var content: some View {
        HStack(spacing: 10) {
            ArtworkTile(
                info: info, palette: palette,
                size: artSize, cornerRadius: Self.cornerRadius - Self.inset)

            VStack(alignment: .leading, spacing: 1) {
                Text(info.title)
                    .font(.headline)
                subtitle
            }
            .lineLimit(1)
            .padding(.trailing, 6)
        }
        // A paused player still deserves its badge, but it shouldn't read as
        // loudly as one that's making the canvas move.
        .opacity(info.isPlaying ? 1 : 0.62)
        .animation(.easeInOut(duration: 0.25), value: info.isPlaying)
        .chromeForeground()
        .padding(Self.inset)
        // Not only where something is drawn, or a click between the lines goes through.
        .contentShape(.rect)
    }

    /// Artist and album share one line — three stacked lines no longer fit the
    /// shared pod height, and a dimmer album beside the artist gives the badge
    /// the same two-step hierarchy the pods have.
    @ViewBuilder
    private var subtitle: some View {
        HStack(spacing: 5) {
            if !info.artist.isEmpty {
                Text(info.artist)
                    .foregroundStyle(.white.opacity(0.82))
                    .layoutPriority(1)
            }
            // The button to connect the player takes the album's room.
            if !compact, info.offer == nil, !info.album.isEmpty {
                if !info.artist.isEmpty {
                    Text(verbatim: "·").foregroundStyle(.white.opacity(0.4))
                }
                Text(info.album).foregroundStyle(.white.opacity(0.55))
            }
        }
        .font(.subheadline)
    }
}

/// The button in the badge that connects the player, until the user has said yes or no.
/// Nothing asks for the permission before somebody clicks here.
private struct ConnectPlayerButton: View {
    let offer: PlayerOffer
    let connect: (MediaPlayer) -> Void

    var body: some View {
        Button {
            connect(offer.player)
        } label: {
            VStack(spacing: 0) {
                Group {
                    if offer.isConnecting {
                        Text("Connecting…")
                    } else {
                        Text("Connect \(offer.player.name)")
                    }
                }
                .font(.callout.weight(.medium))
                if let note = offer.note {
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
        }
        .chromeForeground()
        .disabled(offer.isConnecting)
        .help("Adds play, pause and skip for \(offer.player.name). macOS asks you first.")
        .accessibilityHint("Adds play, pause and skip. macOS asks you first.")
    }
}

/// The same offer for a menu, where it is still made after a no.
struct ConnectPlayerMenuItem: View {
    let appState: AppState

    var body: some View {
        if let offer = appState.playerOffer {
            Divider()
            Button {
                appState.connect(offer.player)
            } label: {
                Text("Connect \(offer.player.name)…")
                if let note = offer.note { Text(note) }
            }
            .disabled(offer.isConnecting)
        }
    }
}

/// The square at the leading edge of the now-playing badge.
///
/// Real cover art when there is any. When there isn't — which is always in the
/// Mac App Store build, and for Spotify in every build that ships — this is a gradient sampled
/// from the current visualizer's palette at an offset derived from the album
/// name, with the reporting player's icon in the corner.
///
/// That is a design decision, not a placeholder. Nobody puts image bytes in a
/// distributed notification, so the alternative was either a grey square with a
/// music note in it, or a network round-trip per track to look art up. The tile
/// costs nothing, is stable per record (so it reads as *this album's* colour
/// rather than noise), sits in the same palette as the canvas, and the player
/// icon answers the question the artwork would have: where is this coming from?
struct ArtworkTile: View {
    let info: NowPlayingInfo
    let palette: PaletteSwatch
    let size: CGFloat
    let cornerRadius: CGFloat

    /// The corner icon, sized so it reads at a glance without eating the tile.
    private var badgeSize: CGFloat { max(14, size * 0.36) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            gradient
            if let artwork = info.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .transition(.opacity)
            } else {
                // A soft highlight off the top-leading corner keeps the flat
                // gradient from looking like a swatch.
                LinearGradient(
                    colors: [.white.opacity(0.22), .clear],
                    startPoint: .topLeading, endPoint: .center)
                if info.player == nil {
                    Image(systemName: info.symbol)
                        .font(.system(size: size * 0.4, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .frame(width: size, height: size)
                }
            }
            if let icon = info.playerIcon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: badgeSize, height: badgeSize)
                    // A dark scrim under the icon: app icons are drawn to sit
                    // on a Dock, not on an arbitrary bright gradient.
                    .background(
                        Circle().fill(.black.opacity(0.35)).blur(radius: 2).padding(-1)
                    )
                    .padding(3)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
        }
        .animation(.easeInOut(duration: 0.3), value: info.artwork)
    }

    private var gradient: LinearGradient {
        let t = Self.paletteOffset(for: info.seed)
        return LinearGradient(
            colors: [palette.color(t), palette.color(Self.wrap(t + 0.42))],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Where in the palette an album sits: deterministic, evenly spread, and
    /// stable across launches.
    ///
    /// This is FNV-1a rather than `String.hashValue` on purpose. Swift seeds
    /// its hasher per process, so `hashValue` would give the same album a
    /// different colour every time the app started — the one property the tile
    /// most needs is that it doesn't.
    static func paletteOffset(for seed: String) -> Float {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Float(hash % 1000) / 1000
    }

    private static func wrap(_ t: Float) -> Float {
        t.truncatingRemainder(dividingBy: 1)
    }
}

// MARK: - Source, capture and transport (centered)

/// The main control pod: audio-source menu (with per-source extras like the
/// input-device picker), the capture button, and — for sources that can be
/// driven — previous/play/next transport buttons.
struct ControlsPod: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var state = appState
        // Built here rather than in a stored property: reading it inside
        // `body` is what registers the observation dependencies.
        let transport = appState.transport

        HStack(spacing: 8) {
            Menu {
                Picker("Audio Source", selection: $state.sourceKind) {
                    ForEach(transport.pickerSources) { kind in
                        Label(kind.label, systemImage: kind.symbol).tag(kind)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                if !transport.lockedSources.isEmpty {
                    Section("Needs Permission") {
                        ForEach(transport.lockedSources) { kind in
                            Button {
                            } label: {
                                Label(kind.label, systemImage: kind.symbol)
                            }
                            .disabled(true)
                        }
                        Button("Grant Access…") { appState.showWelcome() }
                    }
                }

                ConnectPlayerMenuItem(appState: appState)

                if state.sourceKind == .systemAudio {
                    Divider()
                    Picker("Listen To", selection: $state.systemAudioScope) {
                        ForEach(SystemAudioScope.allCases) { Text($0.label).tag($0) }
                    }
                }
                if state.sourceKind == .inputDevice {
                    Divider()
                    Picker("Input Device", selection: $state.selectedInputDeviceID) {
                        Text("Default input").tag(AudioDeviceID?.none)
                        ForEach(appState.inputDevices) { device in
                            Text(device.name).tag(AudioDeviceID?.some(device.id))
                        }
                    }
                }
                if state.sourceKind == .audioFile {
                    Divider()
                    Button("Choose File…") { appState.openFilePanel() }
                }
                // The demo isn't in the list above (it isn't a source anyone
                // chose), so this is where its transport lives — and where
                // someone who has heard the loop enough times looks first.
                if state.sourceKind == .demo {
                    Divider()
                    Button(transport.captureMenuTitle) { appState.toggleSource() }
                }
            } label: {
                PodMenuLabel(symbol: appState.sourceKind.symbol, title: appState.sourceKind.label)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            PodDivider()

            CaptureButton()

            if appState.showsTransport {
                PodDivider()

                Button {
                    appState.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                }
                .buttonStyle(ChromeIconButtonStyle())
                .help("Previous track")
                .accessibilityLabel("Previous track")

                Button {
                    appState.togglePlay()
                } label: {
                    Image(systemName: appState.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(ChromeIconButtonStyle(size: 32, prominent: true))
                .help(appState.isPlaying ? "Pause" : "Play")
                .accessibilityLabel(appState.isPlaying ? "Pause" : "Play")

                Button {
                    appState.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(ChromeIconButtonStyle())
                .help("Next track")
                .accessibilityLabel("Next track")
            }
        }
        .chromeForeground()
        .padding(.horizontal, 14)
        .frame(height: chromePodHeight)
        .chromeGlass(in: .capsule, interactive: true)
    }
}

/// Starts and stops the audio feeding the analyzer, separate from transport.
struct CaptureButton: View {
    @Environment(AppState.self) private var appState

    /// The purple of macOS's menu-bar audio-capture pill (#7163FF). Not a
    /// built-in system color — the closest, `.systemIndigo` (#5856D6), is
    /// visibly darker — so it's hardcoded.
    private static let captureTint = Color(red: 0x71 / 255.0, green: 0x63 / 255.0, blue: 0xFF / 255.0)

    var body: some View {
        let transport = appState.transport
        let active = transport.isLive

        Button {
            appState.toggleSource()
        } label: {
            Image(systemName: transport.captureSymbol)
                // Active: white glyph inside a purple disc, like the menu bar chip.
                .symbolRenderingMode(active ? .palette : .monochrome)
                // Applied inside the label so it wins over the button style's
                // own dimming — capture is a primary action and stays lit.
                .foregroundStyle(.white, Self.captureTint)
                .shadow(color: Self.captureTint.opacity(active ? 0.7 : 0), radius: 6)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(ChromeIconButtonStyle(size: 24, prominent: true))
        .animation(.easeInOut(duration: 0.2), value: active)
        .help(transport.captureHelp)
        .accessibilityLabel(transport.captureHelp)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

// MARK: - Visualizer pod (trailing)

/// Visualizer picker, options-popover button, and fullscreen toggle.
struct VisualizerPod: View {
    @Environment(AppState.self) private var appState
    /// Owned by ContentView so the chrome stays up while the popover is open.
    @Binding var optionsShown: Bool
    /// Only so the toggle can show the direction it will move in. Read once on
    /// appear because the window may already be fullscreen when the pod is built.
    @State private var isFullScreen = false

    var body: some View {
        let selection = Binding(get: { appState.visualizerID }, set: { appState.chooseVisualizer($0) })
        let directs = appState.director.directs(reduceMotion: appState.reduceMotion)

        HStack(spacing: 8) {
            Menu {
                Picker("Visualizer", selection: selection) {
                    ForEach(VisualizerRegistry.shared.all) { descriptor in
                        Text(descriptor.name).tag(descriptor.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Divider()

                DirectorToggle(appState: appState)
            } label: {
                // Whoever picks one sees here that it stays.
                PodMenuLabel(
                    symbol: directs ? "shuffle" : "sparkles", title: appState.transport.visualizerName)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(directs ? "Changes with the music" : "Stays until you pick another one")
            .accessibilityHint(directs ? "Changes with the music" : "Stays until you pick another one")

            PodDivider()

            Button {
                optionsShown.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help("Visualizer options")
            .accessibilityLabel("Visualizer options")
            .popover(isPresented: $optionsShown, arrowEdge: .top) {
                OptionsPanel()
            }

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(
                    systemName: isFullScreen
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
                .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(ChromeIconButtonStyle())
            .help(isFullScreen ? "Exit full screen" : "Enter full screen")
            .accessibilityLabel(isFullScreen ? "Exit full screen" : "Enter full screen")
        }
        .chromeForeground()
        .padding(.horizontal, 14)
        .frame(height: chromePodHeight)
        .chromeGlass(in: .capsule, interactive: true)
        .onAppear {
            isFullScreen = NSApp.keyWindow?.styleMask.contains(.fullScreen) ?? false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
    }
}

// MARK: - Options panel

/// The popover for tuning the current visualizer: palette swatches, the
/// shared Sensitivity/Speed sliders, and whatever options the visualizer's
/// descriptor declares — the UI is generated from the descriptor, so new
/// visualizers get their controls for free.
struct OptionsPanel: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let settings = appState.settings
        let descriptor = VisualizerRegistry.shared.descriptor(id: appState.visualizerID)

        VStack(alignment: .leading, spacing: 0) {
            if let descriptor {
                header(descriptor, settings: settings)

                Divider()

                VStack(alignment: .leading, spacing: 20) {
                    OptionSection("Palette") {
                        PalettePicker(
                            descriptor: descriptor, cover: appState.coverColors,
                            selection: settings.paletteBinding(descriptor))
                    }

                    OptionSection("Audio Response") {
                        LabeledSlider(
                            name: "Sensitivity",
                            value: settings.binding(descriptor, \.sensitivity),
                            range: VisualizerTuning.sensitivities,
                            defaultValue: 1.0)
                        LabeledSlider(
                            name: "Speed",
                            value: settings.binding(descriptor, \.speed),
                            range: VisualizerTuning.speeds,
                            defaultValue: 1.0)
                    }

                    if !descriptor.options.isEmpty {
                        OptionSection("\(descriptor.name) Options") {
                            ForEach(descriptor.options) { option in
                                switch option.kind {
                                case .slider:
                                    LabeledSlider(
                                        name: option.name,
                                        value: settings.binding(descriptor, option: option),
                                        range: option.range,
                                        defaultValue: option.defaultValue)
                                case .toggle:
                                    LabeledToggle(
                                        name: option.name,
                                        isOn: settings.binding(descriptor, toggle: option))
                                case .choice(let choices):
                                    LabeledChoice(
                                        name: option.name,
                                        choices: choices,
                                        selection: settings.binding(descriptor, choice: option))
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 340)
    }

    /// Name, tagline, and the reset that only applies to this visualizer.
    private func header(_ descriptor: VisualizerDescriptor, settings: VisualizerSettings) -> some View {
        let isDefault = settings.isDefault(descriptor)

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.name)
                    .font(.headline)
                Text(descriptor.tagline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { settings.reset(descriptor) }
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .hitTarget(horizontal: 8, vertical: 8)
            }
            .buttonStyle(.borderless)
            .disabled(isDefault)
            .help(isDefault ? "Already at defaults" : "Reset \(descriptor.name) to defaults")
            .accessibilityLabel(isDefault ? "Already at defaults" : "Reset \(descriptor.name) to defaults")
        }
        .padding(18)
    }
}

/// Small caption-headed group used throughout the options popover.
struct OptionSection<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content
        }
    }
}

/// Horizontal row of gradient swatches, one per palette that this visualizer can have,
/// each labelled.
struct PalettePicker: View {
    let descriptor: VisualizerDescriptor
    let cover: CoverColors?
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(descriptor.palettes(), id: \.self) { index in
                let name = Palettes.names[index]
                let isSelected = selection == index
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selection = index }
                } label: {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(gradient(for: index))
                            .frame(height: 26)
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        isSelected ? Color.white : .white.opacity(0.15),
                                        lineWidth: isSelected ? 2 : 1)
                            }
                        Text(name)
                            .font(.system(size: 9))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .lineLimit(1)
                    }
                    // The label and the gap between it and the swatch count too.
                    .hitTarget(horizontal: 3, vertical: 4)
                }
                .buttonStyle(.plain)
                .help(Text(help(for: index)))
                .accessibilityLabel("\(name) palette")
                .accessibilityHint(isWaiting(index) ? Text(help(for: index)) : Text(verbatim: ""))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    /// Without a cover this shows what the canvas shows then, the visualizer's own default.
    private func gradient(for palette: Int) -> LinearGradient {
        LinearGradient(
            colors: descriptor.swatch(for: palette, cover: cover).stops,
            startPoint: .leading, endPoint: .trailing)
    }

    /// Whether picking this one changes nothing until there is a cover.
    private func isWaiting(_ palette: Int) -> Bool { palette == Palettes.cover && cover == nil }

    private func help(for palette: Int) -> LocalizedStringResource {
        switch palette {
        case Palettes.own: "The colors \(descriptor.name) was designed with"
        case Palettes.cover where isWaiting(palette): "The colors of the cover, as soon as one is showing"
        case Palettes.cover: "The colors of the cover"
        default: "\(Palettes.names[palette])"
        }
    }
}

struct LabeledSlider: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// When given, the row offers a one-click revert once it's been moved.
    var defaultValue: Double?

    private var isModified: Bool {
        guard let defaultValue else { return false }
        return abs(value - defaultValue) > 0.005
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(name).font(.caption)
                Spacer(minLength: 4)
                if isModified, let defaultValue {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { value = defaultValue }
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9))
                            .hitTarget(horizontal: 8, vertical: 8)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Reset to default")
                    .accessibilityLabel("Reset \(name) to default")
                    .transition(.opacity)
                }
                Text(value, format: .number.precision(.fractionLength(2)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isModified ? .primary : .secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}

/// The switch counterpart of `LabeledSlider`, for options that are on or off.
/// No per-row revert: flipping it back is already one click.
struct LabeledToggle: View {
    let name: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.caption)
            Spacer(minLength: 4)
            Toggle(name, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(name)
        }
    }
}

/// The pop-up counterpart of `LabeledSlider`, for options that name their
/// values. No per-row revert, for the same reason as `LabeledToggle`.
struct LabeledChoice: View {
    let name: String
    let choices: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(name).font(.caption)
            Spacer(minLength: 4)
            Picker(name, selection: $selection) {
                ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                    Text(choice).tag(index)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel(name)
        }
    }
}
