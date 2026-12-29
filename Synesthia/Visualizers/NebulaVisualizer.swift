import Foundation
import Metal
import Synchronization
import simd

/// Deep space as the great telescopes see it: a cloud of gas and dust with a few young stars in it, whose
/// light eats into it.
///
/// `StarNursery` says where everything is. Here is how it gets into the picture:
///
/// 1. Two parts of the cloud are volumes, made by two kernels: what is where, and how much of the star's
///    light gets there. One of them is on the canvas, and the other is what comes next. That one is made
///    a few slices at a time.
/// 2. `nebulaGas` adds up the light of the gas on a coarse grid that is shaped like the view, anew in every frame.
/// 3. `nebulaMarch` looks for the dust, for one pixel out of four at `lines` or fewer, and `nebulaResolve` puts that
///    together with what the last frames have seen.
/// 4. `nebulaColor` colors the dust and puts it into the gas. The light of the beats and the bands is only in there
///    and in the gas, so none of it waits for the frames before it.
/// 5. `nebulaShow` makes it as large as the canvas, the stars come on top, and then `HDRFinish`.
final class NebulaVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. Nebula.metal reads all but Swirl, which `StarNursery` has.
    /// `draw` makes two more numbers of Density.
    enum Opt {
        static let density = 0
        static let glow = 1
        static let swirl = 2
        static let stars = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "nebula",
        name: "Nebula",
        tagline: "A cloud of gas in deep space, lit from inside by young stars",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.84, 0.62), SIMD3(1.00, 0.50, 0.17), SIMD3(0.62, 0.16, 0.12),
            SIMD3(0.05, 0.38, 0.50),
        ],
        energy: 0.1...0.8, isBright: false,
        options: [
            VisualizerOption(
                id: "density", name: "Density", range: 0.1...1.0, defaultValue: 0.7, slot: Opt.density),
            VisualizerOption(id: "glow", name: "Glow", range: 0.4...2.5, defaultValue: 1.0, slot: Opt.glow),
            VisualizerOption(
                id: "swirl", name: "Swirl", range: 0.0...2.5, defaultValue: 1.0, slot: Opt.swirl),
            VisualizerOption(
                id: "stars", name: "Stars", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stars),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// What a part of the cloud is made of.
    nonisolated static let world = (width: 384, height: 224, depth: 96)
    /// How many of its slices are made in a frame: first all of its dust, then all of its light. `world.depth` has to
    /// be a multiple of it.
    nonisolated static let slices = 2
    nonisolated static let tileSize = 128
    /// The lines that the dust is looked at in.
    nonisolated static let lines = 900
    /// The grid that the gas is added up on.
    nonisolated static let grid = (width: 288, height: 180, depth: 40)
    /// The stars of the sky around it. Mirrored by `kNebulaField`.
    static let field = 7000
    /// How many of those are close to the brightest star of a part. Mirrored by `kNebulaYoung`.
    static let young = 40

    /// Which part of the cloud it begins with where it isn't dealt one (`Dealing`).
    nonisolated static let firstPart = Atomic(0)

    /// Mirrored by `NebulaPart`.
    nonisolated struct Part: Equatable {
        var star = SIMD4<Float>(0, 0, 0, 0)
        var wide: Float = 0
        var site: Float = 0
        var padding = SIMD2<Float>(0, 0)
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let noise, shape, light, gas: any MTLComputePipelineState
        fileprivate let march, resolve, color, show, star: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ name: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: name)
            }
            func pass(_ fragment: String, _ formats: [MTLPixelFormat]) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormats: formats)
            }
            noise = try kernel("nebulaNoise")
            shape = try kernel("nebulaShape")
            light = try kernel("nebulaLight")
            gas = try kernel("nebulaGas")
            march = try pass("nebulaMarch", [.rgba16Float])
            resolve = try pass("nebulaResolve", [.rgba16Float])
            color = try pass("nebulaColor", [HDRFinish.format])
            show = try pass("nebulaShow", [HDRFinish.format])
            star = try makeRenderPipeline(
                device: device, library: library, vertex: "nebulaStarVertex", fragment: "nebulaStarFragment",
                pixelFormat: HDRFinish.format, blend: .additive)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            let isDealt = Dealing.isOn.load(ordering: .relaxed)
            return try prepare(
                part: isDealt
                    ? .random(in: StarNursery.sites.indices)
                    : NebulaVisualizer.firstPart.load(ordering: .relaxed),
                device: device, width: width, height: height)
        }

        func prepare(part: Int, device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try NebulaVisualizer(self, part: part, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private nonisolated(unsafe) let tile, grain, solid, gas: any MTLTexture
    /// The one on the canvas and the one that comes next, in turn. `shown` says which is which.
    private nonisolated(unsafe) let clouds: [any MTLTexture]
    private var shown = 0
    private let fresh, colored: OffscreenTarget
    /// The newest first.
    private var seen: [OffscreenTarget]
    private var nursery: StarNursery
    /// What is being made, and how many slices of its dust and of its light there are already.
    private var making: (part: Part, slices: Int)?
    private var made: [Part]

    private nonisolated init(
        _ pipelines: Pipelines, part first: Int, device: any MTLDevice, width: Int, height: Int
    ) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func volume(
            _ label: String, _ format: MTLPixelFormat, _ size: (width: Int, height: Int, depth: Int),
            levels: Int = 1
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = .type3D
            descriptor.pixelFormat = format
            (descriptor.width, descriptor.height, descriptor.depth) = (size.width, size.height, size.depth)
            descriptor.mipmapLevelCount = levels
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed(label)
            }
            texture.label = label
            return texture
        }
        let side = Self.tileSize
        let tile = try volume("Nebula noise", .rgba8Unorm, (side, side, side))
        // The lumps alone once more: the march looks at them all over the place, and four times as much
        // is too much for the GPU's caches. Smaller copies are for where it is finer than a pixel.
        let grain = try volume("Nebula grain", .r8Unorm, (side, side, side), levels: 6)
        let solid = try volume("Nebula dust", .r8Unorm, Self.world)
        let clouds = try (0..<2).map { try volume("Nebula cloud \($0)", .rgba8Unorm, Self.world) }
        (self.tile, self.grain, self.solid, self.clouds) = (tile, grain, solid, clouds)
        gas = try volume("Nebula gas", .rgba16Float, Self.grid)

        let size = Self.dustSize(width, height)
        func target(_ label: String, _ width: Int, _ height: Int) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: .rgba16Float, label: "Nebula \(label)", width: width, height: height)
        }
        fresh = try target("fresh", size.width / 2, size.height / 2)
        colored = try target("in color", size.width, size.height)
        seen = try (0..<2).map { try target("seen \($0)", size.width, size.height) }

        var nursery = StarNursery(first: first)
        nursery.wide.here = StarNursery.width(aspect: Float(width) / Float(max(height, 1)))
        self.nursery = nursery
        let part = Self.part(nursery.here, nursery.wide.here)
        made = [part, Part()]

        // In pieces, because somebody else is drawing meanwhile.
        let failure = VisualizerError.allocationFailed("Nebula's first cloud")
        guard let queue = device.makeCommandQueue() else { throw failure }
        var work: [any MTLCommandBuffer] = []
        func hand(_ encode: (any MTLCommandBuffer) -> Void) throws {
            guard let commands = queue.makeCommandBuffer() else { throw failure }
            encode(commands)
            commands.commit()
            work.append(commands)
        }
        for first in stride(from: 0, to: side, by: side / 4) {
            try hand { commands in
                guard let encoder = commands.makeComputeCommandEncoder() else { return }
                encoder.setTexture(tile, index: 0)
                encoder.setTexture(grain, index: 1)
                encoder.setBytes(of: UInt32(first), index: 0)
                encoder.setComputePipelineState(pipelines.noise)
                encoder.dispatchThreads(
                    MTLSize(width: side, height: side, depth: side / 4),
                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
                encoder.endEncoding()
            }
        }
        try hand { commands in
            guard let encoder = commands.makeBlitCommandEncoder() else { return }
            encoder.generateMipmaps(for: grain)
            encoder.endEncoding()
        }
        let atOnce = Self.world.depth / 4
        for first in stride(from: 0, to: 2 * Self.world.depth, by: atOnce) {
            try hand {
                Self.make(
                    part, $0, pipelines, solid: solid, cloud: clouds[0], tile: tile, from: first,
                    slices: atOnce)
            }
        }
        work.last?.waitUntilCompleted()
        guard work.allSatisfy({ $0.status == .completed }) else { throw failure }
    }

    nonisolated static func part(_ site: Int, _ wide: Float) -> Part {
        Part(star: StarNursery.sites[site][0], wide: wide, site: Float(site))
    }

    /// The size at which the dust is looked at in a canvas of this one. Even, because it is done in four turns.
    nonisolated static func dustSize(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let scale = min(Double(lines) / Double(max(height, 1)), 1)
        func even(_ length: Int) -> Int { max(Int((Double(length) * scale / 2).rounded()) * 2, 2) }
        return (even(width), even(height))
    }

    /// Makes some slices of a part: first of its dust, and when that is all there, of its gas and its light.
    private nonisolated static func make(
        _ part: Part, _ commands: any MTLCommandBuffer, _ pipelines: Pipelines, solid: any MTLTexture,
        cloud: any MTLTexture, tile: any MTLTexture, from first: Int, slices: Int
    ) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Nebula, another part"
        let isShape = first < world.depth
        encoder.setBytes(of: part, index: 0)
        encoder.setBytes(of: UInt32(first % world.depth), index: 1)
        encoder.setTexture(isShape ? solid : cloud, index: 0)
        encoder.setTexture(isShape ? tile : solid, index: 1)
        encoder.setTexture(tile, index: 2)
        encoder.setComputePipelineState(isShape ? pipelines.shape : pipelines.light)
        encoder.dispatchThreads(
            MTLSize(width: world.width, height: world.height, depth: slices),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
        encoder.endEncoding()
    }

    /// Goes on with whatever has to be made: the part that comes next, or the one on the canvas once
    /// more, when the window has got another shape and that one is too narrow for it.
    private func goOn(_ commands: any MTLCommandBuffer, aspect: Float) {
        guard !nursery.isCrossing else { return }
        let other = 1 - shown
        let wide = StarNursery.width(aspect: aspect, made: made[shown].wide)
        let isAgain = wide != made[shown].wide
        let part = Self.part(isAgain ? nursery.here : nursery.next, wide)
        if made[other] == part {
            if isAgain {
                (shown, nursery.wide.here) = (other, wide)
            } else {
                (nursery.hasNext, nursery.wide.next) = (true, wide)
            }
            return
        }
        nursery.hasNext = false
        if making?.part != part {
            // What has been in there is written over from now on, also if the window goes back to its old shape.
            (making, made[other]) = ((part, 0), Part())
        }
        guard let done = making?.slices else { return }
        Self.make(
            part, commands, pipelines, solid: solid, cloud: clouds[other], tile: tile, from: done,
            slices: Self.slices)
        making?.slices += Self.slices
        if done + Self.slices >= 2 * Self.world.depth { (made[other], making) = (part, nil) }
    }

    func draw(_ frame: VisualizerFrame) {
        let u = frame.uniforms
        let commands = frame.commandBuffer
        goOn(commands, aspect: u.resolution.x / max(u.resolution.y, 1))
        let wasCrossing = nursery.isCrossing
        let life = nursery.advance(u, bands: frame.snapshot.bands)
        let stars = nursery.stars
        let (now, next) = (clouds[shown], clouds[1 - shown])
        if wasCrossing, !nursery.isCrossing { shown = 1 - shown }

        let size = Self.dustSize(frame.target.width, frame.target.height)
        guard let scene = finish.scene(for: frame.target),
            let fresh = fresh.sized(size.width / 2, size.height / 2),
            let seenNow = seen[1].sized(size.width, size.height),
            let colored = colored.sized(size.width, size.height),
            let past = seen[0].texture
        else { return }
        let sizes = SIMD4(
            Float(size.width), Float(size.height), (u.p0 - 0.7) * 0.14, 0.44 + 0.80 * u.p0)

        guard let add = commands.makeComputeCommandEncoder() else { return }
        add.label = "Nebula gas"
        add.setBytes(of: u, index: 0)
        add.setBytes(of: life, index: 3)
        add.setBytes(of: stars, index: 4)
        add.setBytes(of: sizes, index: 5)
        for (index, texture) in [gas, next, now, grain].enumerated() { add.setTexture(texture, index: index) }
        add.setComputePipelineState(pipelines.gas)
        add.dispatchThreads(
            MTLSize(width: Self.grid.width, height: Self.grid.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 1))
        add.endEncoding()

        guard let march = commands.makeRenderCommandEncoder(descriptor: .offscreen([fresh])) else { return }
        march.label = "Nebula dust"
        march.setFragmentBytes(of: life, index: 0)
        march.setFragmentBytes(of: stars, index: 1)
        march.setFragmentBytes(of: sizes, index: 2)
        march.setFragmentTextures([next, now, grain], range: 0..<3)
        march.drawFullscreen(pipelines.march)
        march.endEncoding()

        guard let resolve = commands.makeRenderCommandEncoder(descriptor: .offscreen([seenNow])) else {
            return
        }
        resolve.label = "Nebula, with the last frames"
        resolve.setFragmentBytes(of: life, index: 0)
        resolve.setFragmentBytes(of: stars, index: 1)
        resolve.setFragmentBytes(of: sizes, index: 2)
        resolve.setFragmentTextures([fresh, past, grain], range: 0..<3)
        resolve.drawFullscreen(pipelines.resolve)
        resolve.endEncoding()
        seen.swapAt(0, 1)

        guard let color = commands.makeRenderCommandEncoder(descriptor: .offscreen([colored])) else { return }
        color.label = "Nebula in color"
        color.setFragmentInputs(u, frame.snapshot)
        color.setFragmentBytes(of: life, index: 3)
        color.setFragmentBytes(of: stars, index: 4)
        color.setFragmentTextures([seenNow, gas, grain, tile], range: 0..<4)
        color.drawFullscreen(pipelines.color)
        color.endEncoding()

        guard let show = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) else { return }
        show.label = "Nebula and its stars"
        show.setFragmentTexture(colored, index: 0)
        show.drawFullscreen(pipelines.show)
        show.setVertexInputs(u, frame.snapshot)
        show.setVertexBytes(of: life, index: 3)
        show.setVertexBytes(of: stars, index: 4)
        show.setVertexTexture(seenNow, index: 0)
        show.setRenderPipelineState(pipelines.star)
        show.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Self.field + stars.count)
        show.endEncoding()
        finish.draw(frame, HDRFinish.Look(bloom: 0.2))
    }
}
