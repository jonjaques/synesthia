import Foundation
import Metal
import simd

/// A flight through rings of thick glass, one for every beat: the app's icon, alive and without an end.
final class TunnelVisualizer: Visualizer {
    /// Slots for this visualizer's options. `RingFlight` reads them, and the shaders get what it makes of
    /// them.
    enum Opt {
        static let twist = 0
        static let glow = 1
        static let bend = 2
        static let pulse = 3
        static let ripple = 4
        static let shape = 5
    }

    static let descriptor = VisualizerDescriptor(
        id: "tunnel",
        name: "Spectrum Tunnel",
        tagline: "Fly through rings of glass, one for every beat",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.96, 0.10, 0.52), SIMD3(0.60, 0.18, 0.95), SIMD3(0.10, 0.42, 0.98),
            SIMD3(0.45, 0.98, 0.62),
        ],
        energy: 0.35...1, isBright: false,
        options: [
            VisualizerOption(
                id: "twist", name: "Twist", range: 0.0...3.0, defaultValue: 1.0, slot: Opt.twist),
            VisualizerOption(id: "bend", name: "Bend", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.bend),
            VisualizerOption(
                id: "ripple", name: "Ripple", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.ripple),
            VisualizerOption(
                id: "pulse", name: "Pulse", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.pulse),
            VisualizerOption(id: "glow", name: "Glow", range: 0.3...2.5, defaultValue: 1.0, slot: Opt.glow),
            .choice(
                id: "shape", name: "Shape",
                choices: ["With the Music", "Triangle", "Square", "Circle", "Hexagon", "Star"],
                slot: Opt.shape),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Places around a ring at which its outline is worked out.
    nonisolated static let points = 256
    /// Bytes of a `TunnelPoint` in Tunnel.metal.
    nonisolated static let pointLength = 16

    private enum Binding {
        static let frame = 3
        static let rings = 4
        static let outlines = 5
        static let circles = 6
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let outlines, circles: any MTLComputePipelineState
        fileprivate let picture: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            outlines = try makeComputePipeline(device: device, library: library, function: "tunnelOutlines")
            circles = try makeComputePipeline(device: device, library: library, function: "tunnelCircles")
            picture = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex", fragment: "tunnelFragment",
                pixelFormat: HDRFinish.format)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try TunnelVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    // Unsafe only to the compiler, as in `OffscreenTarget`: `init` runs off the main actor.
    private nonisolated(unsafe) let outlines, circles: any MTLBuffer
    private var flight = RingFlight()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        let points = RingFlight.most * Self.points * Self.pointLength
        guard let outlines = device.makeBuffer(length: points, options: .storageModePrivate),
            let circles = device.makeBuffer(length: RingFlight.most * 16, options: .storageModePrivate)
        else { throw VisualizerError.allocationFailed("Tunnel outlines") }
        (outlines.label, circles.label) = ("Tunnel outlines", "Tunnel circles")
        (self.outlines, self.circles) = (outlines, circles)
    }

    /// What was to be heard `ago` beats ago, out of the texture that shaders have it from. The registers are
    /// those of the Analyzer.
    static func sound(in music: MusicTextures, ago: Double) -> RingFlight.Sound {
        let row = Int((music.beats - ago) * Double(MusicTextures.rowsPerBeat))
        guard row >= 0, let buffer = music.past.buffer else { return RingFlight.Sound() }
        let start = music.past.bufferOffset + row % MusicTextures.rows * music.past.bufferBytesPerRow
        let bands = (buffer.contents() + start).assumingMemoryBound(to: Float16.self)
        func average(_ range: Range<Int>) -> Float {
            range.reduce(0) { $0 + Float(bands[$1]) } / Float(range.count)
        }
        return RingFlight.Sound(average(0..<10), average(20..<42), average(46..<AudioSnapshot.bandCount))
    }

    func draw(_ frame: VisualizerFrame) {
        let (state, rings) = flight.advance(
            frame.uniforms, wave: frame.uniforms.paletteWave, music: frame.music.beats, now: frame.music.now
        ) { Self.sound(in: frame.music, ago: $0) }
        guard let scene = finish.scene(for: frame.target),
            let compute = frame.commandBuffer.makeComputeCommandEncoder()
        else { return }
        compute.label = "Tunnel outlines"
        compute.setBytes(of: frame.uniforms, index: 0)
        compute.setBytes(of: state, index: Binding.frame)
        compute.setBytes(of: rings, index: Binding.rings)
        compute.setBuffer(outlines, offset: 0, index: Binding.outlines)
        compute.setTexture(frame.music.past, index: 0)
        compute.dispatch(pipelines.outlines, width: Self.points, height: rings.count)
        compute.setBuffer(circles, offset: 0, index: Binding.circles)
        compute.dispatch(pipelines.circles, width: rings.count)
        compute.endEncoding()

        guard let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene]))
        else { return }
        encoder.label = "Spectrum Tunnel"
        encoder.setFragmentBytes(of: frame.uniforms, index: 0)
        encoder.setFragmentBytes(of: state, index: Binding.frame)
        encoder.setFragmentBytes(of: rings, index: Binding.rings)
        encoder.setFragmentBuffer(outlines, offset: 0, index: Binding.outlines)
        encoder.setFragmentBuffer(circles, offset: 0, index: Binding.circles)
        encoder.drawFullscreen(pipelines.picture)
        encoder.endEncoding()
        finish.draw(
            frame, HDRFinish.Look(exposure: 0.9 * frame.uniforms.intro, bloom: 0.2 * frame.uniforms.p1))
    }
}
