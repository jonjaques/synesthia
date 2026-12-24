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

            AutomaticSwitchSection(settings: appState.automaticSwitch, reduceMotion: appState.reduceMotion)
        }
        .formStyle(.grouped)
        .frame(width: 420)
    }
}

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
                        ForEach(VisualizerRegistry.all) { descriptor in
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
