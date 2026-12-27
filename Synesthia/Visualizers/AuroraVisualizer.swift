import Metal
import simd

/// A night sky where every element is an instrument. Up to eight aurora
/// ribbons, one per register — sub-bass at the bottom of the sky through air
/// at the top — each with its own motion personality (lows fat and slow,
/// jumping on the beat; highs thin and fast, shivering on hi-hats) and each
/// shaded along its length by the fine spectrum inside its own range. What a
/// register does runs along its ribbon as waves and light. Above them a
/// three-depth star field twinkles with the air band, and every hi-hat and
/// beat lights a different constellation.
///
/// Every ribbon's glow reaches every pixel, and almost all of it is smooth. So
/// a compute pass works out the smooth part of the picture on a small grid, one
/// fullscreen triangle stretches it over the canvas, and thin strips along the
/// curves add the sharp crests at full resolution. The comment at the top of
/// `Aurora.metal` explains how a glow is split so that its parts add up.
///
/// The stars don't move, so they are placed once, here, instead of being
/// searched for by every pixel; the GPU only decides how bright each one is.
final class AuroraVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kAurora…`
    /// constants in Aurora.metal. `optionSlotsMatchTheShaderConstants` pins
    /// the two against each other.
    private enum Opt {
        static let ribbons = 0
        static let height = 1
        static let stars = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "aurora",
        name: "Aurora",
        tagline: "One ribbon per instrument, under a sky that twinkles with the drums",
        energy: 0...0.65, isBright: false,
        options: [
            VisualizerOption(id: "layers", name: "Ribbons", range: 2...8, defaultValue: 8, slot: Opt.ribbons),
            VisualizerOption(
                id: "height", name: "Wave height", range: 0.05...0.6, defaultValue: 0.28, slot: Opt.height),
            VisualizerOption(
                id: "stars", name: "Stars", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stars),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Cells of the grid the smooth part is computed on, whatever the size of
    /// the canvas. More rows make the strips shorter and more columns let them
    /// follow a steep ribbon more closely. Beyond this many, the grid costs as
    /// much as the strips save.
    nonisolated static let grid = SIMD2<UInt32>(512, 320)
    /// Threads in a group: `kAuroraGroupColumns` × `kAuroraGroupRows` in
    /// Aurora.metal. A group is as tall as the grid, because every thread
    /// fills eight rows.
    static let group = MTLSize(width: 8, height: 40, depth: 1)
    /// How many canvas heights of sky get stars at most. No display is this
    /// wide, but a window may pass through any shape on its way to its size,
    /// and the stars for a canvas one pixel high would fill 250 MB.
    private nonisolated static let widestSky: Float = 16

    /// `kAuroraMaxRibbons` in Aurora.metal.
    static let maxRibbons = 8

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let field: MTLComputePipelineState
        fileprivate let sky, crest, star: MTLRenderPipelineState

        init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            field = try makeComputePipeline(device: device, library: library, function: "auroraField")
            sky = try makeRenderPipeline(
                device: device, library: library, vertex: "auroraSkyVertex", fragment: "auroraSkyFragment",
                pixelFormat: pixelFormat)
            // What `auroraOver` in Aurora.metal returns: the share this takes off
            // whatever is still missing to white.
            let light = Blend(source: .oneMinusDestinationColor, destination: .one)
            crest = try makeRenderPipeline(
                device: device, library: library, vertex: "auroraRibbonVertex",
                fragment: "auroraRibbonFragment", pixelFormat: pixelFormat, blend: light)
            star = try makeRenderPipeline(
                device: device, library: library, vertex: "auroraStarVertex", fragment: "auroraStarFragment",
                pixelFormat: pixelFormat, blend: light)
        }

        func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try AuroraVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let device: MTLDevice
    private let pipelines: Pipelines

    private let fieldTarget: OffscreenTarget
    private var afterglow = Afterglow()
    private var waves = AuroraWaves()

    /// The stars, and how many canvas heights of sky they fill.
    private nonisolated(unsafe) var starBuffer: MTLBuffer?
    private var starsAcross: Int

    private nonisolated init(_ pipelines: Pipelines, device: MTLDevice, width: Int, height: Int) throws {
        self.device = device
        self.pipelines = pipelines
        fieldTarget = try OffscreenTarget(
            device: device, format: .rgba16Float, usage: [.shaderRead, .shaderWrite], label: "Aurora field",
            width: Int(Self.grid.x), height: Int(Self.grid.y))
        starsAcross = Self.heights(aspect: Float(width) / Float(max(height, 1)))
        starBuffer = Self.stars(across: starsAcross, device: device)
    }

    func draw(_ frame: VisualizerFrame) {
        let (target, commandBuffer) = (frame.target, frame.commandBuffer)
        waves.advance(frame.uniforms)
        // The ribbons' glow reaches all of the canvas, so what they are lit by has to be slow.
        let (uniforms, snapshot) = afterglow.soften(frame)
        let grid = Self.grid
        // Rounded like `auroraRibbonCount` in Aurora.metal.
        let ribbons = min(max(Int(uniforms[parameter: Opt.ribbons] + 0.5), 2), Self.maxRibbons)

        guard let field = fieldTarget.sized(Int(grid.x), Int(grid.y)),
            let compute = commandBuffer.makeComputeCommandEncoder()
        else { return }
        compute.setInputs(uniforms, snapshot)
        compute.setBytes(of: grid, index: 4)
        compute.setBytes(of: waves.values, index: 5)
        compute.setBytes(of: waves.passed, index: 6)
        compute.setTexture(field, index: 0)
        compute.setComputePipelineState(pipelines.field)
        compute.dispatchThreadgroups(
            MTLSize(width: Int(grid.x) / Self.group.width, height: 1, depth: 1),
            threadsPerThreadgroup: Self.group)
        compute.endEncoding()

        // The sky covers every pixel.
        guard let pass = target.pass(clear: false),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }

        encoder.setVertexInputs(uniforms, snapshot)
        encoder.setVertexBytes(of: grid, index: 4)
        encoder.setVertexBytes(of: waves.values, index: 5)
        encoder.setVertexBytes(of: waves.passed, index: 6)
        encoder.setFragmentTexture(field, index: 0)
        encoder.drawFullscreen(pipelines.sky)

        encoder.setRenderPipelineState(pipelines.crest)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: Int(grid.x) * 2, instanceCount: ribbons)

        let aspect = uniforms.resolution.x / max(uniforms.resolution.y, 1)
        if uniforms[parameter: Opt.stars] > 0, let stars = stars(aspect: aspect) {
            encoder.setVertexBuffer(stars, offset: 0, index: 1)
            encoder.setRenderPipelineState(pipelines.star)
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
        let wanted = Self.heights(aspect: aspect)
        if wanted > starsAcross || starBuffer == nil {
            starsAcross = wanted
            starBuffer = Self.stars(across: wanted, device: device)
        }
        return starBuffer
    }

    /// How many canvas heights of sky to fill for a canvas of this shape.
    private nonisolated static func heights(aspect: Float) -> Int {
        max(Int(min(aspect, widestSky).rounded(.up)), 4)
    }

    private nonisolated static func stars(across heights: Int, device: MTLDevice) -> MTLBuffer? {
        let stars = Star.field(across: heights)
        let buffer = stars.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
        buffer?.label = "Aurora stars"
        return buffer
    }
}

extension AuroraVisualizer {
    /// One star, laid out like `AuroraStar` in Aurora.metal.
    nonisolated struct Star {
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

        /// `hash21` from Shared.h.
        private static func noise(_ point: SIMD2<Float>) -> Float {
            var p = point * SIMD2(123.34, 456.21)
            p -= p.rounded(.down)
            p += simd_dot(p, p + 45.32)
            let product = p.x * p.y
            return product - product.rounded(.down)
        }
    }
}

/// What every register did in the last two seconds, one value every sixtieth of a second and
/// the newest first. The ribbons show it on its way along them, instead of the waveform, which
/// is another one in every frame and threw them about.
nonisolated struct AuroraWaves {
    /// `kAuroraMoments` and `kAuroraMomentsPerSecond` in Aurora.metal.
    static let moments = 128
    static let rate: Float = 60

    /// The eight registers one after another, `moments` values of each.
    private(set) var values = [Float](repeating: 0, count: 8 * moments)
    private var last = SIMD8<Float>.zero
    /// How much of the next moment has passed, 0 to 1. The shader takes it off, or the waves
    /// would stand still in one frame and move two steps in the next.
    private(set) var passed: Float = 0

    mutating func advance(_ u: VizUniforms) {
        let now = SIMD8(u.subBass, u.bass, u.lowMid, u.mid, u.highMid, u.presence, u.treble, u.air)
        let steps = u.dt * Self.rate
        // As if the values had gone from those of the last frame to these in a straight line,
        // so a display with another number of frames makes the same waves.
        var next = 1 - passed
        while next <= steps {
            push(last + (now - last) * (next / steps))
            next += 1
        }
        passed = steps - (next - 1)
        last = now
    }

    private mutating func push(_ moment: SIMD8<Float>) {
        for register in 0..<8 {
            let first = register * Self.moments
            values.replaceSubrange(
                first + 1..<first + Self.moments, with: values[first..<first + Self.moments - 1])
            values[first] = moment[register]
        }
    }
}
