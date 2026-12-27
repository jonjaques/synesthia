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
