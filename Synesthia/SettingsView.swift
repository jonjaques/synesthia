import SwiftUI

/// The Settings window (⌘,). App-wide preferences live here; everything
/// scoped to one visualizer (sensitivity, speed, palette, its own options)
/// stays in the canvas options popover instead.
struct SettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var appState = appState
        Form {
            Section("Audio") {
                Toggle(isOn: $appState.loudnessNormalizationEnabled) {
                    Text("Normalize Loudness")
                    Text(
                        "Slowly adapts to how loud the source actually is, so a quiet microphone and loud music both fill the picture without retuning Sensitivity."
                    )
                }
                .toggleStyle(.switch)
            }

            if let device = appState.ear.device { PictureDelaySection(ear: appState.ear, device: device) }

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

            DirectorSection(appState: appState)
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}

/// Makes the picture wait for the sound, or come sooner, for the device that the Mac plays to.
private struct PictureDelaySection: View {
    @Bindable var ear: WayToTheEar
    let device: OutputDevice

    var body: some View {
        Section {
            LabeledContent {
                HStack {
                    Text("\(signedDelay) ms").monospacedDigit()
                    Button("Reset") { ear.delay = 0 }
                        .controlSize(.small)
                        .disabled(ear.delay == 0)
                }
            } label: {
                Text("Picture Delay for \(device.name)")
                Text(
                    "If the picture comes before the sound, move this to the right. If it comes after the sound, move it to the left."
                )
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
        } header: {
            Text("In Time with the Sound")
        } footer: {
            if milliseconds > 0 {
                Text(
                    "Synesthia already allows for the \(milliseconds) ms that this device says it takes. Every device keeps its own setting. It makes no difference to a microphone."
                )
            } else {
                Text(
                    "This device doesn't say how long it takes. Every device keeps its own setting. It makes no difference to a microphone."
                )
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
            Text("Player Control")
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

/// Whether the Director is on.
private struct DirectorSection: View {
    let appState: AppState

    var body: some View {
        Section("Visualizers") {
            DirectorToggle(appState: appState) {
                if appState.reduceMotion {
                    Text("Off while Reduce Motion is on in System Settings.")
                } else {
                    Text(
                        "Goes on to another visualizer every half minute or so, in time with the music. Picking one yourself turns this off."
                    )
                }
            }
            .toggleStyle(.switch)
        }
    }
}

/// The same switch for the menus next to the visualizers' names, without the `details`.
struct DirectorToggle<Details: View>: View {
    let appState: AppState
    @ViewBuilder var details: Details

    var body: some View {
        // Unchecked under Reduce Motion, because then nothing switches.
        let isOn = Binding(
            get: { appState.director.directs(reduceMotion: appState.reduceMotion) },
            set: { appState.director.isOn = $0 })
        Toggle(isOn: isOn) {
            Text("Change with the Music")
            details
        }
        .disabled(appState.reduceMotion)
    }
}

extension DirectorToggle where Details == EmptyView {
    init(appState: AppState) { self.init(appState: appState) {} }
}
