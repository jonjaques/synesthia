import Foundation
import Testing

@testable import Synesthia

/// Tests for what keeps a large light from flashing, and for the waves that run along Aurora's ribbons. Both work with
/// the time between two frames, and a display that draws twice as many has to show the same.
@MainActor
struct AfterglowTests {
    private static let registers: [WritableKeyPath<VizUniforms, Float>] = [
        \.subBass, \.bass, \.lowMid, \.mid, \.highMid, \.presence, \.treble, \.air, \.level,
    ]

    private static let levels: [WritableKeyPath<AudioSnapshot, Float>] = [\.bass, \.mid, \.treble, \.level]

    /// Every register and band at the same value.
    private func frame(_ value: Float, dt: Float) -> (uniforms: VizUniforms, snapshot: AudioSnapshot) {
        var (u, snapshot) = (VizUniforms(), AudioSnapshot())
        u.dt = dt
        for register in Self.registers { u[keyPath: register] = value }
        snapshot.bands = [Float](repeating: value, count: AudioSnapshot.bandCount)
        snapshot.components = [Float](repeating: value, count: AudioSnapshot.componentCount)
        for level in Self.levels { snapshot[keyPath: level] = value }
        return (u, snapshot)
    }

    /// Up in a moment and down in most of a second, in all of them alike, at 60 frames a second and at 120.
    @Test(arguments: [60, 120])
    func itComesUpFastAndGoesDownSlowly(fps: Int) {
        var glow = Afterglow()
        func run(_ value: Float, seconds: Double) -> Float {
            var last: Float = 0
            for _ in 0..<Int((seconds * Double(fps)).rounded()) {
                let (u, snapshot) = frame(value, dt: 1 / Float(fps))
                let slow = glow.soften(u, snapshot)
                last = slow.uniforms.bass
                for register in Self.registers { #expect(slow.uniforms[keyPath: register] == last) }
                for level in Self.levels { #expect(slow.snapshot[keyPath: level] == last) }
                #expect((slow.snapshot.bands + slow.snapshot.components).allSatisfy { $0 == last })
            }
            return last
        }
        #expect(abs(run(1, seconds: 0.05) - 0.632) < 0.01)
        #expect(run(1, seconds: 0.5) > 0.99)
        #expect(abs(run(0, seconds: 0.6) - 0.368) < 0.01)
        #expect(run(0, seconds: 5) < 0.001)
    }

    /// Sixteen hi-hats a second hardly show in it, which is all that it is for.
    @Test func whatJumpsBecomesNearlyEven() {
        var glow = Afterglow()
        var values: [Float] = []
        for index in 0..<240 {
            let (u, snapshot) = frame(exp(-Float(index % 8) / 2), dt: 1.0 / 120)
            values.append(glow.soften(u, snapshot).uniforms.treble)
        }
        let rest = values.suffix(120)
        #expect(rest.max()! - rest.min()! < 0.15 && rest.min()! > 0.5)
    }

    /// What a small light goes by stays as sudden as it is. So does the beat, which has its own limits.
    @Test func whatIsSuddenStaysSo() {
        var glow = Afterglow()
        var (u, snapshot) = frame(0, dt: 1.0 / 60)
        let sudden: [WritableKeyPath<VizUniforms, Float>] = [
            \.beat, \.beatHit, \.kick, \.kickHit, \.trebleBeat, \.trebleHit, \.flux, \.centroid, \.beats,
        ]
        for (index, value) in sudden.enumerated() { u[keyPath: value] = Float(index + 1) / 10 }
        snapshot.beat = 1
        snapshot.waveform = snapshot.waveform.indices.map { Float($0) }
        let slow = glow.soften(u, snapshot)
        for value in sudden { #expect(slow.uniforms[keyPath: value] == u[keyPath: value]) }
        #expect(slow.snapshot.beat == 1 && slow.snapshot.waveform == snapshot.waveform)
    }

    /// Above 1, Sensitivity lifts what is quiet and not what is loud, and the shader gets none of it to apply a second
    /// time. Up to 1 it is the shader's to apply, as in every other visualizer.
    @Test func sensitivityLiftsWhatIsQuiet() {
        func settled(_ value: Float, sensitivity: Float) -> (uniforms: VizUniforms, snapshot: AudioSnapshot) {
            var glow = Afterglow()
            var (u, snapshot) = frame(value, dt: 0.1)
            u.sensitivity = sensitivity
            snapshot.waveform = [Float](repeating: 0.1, count: AudioSnapshot.waveformCount)
            for _ in 0..<100 { _ = glow.soften(u, snapshot) }
            return glow.soften(u, snapshot)
        }
        for sensitivity in [0.2, 1] as [Float] {
            let slow = settled(0.5, sensitivity: sensitivity)
            #expect(slow.uniforms.sensitivity == sensitivity)
            #expect(abs(slow.uniforms.bass - 0.5) < 1e-4 && abs(slow.snapshot.bands[7] - 0.5) < 1e-4)
            #expect(slow.snapshot.waveform.allSatisfy { $0 == 0.1 })
        }
        let (quiet, loud) = (settled(0.1, sensitivity: 3), settled(1, sensitivity: 3))
        #expect(quiet.uniforms.sensitivity == 1)
        #expect(abs(quiet.uniforms.bass - 0.25) < 1e-4 && abs(quiet.snapshot.bands[7] - 0.25) < 1e-4)
        #expect(abs(loud.uniforms.bass - 1) < 1e-4 && abs(loud.snapshot.bands[7] - 1) < 1e-4)
        #expect(quiet.snapshot.waveform.allSatisfy { abs($0 - 0.3) < 1e-6 })
        // A band can be a little over 1, and mustn't come out lower than it went in.
        #expect(settled(1.3, sensitivity: 3).uniforms.bass > 1.299)
    }

    // MARK: - The waves in Aurora

    /// `kAuroraMoments` and `kAuroraMomentsPerSecond`, transcribed by hand. The shader reads `values` by them.
    @Test func theWavesAreAsLongAsTheShaderThinks() {
        #expect(AuroraWaves.moments == 128 && AuroraWaves.rate == 60)
        #expect(AuroraWaves().values.count == 8 * 128)
        // It travels through `setBytes`, which refuses more than 4 KB.
        #expect(AuroraWaves().values.count * MemoryLayout<Float>.stride <= 4_096)
    }

    /// What the shader finds a second back is what was heard a second ago, in each of the registers, however many
    /// frames there were and if some of them took longer. It takes off how old the newest is, or the waves would move
    /// two moments in one frame and none in the next.
    @Test func theWavesAreTheSameForEveryDisplay() {
        /// The registers at a time, each of them with a tempo of its own.
        func heard(_ time: Float, _ register: Int) -> Float { 0.5 + 0.4 * sin(time * (2 + Float(register))) }
        for steps in [[1 / 60], [1 / 120], [1 / 30], [1 / 144], [1 / 60, 1 / 20, 1 / 120]] as [[Float]] {
            var (waves, time, index) = (AuroraWaves(), Float(0), 0)
            while time < 4 {
                var u = VizUniforms()
                u.dt = steps[index % steps.count]
                (time, index) = (time + u.dt, index + 1)
                for (register, path) in Self.registers.prefix(8).enumerated() {
                    u[keyPath: path] = heard(time, register)
                }
                waves.advance(u)
            }
            for register in 0..<8 {
                for moment in [0, 1, 30, 60, 127] {
                    let value = waves.values[register * AuroraWaves.moments + moment]
                    let age = (Float(moment) + waves.passed) / AuroraWaves.rate
                    // A straight line from frame to frame is this close to the curve.
                    #expect(
                        abs(value - heard(time - age, register)) < 0.012, "\(steps), \(register), \(moment)")
                }
            }
        }
    }
}
