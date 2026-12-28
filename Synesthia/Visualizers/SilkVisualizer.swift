import Foundation
import Metal
import simd

/// A folded cloth made of light, in front of the dark, that turns slowly and becomes another one every four
/// bars.
///
/// Beats run along its threads and pull it out of shape. The bass goes through it as a swell, the middle
/// lights it in bundles, and the treble shoots along single threads. Before a Drop it is wrung into a rope,
/// and the Drop lets go. The comment at the top of Silk.metal walks through the passes, and `SilkCloth` knows
/// how it is folded.
final class SilkVisualizer: Visualizer {
    /// Slots for this visualizer's options. The shaders read the first two. `SilkCloth` gets the last two, and
    /// not as slots.
    enum Opt {
        static let threads = 0
        static let afterglow = 1
        static let spin = 2
    }

    static let descriptor = VisualizerDescriptor(
        id: "silk",
        name: "Silk",
        tagline: "A cloth woven out of light, folded and unfolded by the music",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.02, 0.22, 1.00), SIMD3(0.30, 0.05, 0.95), SIMD3(1.00, 0.07, 0.50),
            SIMD3(1.00, 0.24, 0.08), SIMD3(1.00, 0.50, 0.10),
        ],
        energy: 0.1...0.8, isBright: false,
        options: [
            VisualizerOption(
                id: "threads", name: "Threads", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.threads),
            VisualizerOption(
                id: "afterglow", name: "Afterglow", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.afterglow),
            VisualizerOption(id: "spin", name: "Spin", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.spin),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// The cloth in the distance is drawn at an eighth of the size and blurred at a sixteenth, and the trail
    /// has a quarter.
    private nonisolated static let farScale = 8
    private nonisolated static let hazeScale = 16
    private nonisolated static let trailScale = 4
    /// Squares on each side of a patch.
    private nonisolated static let quads = 64
    /// Patches on each side of the cloth.
    private nonisolated static let patches = 8
    private nonisolated static let farPatches = 2

    /// Mirrored by `SilkMesh` in Silk.metal.
    private struct Mesh {
        var quads = UInt32(SilkVisualizer.quads)
        var patches: UInt32
        /// How far it is turned from the cloth in front.
        var turn: Float = 0
        /// How much of the Palette it goes through.
        var hues: Float = 0.88
        /// How much larger it is.
        var size = SIMD2<Float>(repeating: 1)
    }

    private enum Binding {
        static let frame = 3
        static let mesh = 4
        static let knots = 5
        // For the cloth
        static let dyes = 0
        static let threads = 1
        static let lights = 2
        // For `silkDye`, next to those two
        static let past = 1
        // For everything else
        static let scene = 0
        static let haze = 0
        static let trail = 1
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let weave: any MTLComputePipelineState
        fileprivate let dye: any MTLComputePipelineState
        fileprivate let haze: any MTLRenderPipelineState
        fileprivate let air: any MTLRenderPipelineState
        fileprivate let cloth: any MTLRenderPipelineState
        fileprivate let trail: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ fragment: String, vertex: String = "fullscreenVertex", _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], blend: blend)
            }
            weave = try makeComputePipeline(device: device, library: library, function: "silkWeave")
            dye = try makeComputePipeline(device: device, library: library, function: "silkDye")
            // Added up, but whatever lies in front takes away a little of what is behind it. That makes it
            // cloth.
            let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
            haze = try pipeline("silkHazeFragment")
            air = try pipeline("silkAirFragment")
            cloth = try pipeline("silkFragment", vertex: "silkVertex", over)
            trail = try pipeline("silkTrailFragment")
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try SilkVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let far: OffscreenTarget
    private let haze: OffscreenTarget
    /// The light that it leaves behind: the newest, and the one that the next frame draws. They can differ in
    /// size, since the canvas changes it all the time.
    private var trail: (last: OffscreenTarget, next: OffscreenTarget)
    private var hasTrail = false
    /// Unsafe only to the compiler: `init` runs off the main actor.
    private nonisolated(unsafe) let threads: any MTLTexture
    /// The Palette, and the light of the middle and the treble. See `silkDye` in Silk.metal.
    private nonisolated(unsafe) let dyes: any MTLTexture
    private nonisolated(unsafe) let lights: any MTLTexture
    private nonisolated(unsafe) let patch: any MTLBuffer
    /// The corners of the mesh, which only the GPU writes and reads.
    private nonisolated(unsafe) let knots: any MTLBuffer
    private nonisolated(unsafe) let farKnots: any MTLBuffer
    private var cloth = SilkCloth()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func target(_ label: String, _ scale: Int) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: HDRFinish.format, label: label,
                width: width / scale, height: height / scale)
        }
        far = try target("Silk far", Self.farScale)
        haze = try target("Silk haze", Self.hazeScale)
        trail = (try target("Silk trail", Self.trailScale), try target("Silk trail", Self.trailScale))
        threads = try Self.threads(device)
        dyes = try Self.table(device, "Silk dyes", height: 1)
        lights = try Self.table(device, "Silk lights", height: 64)
        patch = try Self.patch(device)
        // They are measured when somebody first asks for them, and that would be the first frame.
        _ = SilkCloth.figures
        knots = try Self.knots(device, Self.patches)
        farKnots = try Self.knots(device, Self.farPatches)
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let cloth = cloth.advance(
            frame.uniforms, threads: frame.uniforms[parameter: Opt.threads],
            afterglow: frame.uniforms[parameter: Opt.afterglow], spin: frame.uniforms[parameter: Opt.spin],
            now: frame.music.now)
        let light = 1.2 * self.cloth.exposure * simd_smoothstep(0, 1, frame.uniforms.intro)
        guard let scene = finish.scene(for: frame.target),
            let far = far.sized(width / Self.farScale, height / Self.farScale),
            let haze = haze.sized(width / Self.hazeScale, height / Self.hazeScale),
            let last = trail.last.texture,
            let next = trail.next.sized(width / Self.trailScale, height / Self.trailScale)
        else { return }
        if !hasTrail {
            let clear = MTLRenderPassDescriptor.offscreen([last], clear: MTLClearColor())
            frame.commandBuffer.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
            hasTrail = true
        }

        let near = Mesh(patches: UInt32(Self.patches))
        // As wide as the window, or there would be nothing at the sides of a very wide one.
        let aspect = Float(width) / Float(max(height, 1))
        let distant = Mesh(
            patches: UInt32(Self.farPatches), turn: 1.9, hues: 0.5,
            size: SIMD2(2.3 * max(1, aspect / 1.6), 2.3))
        if let encoder = frame.commandBuffer.makeComputeCommandEncoder(dispatchType: .concurrent) {
            encoder.label = "Silk folds"
            encoder.setBytes(of: frame.uniforms, index: 0)
            encoder.setBytes(of: cloth, index: Binding.frame)
            encoder.setTexture(frame.music.past, index: Binding.past)
            encoder.setTexture(dyes, index: Binding.dyes)
            encoder.setTexture(lights, index: Binding.lights)
            encoder.dispatch(pipelines.dye, width: lights.width, height: lights.height)
            for (mesh, buffer) in [(near, knots), (distant, farKnots)] {
                let side = Int(mesh.quads * mesh.patches) + 1
                encoder.setBytes(of: mesh, index: Binding.mesh)
                encoder.setBuffer(buffer, offset: 0, index: Binding.knots)
                encoder.dispatch(pipelines.weave, width: side, height: side)
            }
            encoder.endEncoding()
        }

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(
            descriptor: .offscreen([far], clear: MTLClearColor()))
        {
            encoder.label = "Silk far"
            encoder.setRenderPipelineState(pipelines.cloth)
            draw(cloth, distant, farKnots, frame, encoder)
            encoder.endEncoding()
        }
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([haze])) {
            encoder.label = "Silk haze"
            encoder.setFragmentTexture(far, index: Binding.scene)
            encoder.drawFullscreen(pipelines.haze)
            encoder.endEncoding()
        }

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Silk"
            encoder.setFragmentBytes(of: cloth, index: Binding.frame)
            encoder.setFragmentTexture(haze, index: Binding.haze)
            encoder.setFragmentTexture(last, index: Binding.trail)
            encoder.drawFullscreen(pipelines.air)
            encoder.setRenderPipelineState(pipelines.cloth)
            draw(cloth, near, knots, frame, encoder)
            encoder.endEncoding()
        }

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([next])) {
            encoder.label = "Silk trail"
            encoder.setFragmentBytes(of: frame.uniforms, index: 0)
            encoder.setFragmentTexture(scene, index: Binding.scene)
            encoder.setFragmentTexture(last, index: Binding.trail)
            encoder.drawFullscreen(pipelines.trail)
            encoder.endEncoding()
        }
        trail = (trail.next, trail.last)
        finish.draw(frame, HDRFinish.Look(exposure: light, bloom: 0.4))
    }

    private func draw(
        _ cloth: SilkCloth.Frame, _ mesh: Mesh, _ knots: any MTLBuffer, _ frame: VisualizerFrame,
        _ encoder: any MTLRenderCommandEncoder
    ) {
        encoder.setVertexInputs(frame.uniforms, frame.snapshot)
        encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
        encoder.setVertexBytes(of: cloth, index: Binding.frame)
        encoder.setFragmentBytes(of: cloth, index: Binding.frame)
        encoder.setVertexBytes(of: mesh, index: Binding.mesh)
        encoder.setFragmentBytes(of: mesh, index: Binding.mesh)
        encoder.setVertexBuffer(knots, offset: 0, index: Binding.knots)
        encoder.setFragmentTexture(dyes, index: Binding.dyes)
        encoder.setFragmentTexture(lights, index: Binding.lights)
        encoder.setFragmentTexture(threads, index: Binding.threads)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: Self.quads * Self.quads * 6, indexType: .uint16,
            indexBuffer: patch, indexBufferOffset: 0, instanceCount: Int(mesh.patches * mesh.patches))
    }

    // MARK: - What is only made once

    /// How bright the threads are across the cloth, and coarser and coarser, so that threads that are closer
    /// than pixels are as bright as they are on average. The shader says which level it wants. Of these the
    /// derivatives would make a mess at every fold.
    ///
    /// The second number is for the upper half of Threads. It has three times the contrast in what is fine, and the
    /// same light in each bundle, because brighter bundles flash where they sweep over each other.
    private nonisolated static func threads(_ device: any MTLDevice) throws -> any MTLTexture {
        let count = 4096
        var seed: UInt32 = 12345
        func random() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed >> 8) / Float(1 << 24)
        }
        /// Values from 0 to 1 with `cells` of them random ones, and smooth between those.
        func noise(_ cells: Int, _ sharpness: Float) -> [Float] {
            let values = (0..<cells).map { _ in random() }
            return (0..<count).map { i in
                let place = Float(i * cells) / Float(count), cell = Int(place)
                let t = simd_smoothstep(0, 1, place - Float(cell))
                return pow(simd_mix(values[cell], values[(cell + 1) % cells], t), sharpness)
            }
        }
        // Folds, yarns, threads and fibers
        let (folds, yarns) = (noise(23, 1.5), noise(97, 1.5))
        let (threads, fibers) = (noise(397, 2), noise(1601, 2.5))
        var row = (0..<count).map { i -> SIMD2<Float> in
            let fine = (0.3 + 2.1 * threads[i]) * (0.3 + 2.4 * fibers[i])
            return (0.35 + 1.3 * folds[i]) * (0.35 + 1.3 * yarns[i]) * SIMD2(fine, fine * fine * fine)
        }
        let mean = row.reduce(SIMD2(repeating: 0), +) / Float(count)
        row = row.map { $0 / mean }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: count, height: 1, mipmapped: true)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw VisualizerError.allocationFailed("Silk threads")
        }
        texture.label = "Silk threads"
        for level in 0..<texture.mipmapLevelCount {
            row.map { SIMD2<Float16>($0) }.withUnsafeBytes {
                texture.replace(
                    region: MTLRegionMake2D(0, 0, row.count, 1), mipmapLevel: level,
                    withBytes: $0.baseAddress!, bytesPerRow: $0.count)
            }
            row = stride(from: 0, to: row.count - 1, by: 2).map { (row[$0] + row[$0 + 1]) / 2 }
        }
        return texture
    }

    /// For `silkDye` in Silk.metal, which has `kSilkPlaces` across and `kSilkLaces` for the height.
    private nonisolated static func table(
        _ device: any MTLDevice, _ label: String, height: Int
    ) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 128, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw VisualizerError.allocationFailed(label)
        }
        texture.label = label
        return texture
    }

    private nonisolated static func knots(_ device: any MTLDevice, _ patches: Int) throws -> any MTLBuffer {
        /// Of a `SilkKnot` in Silk.metal: 15 floats.
        let stride = 60, side = quads * patches + 1
        guard let buffer = device.makeBuffer(length: side * side * stride, options: .storageModePrivate)
        else {
            throw VisualizerError.allocationFailed("Silk knots")
        }
        buffer.label = "Silk knots"
        return buffer
    }

    /// The triangles of one patch, always in the same order, so that the same ones lie in front. They come in
    /// strips so narrow that the GPU still has the corners of the row before.
    private nonisolated static func patch(_ device: any MTLDevice) throws -> any MTLBuffer {
        let side = quads + 1, width = 16
        let indices = (0..<(quads * quads)).flatMap { i -> [UInt16] in
            let strip = i / (width * quads), rest = i % (width * quads)
            let a = rest / width * side + strip * width + rest % width
            return [a, a + 1, a + side, a + 1, a + side + 1, a + side].map { UInt16($0) }
        }
        guard
            let buffer = indices.withUnsafeBytes({
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
            })
        else { throw VisualizerError.allocationFailed("Silk patch") }
        buffer.label = "Silk patch"
        return buffer
    }
}
