import Foundation
import Metal
import Synchronization
import simd

/// A flight down a nave that never ends, in the light that the music sends through its windows.
///
/// The lower windows are bass, those of the gallery the middle, and the ones under the vault treble. The
/// comment at the top of Cathedral.metal walks through the passes. `CathedralStone` builds the church and
/// `CathedralWalk` goes through it.
final class CathedralVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kCathedral…` constants in Cathedral.metal.
    enum Opt {
        static let light = 0
        static let haze = 1
        static let stone = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "cathedral",
        name: "Cathedral",
        tagline: "A nave without an end, and the music shines through its windows",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.44, 0.10), SIMD3(0.90, 0.16, 0.42), SIMD3(0.42, 0.14, 0.86),
            SIMD3(0.08, 0.36, 1.00),
        ],
        energy: 0.1...0.8, isBright: false,
        options: [
            VisualizerOption(
                id: "light", name: "Light", range: 0.3...2.0, defaultValue: 1.0, slot: Opt.light),
            VisualizerOption(id: "haze", name: "Haze", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.haze),
            VisualizerOption(
                id: "stone", name: "Stone", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stone),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    private nonisolated static let samples = 4
    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float
    private nonisolated static let lightFormat = MTLPixelFormat.rg11b10Float
    private nonisolated static let playFormat = MTLPixelFormat.rg16Float
    /// 64 texels to each of its 24 bays. When the camera comes into the next bay all of it moves by one, and with
    /// a power of two the coarse mipmaps, which are the soft light in the church, stay what they were.
    nonisolated static let lightSize = (width: 24 * 64, height: 512)
    private nonisolated static let roseSize = 256
    /// The notes by the beats since they were heard: twice the bands of the spectrum, and some 25 to a beat.
    private nonisolated static let playSize = 128
    private static let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    private nonisolated static let masonrySize = 1024
    private nonisolated static let airSize = (width: 160, height: 100, depth: 64)
    /// Bays that are drawn, and from which one on the coarser stone does.
    nonisolated static let bays = 22
    private nonisolated static let nearBays = 6
    private nonisolated static let grains = 2200

    private enum Binding {
        static let frame = 3
        static let corners = 4
        static let sights = 5
        static let bays = 6
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let masonry: any MTLComputePipelineState
        fileprivate let sights: any MTLComputePipelineState
        fileprivate let air: any MTLComputePipelineState
        fileprivate let play: any MTLRenderPipelineState
        fileprivate let light: any MTLRenderPipelineState
        fileprivate let roseLight: any MTLRenderPipelineState
        fileprivate let stone: any MTLRenderPipelineState
        fileprivate let floor: any MTLRenderPipelineState
        fileprivate let glass: any MTLRenderPipelineState
        fileprivate let rose: any MTLRenderPipelineState
        fileprivate let end: any MTLRenderPipelineState
        fileprivate let dust: any MTLRenderPipelineState
        fileprivate let depth: any MTLDepthStencilState
        /// The same for the dust, which is hidden by stone but hides nothing itself.
        fileprivate let depthOfDust: any MTLDepthStencilState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func church(
                _ vertex: String, _ fragment: String, blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], depthFormat: CathedralVisualizer.depthFormat,
                    samples: CathedralVisualizer.samples, blend: blend)
            }
            masonry = try makeComputePipeline(device: device, library: library, function: "cathedralMasonry")
            sights = try makeComputePipeline(
                device: device, library: library, function: "cathedralSightKernel")
            air = try makeComputePipeline(device: device, library: library, function: "cathedralAirKernel")
            play = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cathedralPlayFragment", pixelFormat: CathedralVisualizer.playFormat)
            light = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cathedralLightFragment",
                pixelFormat: CathedralVisualizer.lightFormat)
            roseLight = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cathedralRoseLightFragment", pixelFormat: CathedralVisualizer.lightFormat)
            stone = try church("cathedralStoneVertex", "cathedralStoneFragment")
            floor = try church("cathedralStoneVertex", "cathedralFloorFragment")
            glass = try church("cathedralGlassVertex", "cathedralGlassFragment")
            rose = try church("cathedralRoseVertex", "cathedralRoseFragment")
            end = try church("cathedralEndVertex", "cathedralEndFragment")
            dust = try church("cathedralDustVertex", "cathedralDustFragment", blend: .additive)
            func depth(writes: Bool) throws -> any MTLDepthStencilState {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = .greaterEqual
                descriptor.isDepthWriteEnabled = writes
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    throw VisualizerError.allocationFailed("Cathedral depth")
                }
                return state
            }
            self.depth = try depth(writes: true)
            depthOfDust = try depth(writes: false)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            let isDealt = Dealing.isOn.load(ordering: .relaxed)
            return try CathedralVisualizer(
                self, way: isDealt ? CathedralWalk.beginnings.randomElement()! : 0, device: device,
                width: width,
                height: height)
        }
    }

    /// Mirrored by `CathedralBays` in Cathedral.metal.
    private struct Bays {
        var first: UInt32
        var side: Float
    }

    /// One bay of stone on the GPU, and what each of its corners sees of the windows.
    private nonisolated struct Bay {
        let corners: any MTLBuffer
        let sights: any MTLBuffer
        let indices: any MTLBuffer
        let (count, stoneCount, floorCount): (Int, Int, Int)

        init(_ stone: CathedralStone, device: any MTLDevice) throws {
            (count, stoneCount) = (stone.corners.count, stone.floorStart)
            floorCount = stone.indices.count - stone.floorStart
            guard
                let corners = stone.corners.withUnsafeBytes({
                    device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
                }),
                let indices = stone.indices.withUnsafeBytes({
                    device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
                }),
                let sights = device.makeBuffer(length: count * 16, options: .storageModePrivate)
            else { throw VisualizerError.allocationFailed("Cathedral stone") }
            (corners.label, indices.label, sights.label) = (
                "Cathedral corners", "Cathedral indices", "Cathedral sights"
            )
            (self.corners, self.indices, self.sights) = (corners, indices, sights)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let color: OffscreenTarget
    private let depth: OffscreenTarget
    // Unsafe only to the compiler, as in `OffscreenTarget`: `init` runs off the main actor.
    private nonisolated(unsafe) let near: Bay
    private nonisolated(unsafe) let far: Bay
    private nonisolated(unsafe) let screen: Bay
    private nonisolated(unsafe) let play: any MTLTexture
    private nonisolated(unsafe) let light: any MTLTexture
    private nonisolated(unsafe) let roseLight: any MTLTexture
    private nonisolated(unsafe) let masonry: any MTLTexture
    private nonisolated(unsafe) let air: any MTLTexture
    /// How much of what is worked out once has been. One part in a frame, because another visualizer may be drawing
    /// in the same ones.
    private var built = 0
    private var walk: CathedralWalk

    private nonisolated init(
        _ pipelines: Pipelines, way: Double, device: any MTLDevice, width: Int, height: Int
    ) throws {
        self.pipelines = pipelines
        walk = CathedralWalk(way: way)
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        color = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Cathedral samples",
            width: width, height: height)
        depth = try OffscreenTarget(
            device: device, format: Self.depthFormat, samples: Self.samples, label: "Cathedral depth",
            width: width, height: height)
        near = try Bay(CathedralStone(), device: device)
        far = try Bay(CathedralStone(fineness: 0.5), device: device)
        screen = try Bay(.screen(), device: device)
        func texture(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int, depth: Int = 1,
            _ usage: MTLTextureUsage, mipmapped: Bool = false
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: mipmapped)
            if depth > 1 { (descriptor.textureType, descriptor.depth) = (.type3D, depth) }
            (descriptor.usage, descriptor.storageMode) = (usage, .private)
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed(label)
            }
            texture.label = label
            return texture
        }
        play = try texture(
            "Cathedral notes", Self.playFormat, Self.playSize, Self.playSize, [.renderTarget, .shaderRead])
        light = try texture(
            "Cathedral light", Self.lightFormat, Self.lightSize.width, Self.lightSize.height,
            [.renderTarget, .shaderRead], mipmapped: true)
        roseLight = try texture(
            "Cathedral rose light", Self.lightFormat, Self.roseSize, Self.roseSize,
            [.renderTarget, .shaderRead],
            mipmapped: true)
        masonry = try texture(
            "Cathedral masonry", .rgba8Unorm, Self.masonrySize, Self.masonrySize,
            [.shaderRead, .shaderWrite],
            mipmapped: true)
        air = try texture(
            "Cathedral air", .rgba16Float, Self.airSize.width, Self.airSize.height, depth: Self.airSize.depth,
            [.shaderRead, .shaderWrite])
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let (uniforms, walk) = (frame.uniforms, walk.advance(frame.uniforms, now: frame.music.now))
        guard let scene = finish.scene(for: frame.target), let color = color.sized(width, height),
            let depth = depth.sized(width, height)
        else { return }
        guard built == 3 else {
            build(frame.commandBuffer)
            frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene], clear: Self.black))?
                .endEncoding()
            finish.draw(frame, HDRFinish.Look(exposure: 0, bloom: 0))
            return
        }
        let hasRose = walk.roseAt >= 1 && walk.roseAt < Float(Self.bays)

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([play])) {
            encoder.label = "Cathedral notes"
            encoder.setFragmentInputs(uniforms, frame.snapshot)
            encoder.setFragmentBytes(of: walk, index: Binding.frame)
            encoder.setFragmentTexture(frame.music.past, index: 0)
            encoder.drawFullscreen(pipelines.play)
            encoder.endEncoding()
        }
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([light])) {
            encoder.label = "Cathedral light"
            encoder.setFragmentInputs(uniforms, frame.snapshot)
            encoder.setFragmentBytes(of: walk, index: Binding.frame)
            encoder.setFragmentTexture(play, index: 0)
            encoder.drawFullscreen(pipelines.light)
            encoder.endEncoding()
        }
        // Also without a rose, because it stays bound. Then it is black.
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(
            descriptor: .offscreen([roseLight], clear: Self.black))
        {
            encoder.label = "Cathedral rose light"
            encoder.setFragmentInputs(uniforms, frame.snapshot)
            encoder.setFragmentBytes(of: walk, index: Binding.frame)
            encoder.setFragmentTexture(play, index: 0)
            if hasRose { encoder.drawFullscreen(pipelines.roseLight) }
            encoder.endEncoding()
        }
        if let encoder = frame.commandBuffer.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: light)
            encoder.generateMipmaps(for: roseLight)
            encoder.endEncoding()
        }
        if let encoder = frame.commandBuffer.makeComputeCommandEncoder() {
            encoder.label = "Cathedral air"
            encoder.setBytes(of: uniforms, index: 0)
            encoder.setBytes(of: walk, index: Binding.frame)
            encoder.setTexture(light, index: 0)
            encoder.setTexture(air, index: 1)
            encoder.setTexture(roseLight, index: 3)
            encoder.dispatch(pipelines.air, width: Self.airSize.width, height: Self.airSize.height)
            encoder.endEncoding()
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].resolveTexture = scene
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: pass) {
            encoder.label = "Cathedral"
            encoder.setVertexInputs(uniforms, frame.snapshot)
            encoder.setFragmentInputs(uniforms, frame.snapshot)
            encoder.setVertexBytes(of: walk, index: Binding.frame)
            encoder.setFragmentBytes(of: walk, index: Binding.frame)
            encoder.setVertexTexture(light, index: 0)
            encoder.setFragmentTexture(light, index: 0)
            encoder.setFragmentTexture(masonry, index: 1)
            encoder.setFragmentTexture(air, index: 2)
            encoder.setVertexTexture(roseLight, index: 3)
            encoder.setFragmentTexture(roseLight, index: 3)
            encoder.setDepthStencilState(pipelines.depth)
            draw(near, from: 0, count: Self.nearBays, encoder)
            draw(far, from: Self.nearBays, count: Self.bays - Self.nearBays, encoder)
            if hasRose { draw(screen, from: Int(walk.roseAt), encoder) }
            encoder.setFragmentTexture(play, index: 0)
            encoder.setFragmentTexture(light, index: 1)
            if hasRose {
                encoder.setRenderPipelineState(pipelines.rose)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.setRenderPipelineState(pipelines.glass)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 8 * Self.bays)
            encoder.setRenderPipelineState(pipelines.end)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.setVertexTexture(air, index: 2)
            encoder.setRenderPipelineState(pipelines.dust)
            encoder.setDepthStencilState(pipelines.depthOfDust)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Self.grains)
            encoder.endEncoding()
        }
        finish.draw(
            frame,
            HDRFinish.Look(exposure: 1.3 * walk.exposure * simd_smoothstep(0, 1, uniforms.intro), bloom: 0.3))
    }

    /// Draws so many bays, both sides of each. Without a number it is one of what isn't there on both sides.
    private func draw(_ bay: Bay, from first: Int, count: Int? = nil, _ encoder: any MTLRenderCommandEncoder)
    {
        encoder.setVertexBuffer(bay.corners, offset: 0, index: Binding.corners)
        encoder.setVertexBuffer(bay.sights, offset: 0, index: Binding.sights)
        encoder.setCullMode(.back)
        func draw(_ pipeline: any MTLRenderPipelineState, _ indices: Range<Int>) {
            encoder.setRenderPipelineState(pipeline)
            for side in count == nil ? [Float(1)] : [1, -1] {
                encoder.setVertexBytes(of: Bays(first: UInt32(first), side: side), index: Binding.bays)
                // The left side is the right one in a mirror.
                encoder.setFrontFacing(side > 0 ? .clockwise : .counterClockwise)
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: indices.count, indexType: .uint32, indexBuffer: bay.indices,
                    indexBufferOffset: indices.lowerBound * 4, instanceCount: count ?? 1)
            }
        }
        draw(pipelines.stone, 0..<bay.stoneCount)
        if bay.floorCount > 0 { draw(pipelines.floor, bay.stoneCount..<bay.stoneCount + bay.floorCount) }
        encoder.setCullMode(.none)
    }

    /// What is worked out once: the pattern of the masonry, and what every corner sees of the windows.
    private func build(_ commands: any MTLCommandBuffer) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Cathedral, once"
        func look(from bay: Bay) {
            encoder.setBuffer(bay.corners, offset: 0, index: 0)
            encoder.setBuffer(bay.sights, offset: 0, index: 1)
            encoder.dispatch(pipelines.sights, width: bay.count)
        }
        switch built {
        case 0:
            encoder.setTexture(masonry, index: 0)
            encoder.dispatch(pipelines.masonry, width: masonry.width, height: masonry.height)
        case 1: look(from: near)
        default:
            look(from: far)
            look(from: screen)
        }
        encoder.endEncoding()
        if built == 0, let encoder = commands.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: masonry)
            encoder.endEncoding()
        }
        built += 1
    }
}
