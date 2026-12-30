import SwiftUI

/// The Settings window (⌘,), for what belongs to the whole app. Everything
/// about one visualizer (sensitivity, speed, palette, its own options) is in the
/// options over the canvas, and which of them are favorites or hidden is in the
/// gallery.
struct SettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        Form {
            Section {
                Toggle(isOn: $appState.loudnessNormalizationEnabled) {
                    Text("Normalize Loudness")
                    Text(
                        "Quiet music and loud music fill the picture alike. Without it, Sensitivity has to be set anew for each."
                    )
                }
                .toggleStyle(.switch)

                if let device = appState.ear.device { PictureDelayRow(ear: appState.ear, device: device) }
            } header: {
                Text("Sound")
            } footer: {
                if appState.ear.device != nil {
                    Text(
                        "Synesthia keeps the picture delay of each device. It doesn't apply to a microphone.")
                }
            }

            VisualizersSection(appState: appState)

            #if MUSIC_APP_SOURCE
            PlayerControlSection(remote: appState.remote, connect: { appState.connect($0) })
            #endif
            #if PLAYER_INTEGRATION
            if appState.songMemory.isAvailable {
                SongMemorySection(
                    memory: appState.songMemory, hearsOnlyPlayers: appState.systemAudioScope == .players)
            }
            if appState.songNames.isOffered { SongNamesSection(names: appState.songNames) }
            #endif
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}

/// Makes the picture wait for the sound, or come sooner, for the device that the Mac plays to.
private struct PictureDelayRow: View {
    @Bindable var ear: WayToTheEar
    let device: OutputDevice

    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent {
                HStack {
                    Text("\(signedDelay) ms").monospacedDigit()
                    Button("Reset") { ear.delay = 0 }
                        .controlSize(.small)
                        .disabled(ear.delay == 0)
                }
            } label: {
                Text("Picture Delay for \(device.name)")
                if milliseconds > 0 {
                    Text(
                        "If the picture comes before the sound, move this toward Later. The \(milliseconds) ms that this device reports are already included."
                    )
                } else {
                    Text(
                        "If the picture comes before the sound, move this toward Later. This device doesn't report how long it takes."
                    )
                }
            }
            // Not with its `step`, which draws a hundred ticks. `delay` rounds.
            Slider(value: $ear.delay, in: ear.reach, neutralValue: 0) {
                Text("Picture Delay for \(device.name)")
            } minimumValueLabel: {
                Text("Sooner")
            } maximumValueLabel: {
                Text("Later")
            }
            .labelsHidden()
            .accessibilityValue(spokenValue)
            // Its own steps are a tenth of the way, which is much too far.
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: ear.delay += WayToTheEar.step
                case .decrement: ear.delay -= WayToTheEar.step
                @unknown default: break
                }
            }
        }
    }

    /// What the device says that it takes.
    private var milliseconds: Int { Int((1_000 * device.way).rounded()) }

    private var signedDelay: String {
        ear.delay.formatted(
            .number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
    }

    private var spokenValue: Text {
        let size = abs(ear.delay).formatted(.number.precision(.fractionLength(0)))
        return ear.delay == 0
            ? Text("Not moved")
            : ear.delay > 0 ? Text("\(size) milliseconds later") : Text("\(size) milliseconds sooner")
    }
}

#if MUSIC_APP_SOURCE
/// A switch per player that Synesthia can control. The only place to turn one off, and
/// where to turn one back on that the badge no longer offers.
private struct PlayerControlSection: View {
    let remote: PlayerRemote
    let connect: (MediaPlayer) -> Void

    var body: some View {
        Section {
            ForEach(MediaPlayer.all.filter(\.isScriptable)) { player in
                let connection = remote.connection(to: player)
                // macOS can't ask about a player that isn't running.
                let canConnect = remote.running.contains(player.id)
                Toggle(isOn: isConnected(player)) {
                    Text(player.name)
                    if connection != .connected, !canConnect {
                        Text("Open \(player.name) to connect it.")
                    } else if remote.hasCovers(player) {
                        Text("Play, pause and skip from the canvas, and see the cover of the song.")
                    } else {
                        Text("Play, pause and skip from the canvas.")
                    }
                    if let note = remote.note(for: player) { Text(note) }
                }
                .toggleStyle(.switch)
                .disabled(connection == .asking || (connection != .connected && !canConnect))
            }
        } header: {
            Text("Music and Spotify")
        } footer: {
            Text("macOS asks once for each. Synesthia shows what is playing without it.")
        }
    }

    private func isConnected(_ player: MediaPlayer) -> Binding<Bool> {
        Binding(
            get: { [.connected, .asking].contains(remote.connection(to: player)) },
            set: { $0 ? connect(player) : remote.disconnect(player) })
    }
}
#endif

/// Whether the canvas changes by itself, and who is in on it. Which ones are favorites or hidden is set in the gallery,
/// where one sees them. Somebody who looks for it here gets there with a click.
struct VisualizersSection: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("Visualizers") {
            DirectorToggle(appState: appState, isExplained: true).toggleStyle(.switch)

            LabeledContent {
                Button("Show Gallery") {
                    if !appState.show(.gallery) { openWindow(id: SynesthiaApp.mainWindowID) }
                }
            } label: {
                Text("Favorites and Hidden Ones")
                Text(Self.note(on: appState.director, of: VisualizerRegistry.shared.all))
            }
        }
    }

    /// Those that it is about by name. Without any it says what there is to do.
    static func note(
        on director: DirectorSettings, of all: [VisualizerDescriptor]
    ) -> LocalizedStringResource {
        func names(_ ids: Set<String>) -> String? {
            let names = all.filter { ids.contains($0.id) }.map(\.name)
            return names.isEmpty ? nil : names.formatted(.list(type: .and))
        }
        return switch (names(director.favorites), names(director.hidden)) {
        case (nil, nil): "Favorites come on twice as often, and hidden ones never by themselves."
        case (let favorites?, nil): "Favorites: \(favorites)."
        case (nil, let hidden?): "Hidden: \(hidden)."
        case (let favorites?, let hidden?): "Favorites: \(favorites). Hidden: \(hidden)."
        }
    }
}

/// The switch of the Director, for Settings, the menu bar and the gallery.
struct DirectorToggle: View {
    let appState: AppState
    /// Whether what it does is written below it. Everywhere else it is in the tooltip.
    var isExplained = false

    var body: some View {
        // Unchecked under Reduce Motion, because then nothing switches.
        let isOn = Binding(
            get: { appState.director.directs(reduceMotion: appState.reduceMotion) },
            set: { isOn in oncePerPress { appState.letDirectorChoose(isOn) } })
        let note = Self.note(reduceMotion: appState.reduceMotion)
        Toggle(isOn: isOn) {
            Text("Change with the Music")
            if isExplained { Text(note) }
        }
        .disabled(appState.reduceMotion)
        .help(isExplained ? Text(verbatim: "") : Text(note))
    }

    /// What it does, or why it does nothing.
    static func note(reduceMotion: Bool) -> LocalizedStringResource {
        reduceMotion
            ? "Off while Reduce Motion is on in System Settings."
            : "Goes on to another visualizer every half minute or so, in time with the music. Picking one yourself turns this off."
    }
}
