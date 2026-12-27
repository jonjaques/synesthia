import SwiftUI

/// What `probes.sh cost` measured. The app can't measure it itself, because the sketches
/// read their shaders from the repository, which the sandbox doesn't allow. So the script
/// puts its result into the app.
nonisolated struct Cost: Codable, Sendable {
    struct Sketch: Codable, Sendable, Identifiable {
        var id: String { name }
        var name: String
        /// Milliseconds of GPU time per frame, at 2880 × 1800 and at 5120 × 2880.
        var small: Double
        var large: Double
        /// The first on the M6 that the plan was written on.
        var reference: Double
    }
    var chip: String
    var sketches: [Sketch]
    /// What it means for the limit that visualizers have to keep.
    var verdict: String

    static let measured = Bundle.main.url(forResource: "cost", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(Cost.self, from: Data(contentsOf: $0)) }
}

struct CostPage: View {
    var body: some View {
        Page(
            title: "Cost",
            question: "What do the seventeen sketches cost on the MacBook Air?",
            steps: [
                "Do this on the MacBook Air, plugged in and with nothing else going on.",
                "Run: make probes ARGS=cost",
                "It takes a few minutes, prints a table and says what limit it leads to. The app has the table here the next time it is built.",
            ]
        ) {
            EmptyView()
        } found: {
            if let cost = Cost.measured {
                Text("On \(cost.chip). \(cost.verdict)")
                Table(cost.sketches) {
                    TableColumn("Sketch", value: \.name)
                    TableColumn("2880 × 1800") { Text("\($0.small, specifier: "%.2f") ms") }
                    TableColumn("5120 × 2880") { Text("\($0.large, specifier: "%.2f") ms") }
                    TableColumn("Against the M6") { Text("\($0.small / $0.reference, specifier: "%.2f") ×") }
                }
                .frame(height: 460)
            } else {
                Text("Not measured on this Mac yet.")
            }
        }
    }
}
