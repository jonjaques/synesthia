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

            #if MUSIC_APP_SOURCE
            PlayerControlSection(remote: appState.remote, connect: { appState.connect($0) })
            #endif
            #if PLAYER_INTEGRATION
            if appState.songNames.isOffered { SongNamesSection(names: appState.songNames) }
            #endif

            AutomaticSwitchSection(settings: appState.automaticSwitch, reduceMotion: appState.reduceMotion)
        }
        .formStyle(.grouped)
        .frame(width: 420)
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

/// When the canvas moves on to another visualizer by itself, and between which.
private struct AutomaticSwitchSection: View {
    @Bindable var settings: AutomaticSwitchSettings
    let reduceMotion: Bool

    var body: some View {
        Section("Visualizers") {
            Toggle(isOn: $settings.isOn) {
                Text("Switch Automatically")
                if reduceMotion {
                    Text("Off while Reduce Motion is on in System Settings.")
                } else {
                    Text("Fades to the next visualizer on a beat. Music without a clear beat stays on one.")
                }
            }
            .toggleStyle(.switch)
            .disabled(reduceMotion)

            Group {
                Picker("Switch After", selection: $settings.beats) {
                    ForEach(AutomaticSwitchSettings.beatChoices, id: \.self) { Text("\($0) beats").tag($0) }
                }
                Picker("Minimum Time", selection: $settings.seconds) {
                    ForEach(AutomaticSwitchSettings.secondChoices, id: \.self) { seconds in
                        Text(
                            Duration.seconds(seconds),
                            format: .units(allowed: [.minutes, .seconds], width: .wide)
                        )
                        .tag(seconds)
                    }
                }
                LabeledContent {
                    VStack(alignment: .leading) {
                        ForEach(VisualizerRegistry.shared.all) { descriptor in
                            Toggle(descriptor.name, isOn: takesPart(descriptor.id))
                        }
                    }
                    .toggleStyle(.checkbox)
                } label: {
                    Text("Switch Between")
                    if !settings.hasEnough {
                        Text("Choose at least two.")
                    }
                }
            }
            .disabled(reduceMotion || !settings.isOn)
        }
    }

    private func takesPart(_ id: String) -> Binding<Bool> {
        Binding(get: { settings.takesPart(id) }, set: { settings.setTakesPart(id, $0) })
    }
}

/// The on/off half of that, for the menus next to the visualizers' names.
struct AutomaticSwitchToggle: View {
    let appState: AppState

    var body: some View {
        @Bindable var settings = appState.automaticSwitch
        // Unchecked under Reduce Motion, because then nothing switches.
        let isOn = Binding(
            get: { settings.isOn && !appState.reduceMotion }, set: { settings.isOn = $0 })
        Toggle("Switch Automatically", isOn: isOn)
            .disabled(appState.reduceMotion)
    }
}
