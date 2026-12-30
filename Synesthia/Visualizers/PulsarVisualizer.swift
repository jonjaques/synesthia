import Foundation
import Metal
import simd

/// The last beats of the spectrum as ridgelines on black, one behind the other, like the plot of the pulsar CP 1919
/// that everybody knows from a record sleeve.
///
/// The lines stand still. The newest sound is in front, and every beat pushes the music back through them by a
/// few lines and sends light after it. The comment at the top of Pulsar.metal walks through the passes, and
/// `PulsarChart` knows which moment every line shows.
final class PulsarVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. Pulsar.metal reads Color itself, and `PulsarChart` the others.
    enum Opt {
        static let lines = 0
        static let height = 1
        static let tilt = 2
        static let color = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "pulsar",
        name: "Pulsar",
        tagline: "Fine lines on black, where the music rises and travels away",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.80, 0.90, 1.00), SIMD3(1.00, 0.26, 0.05), SIMD3(0.20, 0.56, 1.00),
            SIMD3(1.00, 0.14, 0.42),
        ],
        energy: 0.0...0.6, isBright: false,
        options: [
            VisualizerOption(id: "lines", name: "Lines", range: 30...90, defaultValue: 72, slot: Opt.lines),
            VisualizerOption(
                id: "height", name: "Height", range: 0.3...2.0, defaultValue: 1.0, slot: Opt.height),
            VisualizerOption(id: "tilt", name: "Tilt", range: 0.5...1.3, defaultValue: 1.0, slot: Opt.tilt),
            VisualizerOption(
                id: "color", name: "Color", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.color),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    private enum Binding {
        static let frame = 3
        static let lines = 4
        static let past = 0
        static let curves = 1
        static let lights = 2
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let shape: any MTLComputePipelineState
        fileprivate let line: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            shape = try makeComputePipeline(device: device, library: library, function: "pulsarShapeKernel")
            line = try makeRenderPipeline(
                device: device, library: library, vertex: "pulsarLineVertex", fragment: "pulsarLineFragment",
                pixelFormat: HDRFinish.format, blend: Blend(source: .one, destination: .oneMinusSourceAlpha))
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try PulsarVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    /// How high every line is at every column, in pixels from the top, and its light. They don't follow the canvas.
    private nonisolated(unsafe) let curves: any MTLTexture
    private nonisolated(unsafe) let lights: any MTLTexture
    private var chart = PulsarChart()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func table(_ format: MTLPixelFormat, _ label: String) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: PulsarChart.mostColumns + 5, height: PulsarChart.mostLines,
                mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed(label)
            }
            texture.label = label
            return texture
        }
        curves = try table(.r32Float, "Pulsar curves")
        lights = try table(.rgba16Float, "Pulsar light")
    }

    func draw(_ frame: VisualizerFrame) {
        let u = frame.uniforms
        var (chart, lines) = chart.advance(u, beats: frame.music.beats, now: frame.music.now)
        if Int(u.palette + 0.5) != Palettes.own { chart.paint(with: PulsarColors(u.paletteWave)) }
        guard let scene = finish.scene(for: frame.target) else { return }

        if let encoder = frame.commandBuffer.makeComputeCommandEncoder() {
            encoder.label = "Pulsar shape"
            encoder.setInputs(frame.uniforms, frame.snapshot)
            encoder.setBytes(of: chart, index: Binding.frame)
            encoder.setBytes(of: lines, index: Binding.lines)
            encoder.setTexture(frame.music.past, index: Binding.past)
            encoder.setTexture(curves, index: Binding.curves)
            encoder.setTexture(lights, index: Binding.lights)
            encoder.dispatch(pipelines.shape, width: Int(chart.columns) + 5, height: lines.count)
            encoder.endEncoding()
        }

        let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(
            descriptor: .offscreen([scene], clear: black))
        {
            encoder.label = "Pulsar"
            encoder.setRenderPipelineState(pipelines.line)
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setVertexBytes(of: chart, index: Binding.frame)
            encoder.setFragmentBytes(of: chart, index: Binding.frame)
            encoder.setVertexTexture(curves, index: Binding.curves)
            encoder.setFragmentTexture(curves, index: Binding.curves)
            encoder.setFragmentTexture(lights, index: Binding.lights)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4 * (Int(chart.columns) + 1),
                instanceCount: lines.count)
            encoder.endEncoding()
        }

        finish.draw(
            frame,
            HDRFinish.Look(
                exposure: simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.12, vignette: 0.1))
    }
}
