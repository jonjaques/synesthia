import Foundation
import Metal
import simd

/// Jellyfish in the deep: glass bells that take their strokes on the beat, with frilled arms and long tentacles that
/// follow late, and far above them the light of the surface.
///
/// Each of them glows with a part of the spectrum of its own. The comment at the top of Medusa.metal walks through the
/// passes, and `MedusaSmack` knows where they are and when they stroke.
final class MedusaVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. `MedusaSmack` reads all of them.
    enum Opt {
        static let count = 0
        static let tentacles = 1
        static let light = 2
        static let depth = 3
    }

    nonisolated static let colors: [SIMD3<Float>] = [
        SIMD3(0.10, 0.62, 1.00), SIMD3(0.42, 0.26, 1.00), SIMD3(1.00, 0.10, 0.62), SIMD3(1.00, 0.42, 0.08),
    ]

    static let descriptor = VisualizerDescriptor(
        id: "medusa",
        name: "Medusa",
        tagline: "Glass jellyfish that swim to the beat, each with a sound of its own",
        palette: Palettes.own,
        ownColors: colors,
        energy: 0.1...0.7, isBright: false,
        options: [
            VisualizerOption(id: "count", name: "Count", range: 1...9, defaultValue: 6, slot: Opt.count),
            VisualizerOption(
                id: "tentacles", name: "Tentacles", range: 0.2...1.6, defaultValue: 1, slot: Opt.tentacles),
            VisualizerOption(id: "light", name: "Light", range: 0...2, defaultValue: 1, slot: Opt.light),
            VisualizerOption(id: "depth", name: "Depth", range: 0...2, defaultValue: 1, slot: Opt.depth),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    private nonisolated static let samples = 4
    /// What is smooth or out of focus is drawn at a quarter of the size.
    private nonisolated static let softScale = 4
    /// Frames that can be on their way to the display at once, and one more.
    private nonisolated static let turns = 4

    /// How finely something is cut into triangles.
    private nonisolated struct Grid {
        let columns: Int
        let rows: Int
        var count: Int { 6 * columns * rows }
        var indices: [UInt16] {
            (0..<rows).flatMap { row in
                (0..<columns).flatMap { column -> [UInt16] in
                    let a = UInt16(row * (columns + 1) + column)
                    let b = a + UInt16(columns + 1)
                    return [a, b, a + 1, a + 1, b, b + 1]
                }
            }
        }
    }

    // A lappet has 18 pieces, 8 or 2 and a half, and the last ones are too small for anybody to count.
    nonisolated private static let fineBell = Grid(columns: 288, rows: 40)
    nonisolated private static let plainBell = Grid(columns: 128, rows: 24)
    nonisolated private static let coarseBell = Grid(columns: 40, rows: 9)
    nonisolated private static let organ = Grid(columns: 16, rows: 96)
    nonisolated private static let plainOrgan = Grid(columns: 8, rows: 48)
    nonisolated private static let arm = Grid(columns: 14, rows: 300)
    nonisolated private static let plainArm = Grid(columns: 8, rows: 130)
    nonisolated private static let coarseArm = Grid(columns: 2, rows: 16)

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let skin, ripple: any MTLComputePipelineState
        fileprivate let deep, blur: any MTLRenderPipelineState
        fileprivate let soft, sharp: Parts
        fileprivate let finish: HDRFinish.Pipelines

        /// The same shaders for a pass with this many samples.
        fileprivate struct Parts {
            let copy, glass, muscle, organ, arm, thread, snow: any MTLRenderPipelineState
        }

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ name: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: name)
            }
            func pass(
                _ vertex: String, _ fragment: String, samples: Int = 1, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], samples: samples, blend: blend)
            }
            func parts(_ samples: Int) throws -> Parts {
                let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
                return Parts(
                    copy: try pass("fullscreenVertex", "medusaCopyFragment", samples: samples, over),
                    glass: try pass("medusaBellVertex", "medusaGlassFragment", samples: samples, over),
                    muscle: try pass("medusaBellVertex", "medusaMuscleFragment", samples: samples, over),
                    organ: try pass("medusaOrganVertex", "medusaOrganFragment", samples: samples, over),
                    arm: try pass("medusaArmVertex", "medusaArmFragment", samples: samples, over),
                    thread: try pass("medusaThreadVertex", "medusaThreadFragment", samples: samples, over),
                    snow: try pass("medusaSnowVertex", "medusaSnowFragment", samples: samples, .additive))
            }
            skin = try kernel("medusaSkinKernel")
            ripple = try kernel("medusaRippleKernel")
            deep = try pass("fullscreenVertex", "medusaDeepFragment")
            blur = try pass("fullscreenVertex", "medusaBlurFragment")
            soft = try parts(1)
            sharp = try parts(MedusaVisualizer.samples)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try MedusaVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let deep, near: [OffscreenTarget]
    private let color: OffscreenTarget
    private nonisolated(unsafe) let skin, ripples: any MTLTexture
    /// What each of the cast has done in the last seconds. A knot is written once and read until it is too old, and by
    /// the time its place is needed again no frame on its way can ask for it.
    private nonisolated(unsafe) let knots: any MTLBuffer
    /// What there is to draw, once for every frame that can be on its way.
    private nonisolated(unsafe) let bodies: any MTLBuffer
    private nonisolated(unsafe) let indices: [any MTLBuffer]
    private nonisolated static let grids = [
        fineBell, plainBell, coarseBell, organ, plainOrgan, arm, plainArm, coarseArm,
    ]
    private var smack = MedusaSmack()
    private var turn = 0

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func soft(_ label: String) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: HDRFinish.format, label: label, width: width / Self.softScale,
                height: height / Self.softScale)
        }
        deep = try (0..<2).map { try soft("Medusa deep \($0)") }
        near = try (0..<2).map { try soft("Medusa near \($0)") }
        color = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Medusa samples",
            width: width, height: height)
        func texture(
            _ width: Int, _ height: Int, _ format: MTLPixelFormat, _ label: String
        ) -> (any MTLTexture)? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: true)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            let texture = device.makeTexture(descriptor: descriptor)
            texture?.label = label
            return texture
        }
        let buffers = Self.grids.compactMap { grid in
            grid.indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
        }
        guard let skin = texture(1024, 1024, .rgba8Unorm, "Medusa skin"),
            let ripples = texture(256, 256, .rg16Float, "Medusa ripples"),
            let knots = device.makeBuffer(
                length: MedusaSmack.cast * MedusaSmack.room * MemoryLayout<MedusaSmack.Knot>.stride,
                options: .storageModeShared),
            let bodies = device.makeBuffer(length: Self.turns * Self.turnSize, options: .storageModeShared),
            buffers.count == Self.grids.count,
            let commands = device.makeCommandQueue()?.makeCommandBuffer(),
            let encoder = commands.makeComputeCommandEncoder()
        else { throw VisualizerError.allocationFailed("Medusa") }
        (self.skin, self.ripples, self.knots, self.bodies, indices) = (skin, ripples, knots, bodies, buffers)
        for (pipeline, texture) in [(pipelines.skin, skin), (pipelines.ripple, ripples)] {
            encoder.setTexture(texture, index: 0)
            encoder.dispatch(pipeline, width: texture.width, height: texture.height)
        }
        encoder.endEncoding()
        if let encoder = commands.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: skin)
            encoder.generateMipmaps(for: ripples)
            encoder.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else {
            throw VisualizerError.allocationFailed("the skin of Medusa's bells")
        }
    }

    private nonisolated static var nowSize: Int {
        256 * ((MedusaSmack.cast * MemoryLayout<MedusaSmack.Knot>.stride + 255) / 256)
    }
    private nonisolated static var turnSize: Int {
        256 * ((nowSize + MedusaSmack.mostBodies * MemoryLayout<MedusaSmack.Body>.stride + 255) / 256)
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let small = (width: width / Self.softScale, height: height / Self.softScale)
        let dyes = MedusaDyes(
            isOwn: Int(frame.uniforms.palette + 0.5) == Palettes.own, own: Self.colors,
            palette: frame.uniforms.paletteWave)
        let picture = smack.advance(frame.uniforms, frame.snapshot.bands, dyes)
        let deep = deep.compactMap { $0.sized(small.width, small.height) }
        let near = near.compactMap { $0.sized(small.width, small.height) }
        guard deep.count == 2, near.count == 2, let scene = finish.scene(for: frame.target),
            let color = color.sized(width, height)
        else { return }
        keep(picture)
        let (bloom, cast) = (picture.far.count, picture.far.count + picture.bloom.count)
        let commands = frame.commandBuffer

        func pass(
            _ to: MTLRenderPassDescriptor, _ label: String, _ encode: (any MTLRenderCommandEncoder) -> Void
        ) {
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: to) else { return }
            encoder.label = label
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            encoder.setVertexBytes(of: picture.frame, index: 3)
            encoder.setFragmentBytes(of: picture.frame, index: 3)
            encoder.setVertexBuffer(bodies, offset: turn * Self.turnSize + Self.nowSize, index: 4)
            encoder.setVertexBuffer(knots, offset: 0, index: 5)
            encoder.setVertexBuffer(bodies, offset: turn * Self.turnSize, index: 6)
            encoder.setVertexTexture(ripples, index: 0)
            encoder.setFragmentTexture(ripples, index: 0)
            encoder.setFragmentTexture(skin, index: 1)
            encode(encoder)
            encoder.endEncoding()
        }
        func soften(_ textures: [any MTLTexture], _ widths: [Float]) {
            for width in widths {
                for (from, step) in [(0, SIMD2<Float>(width, 0)), (1, SIMD2<Float>(0, width))] {
                    guard
                        let encoder = commands.makeRenderCommandEncoder(
                            descriptor: .offscreen([textures[1 - from]]))
                    else { return }
                    encoder.setFragmentBytes(of: step, index: 0)
                    encoder.setFragmentTexture(textures[from], index: 0)
                    encoder.drawFullscreen(pipelines.blur)
                    encoder.endEncoding()
                }
            }
        }

        pass(.offscreen([deep[0]]), "Medusa deep") { encoder in
            encoder.drawFullscreen(pipelines.deep)
            draw(encoder, pipelines.soft, 0, count: picture.far.count, .coarse)
        }
        soften(deep, [1])
        if !picture.near.isEmpty {
            pass(
                .offscreen([near[0]], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)),
                "Medusa near"
            ) {
                encoder in
                draw(encoder, pipelines.soft, cast + picture.cast.count, .plain)
            }
            soften(near, [1, 2, 3, 1.5])
        }

        let world = MTLRenderPassDescriptor()
        world.colorAttachments[0].texture = color
        world.colorAttachments[0].resolveTexture = scene
        // The first thing in it is laid over what is there.
        world.colorAttachments[0].loadAction = .clear
        world.colorAttachments[0].storeAction = .multisampleResolve
        pass(world, "Medusa") { encoder in
            encoder.setFragmentTexture(deep[0], index: 0)
            encoder.drawFullscreen(pipelines.sharp.copy)
            snow(encoder, 4, 15)
            draw(encoder, pipelines.sharp, bloom, count: picture.bloom.count, .coarse)
            for (index, body) in picture.cast.enumerated() {
                draw(
                    encoder, pipelines.sharp, cast + index, Self.large.contains(body.life.x) ? .fine : .plain)
            }
            snow(encoder, 0.5, 4.4)
            if !picture.near.isEmpty {
                encoder.setFragmentTexture(near[0], index: 0)
                encoder.drawFullscreen(pipelines.sharp.copy)
            }
        }
        finish.draw(
            frame, HDRFinish.Look(exposure: 1.0 * simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.30))
        turn = (turn + 1) % Self.turns
    }

    /// Puts down what the shaders look up.
    private func keep(_ picture: MedusaSmack.Picture) {
        smack.write(
            into: knots.contents().bindMemory(
                to: MedusaSmack.Knot.self, capacity: MedusaSmack.cast * MedusaSmack.room))
        let start = bodies.contents() + turn * Self.turnSize
        picture.knots.withUnsafeBytes { start.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let all = (picture.far + picture.bloom + picture.cast + picture.near).prefix(MedusaSmack.mostBodies)
        Array(all).withUnsafeBytes {
            if let from = $0.baseAddress {
                (start + Self.nowSize).copyMemory(from: from, byteCount: $0.count)
            }
        }
    }

    private func snow(_ encoder: any MTLRenderCommandEncoder, _ from: Float, _ to: Float) {
        encoder.setRenderPipelineState(pipelines.sharp.snow)
        encoder.setVertexBytes(of: SIMD2(from, to), index: 7)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1400)
    }

    /// How finely a jellyfish is made. By who it is and not by its size at the moment, or it would change to and fro
    /// while everybody looks at it.
    private enum Detail { case fine, plain, coarse }
    private static let large: ClosedRange<Float> = 0...2

    /// One jellyfish from the back to the front, or several that are too small for anybody to notice what of them is
    /// drawn first.
    private func draw(
        _ encoder: any MTLRenderCommandEncoder, _ parts: Pipelines.Parts, _ first: Int, count: Int = 1,
        _ detail: Detail
    ) {
        guard count > 0 else { return }
        func mesh(
            _ pipeline: any MTLRenderPipelineState, _ grid: Int, _ inside: Float, _ cull: MTLCullMode = .none,
            times: Int = 1
        ) {
            let size = Self.grids[grid]
            encoder.setRenderPipelineState(pipeline)
            encoder.setCullMode(cull)
            encoder.setVertexBytes(
                of: SIMD4(Float(size.columns), Float(size.rows), inside, Float(first)), index: 7)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: size.count, indexType: .uint16, indexBuffer: indices[grid],
                indexBufferOffset: 0, instanceCount: count * times)
        }
        func threads(_ isFront: Bool) {
            let (each, pieces) =
                switch detail {
                case .fine: (32, 110)
                case .plain: (32, 64)
                case .coarse: (8, 32)
                }
            encoder.setRenderPipelineState(parts.thread)
            encoder.setCullMode(.none)
            encoder.setVertexBytes(
                of: SIMD4(Float(each), Float(pieces), isFront ? 1 : 0, Float(first)), index: 7)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (pieces + 1),
                instanceCount: count * each)
        }
        let (bell, organ, arm) =
            switch detail {
            case .fine: (0, 3, 5)
            case .plain: (1, 4, 6)
            case .coarse: (2, 4, 7)
            }
        threads(false)
        mesh(parts.glass, bell, 0, .front)
        mesh(parts.muscle, bell, 1, .front)
        // Room for six loops, and as many are shown as this one has.
        if detail != .coarse { mesh(parts.organ, organ, 0, times: 6) }
        mesh(parts.arm, arm, 0, times: 8)
        mesh(parts.muscle, bell, 1, .back)
        mesh(parts.glass, bell, 0, .back)
        encoder.setCullMode(.none)
        threads(true)
    }
}
