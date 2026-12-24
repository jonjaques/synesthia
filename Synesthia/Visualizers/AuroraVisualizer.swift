import Metal
import MetalKit
import simd

/// A night sky where every element is an instrument. Up to eight aurora
/// ribbons, one per register — sub-bass at the bottom of the sky through air
/// at the top — each with its own motion personality (lows fat and slow,
/// jumping on the kick; mids carrying the waveform and answering onsets;
/// highs thin and fast, shivering on hi-hats) and each shaded along its
/// length by the fine spectrum inside its own range. Above them a
/// three-depth star field twinkles with the air band, and every hi-hat and
/// kick lights a different constellation.
///
/// Every ribbon's glow reaches every pixel, and almost all of it is smooth. So
/// a compute pass works out the smooth part of the picture on a small grid, one
/// fullscreen triangle stretches it over the canvas, and thin strips along the
/// curves add the sharp crests at full resolution. The Aurora section of
/// `Shaders.metal` explains how a glow is split so that its parts add up.
///
/// The stars don't move, so they are placed once, here, instead of being
/// searched for by every pixel; the GPU only decides how bright each one is.
final class AuroraVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kAurora…`
    /// constants in Shaders.metal. `optionSlotsMatchTheShaderConstants` pins
    /// the two against each other.
    private enum Opt {
        static let ribbons = 0
        static let height = 1
        static let stars = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "aurora",
        name: "Aurora",
        tagline: "One ribbon per instrument, under a sky that flashes with the drums",
        options: [
            VisualizerOption(id: "layers", name: "Ribbons", range: 2...8, defaultValue: 8, slot: Opt.ribbons),
            VisualizerOption(
                id: "height", name: "Wave height", range: 0.05...0.6, defaultValue: 0.28, slot: Opt.height),
            VisualizerOption(
                id: "stars", name: "Stars", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stars),
        ],
        make: { try AuroraVisualizer(device: $0, library: $1, pixelFormat: $2) })

    /// Cells of the grid the smooth part is computed on, whatever the size of
    /// the canvas. More rows make the strips shorter and more columns let them
    /// follow a steep ribbon more closely. Beyond this many, the grid costs as
    /// much as the strips save.
    static let grid = SIMD2<UInt32>(512, 320)
    /// Threads in a group: `kAuroraGroupColumns` × `kAuroraGroupRows` in
    /// Shaders.metal. A group is as tall as the grid, because every thread
    /// fills eight rows.
    static let group = MTLSize(width: 8, height: 40, depth: 1)
    /// How many canvas heights of sky get stars at most. No display is this
    /// wide, but a window may pass through any shape on its way to its size,
    /// and the stars for a canvas one pixel high would fill 250 MB.
    private static let widestSky: Float = 16

    /// `kAuroraMaxRibbons` in Shaders.metal.
    static let maxRibbons = 8

    private let device: MTLDevice

    private let fieldPipeline: MTLComputePipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let crestPipeline: MTLRenderPipelineState
    private let starPipeline: MTLRenderPipelineState

    private let fieldTarget: OffscreenTarget

    private var starBuffer: MTLBuffer?
    /// How many canvas heights of sky the stars in the buffer fill.
    private var starsAcross = 0

    nonisolated init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        self.device = device

        fieldPipeline = try makeComputePipeline(device: device, library: library, function: "auroraField")
        fieldTarget = OffscreenTarget(
            device: device, format: .rgba16Float, usage: [.shaderRead, .shaderWrite], label: "Aurora field")

        skyPipeline = try makeRenderPipeline(
            device: device, library: library, vertex: "auroraSkyVertex", fragment: "auroraSkyFragment",
            pixelFormat: pixelFormat)
        // What `auroraOver` in Shaders.metal returns: the share this takes off
        // whatever is still missing to white.
        let light = Blend(source: .oneMinusDestinationColor, destination: .one)
        crestPipeline = try makeRenderPipeline(
            device: device, library: library, vertex: "auroraRibbonVertex", fragment: "auroraRibbonFragment",
            pixelFormat: pixelFormat, blend: light)
        starPipeline = try makeRenderPipeline(
            device: device, library: library, vertex: "auroraStarVertex", fragment: "auroraStarFragment",
            pixelFormat: pixelFormat, blend: light)
    }

    func draw(
        in view: MTKView,
        commandBuffer: MTLCommandBuffer,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        let grid = Self.grid
        // Rounded like `auroraRibbonCount` in Shaders.metal.
        let ribbons = min(max(Int(uniforms[parameter: Opt.ribbons] + 0.5), 2), Self.maxRibbons)

        guard let field = fieldTarget.sized(Int(grid.x), Int(grid.y)),
            let compute = commandBuffer.makeComputeCommandEncoder()
        else { return }
        compute.setInputs(uniforms, snapshot)
        compute.setBytes(of: grid, index: 4)
        compute.setTexture(field, index: 0)
        compute.setComputePipelineState(fieldPipeline)
        compute.dispatchThreadgroups(
            MTLSize(width: Int(grid.x) / Self.group.width, height: 1, depth: 1),
            threadsPerThreadgroup: Self.group)
        compute.endEncoding()

        guard let pass = view.currentRenderPassDescriptor else { return }
        pass.colorAttachments[0].loadAction = .dontCare  // the sky covers every pixel
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        encoder.setVertexInputs(uniforms, snapshot)
        encoder.setVertexBytes(of: grid, index: 4)
        encoder.setFragmentTexture(field, index: 0)
        encoder.drawFullscreen(skyPipeline)

        encoder.setRenderPipelineState(crestPipeline)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: Int(grid.x) * 2, instanceCount: ribbons)

        let aspect = uniforms.resolution.x / max(uniforms.resolution.y, 1)
        if uniforms[parameter: Opt.stars] > 0, let stars = stars(aspect: min(aspect, Self.widestSky)) {
            encoder.setVertexBuffer(stars, offset: 0, index: 1)
            encoder.setRenderPipelineState(starPipeline)
            encoder.drawPrimitives(
                type: .point, vertexStart: 0, vertexCount: stars.length / MemoryLayout<Star>.stride)
        }

        encoder.endEncoding()
    }

    /// The stars for a canvas this many times as wide as it is high. A star's
    /// place doesn't depend on the canvas, so only one wider than any before it
    /// needs more of them.
    ///
    /// All of them are drawn, whatever the canvas has room for. A star whose
    /// center is just past the right edge still reaches into the picture, and
    /// those farther out cost next to nothing.
    private func stars(aspect: Float) -> MTLBuffer? {
        if aspect > Float(starsAcross) || starBuffer == nil {
            starsAcross = max(Int(aspect.rounded(.up)), 4)
            let stars = Star.field(across: starsAcross)
            starBuffer = stars.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
            starBuffer?.label = "Aurora stars"
        }
        return starBuffer
    }
}

extension AuroraVisualizer {
    /// One star, laid out like `AuroraStar` in Shaders.metal.
    struct Star {
        /// From the bottom left corner of the canvas, in canvas heights.
        var position: SIMD2<Float>
        /// The star's unit of size, in canvas heights.
        var cell: Float
        var brightness: Float
        /// Strength of the diffraction cross. Only the brightest have one.
        var sparkle: Float
        /// Three numbers of its own, 0…1: its size and tint, when it twinkles,
        /// and which drum hits light it up.
        var size: Float
        var phase: Float
        var gate: Float

        /// Every star over a stretch of sky this many canvas heights wide.
        ///
        /// There are three depths of sky, each a grid with a star in about 10%
        /// of its cells, off center by a random amount. The stars fade out
        /// toward the ground.
        static func field(across width: Int) -> [Star] {
            // (cells per canvas height, offset into the noise, gain)
            let depths: [(Float, Float, Float)] = [(40, 0, 1), (75, 5.3, 0.6), (140, 9.1, 0.35)]
            var stars: [Star] = []
            for (scale, offset, gain) in depths {
                let first = Int(offset * scale)
                for row in first...first + Int(scale) + 1 {
                    for column in first...first + width * Int(scale) + 1 {
                        let cell = SIMD2(Float(column), Float(row))
                        let chance = noise(cell)
                        guard chance >= 0.90 else { continue }
                        let jitter = SIMD2(noise(cell + 7.1), noise(cell + 3.7)) - 0.5
                        let position = (cell + 0.5 + jitter * 0.7) / scale - offset
                        let rise = min(max((position.y - 0.16) / 0.34, 0), 1)
                        let fade = rise * rise * (3 - 2 * rise)
                        guard fade > 0 else { continue }
                        stars.append(
                            Star(
                                position: position, cell: 1 / scale,
                                brightness: (chance - 0.90) * 10 * gain * fade,
                                sparkle: max(chance - 0.975, 0) * 40,
                                size: noise(cell + 11.3), phase: noise(cell + 17.9),
                                gate: noise(cell + 23.7)))
                    }
                }
            }
            return stars
        }

        /// `hash21` from Shaders.metal.
        private static func noise(_ point: SIMD2<Float>) -> Float {
            var p = point * SIMD2(123.34, 456.21)
            p -= p.rounded(.down)
            p += simd_dot(p, p + 45.32)
            let product = p.x * p.y
            return product - product.rounded(.down)
        }
    }
}
