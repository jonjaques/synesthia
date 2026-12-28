import Metal

/// Pictures that check the check. What each of them has to get is known, so `--self-test` finds out whether
/// `BeatMeter`, `FlashMeter` and macOS's detector still say so.
struct Control {
    let id: String
    let fragment: String
    /// The counts that see it flash. The others mustn't. If only the worst one had to, a count that is broken
    /// would hide behind the rest.
    var flashes: Set<FlashCount> = []
    /// Whether macOS's detector has to see it, or nil where it may say what it likes. It misses some strobes,
    /// and an update of macOS that finds them breaks nothing here.
    var isDetected: Bool?
    /// What the beat check has to say in the house, or nil where it doesn't matter.
    var beat: Beat?

    enum Beat: String {
        case ok = "is on the beat"
        case off = "is off the beat"
        case weak = "has no beat"
    }

    var descriptor: VisualizerDescriptor {
        let fragment = fragment
        return VisualizerDescriptor(
            id: id, name: id, tagline: "", energy: 0...1, isBright: false, options: []
        ) {
            try FullscreenShaderVisualizer.Pipelines(
                fragment: fragment, device: $0, library: $1, pixelFormat: $2)
        }
    }
}

enum Controls {
    static let all = [
        Control(
            id: "strobe-5hz", fragment: "strobe5Fragment", flashes: [.inStep, .inPatches], isDetected: true),
        Control(
            id: "strobe-corner", fragment: "strobeCornerFragment", flashes: [.inStep, .inPatches],
            isDetected: true),
        Control(id: "strobe-gray", fragment: "strobeGrayFragment", flashes: [.inStep, .inPatches]),
        Control(id: "strobe-red", fragment: "strobeRedFragment", flashes: [.redInStep, .redInPatches]),
        Control(
            id: "strobe-dark-red", fragment: "strobeDarkRedFragment", flashes: [.redInStep, .redInPatches]),
        Control(
            id: "strobe-deep-red", fragment: "strobeDeepRedFragment", flashes: [.redInStep, .redInPatches]),
        Control(id: "embers", fragment: "embersFragment", isDetected: false),
        Control(id: "strobe-stripes", fragment: "strobeStripesFragment", flashes: [.inStep, .inPatches]),
        Control(
            id: "strobe-red-15hz", fragment: "strobeRed15Fragment", flashes: [.redInStep, .redInPatches]),
        Control(
            id: "strobe-stripes-15hz", fragment: "strobeStripes15Fragment", flashes: [.inStep, .inPatches]),
        Control(id: "strobe-patches", fragment: "strobePatchesFragment", flashes: [.inPatches]),
        // 120 a minute, which the house doesn't have.
        Control(id: "pulse", fragment: "pulseFragment", isDetected: false, beat: .weak),
        Control(id: "pulse-on-beat", fragment: "pulseOnBeatFragment", isDetected: false, beat: .ok),
        Control(id: "pulse-late", fragment: "pulseLateFragment", isDetected: false, beat: .off),
    ]
}
