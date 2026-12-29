import Metal
import simd

/// A still winter night: mountains in the snow, a lake, firs, and curtains of light over all of it.
///
/// **The curtains are lines on a map.** `AuroraNight` hangs up to eight of them on a map of the sky as seen from
/// above, and folds that map. Every frame they are drawn into it as thousands of small spots of light, which add up
/// however often a curtain turns back on itself. The map is a polar one around the point where all rays seem to meet,
/// so each of its columns is one ray, and `auroraRise` goes once through each of them and lets the light rise from the
/// lower edges. A pixel of the sky then looks up one place in the map. So there can be any number of rays, and none of
/// them costs a pixel anything.
///
/// **The land is drawn once**, as which way it faces and how much light it gives back, and is lit by what is in the
/// sky: `auroraGather` adds up the map. All four places, the firs and the Milky Way are drawn in `prepare`.
///
/// **The water** mirrors the land and a small copy of the map that is a moment behind.
final class AuroraVisualizer: Visualizer {
    enum Opt {
        static let curtains = 0
        static let height = 1
        static let stars = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "aurora",
        name: "Aurora",
        tagline: "Northern lights over snow and a still lake",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.98, 0.40, 0.66), SIMD3(0.45, 1.0, 0.50), SIMD3(0.12, 0.88, 0.66), SIMD3(0.62, 0.22, 0.66),
        ],
        energy: 0...0.65, isBright: false,
        options: [
            VisualizerOption(
                id: "layers", name: "Curtains", range: 2...8, defaultValue: 8, slot: Opt.curtains),
            VisualizerOption(
                id: "height", name: "Height", range: 0.05...0.6, defaultValue: 0.28, slot: Opt.height),
            VisualizerOption(
                id: "stars", name: "Stars", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stars),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// The map of the sky, and its copy for the water and the snow.
    nonisolated static let map = (columns: 6144, rows: 1024)
    nonisolated static let soft = (columns: 1536, rows: 256)
    /// Along each curtain, and how many of them a thread makes spots of.
    nonisolated static let points = 8192
    nonisolated static let together = 8
    nonisolated static let most = 8
    /// Of an `AuroraPoint` and an `AuroraSpot`, which only the shaders know.
    nonisolated static let bytes = (point: 32, spot: 48)
    /// The picture of a land. There are four of them, and with 64 rows more Aurora takes more than its 250 MB: the GPU
    /// wants the rows in blocks of 128.
    nonisolated static let land = (width: 5120, height: 384)
    nonisolated static let firs = (width: 5 * 384, height: 1024)
    nonisolated static let stars = 7000

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let curtains, spots, rise, soften, gather: any MTLComputePipelineState
        fileprivate let landFar, landFace, firs, milkyWay: any MTLComputePipelineState
        fileprivate let spot, sky, star, water, land, mist, fir, bank: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ function: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: function)
            }
            func pass(
                _ vertex: String, _ fragment: String, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: HDRFinish.format, blend: blend)
            }
            curtains = try kernel("auroraCurtains")
            spots = try kernel("auroraSpots")
            rise = try kernel("auroraRise")
            soften = try kernel("auroraSoften")
            gather = try kernel("auroraGather")
            landFar = try kernel("auroraLandFar")
            landFace = try kernel("auroraLandFace")
            firs = try kernel("auroraFirs")
            milkyWay = try kernel("auroraMilkyWay")
            let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
            spot = try pass("auroraSpotVertex", "auroraSpotFragment", .additive)
            sky = try pass("auroraBandVertex", "auroraSkyFragment")
            star = try pass("auroraStarVertex", "auroraStarFragment", .additive)
            water = try pass("auroraBandVertex", "auroraWaterFragment")
            land = try pass("auroraBandVertex", "auroraLandFragment", over)
            mist = try pass("auroraBandVertex", "auroraMistFragment", over)
            fir = try pass("auroraFirVertex", "auroraFirFragment", over)
            bank = try pass("auroraBandVertex", "auroraBankFragment", over)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try AuroraVisualizer(self, device: device, width: width, height: height)
        }
    }

    /// The picture of a land: which way it faces, and what is there at all.
    private nonisolated struct Ground {
        let surface, mask: any MTLTexture
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private nonisolated(unsafe) let points, spots, light: any MTLBuffer
    private nonisolated(unsafe) let map, soft, firSurface, firMask, milkyWay: any MTLTexture
    /// In the order of `AuroraNight.places`.
    private nonisolated(unsafe) let grounds: [Ground]
    private var night = AuroraNight()

    /// Off the main actor, and it waits for the GPU: a fifth of a second here, before the Lineup brings it on.
    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func texture(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int, hasLevels: Bool = true
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: hasLevels)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed("Aurora: \(label)")
            }
            texture.label = "Aurora, \(label)"
            return texture
        }
        map = try texture("map", .rgba16Float, Self.map.columns, Self.map.rows, hasLevels: false)
        soft = try texture("soft map", .rgba16Float, Self.soft.columns, Self.soft.rows)
        let land = Self.land
        grounds = try AuroraNight.places.indices.map { index in
            Ground(
                surface: try texture("Land \(index)", .rgba8Unorm, land.width, land.height),
                mask: try texture("Land mask \(index)", .rg8Unorm, land.width, land.height))
        }
        let far = try texture("Land distance", .r32Float, land.width, land.height, hasLevels: false)
        firSurface = try texture("Firs", .rgba8Unorm, Self.firs.width, Self.firs.height)
        firMask = try texture("Fir mask", .r8Unorm, Self.firs.width, Self.firs.height)
        milkyWay = try texture("Milky Way", .rg8Unorm, 3072, 1024)
        guard
            let points = device.makeBuffer(
                length: Self.points * Self.most * Self.bytes.point, options: .storageModePrivate),
            let spots = device.makeBuffer(
                length: Self.points * Self.most * Self.bytes.spot, options: .storageModePrivate),
            let light = device.makeBuffer(length: 4 * 16, options: .storageModePrivate),
            let queue = device.makeCommandQueue()
        else { throw VisualizerError.allocationFailed("Aurora") }
        (self.points, self.spots, self.light) = (points, spots, light)

        // A strip at a time, and each takes an M6 5 ms or so. So whoever is on the canvas meanwhile gets a turn
        // between them, and macOS doesn't stop a slow GPU because it seems to hang, as it did with a whole land.
        var pieces: [any MTLCommandBuffer] = []
        func commands() throws -> any MTLCommandBuffer {
            guard let commands = queue.makeCommandBuffer() else {
                throw VisualizerError.allocationFailed("Aurora")
            }
            pieces.append(commands)
            return commands
        }
        func paint(
            _ pipeline: any MTLComputePipelineState, _ textures: [any MTLTexture],
            _ size: (width: Int, height: Int),
            in strips: Int, of place: AuroraNight.Land = .init()
        ) throws {
            let width = size.width / strips
            for strip in 0..<strips {
                let commands = try commands()
                guard let encoder = commands.makeComputeCommandEncoder() else {
                    throw VisualizerError.allocationFailed("Aurora")
                }
                encoder.setBytes(of: place, index: 0)
                encoder.setBytes(of: UInt32(strip * width), index: 1)
                encoder.setTextures(textures, range: 0..<textures.count)
                encoder.dispatch(pipeline, width: width, height: size.height)
                encoder.endEncoding()
                commands.commit()
            }
        }
        try paint(pipelines.firs, [firSurface, firMask], Self.firs, in: 8)
        try paint(pipelines.milkyWay, [milkyWay], (milkyWay.width, milkyWay.height), in: 8)
        for (place, ground) in zip(AuroraNight.places, grounds) {
            try paint(pipelines.landFar, [far], (land.width, 1), in: 4, of: place.land)
            try paint(pipelines.landFace, [far, ground.surface, ground.mask], land, in: 8, of: place.land)
        }
        let last = try commands()
        Self.level([firSurface, firMask, milkyWay] + grounds.flatMap { [$0.surface, $0.mask] }, last)
        last.commit()
        for commands in pieces {
            commands.waitUntilCompleted()
            guard commands.status == .completed else {
                throw VisualizerError.allocationFailed("Aurora's land")
            }
        }
    }

    private nonisolated static func level(_ textures: [any MTLTexture], _ commands: any MTLCommandBuffer) {
        guard let encoder = commands.makeBlitCommandEncoder() else { return }
        for texture in textures { encoder.generateMipmaps(for: texture) }
        encoder.endEncoding()
    }

    func draw(_ frame: VisualizerFrame) {
        let commands = frame.commandBuffer
        let night = night.advance(
            frame.uniforms, palette: frame.uniforms.paletteWave, now: frame.music.now)
        guard let scene = finish.scene(for: frame.target) else { return }
        shine(frame, night)
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Aurora"
            show(encoder, frame, night)
            encoder.endEncoding()
        }
        finish.draw(frame, HDRFinish.Look(exposure: 0.95 * frame.uniforms.intro))
    }

    /// The map of the sky, and what it throws on the snow.
    private func shine(_ frame: VisualizerFrame, _ night: AuroraNight.Frame) {
        let commands = frame.commandBuffer, curtains = self.night.curtains
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Aurora curtains"
            encoder.setBytes(of: frame.uniforms, index: 0)
            encoder.setBytes(of: night, index: 3)
            encoder.setBytes(of: curtains, index: 4)
            encoder.setBuffer(points, offset: 0, index: 5)
            encoder.setTexture(frame.music.past, index: 0)
            encoder.dispatch(pipelines.curtains, width: Self.points, height: curtains.count)
            encoder.setBuffer(spots, offset: 0, index: 6)
            encoder.dispatch(pipelines.spots, width: Self.points / Self.together, height: curtains.count)
            encoder.endEncoding()
        }
        let empty = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([map], clear: empty)) {
            encoder.label = "Aurora map"
            encoder.setRenderPipelineState(pipelines.spot)
            encoder.setVertexBuffer(spots, offset: 0, index: 6)
            // In a storm one sees the seam of the map, and there they have to be drawn on both sides of it.
            let sides = night.magnet.y < 1.15 ? 2 : 1
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: sides * curtains.count * Self.points)
            encoder.endEncoding()
        }
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Aurora light"
            encoder.setBytes(of: night, index: 3)
            encoder.setTexture(map, index: 0)
            encoder.dispatch(pipelines.rise, width: Self.map.columns)
            encoder.setTexture(soft, index: 1)
            encoder.dispatch(pipelines.soften, width: Self.soft.columns, height: Self.soft.rows)
            encoder.setComputePipelineState(pipelines.gather)
            encoder.setTexture(soft, index: 0)
            encoder.setBuffer(light, offset: 0, index: 4)
            encoder.setThreadgroupMemoryLength(128 * 4 * 16, index: 0)
            encoder.dispatchThreadgroups(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
            encoder.endEncoding()
        }
        Self.level([soft], commands)
    }

    private func show(
        _ encoder: any MTLRenderCommandEncoder, _ frame: VisualizerFrame, _ night: AuroraNight.Frame
    ) {
        func band(_ pipeline: any MTLRenderPipelineState, _ from: Float, _ to: Float) {
            guard to > from else { return }
            encoder.setVertexBytes(of: SIMD2(from, to), index: 5)
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let horizon = night.horizon, land = AuroraNight.Land()
        encoder.setVertexBytes(of: frame.uniforms, index: 0)
        encoder.setVertexBytes(of: night, index: 3)
        encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
        encoder.setFragmentBytes(of: night, index: 3)
        encoder.setFragmentBuffer(light, offset: 0, index: 4)
        encoder.setFragmentTexture(map, index: 0)
        encoder.setFragmentTexture(milkyWay, index: 1)
        band(pipelines.sky, horizon - 0.002, 1)
        if night.stars > 0 {
            encoder.setRenderPipelineState(pipelines.star)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: Self.stars * (night.skies > 0 ? 2 : 1))
        }
        encoder.setFragmentTexture(soft, index: 0)
        for (index, place) in [self.night.place, self.night.next].enumerated() {
            encoder.setFragmentTexture(grounds[place].surface, index: 1 + 2 * index)
            encoder.setFragmentTexture(grounds[place].mask, index: 2 + 2 * index)
        }
        band(pipelines.water, 0, horizon - 0.002)
        band(
            pipelines.land, horizon - land.horizon, min(horizon + land.size.y - land.horizon, 1))
        if night.mist > 0 { band(pipelines.mist, max(horizon - 0.25, 0), min(horizon + 0.65, 1)) }
        let trees = self.night.trees
        if !trees.isEmpty {
            encoder.setVertexBytes(of: trees, index: 4)
            encoder.setFragmentTexture(firSurface, index: 0)
            encoder.setFragmentTexture(firMask, index: 1)
            encoder.setRenderPipelineState(pipelines.fir)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: trees.count)
        }
        band(pipelines.bank, 0, 0.16)
    }
}
