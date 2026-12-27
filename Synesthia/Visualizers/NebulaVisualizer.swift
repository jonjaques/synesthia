import Metal
import simd

/// A 3D particle cloud simulated entirely on the GPU: each particle is bound to
/// a frequency band and flares outward as that band gets loud, with a slow
/// orbiting camera and a smoky audio-reactive background. Closest in spirit to
/// the classic iTunes visualizer.
///
/// Each register gets its own body so the mix is legible at a glance: bass is
/// a tight pulsing core, the mids form a flattened galaxy disc with
/// differential rotation (inner particles orbit faster, shearing the disc
/// into spiral streaks), and the treble is a spherical halo that throws
/// comets on hi-hat/snare transients. Every beat launches a shockwave that
/// sweeps outward through all three. The bodies themselves drift: the heavy
/// core lurches on the beat while the disc and halo counter-orbit around it, and
/// the background paints a colored halo behind each, with a dust lane lying in
/// the disc's own plane.
///
/// **This is the one that simulates on the GPU**, and the Swift here is only
/// plumbing — the cloud is advanced by `nebulaStep` in Nebula.metal, one GPU
/// thread per mote, and costs the render thread a single dispatch. Motes have
/// velocity and are *pulled* toward the shape their band asks for, while
/// divergence-free turbulence, comet impulses and the shockwave push them
/// off it, so they overshoot, lag, and stream instead of tracking a formula.
/// The front of that shockwave is derived from the time since the beat,
/// which is also where the background's ring gets it, so the two are one wave.
///
/// Density asks for up to 131,072 particles, but only 1,794 of them differ (see
/// `NebulaCloud`), so that is how many are simulated and drawn, each with the
/// light of the particles it stands for. The kernel projects each one once and
/// leaves a record of what the camera sees for the vertex shaders to read.
///
/// Only the light that has to be sharp is drawn at full size: the stars, the
/// scope and the sprites, added up in float16 so that pile-ups go past 1.0. The
/// sky has nothing sharp in it, so it is computed 128 rows tall, from a tile of
/// smoke made on the first frame. Bloom is a wide soft sprite behind every mote
/// rather than a blur of the picture, and is drawn a sixth as wide and as tall as
/// the canvas, with the sky and the motes that are wide and soft themselves. The last
/// draw adds the two halves and maps the total to the display with Reinhard and
/// an S-curve, so bright cores roll off instead of clipping. It belongs to the
/// same pass as the light and reads it straight out of tile memory.
final class NebulaVisualizer: Visualizer {
    static let descriptor = VisualizerDescriptor(
        id: "nebula",
        name: "Nebula",
        tagline: "A particle cloud orbiting a bass core, galaxy disc, and comet halo",
        energy: 0.3...1, isBright: false,
        options: [
            VisualizerOption(id: "density", name: "Density", range: 0.1...1.0, defaultValue: 0.7, slot: 0),
            VisualizerOption(id: "glow", name: "Glow", range: 0.4...2.5, defaultValue: 1.0, slot: 1),
            VisualizerOption(id: "trails", name: "Trails", range: 0.0...2.0, defaultValue: 0.9, slot: 2),
            VisualizerOption(
                id: "turbulence", name: "Turbulence", range: 0.0...2.5, defaultValue: 1.0, slot: 3),
            VisualizerOption(id: "swirl", name: "Swirl", range: 0.0...2.5, defaultValue: 1.0, slot: 4),
            VisualizerOption(
                id: "orbits", name: "Orbit speed", range: 0.0...2.5, defaultValue: 1.0, slot: 5),
            VisualizerOption(id: "spread", name: "Spread", range: 0.0...2.0, defaultValue: 1.0, slot: 6),
            VisualizerOption(id: "halos", name: "Halos", range: 0.0...2.0, defaultValue: 1.0, slot: 7),
            VisualizerOption(id: "impact", name: "Impact", range: 0.0...2.0, defaultValue: 1.0, slot: 8),
            VisualizerOption(id: "form", name: "Form", range: 0.0...2.0, defaultValue: 1.0, slot: 9),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Mirror of `NebulaParticle` in Nebula.metal. The CPU never reads or
    /// writes one — the buffers are `.storageModePrivate` and it *can't* — so
    /// this exists for two reasons: the buffer stride comes from a layout
    /// rather than a magic number, and the layout is written down once in
    /// Swift where the rest of the contract lives. The shader asserts the same
    /// 80 bytes on its side.
    private struct GPUParticle {
        var position = SIMD4<Float>()
        var velHeat = SIMD4<Float>()
        var dirSpin = SIMD4<Float>()
        var axisBand = SIMD4<Float>()
        var traits = SIMD4<Float>()
    }

    /// Mirror of `NebulaMote`, for the same reasons.
    private struct GPUMote {
        var center = SIMD2<Float>()
        var along = SIMD2<Float>()
        var extent = SIMD2<Float>()
        var glowExtent = SIMD2<Float>()
        var light = SIMD4<Float16>()
        var glow = SIMD4<Float16>()
    }

    /// Bytes of simulation state per particle, straight from the mirror's
    /// layout. Exposed so the test suite can pin it against the
    /// `static_assert` on the MSL side.
    nonisolated static let particleStride = MemoryLayout<GPUParticle>.stride
    /// The same for what the kernel leaves for the vertex shaders.
    nonisolated static let moteStride = MemoryLayout<GPUMote>.stride

    /// The particle counts Density can ask for. It can't reach zero: below a few
    /// thousand particles the bodies stop reading as bodies at all.
    private static let counts = 3_000...NebulaCloud.particleLimit
    /// The sky's height in texels, whatever the canvas: its features scale with
    /// the frame, and this is two and a half rows for the finest of them.
    private nonisolated static let skyRows = 128
    /// The side of the smoke tile in texels, two to a cell of its finest octave.
    private nonisolated static let smokeSide = 256
    /// How many times smaller than the canvas the haze is. The narrowest glow
    /// reaches 78 pixels from its middle, so 13 texels draw it smoothly.
    private nonisolated static let hazeDivisor = 6
    /// Stars out to where the vignette ends, two half-heights from the middle.
    private static let starCount = 5_120
    /// Must match `kNebulaScopeSteps` in Nebula.metal.
    static let scopeSteps = 510

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let particles: GPUParticleSystem.Kernels
        fileprivate let smoke, sky: MTLComputePipelineState
        fileprivate let glow, scopeGlow, star, scope, sprite, wideSprite: MTLRenderPipelineState
        /// These two end their pass by reading what the tile holds: the glows, and
        /// the light.
        fileprivate let haze, resolve: MTLRenderPipelineState

        init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            let light = NebulaVisualizer.light
            let canvas = [light, pixelFormat]

            func adding(
                _ vertex: String, _ fragment: String, to targets: [MTLPixelFormat]
            ) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: targets, blend: .additive)
            }
            func filling(_ fragment: String, _ targets: [MTLPixelFormat]) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormats: targets)
            }
            particles = try GPUParticleSystem.Kernels(
                device: device, library: library, seed: "nebulaSeed", step: "nebulaStep")
            smoke = try makeComputePipeline(device: device, library: library, function: "nebulaSmoke")
            sky = try makeComputePipeline(device: device, library: library, function: "nebulaSky")
            glow = try adding("nebulaGlowVertex", "nebulaGlowFragment", to: [light])
            scopeGlow = try adding("nebulaScopeGlowVertex", "nebulaGlowFragment", to: [light])
            star = try adding("nebulaStarVertex", "nebulaSoftFragment", to: canvas)
            scope = try adding("nebulaScopeVertex", "nebulaSoftFragment", to: canvas)
            sprite = try adding("nebulaSpriteVertex", "nebulaSpriteFragment", to: canvas)
            wideSprite = try adding("nebulaWideSpriteVertex", "nebulaSpriteFragment", to: [light])
            haze = try filling("nebulaHazeFragment", [light])
            resolve = try filling("nebulaResolveFragment", canvas)
        }

        func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try NebulaVisualizer(self, device: device, width: width, height: height)
        }
    }

    private nonisolated static let light = MTLPixelFormat.rgba16Float

    private let device: MTLDevice
    private let pipelines: Pipelines
    private let cloud = NebulaCloud()
    /// How many particles each mote stands for in a cloud of `weighed`.
    private var weights: [UInt16] = []
    private var weighed = 0
    private let particles: GPUParticleSystem
    private var afterglow = Afterglow()
    private var flow = NebulaFlow()
    private let smoke: OffscreenTarget
    private var needsSmoke = true
    private let sky: OffscreenTarget
    private let haze: OffscreenTarget
    private nonisolated(unsafe) var hdr: MTLTexture?

    private nonisolated init(_ pipelines: Pipelines, device: MTLDevice, width: Int, height: Int) throws {
        self.device = device
        self.pipelines = pipelines
        func target(
            _ label: String, _ format: MTLPixelFormat, _ usage: MTLTextureUsage, _ size: SIMD2<Int>
        ) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: format, usage: usage, label: label, width: size.x, height: size.y)
        }
        smoke = try target(
            "Nebula smoke", .r16Float, [.shaderWrite, .shaderRead], SIMD2(repeating: Self.smokeSide))
        sky = try target(
            "Nebula sky", Self.light, [.shaderWrite, .shaderRead], Self.skySize(width, height))
        haze = try target(
            "Nebula haze", Self.light, [.renderTarget, .shaderRead], Self.hazeSize(width, height))
        particles = try GPUParticleSystem(
            pipelines.particles, device: device,
            capacity: cloud.seeds.count,
            stateStride: Self.particleStride,
            spriteStride: Self.moteStride)
        hdr = Self.lightTarget(device, width, height)
    }

    private nonisolated static func skySize(_ width: Int, _ height: Int) -> SIMD2<Int> {
        let rows = min(skyRows, height)
        return SIMD2(rows * width / max(height, 1), rows)
    }

    private nonisolated static func hazeSize(_ width: Int, _ height: Int) -> SIMD2<Int> {
        SIMD2((width + hazeDivisor - 1) / hazeDivisor, (height + hazeDivisor - 1) / hazeDivisor)
    }

    func draw(_ frame: VisualizerFrame) {
        let (target, commandBuffer) = (frame.target, frame.commandBuffer)
        // Sixty-four motes have most of the light, and the sky behind them is all one wash.
        let (uniforms, snapshot) = afterglow.soften(frame)
        let (width, height) = (target.width, target.height)
        guard width > 0, height > 0 else { return }
        let (skySize, hazeSize) = (Self.skySize(width, height), Self.hazeSize(width, height))
        guard let smoke = smoke.sized(Self.smokeSide, Self.smokeSide),
            let sky = sky.sized(skySize.x, skySize.y),
            let haze = haze.sized(hazeSize.x, hazeSize.y),
            let hdr = hdrTarget(width, height),
            let compute = commandBuffer.makeComputeCommandEncoder(dispatchType: .concurrent)
        else { return }

        // The simulation and the sky, side by side: neither reads the other.
        // Density, in slot 0, is the one option the CPU acts on.
        compute.label = "Nebula simulation and sky"
        let asked = Int(Float(NebulaCloud.particleLimit) * uniforms[parameter: 0])
        let count = min(max(asked, Self.counts.lowerBound), Self.counts.upperBound)
        if count != weighed {
            weights = cloud.weights(count: count)
            weighed = count
        }
        compute.setBytes(of: cloud.seeds, index: GPUParticleSystem.Binding.custom)
        compute.setBytes(of: weights, index: GPUParticleSystem.Binding.custom + 1)
        flow.advance(uniforms)
        compute.setBytes(of: flow.time, index: GPUParticleSystem.Binding.custom + 2)
        particles.step(on: compute, count: weights.count, uniforms: uniforms, snapshot: snapshot)
        // The tile of smoke never changes, so the first frame fills it.
        if needsSmoke {
            compute.setTexture(smoke, index: 0)
            compute.dispatch(pipelines.smoke, width: smoke.width, height: smoke.height)
            compute.memoryBarrier(resources: [smoke])
            needsSmoke = false
        }
        compute.setInputs(uniforms, snapshot)
        compute.setTexture(sky, index: 0)
        compute.setTexture(smoke, index: 1)
        compute.dispatch(pipelines.sky, width: sky.width, height: sky.height)
        compute.endEncoding()

        // The glows, the sky behind them, and the wide sprites on top.
        guard
            let glows = commandBuffer.makeRenderCommandEncoder(
                descriptor: .offscreen([haze], clear: MTLClearColor()))
        else { return }
        bindVertexInputs(uniforms, snapshot, to: glows)
        glows.setRenderPipelineState(pipelines.glow)
        particles.encodeSprites(into: glows, count: weights.count)
        encodeScope(pipelines.scopeGlow, into: glows)
        glows.setFragmentInputs(uniforms, snapshot)
        glows.setFragmentTexture(sky, index: 0)
        glows.drawFullscreen(pipelines.haze)
        encodeWideSprites(into: glows)
        glows.endEncoding()

        // The target comes last: when it is the drawable, asking for it blocks
        // until Core Animation has one to spare.
        guard let picture = target.texture() else { return }
        let pass = MTLRenderPassDescriptor.offscreen([hdr, picture], clear: MTLClearColor())
        pass.colorAttachments[0].storeAction = .dontCare
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encodeLight(uniforms, snapshot, into: encoder)
        encoder.setFragmentInputs(uniforms, snapshot)
        encoder.setFragmentTexture(haze, index: 0)
        encoder.drawFullscreen(pipelines.resolve)
        encoder.endEncoding()
    }

    /// Everything that has to be sharp: the stars, the scope, and the sprites
    /// that aren't wide.
    private func encodeLight(
        _ uniforms: VizUniforms, _ snapshot: AudioSnapshot, into encoder: MTLRenderCommandEncoder
    ) {
        bindVertexInputs(uniforms, snapshot, to: encoder)
        // Stars are numbered outward from the middle, so the ones past the sides
        // of the canvas come last.
        let aspect = uniforms.resolution.x / uniforms.resolution.y
        encoder.setVertexBytes(of: UInt32(Self.starCount), index: 0)
        encoder.setRenderPipelineState(pipelines.star)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4,
            instanceCount: Int(Float(Self.starCount) * min(aspect / 2, 1)))
        encodeScope(pipelines.scope, into: encoder)
        encoder.setRenderPipelineState(pipelines.sprite)
        particles.encodeSprites(into: encoder, count: weights.count)
    }

    /// The sprites that `encodeLight` leaves out.
    private func encodeWideSprites(into encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipelines.wideSprite)
        particles.encodeSprites(into: encoder, count: weights.count)
    }

    /// The ring of the scope or of its glow, closed by repeating the first step.
    private func encodeScope(_ pipeline: MTLRenderPipelineState, into encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(pipeline)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (Self.scopeSteps + 1))
    }

    /// The uniforms and the waveform, where every vertex function here expects
    /// them. The first index belongs to the draw.
    private func bindVertexInputs(
        _ uniforms: VizUniforms, _ snapshot: AudioSnapshot, to encoder: MTLRenderCommandEncoder
    ) {
        encoder.setVertexBytes(of: uniforms, index: GPUParticleSystem.VertexBinding.uniforms)
        encoder.setVertexBytes(of: snapshot.waveform, index: GPUParticleSystem.VertexBinding.custom)
    }

    /// The target the light is added up in, at the canvas's size. It exists in
    /// tile memory alone, because the pass that fills it also reads it.
    private func hdrTarget(_ width: Int, _ height: Int) -> MTLTexture? {
        if let hdr, hdr.width == width, hdr.height == height { return hdr }
        hdr = Self.lightTarget(device, width, height)
        return hdr
    }

    private nonisolated static func lightTarget(
        _ device: MTLDevice, _ width: Int, _ height: Int
    ) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: light, width: max(width, 1), height: max(height, 1), mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .memoryless
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "Nebula light"
        return texture
    }
}

/// The clock that the turbulence scrolls by, which the treble makes run faster.
///
/// It is added up from frame to frame. The shader used to multiply the time since launch by
/// the treble instead, so the same hi-hat threw the flow further with every minute, and
/// after 100 seconds the cloud flashed.
nonisolated struct NebulaFlow {
    /// `nebulaFlow` turns by this in steps of a tenth, so after ten turns it is back where it
    /// began, and nobody sees it start over.
    static let period = 20 * Float.pi

    private(set) var time: Float = 0

    mutating func advance(_ u: VizUniforms) {
        time += u.dt * u.speed * (0.3 + 0.8 * u.treble * u.sensitivity)
        time.formTruncatingRemainder(dividingBy: Self.period)
    }
}
