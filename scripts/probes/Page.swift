import SwiftUI

/// What every probe looks like. The question, what to do, the buttons and what came out.
struct Page<Controls: View, Found: View>: View {
    let title: String
    let question: String
    let steps: [String]
    @ViewBuilder let controls: Controls
    @ViewBuilder let found: Found

    var body: some View {
        Form {
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { number, step in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(number + 1)").foregroundStyle(.secondary).monospacedDigit()
                        Text(step).textSelection(.enabled)
                    }
                }
            } header: {
                Text(question).font(.title3)
            }
            Section { controls }
            Section("What it found") { found }
        }
        .formStyle(.grouped)
        .navigationTitle(title)
    }
}

/// How loud it is, from silence to -60 dB up to full.
struct Meter: View {
    let level: Float

    var body: some View {
        let height = level > 0 ? max(0, 1 + 20 * log10(Double(level)) / 60) : 0
        HStack {
            ProgressView(value: min(height, 1))
            Text(level > 0 ? "sound" : "silence").foregroundStyle(.secondary).frame(width: 60)
        }
        .frame(minWidth: 240)
    }
}
