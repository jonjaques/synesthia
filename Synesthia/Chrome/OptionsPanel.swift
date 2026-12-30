import SwiftUI

/// The popover for the visualizer on the canvas: its palette, how it answers to the sound, and whatever options its
/// descriptor declares, each on one line. It is made from the descriptor, so a new visualizer gets its controls for
/// free. Everything in here belongs to that visualizer alone.
struct OptionsPanel: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let settings = appState.settings

        if let descriptor = VisualizerRegistry.shared.descriptor(id: appState.visualizerID) {
            VStack(alignment: .leading, spacing: 18) {
                header(descriptor, settings: settings)

                OptionSection("Palette") {
                    PalettePicker(
                        descriptor: descriptor, cover: appState.coverColors,
                        playersWithCovers: appState.playersWithCovers,
                        selection: settings.paletteBinding(descriptor))
                }

                // Every visualizer has these two.
                OptionSection("Motion") {
                    LabeledSlider(
                        name: "Sensitivity",
                        value: settings.binding(descriptor, \.sensitivity),
                        range: VisualizerTuning.sensitivities,
                        defaultValue: 1.0
                    )
                    .help("How strongly it answers to the sound")
                    LabeledSlider(
                        name: "Speed",
                        value: settings.binding(descriptor, \.speed),
                        range: VisualizerTuning.speeds,
                        defaultValue: 1.0
                    )
                    .help("How fast everything moves that isn't the beat")
                }

                if !descriptor.options.isEmpty {
                    OptionSection("Only in \(descriptor.name)") {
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
            .frame(width: 360)
        }
    }

    private func header(_ descriptor: VisualizerDescriptor, settings: VisualizerSettings) -> some View {
        let isDefault = settings.isDefault(descriptor)

        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.name)
                    .font(.headline)
                Text(descriptor.tagline)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Reset") {
                withAnimation(.easeInOut(duration: 0.2)) { settings.reset(descriptor) }
            }
            .controlSize(.small)
            .disabled(isDefault)
            .help(isDefault ? "Everything is as it was at the start" : "Reset \(descriptor.name) (⇧⌘R)")
            .accessibilityLabel("Reset \(descriptor.name)")
        }
    }
}

/// A group of options with a name.
struct OptionSection<Content: View>: View {
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

/// Horizontal row of gradient swatches, one per palette that this visualizer can have,
/// each labelled.
struct PalettePicker: View {
    let descriptor: VisualizerDescriptor
    let cover: CoverColors?
    /// By name (see `AppState.playersWithCovers`).
    let playersWithCovers: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(descriptor.palettes(cover: cover, picked: selection), id: \.self) { index in
                let name = Palettes.names[index]
                let isSelected = selection == index
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selection = index }
                } label: {
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(gradient(for: index))
                            // Without a cover these are other colors than it will have.
                            .opacity(isWaiting(index) ? 0.5 : 1)
                            .frame(height: 26)
                            .overlay {
                                if isWaiting(index) {
                                    Image(systemName: "photo").font(.caption).foregroundStyle(.white)
                                }
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        isSelected ? Color.white : .white.opacity(0.15),
                                        lineWidth: isSelected ? 2 : 1)
                            }
                        Text(name)
                            .font(.caption2)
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
        case Palettes.cover where isWaiting(palette):
            Self.whereCoversComeFrom(players: playersWithCovers)
        case Palettes.cover: "The colors of the cover"
        default: "\(Palettes.names[palette])"
        }
    }

    /// For somebody who has picked the palette and sees no cover. Only a file that is open has one in every build.
    static func whereCoversComeFrom(players: [String]) -> LocalizedStringResource {
        players.isEmpty
            ? "The colors of the cover in your file"
            : "The colors of the cover in your file, or from \(players.formatted(.list(type: .or))) once it is connected"
    }
}

/// How wide the names in front of the controls are, so that all of those begin at the same place.
private let optionNameWidth: CGFloat = 104

struct LabeledSlider: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// Once it has been moved, a click on the number puts it back here.
    let defaultValue: Double

    private var isModified: Bool { abs(value - defaultValue) > 0.005 }
    private var number: some View {
        Text(value, format: .number.precision(.fractionLength(2))).monospacedDigit()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .lineLimit(1)
                .frame(width: optionNameWidth, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: $value, in: range) { Text(name) }
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(Text(value, format: .number.precision(.fractionLength(2))))
            Group {
                if isModified {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { value = defaultValue }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise").font(.caption2.weight(.semibold))
                            number
                        }
                        .frame(width: 48, alignment: .trailing)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Reset \(name)")
                    .accessibilityLabel("Reset \(name)")
                } else {
                    // Not a button that is disabled, which macOS dims once more and nobody could read. The slider says
                    // the same to VoiceOver.
                    number.foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .frame(width: 48, alignment: .trailing)
        }
        .font(.callout)
        .frame(minHeight: 20)
    }
}

/// The same for options that are on or off. Flipping one back is already one click.
struct LabeledToggle: View {
    let name: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.callout).accessibilityHidden(true)
            Spacer(minLength: 4)
            Toggle(name, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(name)
        }
    }
}

/// And for options that name their values.
struct LabeledChoice: View {
    let name: String
    let choices: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.callout).accessibilityHidden(true)
            Spacer(minLength: 4)
            Picker(name, selection: $selection) {
                ForEach(choices.indices, id: \.self) { index in
                    Text(choices[index]).tag(index)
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
