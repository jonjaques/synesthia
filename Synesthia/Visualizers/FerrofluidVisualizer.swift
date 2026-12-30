import Foundation
import Metal
import simd

/// Black liquid over a magnet, seen up close.
final class FerrofluidVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kFerro…` constants in Ferrofluid.metal.
    enum Opt {
        static let spikes = 0
        static let pool = 1
        static let lamps = 2
        static let film = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "ferrofluid",
        name: "Ferrofluid",
        tagline: "A mirror-black liquid that the music pulls up into spikes",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.05, 0.75, 1.00), SIMD3(0.55, 0.15, 1.00), SIMD3(1.00, 0.12, 0.45),
            SIMD3(1.00, 0.42, 0.08),
        ],
        energy: 0.2...0.9, isBright: false,
        options: [
            VisualizerOption(
                id: "spikes", name: "Spikes", range: 0.3...1.5, defaultValue: 1.0, slot: Opt.spikes),
            VisualizerOption(id: "pool", name: "Pool", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.pool),
            VisualizerOption(
                id: "lamps", name: "Lamps", range: 0.4...1.6, defaultValue: 1.0, slot: Opt.lamps),
            VisualizerOption(id: "film", name: "Film", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.film),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    private nonisolated static let samples = 4
    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float
    /// Texels a side of the table that has every spike. The middle of the pool is in its middle, and there is
    /// room for the one at 32:9.
    private nonisolated static let cells = 96
    /// The mesh of a spike in the middle and that of any other. They have as many sides, or their edges
    /// wouldn't meet and the pool behind would show through.
    nonisolated static let meshes = (near: (rings: 14, sides: 30), far: (rings: 5, sides: 30))

    private enum Binding {
        static let frame = 3
        static let order = 4
        static let side = 5
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let cells: any MTLComputePipelineState
        fileprivate let spike: any MTLRenderPipelineState
        fileprivate let pool: any MTLRenderPipelineState
        fileprivate let mirror: any MTLRenderPipelineState
        fileprivate let shrink: any MTLRenderPipelineState
        fileprivate let lens: any MTLRenderPipelineState
        fileprivate let fill: any MTLRenderPipelineState
        fileprivate let focus: any MTLRenderPipelineState
        fileprivate let writesDepth: any MTLDepthStencilState
        fileprivate let readsDepth: any MTLDepthStencilState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func world(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], depthFormat: FerrofluidVisualizer.depthFormat,
                    samples: FerrofluidVisualizer.samples)
            }
            func fullscreen(_ fragment: String) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormat: HDRFinish.format)
            }
            cells = try makeComputePipeline(device: device, library: library, function: "ferroCells")
            spike = try world("ferroSpikeVertex", "ferroSpikeFragment")
            pool = try world("fullscreenVertex", "ferroPoolFragment")
            mirror = try makeRenderPipeline(
                device: device, library: library, vertex: "ferroSpikeVertex", fragment: "ferroMirrorFragment",
                pixelFormats: [HDRFinish.format], depthFormat: FerrofluidVisualizer.depthFormat)
            shrink = try fullscreen("ferroShrinkFragment")
            lens = try fullscreen("ferroLensFragment")
            fill = try fullscreen("ferroFillFragment")
            focus = try fullscreen("ferroFocusFragment")
            func depth(writes: Bool) throws -> any MTLDepthStencilState {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = .greaterEqual
                descriptor.isDepthWriteEnabled = writes
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    throw VisualizerError.allocationFailed("Ferrofluid depth")
                }
                return state
            }
            writesDepth = try depth(writes: true)
            readsDepth = try depth(writes: false)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try FerrofluidVisualizer(self, device: device, width: width, height: height)
        }
    }

    /// `patch` on the GPU.
    private nonisolated struct Mesh {
        nonisolated(unsafe) let corners, triangles: any MTLBuffer
        let indexCount: Int

        init(_ device: any MTLDevice, _ size: (rings: Int, sides: Int)) throws {
            let (points, indices) = patch(rings: size.rings, sides: size.sides)
            guard let corners = device.makeBuffer(points), let triangles = device.makeBuffer(indices)
            else { throw VisualizerError.allocationFailed("Ferrofluid mesh") }
            (self.corners, self.triangles, indexCount) = (corners, triangles, indices.count)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let color: OffscreenTarget
    private let depth: OffscreenTarget
    private let mirrorDepth: OffscreenTarget
    private let mirror: OffscreenTarget
    private let thirds: [OffscreenTarget]
    // Unsafe only to the compiler: `init` runs off the main actor.
    private nonisolated(unsafe) let cells: any MTLTexture
    private nonisolated(unsafe) let order: any MTLBuffer
    private let orderCount: Int
    /// The mesh of the spikes in the middle, and of all others.
    private let near, far: Mesh
    private var pool = FerroPool()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        color = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Ferro samples",
            width: width, height: height)
        depth = try OffscreenTarget(
            device: device, format: Self.depthFormat, samples: Self.samples, label: "Ferro depth",
            width: width, height: height)
        mirrorDepth = try OffscreenTarget(
            device: device, format: Self.depthFormat, label: "Ferro mirror depth", width: width / 2,
            height: height / 2)
        mirror = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Ferro mirror", width: width / 2,
            height: height / 2)
        thirds = try (0..<2).map { _ in
            try OffscreenTarget(
                device: device, format: HDRFinish.format, label: "Ferro third", width: width / 3,
                height: height / 3)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Self.cells, height: Self.cells, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        near = try Mesh(device, Self.meshes.near)
        far = try Mesh(device, Self.meshes.far)
        guard let table = device.makeTexture(descriptor: descriptor),
            let order = device.makeBuffer(Self.byDistance)
        else { throw VisualizerError.allocationFailed("Ferrofluid spikes") }
        self.cells = table
        self.order = order
        orderCount = Self.byDistance.count
    }

    /// One cell of the lattice: rings around its middle, the last of which is the hexagon itself.
    nonisolated static func patch(rings: Int, sides: Int) -> (points: [SIMD2<Float>], indices: [UInt16]) {
        var points = [SIMD2<Float>(0, 0)]
        for ring in 1...rings {
            let away = pow(Float(ring) / Float(rings), 1.5)
            for side in 0..<sides {
                // From corner to corner in straight lines.
                let turn = Float(side) / Float(sides) * 6
                let (corner, part) = (turn.rounded(.down), turn - turn.rounded(.down))
                func at(_ corner: Float) -> SIMD2<Float> {
                    let angle = (corner + 0.5) * Float.pi / 3
                    return SIMD2(cos(angle), sin(angle)) * 0.57735
                }
                let edge = simd_mix(at(corner), at(corner + 1), SIMD2(repeating: part))
                let round = simd_normalize(edge) * 0.5
                points.append(simd_mix(round, edge, SIMD2(repeating: away)) * away * 1.004)
            }
        }
        var indices: [UInt16] = []
        for side in 0..<sides {
            let next = (side + 1) % sides
            indices += [0, UInt16(1 + side), UInt16(1 + next)]
            for ring in 0..<(rings - 1) {
                let (inner, outer) = (1 + ring * sides, 1 + (ring + 1) * sides)
                indices += [inner + side, outer + side, outer + next].map(UInt16.init)
                indices += [inner + side, outer + next, inner + next].map(UInt16.init)
            }
        }
        return (points, indices)
    }

    /// The cells of the lattice, from the middle out.
    nonisolated static let byDistance: [SIMD2<Int32>] = {
        let half = Int32(cells / 2)
        var all: [(SIMD2<Int32>, Int32)] = []
        for y in -(half - 1)..<half {
            for x in -(half - 1)..<half { all.append((SIMD2(x, y), x * x + x * y + y * y)) }
        }
        return all.filter { $0.1 <= (half - 7) * (half - 7) }.sorted {
            ($0.1, $0.0.y, $0.0.x) < ($1.1, $1.0.y, $1.0.x)
        }.map(\.0)
    }()

    func draw(_ frame: VisualizerFrame) {
        let commands = frame.commandBuffer
        let (width, height) = (frame.target.width, frame.target.height)
        let pool = self.pool.advance(
            frame.uniforms, frame.snapshot.bands, palette: frame.uniforms.paletteWave)
        guard let scene = finish.scene(for: frame.target), let color = color.sized(width, height),
            let depth = depth.sized(width, height), let small = thirds[0].sized(width / 3, height / 3),
            let soft = thirds[1].sized(width / 3, height / 3),
            let mirror = mirror.sized(width / 2, height / 2),
            let mirrorDepth = mirrorDepth.sized(width / 2, height / 2)
        else { return }

        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Ferro cells"
            encoder.setBytes(of: frame.uniforms, index: 0)
            encoder.setBytes(of: self.pool.bands, index: 1)
            encoder.setBytes(of: pool, index: Binding.frame)
            encoder.setTexture(cells, index: 0)
            encoder.dispatch(pipelines.cells, width: Self.cells, height: Self.cells)
            encoder.endEncoding()
        }

        /// Every spike, standing on the pool or hanging below it.
        func drawSpikes(_ encoder: any MTLRenderCommandEncoder, side: Float) {
            encoder.setVertexBytes(of: frame.uniforms, index: 0)
            encoder.setVertexBytes(of: pool, index: Binding.frame)
            encoder.setVertexBuffer(order, offset: 0, index: Binding.order)
            encoder.setVertexBytes(of: side, index: Binding.side)
            encoder.setVertexTexture(cells, index: 0)
            encoder.setFragmentBytes(of: frame.uniforms, index: 0)
            encoder.setFragmentBytes(of: pool, index: Binding.frame)
            encoder.setFragmentTexture(cells, index: 0)
            encoder.setDepthStencilState(pipelines.writesDepth)
            let count = min(Int(3.7 * pool.rings * pool.rings) + 7, orderCount)
            // The three innermost rings of the lattice are 37 spikes.
            for (mesh, cells) in [(near, 0..<min(37, count)), (far, min(37, count)..<count)]
            where !cells.isEmpty {
                encoder.setVertexBuffer(mesh.corners, offset: 0, index: 1)
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: mesh.indexCount, indexType: .uint16,
                    indexBuffer: mesh.triangles, indexBufferOffset: 0, instanceCount: cells.count,
                    baseVertex: 0, baseInstance: cells.lowerBound)
            }
        }

        if pool.mirrors > 0 {
            let below = MTLRenderPassDescriptor.offscreen(
                [mirror], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0))
            below.depthAttachment.texture = mirrorDepth
            below.depthAttachment.loadAction = .clear
            below.depthAttachment.clearDepth = 0
            below.depthAttachment.storeAction = .dontCare
            if let encoder = commands.makeRenderCommandEncoder(descriptor: below) {
                encoder.label = "Ferro mirror"
                encoder.setRenderPipelineState(pipelines.mirror)
                drawSpikes(encoder, side: -1)
                encoder.endEncoding()
            }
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
            encoder.label = "Ferrofluid"
            encoder.setFragmentTexture(mirror, index: 1)
            encoder.setRenderPipelineState(pipelines.spike)
            drawSpikes(encoder, side: 1)
            encoder.setDepthStencilState(pipelines.readsDepth)
            encoder.drawFullscreen(pipelines.pool)
            encoder.endEncoding()
        }

        func pass(
            _ to: MTLRenderPassDescriptor, _ pipeline: any MTLRenderPipelineState, _ from: any MTLTexture
        ) {
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: to) else { return }
            encoder.label = pipeline.label
            encoder.setFragmentTexture(from, index: 0)
            encoder.drawFullscreen(pipeline)
            encoder.endEncoding()
        }
        pass(.offscreen([small]), pipelines.shrink, scene)
        pass(.offscreen([soft]), pipelines.lens, small)
        pass(.offscreen([small]), pipelines.fill, soft)
        let onto = MTLRenderPassDescriptor.offscreen([scene])
        onto.colorAttachments[0].loadAction = .load
        pass(onto, pipelines.focus, small)

        finish.draw(
            frame,
            HDRFinish.Look(exposure: 1.1 * simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.22))
    }
}

extension MTLDevice {
    /// A buffer with these in it, for what never changes.
    fileprivate nonisolated func makeBuffer<Value: BitwiseCopyable>(_ values: [Value]) -> (any MTLBuffer)? {
        values.withUnsafeBytes { makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
    }
}
