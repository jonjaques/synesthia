import Metal

/// The hot gas in the fireplace of Holidays, on the GPU: how fast it goes, how hot it is, what of it is left to burn,
/// the sparks that go up in it, and how much light it throws into the room. Holidays.metal has what happens to it.
///
/// It always has the same size, whatever that of the canvas is, so the fire costs the same everywhere and doesn't
/// change when somebody drags the window.
final class HearthGas {
    /// Cells for the speed of the gas. For how hot it is there are twice as many each way.
    nonisolated static let cells = (x: 80, y: 72, z: 36)
    /// The picture of the flames, in pixels, and what of the front of the fireplace it shows.
    nonisolated static let picture = (width: 720, height: 500)
    nonisolated static let view = HearthRoom.View(corner: SIMD2(-0.576, 0.05), size: SIMD2(1.152, 0.80))
    /// Rounds for the pressure, each of which goes over all cells. It begins with the pressure of the step before, so a
    /// few are enough.
    private nonisolated static let rounds = 9

    nonisolated struct Pipelines: Sendable {
        fileprivate let curl, swirl, push, piles, pressure, settle, burn, sparks, blocks, wood, bed,
            flames, even, columns, lamps: any MTLComputePipelineState

        init(device: any MTLDevice, library: any MTLLibrary) throws {
            func pipeline(_ function: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: function)
            }
            curl = try pipeline("holidaysCurl")
            swirl = try pipeline("holidaysSwirl")
            push = try pipeline("holidaysPush")
            piles = try pipeline("holidaysPiles")
            pressure = try pipeline("holidaysPressure")
            settle = try pipeline("holidaysSettle")
            burn = try pipeline("holidaysBurn")
            sparks = try pipeline("holidaysSparks")
            blocks = try pipeline("holidaysBlocks")
            wood = try pipeline("holidaysWood")
            bed = try pipeline("holidaysBed")
            flames = try pipeline("holidaysFlames")
            even = try pipeline("holidaysEven")
            columns = try pipeline("holidaysColumns")
            lamps = try pipeline("holidaysLamps")
        }
    }

    private let pipelines: Pipelines
    // Unsafe only to the compiler, which doesn't take Metal's types for `Sendable`: `init` runs off the main actor.
    /// The one that is true, and the one that the next step writes.
    private nonisolated(unsafe) var speed: [any MTLTexture]
    private nonisolated(unsafe) var heat: [any MTLTexture]
    private nonisolated(unsafe) let curl, force: any MTLTexture
    private nonisolated(unsafe) let piles: any MTLBuffer
    private nonisolated(unsafe) let pressure: any MTLBuffer
    private nonisolated(unsafe) let columns: any MTLTexture
    /// Which blocks of 8 × 8 × 8 cells have anything to see in them.
    private nonisolated(unsafe) let blocks: any MTLTexture
    nonisolated(unsafe) let sparks: any MTLBuffer
    /// How bright the left, the middle and the right of the fire are.
    nonisolated(unsafe) let lamps: any MTLBuffer
    /// All flames, smaller and smaller for what mirrors them, and those in front of the logs.
    nonisolated(unsafe) let flames, front: any MTLTexture
    /// How much brighter or darker the flames have to be around a place, so that it doesn't flash there.
    nonisolated(unsafe) let even: any MTLTexture
    /// How bright they were there a moment ago.
    private nonisolated(unsafe) let kept: any MTLBuffer
    /// How deep behind the front of the fireplace a ray meets the first log, and the first coal.
    nonisolated(unsafe) let wood, bed: any MTLTexture
    /// The cells of `even`. Mirrored by `kFlameCells` in Holidays.metal.
    private nonisolated static let flameCells = (width: 45, height: 32)
    /// Whether the first frame is still to come.
    private var isNew = true
    /// How the logs lay in the last picture of the flames, and whether that has been shown twice.
    private var logs = [8 of SIMD4<Float>](repeating: SIMD4(repeating: 0))
    private var isOld = false
    /// Over how long the brightness of a place is averaged, in seconds.
    private static let exposure: Float = 0.070

    /// With a fire that has burned for a while.
    nonisolated init(_ pipelines: Pipelines, device: any MTLDevice) throws {
        self.pipelines = pipelines
        let cells = Self.cells
        func texture(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ depth: Int = 1,
            isMipmapped: Bool = false
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: isMipmapped)
            if depth > 1 { (descriptor.textureType, descriptor.depth) = (.type3D, depth) }
            (descriptor.usage, descriptor.storageMode) = ([.shaderRead, .shaderWrite], .private)
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed("Hearth, \(label)")
            }
            texture.label = "Hearth, \(label)"
            return texture
        }
        func buffer(_ label: String, _ length: Int) throws -> any MTLBuffer {
            guard let buffer = device.makeBuffer(length: length, options: .storageModePrivate) else {
                throw VisualizerError.allocationFailed("Hearth, \(label)")
            }
            buffer.label = "Hearth, \(label)"
            return buffer
        }
        speed = try (0..<2).map { try texture("speed \($0)", .rgba16Float, cells.x, cells.y, cells.z) }
        heat = try (0..<2).map {
            try texture("heat \($0)", .rg16Float, 2 * cells.x, 2 * cells.y, 2 * cells.z)
        }
        curl = try texture("curl", .rgba16Float, cells.x, cells.y, cells.z)
        force = try texture("force", .rgba16Float, cells.x, cells.y, cells.z)
        let length = cells.x * cells.y * cells.z * MemoryLayout<Float>.stride
        piles = try buffer("piles", length)
        pressure = try buffer("pressure", length)
        columns = try texture("columns", .r32Float, cells.x / 2, cells.y / 2)
        blocks = try texture("blocks", .r8Unorm, cells.x / 4, cells.y / 4, cells.z / 4)
        sparks = try buffer("sparks", HearthFire.sparkCount * 2 * MemoryLayout<SIMD4<Float>>.stride)
        lamps = try buffer("lamps", MemoryLayout<SIMD4<Float>>.stride)
        let (width, height) = Self.picture
        flames = try texture("flames", .rgba16Float, width, height, isMipmapped: true)
        front = try texture("flames in front", .rgba16Float, width, height)
        wood = try texture("wood", .r32Float, width, height)
        bed = try texture("bed", .r16Float, width, height)
        even = try texture("even", .r16Float, Self.flameCells.width, Self.flameCells.height)
        kept = try buffer(
            "kept", Self.flameCells.width * Self.flameCells.height * MemoryLayout<Float>.stride)

        guard let queue = device.makeCommandQueue(), let commands = queue.makeCommandBuffer(),
            let blit = commands.makeBlitCommandEncoder()
        else { throw VisualizerError.allocationFailed("A queue for the hearth") }
        // Still, cold air. A new texture has anything in it.
        for buffer in [piles, pressure, sparks, lamps] {
            blit.fill(buffer: buffer, range: 0..<buffer.length, value: 0)
        }
        for texture in speed + heat {
            let row = texture.width * (texture.pixelFormat == .rgba16Float ? 8 : 4)
            for slice in 0..<texture.depth {
                blit.copy(
                    from: pressure, sourceOffset: 0, sourceBytesPerRow: row,
                    sourceBytesPerImage: row * texture.height,
                    sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: texture,
                    destinationSlice: 0, destinationLevel: 0,
                    destinationOrigin: MTLOrigin(x: 0, y: 0, z: slice))
            }
        }
        blit.endEncoding()
        guard let encoder = commands.makeComputeCommandEncoder() else {
            throw VisualizerError.allocationFailed("The bed of the hearth")
        }
        encoder.setBytes(of: Self.view, index: 0)
        encoder.setTexture(bed, index: 0)
        encoder.dispatch(pipelines.bed, width: width, height: height)
        encoder.endEncoding()
        commands.commit()
        // In small pieces, because another visualizer is on the canvas. Their numbers are where the tongues of a fire
        // are, and with the first ones it would begin by burning the same way twice.
        var last = commands
        for part in 0..<20 where last.status != .error {
            guard let commands = queue.makeCommandBuffer() else {
                throw VisualizerError.allocationFailed("Hearth, a command buffer")
            }
            go(HearthFire.warm(from: 500_000 + 10 * part, count: 10), commands)
            light(-1, commands)
            commands.commit()
            commands.waitUntilCompleted()
            last = commands
        }
        // Without this a GPU that has just given up would leave whatever its memory says as gas.
        guard commands.status == .completed, last.status == .completed else {
            throw VisualizerError.allocationFailed("Hearth, the first fire")
        }
    }

    /// Lets it burn for these steps.
    nonisolated func go(_ steps: [HearthFire.Step], _ commands: any MTLCommandBuffer) {
        guard !steps.isEmpty, let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Hearth, gas"
        let cells = Self.cells
        func dispatch(_ pipeline: any MTLComputePipelineState, _ scale: Int = 1, isHalf: Bool = false) {
            encoder.setComputePipelineState(pipeline)
            encoder.dispatchThreads(
                MTLSize(
                    width: cells.x * scale / (isHalf ? 2 : 1), height: cells.y * scale, depth: cells.z * scale
                ),
                threadsPerThreadgroup: MTLSize(
                    width: 8, height: pipeline.maxTotalThreadsPerThreadgroup >= 256 ? 8 : 4, depth: 4))
        }
        for step in steps {
            encoder.setBytes(of: step, index: 0)
            encoder.setBuffer(piles, offset: 0, index: 1)
            encoder.setBuffer(pressure, offset: 0, index: 2)
            encoder.setTextures([speed[0], curl], range: 0..<2)
            dispatch(pipelines.curl)
            encoder.setTextures([curl, heat[0], force], range: 0..<3)
            dispatch(pipelines.swirl)
            encoder.setTextures([speed[0], force, speed[1]], range: 0..<3)
            dispatch(pipelines.push)
            encoder.setTextures([speed[1], heat[0]], range: 0..<2)
            dispatch(pipelines.piles)
            for round in 0..<(2 * Self.rounds) {
                encoder.setBytes(of: UInt32(round & 1), index: 0)
                dispatch(pipelines.pressure, isHalf: true)
            }
            encoder.setTextures([speed[1], speed[0]], range: 0..<2)
            dispatch(pipelines.settle)
            encoder.setBytes(of: step, index: 0)
            encoder.setTextures([speed[0], heat[0], heat[1]], range: 0..<3)
            dispatch(pipelines.burn, 2)
            heat.swapAt(0, 1)
            encoder.setBuffer(sparks, offset: 0, index: 1)
            encoder.setTexture(speed[0], index: 0)
            encoder.dispatch(pipelines.sparks, width: HearthFire.sparkCount)
        }
        encoder.endEncoding()
    }

    /// Measures how bright it is. A `dt` below zero takes that as it is, and doesn't go there slowly.
    nonisolated func light(_ dt: Float, _ commands: any MTLCommandBuffer) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Hearth, light"
        encoder.setTextures([heat[0], columns], range: 0..<2)
        encoder.dispatch(pipelines.columns, width: columns.width, height: columns.height)
        encoder.setTexture(columns, index: 0)
        encoder.setBytes(of: dt, index: 0)
        encoder.setBuffer(lamps, offset: 0, index: 1)
        encoder.dispatch(pipelines.lamps, width: 1)
        encoder.endEncoding()
    }

    /// Draws the flames as the camera sees them. At 120 frames a second there is something new to see in every other one,
    /// so at most every other one gets by with the last picture.
    func look(
        _ frame: HolidaysVisualizer.Frame, _ uniforms: VizUniforms, hasBurned: Bool,
        _ commands: any MTLCommandBuffer
    ) {
        let isSame = (0..<8).allSatisfy { frame.logs[$0] == logs[$0] }
        isOld = !isNew && !hasBurned && !isOld && isSame
        if !isOld { flames(frame, uniforms, haveMoved: !isSame, commands) }
        logs = frame.logs
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Hearth, exposure"
        encoder.setBytes(of: isNew ? 1 : 1 - exp(-uniforms.dt / Self.exposure), index: 0)
        isNew = false
        encoder.setBuffer(kept, offset: 0, index: 1)
        encoder.setTextures([flames, even], range: 0..<2)
        encoder.dispatch(pipelines.even, width: even.width, height: even.height)
        encoder.endEncoding()
    }

    private func flames(
        _ frame: HolidaysVisualizer.Frame, _ uniforms: VizUniforms, haveMoved: Bool,
        _ commands: any MTLCommandBuffer
    ) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Hearth, flames"
        encoder.setTextures([heat[0], blocks], range: 0..<2)
        encoder.setComputePipelineState(pipelines.blocks)
        encoder.dispatchThreads(
            MTLSize(width: blocks.width, height: blocks.height, depth: blocks.depth),
            threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 3))
        encoder.setBytes(of: frame, index: 0)
        if haveMoved {
            encoder.setTexture(wood, index: 0)
            encoder.dispatch(pipelines.wood, width: wood.width, height: wood.height)
        }
        encoder.setBytes(of: uniforms, index: 1)
        encoder.setTextures([heat[0], flames, front, wood, blocks], range: 0..<5)
        encoder.dispatch(pipelines.flames, width: flames.width, height: flames.height)
        encoder.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: flames)
        blit.endEncoding()
    }
}
