import Foundation

/// The music as a light sees it that covers much of the picture: every value comes up
/// within a moment and goes down slowly.
///
/// The bands, the registers and the level jump with every kick, snare and hi-hat, up to
/// sixteen times a second. That is right for whatever is small. But if a large part of
/// the picture got brighter and darker that often, it would flash (docs/visualizers.md,
/// "Showing the beat"). The Pulse comes three times a second at the most, and that is all
/// that can be allowed. So the Pulse may light up something large, and everything else
/// that does reads its values from here.
///
/// The Hits, `flux` and the waveform stay as they are, because nothing large should
/// follow them.
nonisolated struct Afterglow {
    /// How long it takes to come up to two thirds of a louder value, in seconds, and to go
    /// down to one third.
    private static let rise: Float = 0.05
    private static let fall: Float = 0.6

    // Not stored, because a key path that writes isn't `Sendable`.
    private static var registers: [WritableKeyPath<VizUniforms, Float>] {
        [\.subBass, \.bass, \.lowMid, \.mid, \.highMid, \.presence, \.treble, \.air, \.level]
    }
    /// The uniforms have these too, but there Reduce Motion has already been at them.
    private static var levels: [WritableKeyPath<AudioSnapshot, Float>] { [\.bass, \.mid, \.treble, \.level] }

    private var bands = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    private var components = [Float](repeating: 0, count: AudioSnapshot.componentCount)
    private var levels = [Float](repeating: 0, count: Self.levels.count)
    private var registers = [Float](repeating: 0, count: Self.registers.count)

    /// The uniforms and the Snapshot of a frame with the slow values in them. Once per frame.
    mutating func soften(_ frame: VisualizerFrame) -> (uniforms: VizUniforms, snapshot: AudioSnapshot) {
        soften(frame.uniforms, frame.snapshot)
    }

    /// A Sensitivity above 1 is in the values that come back, and what is left of it for the
    /// shader is 1. As a factor it makes a loud band three times as loud, and three times as
    /// far to fall, so a large light flashes again. Here it lifts what is quiet and leaves
    /// what is loud where it is.
    mutating func soften(
        _ uniforms: VizUniforms, _ snapshot: AudioSnapshot
    ) -> (uniforms: VizUniforms, snapshot: AudioSnapshot) {
        let up = 1 - exp(-uniforms.dt / Self.rise)
        let down = 1 - exp(-uniforms.dt / Self.fall)
        let gain = max(uniforms.sensitivity, 1)
        func follow(_ heard: [Float], _ kept: inout [Float]) {
            for index in kept.indices where heard.indices.contains(index) {
                let now = max(heard[index], heard[index] * gain / (1 + heard[index] * (gain - 1)))
                kept[index] += (now - kept[index]) * (now > kept[index] ? up : down)
            }
        }
        follow(snapshot.bands, &bands)
        follow(snapshot.components, &components)
        follow(Self.levels.map { snapshot[keyPath: $0] }, &levels)
        follow(Self.registers.map { uniforms[keyPath: $0] }, &registers)

        var (u, slow) = (uniforms, snapshot)
        u.sensitivity = min(u.sensitivity, 1)
        (slow.bands, slow.components) = (bands, components)
        if gain > 1 { slow.waveform = snapshot.waveform.map { $0 * gain } }
        for (path, value) in zip(Self.levels, levels) { slow[keyPath: path] = value }
        for (path, value) in zip(Self.registers, registers) { u[keyPath: path] = value }
        return (u, slow)
    }
}
