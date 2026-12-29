import SwiftUI

/// Everything about the sound, in one pod: what is playing, where in the song it is, the buttons for it, and at the end
/// where the sound comes from. It is there whatever is heard, so there is always one place to look and to click.
struct SoundPod: View {
    @Environment(AppState.self) private var appState
    let info: NowPlayingInfo
    /// What the tile in place of a cover is made of: the palette on the canvas, so that the two belong together.
    let palette: PaletteSwatch
    /// For a narrow window: without the name next to the symbol of the Source, and as wide as there is room.
    let isCompact: Bool
    /// How wide the timeline is at most, where there is one and the pod isn't compact.
    let timelineWidth: CGFloat
    /// Whether anybody can see it. The timeline stands still otherwise.
    let isVisible: Bool

    var body: some View {
        HStack(spacing: 10) {
            HeardSong(
                given: info, palette: palette, showsAlbum: !isCompact && info.offer == nil,
                // The button for the Source says it already, unless the pod is compact.
                showsSource: isCompact, timelineWidth: isCompact ? .infinity : timelineWidth,
                isVisible: isVisible
            )
            .frame(maxWidth: isCompact ? .infinity : nil, alignment: .leading)
            if appState.awaitedFile != nil {
                // The words next to it say what for.
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
            buttons.layoutPriority(1)
            PodDivider()
            SourceButton(isCompact: isCompact).layoutPriority(1)
        }
        .chromeForeground()
        .padding(.trailing, PodShape.buttonInset)
        .frame(height: chromePodHeight)
        .chromeGlass(in: .rect(cornerRadius: PodShape.corner), interactive: true)
    }

    // MARK: - Buttons

    /// What there is to press about what is heard, if anything. Never two things that both look like play, and not what
    /// the card for a missing permission has already.
    @ViewBuilder private var buttons: some View {
        if appState.sourceKind.isListenedTo, !appState.isLive, appState.blockedPermission == nil {
            Button("Listen") { appState.toggleSource() }
                .font(.callout.weight(.medium))
                .buttonStyle(ChromeLabelButtonStyle())
                .help("Start listening (⌘L)")
        } else if appState.showsTransport {
            HStack(spacing: 8) {
                Button {
                    appState.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                }
                .buttonStyle(ChromeIconButtonStyle())
                .help("Previous track (⌘←)")
                .accessibilityLabel("Previous track")
                PlayButton()
                Button {
                    appState.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(ChromeIconButtonStyle())
                .help("Next track (⌘→)")
                .accessibilityLabel("Next track")
            }
        } else if appState.sourceKind == .audioFile, !appState.hasFile || appState.awaitedFile != nil {
            // This looks for the last file once more, whose drive may be connected by now, and asks for another if it is
            // still gone. While it looks, a second press asks at once.
            let isLooking = appState.awaitedFile != nil
            Button("Choose…") { if isLooking { appState.openFilePanel() } else { appState.togglePlay() } }
                .font(.callout.weight(.medium))
                .buttonStyle(ChromeLabelButtonStyle())
                .help(
                    appState.missingFile == nil || isLooking
                        ? "Choose an audio file (⌘O)" : "Look for the file again, or choose another")
        } else if !appState.sourceKind.isListenedTo {
            PlayButton()
        } else if let offer = info.offer {
            ConnectPlayerButton(offer: offer) { appState.connect($0) }
                .buttonStyle(ChromeLabelButtonStyle())
        }
    }
}

/// Play and pause, for whatever can be: the Player that is connected, the file or the Demo Track.
private struct PlayButton: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let isPlaying = appState.isPlaying
        Button {
            appState.togglePlay()
        } label: {
            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(ChromeIconButtonStyle(size: 32, prominent: true))
        .help(isPlaying ? "Pause (Space)" : "Play (Space)")
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// The button in the pod that connects the player, until the user has said yes or no.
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
                        .font(.caption2)
                        .foregroundStyle(.ink(0.72))
                }
            }
        }
        .disabled(offer.isConnecting)
        .help("Adds play, pause and skip for \(offer.player.name). macOS asks you first.")
        .accessibilityHint("Adds play, pause and skip. macOS asks you first.")
    }
}

// MARK: - Where the sound comes from

/// The Source, and the menu to choose another. While the app listens to something its symbol is on a purple disc, like
/// the one that macOS shows in the menu bar then.
private struct SourceButton: View {
    @Environment(AppState.self) private var appState
    @Environment(\.isEnabled) private var isEnabled
    let isCompact: Bool
    @State private var hovering = false

    /// Of macOS's own sign for an app that hears the Mac. None of the system's colors is the same.
    private static let listening = Color(red: 0x71 / 255.0, green: 0x63 / 255.0, blue: 0xFF / 255.0)

    var body: some View {
        let kind = appState.sourceKind
        let listens = appState.isHearing

        Menu {
            SourceMenuItems(appState: appState)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .background(
                        listens ? AnyShapeStyle(Self.listening) : AnyShapeStyle(.wash(0.12)), in: .circle
                    )
                    .contentTransition(.symbolEffect(.replace))
                if !isCompact {
                    Text(kind.label).font(.callout.weight(.semibold))
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.ink(0.6))
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .frame(height: 36)
            // White on glass doesn't dim by itself.
            .opacity(isEnabled ? 1 : 0.45)
            .background(.wash(hovering ? 0.1 : 0), in: .rect(cornerRadius: PodShape.buttonCorner))
            .contentShape(.rect)
            // In here and not on the menu, or VoiceOver gets a menu for every part of the label.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Source")
            .accessibilityValue(kind.label)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(listens ? "Listening to \(kind.label). Choose another source." : "Choose another source")
    }
}

/// Everything about where the sound comes from. The menu bar has the same.
struct SourceMenuItems: View {
    let appState: AppState
    /// Only in the menu bar. In the pod's menu they would show and not work.
    var hasShortcuts = false

    var body: some View {
        @Bindable var state = appState
        let source = Binding(get: { appState.sourceKind }, set: { appState.chooseSource($0) })

        Picker("Source", selection: source) {
            ForEach(AudioSourceKind.menuOrder) { kind in
                Label(kind.label, systemImage: kind.symbol).tag(kind)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()

        switch appState.sourceKind {
        case .systemAudio:
            Picker("Listen To", selection: $state.systemAudioScope) {
                ForEach(SystemAudioScope.allCases) { Text($0.label).tag($0) }
            }
        case .inputDevice:
            Picker("Input Device", selection: $state.selectedInputDeviceID) {
                Text("Default Input").tag(AudioInputDevice.ID?.none)
                ForEach(appState.inputDevices) { Text($0.name).tag(Optional($0.id)) }
            }
        case .audioFile:
            Button("Choose Another File…") { appState.openFilePanel() }
        case .demo:
            EmptyView()
        }
        if appState.sourceKind.isListenedTo {
            Button {
                oncePerPress(appState.toggleSource)
            } label: {
                Text(appState.transport.captureMenuTitle)
            }
            .keyboardShortcut(hasShortcuts ? KeyboardShortcut("l") : nil)
        }

        ConnectPlayerMenuItem(appState: appState)
    }
}

/// The offer of the pod for a menu, where it is still made after a no.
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
