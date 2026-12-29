import Foundation
import Metal
import simd

/// Sand on a dark plate that the music makes ring, as Ernst Chladni showed it with a violin bow. Where the
/// plate moves the sand is thrown off, so it gathers on the lines that stand still. Every bar has another
/// figure, and the sand has to go there: nothing here fades from one to the next.
///
/// A frame draws the wave into a small texture (`cymaticsFieldFragment`), but only when there is another
/// figure. A kernel moves the grains. They are then drawn twice: small and added up, which after a blur says
/// how high the sand lies and where its shadow falls, and in full, as opaque stones over a plate of spun
/// metal. `HDRFinish` ends it.
///
/// `SandPlate` decides which figure it is and how hard the plate is struck.
final class CymaticsVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kCymatics…` constants in
    /// Cymatics.metal.
    enum Opt {
        static let grains = 0
        static let shake = 1
        static let plate = 2
        static let symmetry = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "cymatics",
        name: "Cymatics",
        tagline: "Sand that jumps from figure to figure with the bars",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.70, 0.34), SIMD3(0.10, 0.42, 1.00), SIMD3(0.55, 0.20, 1.00),
            SIMD3(1.00, 0.86, 0.62),
        ],
        energy: 0.25...0.9, isBright: false,
        options: [
            VisualizerOption(
                id: "grains", name: "Grains", range: 0.4...1.6, defaultValue: 1.0, slot: Opt.grains),
            VisualizerOption(
                id: "shake", name: "Shake", range: 0.2...1.6, defaultValue: 1.0, slot: Opt.shake),
            VisualizerOption(
                id: "plate", name: "Plate", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.plate),
            VisualizerOption(
                id: "symmetry", name: "Symmetry", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.symmetry),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// What the kernels keep of a grain. Mirrored by `CymaticsGrain` in Cymatics.metal, which says what is in
    /// it.
    nonisolated struct Grain {
        var place = SIMD2<Float>()
        var drift = SIMD2<Float16>()
        var height: Float16 = 0
        var climb: Float16 = 0
    }

    /// Enough for a window of 32:9. One that wide has no more of them from Grains 1.3 on.
    nonisolated static let capacity = 600_000
    /// How much larger than the picture the plate is. Mirrored by `kCymaticsMargin`.
    nonisolated static let margin: Float = 1.08
    private nonisolated static let samples = 4
    /// How far apart the blur of the sand looks, four times to each side.
    private static let softness: Float = 0.0085
    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let sand: GPUParticleSystem.Kernels
        fileprivate let field, splat, soft, relief, grains, plate: any MTLRenderPipelineState
        fileprivate let depth: any MTLDepthStencilState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            sand = try GPUParticleSystem.Kernels(
                device: device, library: library, seed: "cymaticsSeed", step: "cymaticsStep")
            field = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cymaticsFieldFragment", pixelFormat: .rgba16Float)
            splat = try makeRenderPipeline(
                device: device, library: library, vertex: "cymaticsSplatVertex",
                fragment: "cymaticsSplatFragment", pixelFormat: .rg16Float, blend: .additive)
            soft = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cymaticsSoftFragment", pixelFormat: .rg16Float)
            relief = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cymaticsReliefFragment", pixelFormat: .rgba16Float)
            func world(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], depthFormat: CymaticsVisualizer.depthFormat,
                    samples: CymaticsVisualizer.samples)
            }
            grains = try world("cymaticsGrainVertex", "cymaticsGrainFragment")
            plate = try world("fullscreenVertex", "cymaticsPlateFragment")
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = .greaterEqual
            descriptor.isDepthWriteEnabled = true
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed("Cymatics depth")
            }
            depth = state
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try CymaticsVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let sand: GPUParticleSystem
    private let field, layers, across, soft, relief, color, depth: OffscreenTarget
    private var plate = SandPlate()
    private var afterglow = Afterglow()
    /// The figure that is in `field`, and the canvas it was drawn for.
    private var drawn: (figure: Int, canvas: SIMD2<Int>)?
    /// How many grains there were in the last frame. The kernel puts down whatever is beyond that.
    private var moved = 0

    /// The wave is smooth, so it doesn't take many texels, however large the picture is.
    private nonisolated static func fieldSize(_ width: Int, _ height: Int) -> SIMD2<Int> {
        let aspect = Float(width) / Float(max(height, 1))
        return SIMD2(min(Int(384 * aspect), 2048), 384)
    }

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        sand = try GPUParticleSystem(
            pipelines.sand, device: device, capacity: Self.capacity, stateStride: MemoryLayout<Grain>.stride)
        let size = Self.fieldSize(width, height)
        field = try OffscreenTarget(
            device: device, format: .rgba16Float, label: "Cymatics field", width: size.x, height: size.y)
        func third(_ format: MTLPixelFormat, _ label: String) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: format, label: label, width: width / 3, height: height / 3)
        }
        layers = try third(.rg16Float, "Cymatics layers")
        across = try third(.rg16Float, "Cymatics across")
        soft = try third(.rg16Float, "Cymatics soft")
        relief = try third(.rgba16Float, "Cymatics relief")
        color = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Cymatics samples",
            width: width, height: height)
        depth = try OffscreenTarget(
            device: device, format: Self.depthFormat, samples: Self.samples, label: "Cymatics depth",
            width: width, height: height)
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let (u, snapshot) = afterglow.soften(frame)
        let steps = plate.advance(
            u, palette: Int(u.palette + 0.5) == Palettes.own ? nil : u.paletteWave,
            grains: u[parameter: Opt.grains], shake: u[parameter: Opt.shake],
            symmetry: u[parameter: Opt.symmetry])
        let light = plate.light
        let size = Self.fieldSize(width, height)
        let commands = frame.commandBuffer
        guard let last = steps.last, let scene = finish.scene(for: frame.target),
            let field = field.sized(size.x, size.y),
            let layers = layers.sized(width / 3, height / 3),
            let across = across.sized(width / 3, height / 3),
            let soft = soft.sized(width / 3, height / 3),
            let relief = relief.sized(width / 3, height / 3),
            let color = color.sized(width, height),
            let depth = depth.sized(width, height)
        else { return }

        if drawn?.figure != plate.figures || drawn?.canvas != SIMD2(width, height),
            let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([field]))
        {
            encoder.setFragmentInputs(u, snapshot)
            encoder.setFragmentBytes(of: plate.waves, index: 3)
            encoder.setFragmentBytes(of: last, index: 4)
            encoder.drawFullscreen(pipelines.field)
            encoder.endEncoding()
            drawn = (plate.figures, SIMD2(width, height))
        }

        let count = plate.count(grains: u[parameter: Opt.grains], resolution: u.resolution)
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Cymatics sand"
            encoder.setTexture(field, index: 0)
            for var step in steps {
                step.known = Float(moved)
                encoder.setBytes(of: step, index: GPUParticleSystem.Binding.custom)
                sand.step(on: encoder, count: count, uniforms: u, snapshot: snapshot)
                moved = count
            }
            encoder.endEncoding()
        }

        let clear = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([layers], clear: clear)) {
            encoder.label = "Cymatics layers"
            encoder.setRenderPipelineState(pipelines.splat)
            encoder.setVertexBuffer(sand.state, offset: 0, index: 0)
            encoder.setVertexBytes(of: u, index: 1)
            encoder.setVertexBytes(of: last, index: 2)
            encoder.setVertexBytes(of: Float(layers.height), index: 3)
            encoder.setVertexBytes(of: light, index: 4)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count / 2)
            encoder.endEncoding()
        }
        func blur(_ from: any MTLTexture, _ to: any MTLTexture, along: SIMD2<Float>) {
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([to])) else {
                return
            }
            encoder.label = to.label
            encoder.setFragmentBytes(of: along, index: 3)
            encoder.setFragmentTexture(from, index: 0)
            encoder.drawFullscreen(pipelines.soft)
            encoder.endEncoding()
        }
        let apart = 0.5 * Self.softness / Self.margin
        blur(layers, across, along: SIMD2(apart * u.resolution.y / u.resolution.x, 0))
        blur(across, soft, along: SIMD2(0, apart))
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([relief])) {
            encoder.label = "Cymatics relief"
            encoder.setFragmentInputs(u, snapshot)
            encoder.setFragmentBytes(of: light, index: 3)
            encoder.setFragmentBytes(of: last, index: 4)
            encoder.setFragmentTexture(layers, index: 0)
            encoder.setFragmentTexture(soft, index: 1)
            encoder.drawFullscreen(pipelines.relief)
            encoder.endEncoding()
        }

        let world = MTLRenderPassDescriptor()
        world.colorAttachments[0].texture = color
        world.colorAttachments[0].resolveTexture = scene
        world.colorAttachments[0].loadAction = .dontCare
        world.colorAttachments[0].storeAction = .multisampleResolve
        world.depthAttachment.texture = depth
        world.depthAttachment.loadAction = .clear
        world.depthAttachment.clearDepth = 0
        world.depthAttachment.storeAction = .dontCare
        if let encoder = commands.makeRenderCommandEncoder(descriptor: world) {
            encoder.label = "Cymatics"
            encoder.setDepthStencilState(pipelines.depth)
            encoder.setVertexBuffer(sand.state, offset: 0, index: 0)
            encoder.setVertexBytes(of: u, index: 1)
            encoder.setVertexBytes(of: last, index: 2)
            encoder.setVertexBytes(of: light, index: 4)
            encoder.setVertexTexture(relief, index: 0)
            encoder.setVertexTexture(field, index: 1)
            encoder.setFragmentInputs(u, snapshot)
            encoder.setFragmentBytes(of: last, index: 3)
            encoder.setFragmentBytes(of: light, index: 4)
            encoder.setFragmentTexture(relief, index: 0)
            encoder.setFragmentTexture(field, index: 1)
            encoder.setRenderPipelineState(pipelines.grains)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
            encoder.drawFullscreen(pipelines.plate)
            encoder.endEncoding()
        }
        finish.draw(frame, HDRFinish.Look(exposure: 0.95 * simd_smoothstep(0, 1, frame.uniforms.intro)))
    }
}
