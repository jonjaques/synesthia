import Foundation
import Metal
import Synchronization
import simd

/// Living threads, wet and lit from one side, in three colonies that keep out of each other's way.
/// Every beat sends a ring of light out from the heart of the picture, which pushes them along.
///
/// The thick threads feed on the bass, the finer ones on the middle and the hairs on treble. A Build draws
/// all of them together, a Drop throws them out to the edges, and then a new one grows in the empty
/// middle. The comment at the top of Mycelium.metal walks through the passes, and `MyceliumGrowth` says
/// how the threads steer.
final class MyceliumVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. `MyceliumGrowth` reads them, and the shader only Relief, which
    /// is `kMyceliumRelief` in Mycelium.metal.
    enum Opt {
        static let colonies = 0
        static let reach = 1
        static let wander = 2
        static let relief = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "mycelium",
        name: "Mycelium",
        tagline: "Living threads that branch, meet and feed on the music",
        palette: Palettes.own,
        ownColors: [SIMD3(1.00, 0.45, 0.12), SIMD3(0.05, 0.68, 0.90), SIMD3(0.66, 0.30, 1.00)],
        energy: 0.1...0.75, isBright: false,
        options: [
            .choice(
                id: "colonies", name: "Colonies", choices: ["One", "Two", "Three"], defaultIndex: 2,
                slot: Opt.colonies),
            VisualizerOption(
                id: "reach", name: "Reach", range: 0.5...2.0, defaultValue: 1.0, slot: Opt.reach),
            VisualizerOption(
                id: "wander", name: "Wander", range: 0.0...2.0, defaultValue: 0.5, slot: Opt.wander),
            VisualizerOption(
                id: "relief", name: "Relief", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.relief),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// How high the field is. Threads are as thick as a number of texels, so this is also what makes them
    /// thinner on a large canvas than on a small one, up to a point: on every display they look alike.
    nonisolated static let fieldHeights = 560...896
    /// What a field has that is twice as wide as high, at its full height. A wider one isn't as high, or it would
    /// cost more.
    nonisolated static let mostTexels = 1_640_000
    nonisolated static let tipsPerTexel = 0.30
    /// How large a `MyceliumTip` in Mycelium.metal is.
    nonisolated static let tipSize = 12
    /// The haze is drawn at a quarter of the field's size.
    private nonisolated static let hazeScale = 4
    /// The distances from the heart that the table of the rings has a column for.
    private nonisolated static let ringSteps = 1024
    /// How many steps the threads have grown before anybody sees them, and how many of those go to the
    /// GPU at a time, so that a visualizer on the canvas gets its turn in between.
    private nonisolated static let head = (steps: 120, atATime: 4)

    /// Whether it begins with another net each time. The canvas of the app turns this on. Tests and
    /// `make visualizers` compare pictures, so there it is always the same one.
    nonisolated static let dealsNets = Atomic(false)
    /// The ones it deals. How much a picture flashes depends on where the threads are, so these have been
    /// measured, one by one. There are as many as clearings, and each has other ones.
    nonisolated static let nets: Range<UInt32> = 0..<16

    /// The size of the field for a canvas.
    nonisolated static func field(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let aspect = Double(max(width, 1)) / Double(max(height, 1))
        let wanted = Double(min(max(height, fieldHeights.lowerBound), fieldHeights.upperBound))
        let high = min(wanted, (Double(mostTexels) / aspect).squareRoot())
        // In steps, so a window that is being resized doesn't need another field in every frame
        return (max(Int(high * aspect / 16) * 16, 16), max(Int(high / 8) * 8, 16))
    }

    nonisolated static func tips(for field: (width: Int, height: Int)) -> Int {
        Int(Double(field.width * field.height) * tipsPerTexel)
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let seed, wake, bare, stretch: any MTLComputePipelineState
        fileprivate let step, spread, body, rings: any MTLComputePipelineState
        fileprivate let haze, show: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ function: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: function)
            }
            func pass(_ fragment: String) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormat: HDRFinish.format)
            }
            seed = try kernel("myceliumSeed")
            wake = try kernel("myceliumWake")
            bare = try kernel("myceliumBare")
            stretch = try kernel("myceliumStretch")
            step = try kernel("myceliumStep")
            spread = try kernel("myceliumSpread")
            body = try kernel("myceliumBody")
            rings = try kernel("myceliumRings")
            haze = try pass("myceliumHazeFragment")
            show = try pass("myceliumShowFragment")
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            let isDealt = MyceliumVisualizer.dealsNets.load(ordering: .relaxed)
            return try prepare(
                net: isDealt ? .random(in: MyceliumVisualizer.nets) : 0, device: device, width: width,
                height: height)
        }

        func prepare(net: UInt32, device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try MyceliumVisualizer(self, net: net, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    /// Where all the tips are. As many as the largest field takes, because the canvas can grow.
    private nonisolated(unsafe) let tips: any MTLBuffer
    /// What they have left in a step, a number for each colony in a texel. Always empty between two steps.
    private nonisolated(unsafe) let marks: any MTLBuffer
    /// Read and written in turn. The first has the newest trail.
    private nonisolated(unsafe) var trails: [OffscreenTarget]
    /// The trail at half the size, for the tips to smell.
    private let scent: OffscreenTarget
    private let body, haze, rings: OffscreenTarget
    private var growth: MyceliumGrowth
    /// How many tips took part in the last frame. All others are wherever they stopped.
    private var tipsBefore: Int

    /// Off the main actor, and it waits for the GPU: a tenth of a second here, before the Lineup brings it
    /// on.
    private nonisolated init(
        _ pipelines: Pipelines, net: UInt32, device: any MTLDevice, width: Int, height: Int
    ) throws {
        self.pipelines = pipelines
        let growth = MyceliumGrowth(net: net)
        self.growth = growth
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        let field = Self.field(width, height)
        tipsBefore = Self.tips(for: field)
        func target(
            _ label: String, _ usage: MTLTextureUsage, _ width: Int, _ height: Int
        ) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: .rgba16Float, usage: usage, label: label, width: width, height: height
            )
        }
        let computed: MTLTextureUsage = [.shaderRead, .shaderWrite]
        trails = try (0..<2).map { try target("Trail \($0)", computed, field.width, field.height) }
        scent = try OffscreenTarget(
            device: device, format: .rg11b10Float, usage: computed, label: "Scent", width: field.width / 2,
            height: field.height / 2)
        body = try target("Threads", computed, field.width, field.height)
        rings = try target("Rings", computed, Self.ringSteps, 2)
        haze = try target(
            "Haze", [.renderTarget, .shaderRead], field.width / Self.hazeScale, field.height / Self.hazeScale)
        guard
            let tips = device.makeBuffer(
                length: Int(Double(Self.mostTexels) * Self.tipsPerTexel) * Self.tipSize,
                options: .storageModePrivate),
            let marks = device.makeBuffer(
                length: Self.mostTexels * 3 * MemoryLayout<UInt32>.stride, options: .storageModePrivate),
            let queue = device.makeCommandQueue(),
            let old = trails[0].texture, let new = trails[1].texture, let scent = scent.texture,
            let seen = body.texture
        else { throw VisualizerError.allocationFailed("Mycelium") }
        (self.tips, self.marks) = (tips, marks)

        // Somebody who picks it by hand sees its first second. So it grows for two seconds before that, and
        // what it has grown to is there from the first frame on.
        var work: [any MTLCommandBuffer] = []
        func hand(_ encode: (any MTLCommandBuffer) -> Void) throws {
            guard let commands = queue.makeCommandBuffer() else {
                throw VisualizerError.allocationFailed("Mycelium's first net")
            }
            encode(commands)
            commands.commit()
            work.append(commands)
        }
        try hand { commands in
            if let encoder = commands.makeBlitCommandEncoder() {
                encoder.fill(buffer: marks, range: 0..<marks.length, value: 0)
                encoder.endEncoding()
            }
            guard let encoder = commands.makeComputeCommandEncoder() else { return }
            encoder.setBuffer(tips, offset: 0, index: 0)
            encoder.setBytes(of: SIMD2(Float(field.width), Float(field.height)), index: 1)
            encoder.setBytes(of: net, index: 2)
            encoder.dispatch(pipelines.seed, width: tips.length / Self.tipSize)
            for texture in [old, scent, seen] {
                encoder.setTexture(texture, index: 0)
                encoder.dispatch(pipelines.bare, width: texture.width, height: texture.height)
            }
            encoder.endEncoding()
        }
        for step in stride(from: 0, to: Self.head.steps, by: Self.head.atATime) {
            try hand {
                grow($0, old, new, scent, growth.frame, from: UInt32(step), steps: Self.head.atATime)
            }
        }
        try hand { commands in
            guard let encoder = commands.makeComputeCommandEncoder() else { return }
            smooth(encoder, old, scent, into: seen, growth.frame)
            encoder.endEncoding()
        }
        work.last?.waitUntilCompleted()
        // Without this a GPU that has just given up would leave the tips wherever its memory says, for good.
        guard work.allSatisfy({ $0.status == .completed }) else {
            throw VisualizerError.allocationFailed("Mycelium's first net")
        }
    }

    func draw(_ frame: VisualizerFrame) {
        let life = growth.advance(frame.uniforms, now: frame.music.now)
        let commands = frame.commandBuffer
        let field = Self.field(frame.target.width, frame.target.height)
        guard let scene = finish.scene(for: frame.target),
            let old = fitted(trails[0], field, commands),
            let new = trails[1].sized(field.width, field.height),
            let scent = fitted(scent, (field.width / 2, field.height / 2), commands),
            let body = fitted(body, field, commands),
            let haze = haze.sized(field.width / Self.hazeScale, field.height / Self.hazeScale),
            let rings = rings.sized(Self.ringSteps, 2)
        else { return }

        wake(commands, field)
        grow(commands, old, new, scent, life, from: growth.tick, steps: growth.steps)
        if growth.steps % 2 == 1 { trails.swapAt(0, 1) }
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Mycelium threads and rings"
            smooth(encoder, growth.steps % 2 == 1 ? new : old, scent, into: body, life)
            encoder.setTexture(frame.music.past, index: 0)
            encoder.setTexture(rings, index: 1)
            encoder.dispatch(pipelines.rings, width: rings.width, height: rings.height)
            encoder.endEncoding()
        }
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([haze])) {
            encoder.label = "Mycelium haze"
            encoder.setFragmentTexture(body, index: 0)
            encoder.drawFullscreen(pipelines.haze)
            encoder.endEncoding()
        }
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Mycelium"
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentBytes(of: life, index: 3)
            encoder.setFragmentTextures([body, haze, rings], range: 0..<3)
            encoder.drawFullscreen(pipelines.show)
            encoder.endEncoding()
        }
        finish.draw(frame, HDRFinish.Look(exposure: frame.uniforms.intro))
    }

    /// A texture at the size of the field, with what was in it. The field gets another size when the canvas
    /// does, and starting over each time would show.
    private func fitted(
        _ target: OffscreenTarget, _ field: (width: Int, height: Int), _ commands: any MTLCommandBuffer
    ) -> (any MTLTexture)? {
        let before = target.texture
        guard let after = target.sized(field.width, field.height) else { return nil }
        if let before, before !== after, let encoder = commands.makeComputeCommandEncoder() {
            encoder.setTexture(before, index: 0)
            encoder.setTexture(after, index: 1)
            encoder.dispatch(pipelines.stretch, width: field.width, height: field.height)
            encoder.endEncoding()
        }
        return after
    }

    /// A larger field has more tips, and those that weren't there in the last frame need a place.
    private func wake(_ commands: any MTLCommandBuffer, _ field: (width: Int, height: Int)) {
        let count = Self.tips(for: field)
        if count > tipsBefore, let encoder = commands.makeComputeCommandEncoder() {
            encoder.setBuffer(tips, offset: 0, index: 0)
            encoder.setBytes(of: UInt32(tipsBefore), index: 1)
            encoder.setBytes(of: SIMD2(Float(field.width), Float(field.height)), index: 2)
            encoder.dispatch(pipelines.wake, width: count - tipsBefore)
            encoder.endEncoding()
        }
        tipsBefore = count
    }

    /// So many steps. `old` has the trail, and after an odd number of them `new` has.
    private nonisolated func grow(
        _ commands: any MTLCommandBuffer, _ old: any MTLTexture, _ new: any MTLTexture,
        _ scent: any MTLTexture, _ frame: MyceliumGrowth.Frame, from tick: UInt32, steps: Int
    ) {
        guard steps > 0, let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Mycelium grows"
        let count = Self.tips(for: (old.width, old.height))
        encoder.setBytes(of: frame, index: 1)
        encoder.setBytes(of: SIMD2(Float(old.width), Float(old.height)), index: 4)
        encoder.setTexture(scent, index: 2)
        for step in 0..<steps {
            encoder.setTextures(step % 2 == 0 ? [old, new] : [new, old], range: 0..<2)
            encoder.setBuffer(tips, offset: 0, index: 0)
            encoder.setBytes(of: tick &+ UInt32(step), index: 2)
            encoder.setBuffer(marks, offset: 0, index: 3)
            encoder.dispatch(pipelines.step, width: count)
            encoder.setBuffer(marks, offset: 0, index: 0)
            encoder.dispatch(pipelines.spread, width: old.width, height: old.height)
        }
        encoder.endEncoding()
    }

    private nonisolated func smooth(
        _ encoder: any MTLComputeCommandEncoder, _ trail: any MTLTexture, _ scent: any MTLTexture,
        into body: any MTLTexture, _ frame: MyceliumGrowth.Frame
    ) {
        encoder.setBytes(of: frame, index: 0)
        encoder.setTextures([trail, body, scent], range: 0..<3)
        encoder.dispatch(pipelines.body, width: body.width, height: body.height)
    }
}
