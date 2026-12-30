import SwiftUI

/// The visualizers the app offers, in menu order.
///
/// A plain value, so that tests can make one of their own. The app's is `shared`.
struct VisualizerRegistry {
    /// `scripts/take-screenshots.sh` reads this list, and each id out of the file
    /// that is named like its class. So it takes one line per visualizer, and
    /// `make healthcheck` fails when the script can't follow.
    static var shared = VisualizerRegistry([
        NebulaVisualizer.descriptor,
        TunnelVisualizer.descriptor,
        AuroraVisualizer.descriptor,
        BarsVisualizer.descriptor,
        HolidaysVisualizer.descriptor,
        NightDriveVisualizer.descriptor,
        EventHorizonVisualizer.descriptor,
        SilkVisualizer.descriptor,
        CymaticsVisualizer.descriptor,
        FireworksVisualizer.descriptor,
        MyceliumVisualizer.descriptor,
        InkVisualizer.descriptor,
        FerrofluidVisualizer.descriptor,
        PulsarVisualizer.descriptor,
        KaleidoVisualizer.descriptor,
        LaserShowVisualizer.descriptor,
        MedusaVisualizer.descriptor,
        MarblingVisualizer.descriptor,
        MurmurationVisualizer.descriptor,
        CathedralVisualizer.descriptor,
        LissajousVisualizer.descriptor,
        RainVisualizer.descriptor,
    ])

    private(set) var all: [VisualizerDescriptor]

    /// Takes them as they are. Two with the same id are a mistake that a test finds,
    /// and it couldn't if one of them were left out here.
    init(_ all: [VisualizerDescriptor]) {
        self.all = all
    }

    /// Plugin entry point: external code can add visualizers at runtime. An id that
    /// is taken stays with whoever had it first, because tunings are stored by id.
    mutating func register(_ descriptor: VisualizerDescriptor) {
        guard self.descriptor(id: descriptor.id) == nil else { return }
        all.append(descriptor)
    }

    func descriptor(id: String) -> VisualizerDescriptor? {
        all.first { $0.id == id }
    }

    /// ⌘1 to ⌘9 for the first nine, and nothing for the rest. A `KeyEquivalent` is a
    /// single character, and "10" isn't one: made into a `Character` it crashes.
    func shortcut(for id: String) -> KeyboardShortcut? {
        guard let index = all.firstIndex(where: { $0.id == id }), index < 9 else { return nil }
        return KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
    }
}
