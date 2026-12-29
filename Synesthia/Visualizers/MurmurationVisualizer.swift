import Foundation
import Metal
import simd

final class MurmurationVisualizer: Visualizer {
    enum Opt {
        static let birds = 0
        static let hour = 1
        static let falcon = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "murmuration",
        name: "Murmuration",
        tagline: "A flock of starlings that folds and pours over a winter sunset",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.62, 0.22), SIMD3(0.95, 0.36, 0.34), SIMD3(0.45, 0.32, 0.62),
            SIMD3(0.10, 0.17, 0.38),
        ],
        energy: 0.1...0.75, isBright: true,
        options: [
            VisualizerOption(
                id: "birds", name: "Birds", range: 0.3...1.6, defaultValue: 1.0, slot: Opt.birds),
            VisualizerOption(id: "hour", name: "Hour", range: -1.0...1.0, defaultValue: 0.0, slot: Opt.hour),
            VisualizerOption(
                id: "falcon", name: "Falcon", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.falcon),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    nonisolated static let grid = SIMD3<Int>(80, 44, 40)
    nonisolated static let capacity = 208_000
    /// How many birds fly at this place of the slider.
    nonisolated static func count(_ birds: Float) -> Int { min(max(Int(130_000 * birds), 1), capacity) }
    /// Steps before anybody sees them.
    private nonisolated static let warmUp = 150

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let tile, seed, join, clear, gather, field, step: any MTLComputePipelineState
        fileprivate let evening, sky, birds, strokes, falcon, shade: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ name: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: name)
            }
            tile = try kernel("starlingTile")
            seed = try kernel("starlingSeed")
            join = try kernel("starlingJoin")
            clear = try kernel("starlingClear")
            gather = try kernel("starlingGather")
            field = try kernel("starlingField")
            step = try kernel("starlingStep")
            evening = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "starlingEveningFragment", pixelFormat: HDRFinish.format)
            sky = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex", fragment: "starlingSkyFragment",
                pixelFormat: HDRFinish.format)
            strokes = try makeRenderPipeline(
                device: device, library: library, vertex: "starlingStrokeVertex",
                fragment: "starlingStrokeFragment", pixelFormat: HDRFinish.format,
                blend: Blend(source: .one, destination: .oneMinusSourceAlpha))
            birds = try makeRenderPipeline(
                device: device, library: library, vertex: "starlingBirdVertex",
                fragment: "starlingBirdFragment", pixelFormat: HDRFinish.format,
                blend: Blend(source: .one, destination: .oneMinusSourceAlpha))
            falcon = try makeRenderPipeline(
                device: device, library: library, vertex: "starlingFalconVertex",
                fragment: "starlingFalconFragment", pixelFormat: HDRFinish.format,
                blend: Blend(source: .one, destination: .oneMinusSourceAlpha))
            shade = try makeRenderPipeline(
                device: device, library: library, vertex: "starlingShadeVertex",
                fragment: "starlingShadeFragment", pixelFormat: .r16Float,
                blend: Blend(source: .one, destination: .one))
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try MurmurationVisualizer(self, device: device, width: width, height: height)
        }
    }

    /// The birds, and the grid in which they find their neighbors.
    nonisolated struct Flock {
        /// Of 48 bytes each: `Starling` in Murmuration.metal.
        let birds: any MTLBuffer
        private let cells: any MTLBuffer
        private let field: any MTLTexture
        private let pipelines: Pipelines

        init(_ pipelines: Pipelines, device: any MTLDevice) throws {
            let grid = MurmurationVisualizer.grid
            let space = MTLTextureDescriptor()
            space.textureType = .type3D
            (space.width, space.height, space.depth) = (grid.x, grid.y, grid.z)
            space.pixelFormat = .rgba16Float
            space.usage = [.shaderRead, .shaderWrite]
            space.storageMode = .private
            // One more cell than the grid has, for where the flock is as a whole.
            guard
                let birds = device.makeBuffer(
                    length: MurmurationVisualizer.capacity * 48, options: .storageModePrivate),
                let cells = device.makeBuffer(
                    length: (grid.x * grid.y * grid.z + 1) * 16, options: .storageModePrivate),
                let field = device.makeTexture(descriptor: space)
            else { throw VisualizerError.allocationFailed("Murmuration's flock") }
            (self.pipelines, self.birds, self.cells, self.field) = (pipelines, birds, cells, field)
        }

        /// So many come to those that there are.
        func grow(from before: Int, to count: Int, _ commands: any MTLCommandBuffer) {
            guard count > before, let encoder = commands.makeComputeCommandEncoder() else { return }
            encoder.label = "More starlings"
            encoder.setBuffer(birds, offset: 0, index: 0)
            encoder.setBytes(of: UInt32(before), index: 1)
            encoder.dispatch(pipelines.join, width: count - before)
            encoder.endEncoding()
        }

        /// Every bird takes the steps of this frame.
        func fly(
            _ flight: StarlingFlight, _ count: Int, isNew: Bool = false, _ commands: any MTLCommandBuffer
        ) {
            guard !flight.steps.isEmpty, let encoder = commands.makeComputeCommandEncoder() else { return }
            let grid = MurmurationVisualizer.grid
            encoder.label = "Starlings"
            encoder.setBuffer(birds, offset: 0, index: 0)
            encoder.setBuffer(cells, offset: 0, index: 1)
            encoder.setTexture(field, index: 0)
            for (index, rope) in flight.ropes.enumerated() {
                var step = flight.steps[index]
                step.count = Float(count)
                encoder.setBytes(of: step, index: 2)
                rope.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 3) }
                if isNew, index == 0 {
                    encoder.dispatch(pipelines.seed, width: MurmurationVisualizer.capacity)
                }
                encoder.dispatch(pipelines.clear, width: grid.x * grid.y * grid.z + 1)
                encoder.dispatch(pipelines.gather, width: count)
                encoder.setComputePipelineState(pipelines.field)
                encoder.dispatchThreads(
                    MTLSize(width: grid.x, height: grid.y, depth: grid.z),
                    threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 4))
                encoder.dispatch(pipelines.step, width: count)
            }
            encoder.endEncoding()
        }
    }

    /// The sizes of what is drawn beforehand for a canvas of that size: the flock that the pond mirrors, and the sky.
    private nonisolated static func sizes(
        _ width: Int, _ height: Int
    ) -> (pond: SIMD2<Int>, evening: SIMD2<Int>) {
        (
            SIMD2(max(width / 5, 1), max(height * 4 / 25, 1)),
            SIMD2(max(width / 2, 1), max(height * 39 / 100, 1))
        )
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let shade, evening: OffscreenTarget
    nonisolated(unsafe) let flock: Flock
    private nonisolated(unsafe) let trees, reeds: any MTLBuffer
    private let counts: (trees: Int, reeds: Int)
    private nonisolated(unsafe) let tile: any MTLTexture
    private var dusk = WinterDusk()
    private var flight: StarlingFlight
    /// Birds that fly. Those after them stay where they were, so they can't just be drawn when somebody wants more.
    private(set) var flying = MurmurationVisualizer.capacity

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        let (pond, half) = Self.sizes(width, height)
        shade = try OffscreenTarget(
            device: device, format: .r16Float, label: "Flock in the pond", width: pond.x, height: pond.y)
        evening = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Evening", width: half.x, height: half.y)
        let flat = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 512, height: 512, mipmapped: true)
        flat.usage = [.shaderRead, .shaderWrite]
        flat.storageMode = .private
        let shore = WinterShore()
        counts = (shore.trees.count, shore.reeds.count)
        func buffer(_ strokes: [WinterShore.Stroke]) -> (any MTLBuffer)? {
            strokes.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
        }
        guard
            let trees = buffer(shore.trees), let reeds = buffer(shore.reeds),
            let tile = device.makeTexture(descriptor: flat), let queue = device.makeCommandQueue()
        else { throw VisualizerError.allocationFailed("Murmuration") }
        let flock = try Flock(pipelines, device: device)
        (self.flock, self.tile, self.trees, self.reeds) = (flock, tile, trees, reeds)

        // The birds begin on their places and need a moment to become a flock. Nobody is to see that.
        var flight = StarlingFlight()
        var work: [any MTLCommandBuffer] = []
        for turn in 0..<Self.warmUp / 10 {
            guard let commands = queue.makeCommandBuffer() else {
                throw VisualizerError.allocationFailed("Murmuration's first flock")
            }
            if turn == 0 {
                if let encoder = commands.makeComputeCommandEncoder() {
                    encoder.setTexture(tile, index: 0)
                    encoder.dispatch(pipelines.tile, width: 512, height: 512)
                    encoder.endEncoding()
                }
                if let encoder = commands.makeBlitCommandEncoder() {
                    encoder.generateMipmaps(for: tile)
                    encoder.endEncoding()
                }
            }
            for index in 0..<10 {
                flight.settle(aspect: Float(width) / Float(max(height, 1)))
                flock.fly(flight, Self.capacity, isNew: turn == 0 && index == 0, commands)
            }
            commands.commit()
            work.append(commands)
        }
        work.last?.waitUntilCompleted()
        guard work.allSatisfy({ $0.status == .completed }) else {
            throw VisualizerError.allocationFailed("Murmuration's first flock")
        }
        self.flight = flight
    }

    func draw(_ frame: VisualizerFrame) {
        let u = frame.uniforms
        flight.advance(u, sun: dusk.sun)
        let light = dusk.advance(u, u.paletteWave, flight.mood)
        let count = Self.count(u[parameter: Opt.birds])
        let commands = frame.commandBuffer
        let (pond, half) = Self.sizes(frame.target.width, frame.target.height)
        guard let scene = finish.scene(for: frame.target),
            let shade = shade.sized(pond.x, pond.y), let evening = evening.sized(half.x, half.y)
        else { return }
        flock.grow(from: flying, to: count, commands)
        flying = count
        flock.fly(flight, count, commands)
        if let encoder = commands.makeRenderCommandEncoder(
            descriptor: .offscreen([shade], clear: MTLClearColor()))
        {
            encoder.label = "Flock in the pond"
            encoder.setVertexBytes(of: u, index: 0)
            encoder.setVertexBuffer(flock.birds, offset: 0, index: 1)
            encoder.setVertexBytes(of: flight.frame, index: 2)
            encoder.setRenderPipelineState(pipelines.shade)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count / 8)
            encoder.endEncoding()
        }
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([evening])) {
            encoder.label = "Evening"
            encoder.setFragmentInputs(u, frame.snapshot)
            encoder.setFragmentBytes(of: light, index: 3)
            encoder.setFragmentTexture(tile, index: 0)
            encoder.drawFullscreen(pipelines.evening)
            encoder.endEncoding()
        }
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Murmuration"
            encoder.setFragmentInputs(u, frame.snapshot)
            encoder.setFragmentBytes(of: light, index: 3)
            encoder.setFragmentTexture(tile, index: 0)
            encoder.setFragmentTexture(shade, index: 1)
            encoder.setFragmentTexture(evening, index: 2)
            encoder.drawFullscreen(pipelines.sky)
            encoder.setVertexBytes(of: u, index: 0)
            encoder.setVertexBytes(of: light, index: 3)
            encoder.setRenderPipelineState(pipelines.strokes)
            encoder.setVertexBuffer(trees, offset: 0, index: 1)
            for mirrored in [Float(1), 0] {
                encoder.setVertexBytes(of: mirrored, index: 4)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: counts.trees)
            }
            encoder.setVertexBuffer(flock.birds, offset: 0, index: 1)
            encoder.setVertexBytes(of: flight.frame, index: 2)
            encoder.setFragmentBytes(of: flight.frame, index: 2)
            encoder.setRenderPipelineState(pipelines.birds)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 6, instanceCount: count)
            if flight.frame.falcon.w > 0 {
                encoder.setRenderPipelineState(pipelines.falcon)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.setRenderPipelineState(pipelines.strokes)
            encoder.setVertexBuffer(reeds, offset: 0, index: 1)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: counts.reeds)
            encoder.endEncoding()
        }
        finish.draw(frame, HDRFinish.Look(exposure: u.intro))
    }
}
