import Metal
import MetalKit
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
/// comets on hi-hat/snare transients. Every kick launches a shockwave that
/// sweeps outward through all three. The bodies themselves drift: the heavy
/// core lurches on kicks while the disc and halo counter-orbit around it, and
/// the background paints a colored halo behind each, with a dust lane lying in
/// the disc's own plane.
///
/// **This is the one that simulates on the GPU**, and the Swift here is only
/// plumbing — the cloud is advanced by `nebulaStep` in Shaders.metal, one GPU
/// thread per mote, and costs the render thread a single dispatch. Motes have
/// velocity and are *pulled* toward the shape their band asks for, while
/// divergence-free turbulence, comet impulses and the kick shockwave push them
/// off it, so they overshoot, lag, and stream instead of tracking a formula.
/// The front of that shockwave is derived from the decaying `beat` envelope,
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
/// an S-curve, so bright cores roll off instead of clipping. On Apple GPUs it
/// belongs to the same pass as the light and reads it straight out of tile
/// memory.
final class NebulaVisualizer: Visualizer {
    static let descriptor = VisualizerDescriptor(
        id: "nebula",
        name: "Nebula",
        tagline: "A particle cloud orbiting a bass core, galaxy disc, and comet halo",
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
        make: { try NebulaVisualizer(device: $0, library: $1, pixelFormat: $2) })

    /// Mirror of `NebulaParticle` in Shaders.metal. The CPU never reads or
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

    /// Mirror of `NebulaMote`, for the same reasons. Its colors are half
    /// floats, a type Swift doesn't have on Intel Macs.
    private struct GPUMote {
        var center = SIMD2<Float>()
        var along = SIMD2<Float>()
        var extent = SIMD2<Float>()
        var glowExtent = SIMD2<Float>()
        var light = SIMD4<UInt16>()
        var glow = SIMD4<UInt16>()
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
    private static let skyRows = 128
    /// The side of the smoke tile in texels, two to a cell of its finest octave.
    private static let smokeSide = 256
    /// How many times smaller than the canvas the haze is. The narrowest glow
    /// reaches 78 pixels from its middle, so 13 texels draw it smoothly.
    private static let hazeDivisor = 6
    /// Stars out to where the vignette ends, two half-heights from the middle.
    private static let starCount = 5_120
    /// Must match `kNebulaScopeSteps` in Shaders.metal.
    static let scopeSteps = 510

    /// How the light added up in the HDR target gets from there to the display.
    private enum Finish {
        /// Within the pass that gathered it, by fragment shaders that read what
        /// the tile holds. The HDR target takes up no memory.
        case inTile(haze: MTLRenderPipelineState, resolve: MTLRenderPipelineState)
        /// In a pass of its own that samples the HDR target, for GPUs whose
        /// fragment shaders can't read the attachments they draw into.
        case plain(MTLRenderPipelineState)
    }

    private let device: MTLDevice
    private let cloud = NebulaCloud()
    /// How many particles each mote stands for in a cloud of `weighed`.
    private var weights: [UInt16] = []
    private var weighed = 0
    private let particles: GPUParticleSystem
    private let smokePipeline: MTLComputePipelineState
    private let skyPipeline: MTLComputePipelineState
    private let glowPipeline: MTLRenderPipelineState
    private let scopeGlowPipeline: MTLRenderPipelineState
    private let starPipeline: MTLRenderPipelineState
    private let scopePipeline: MTLRenderPipelineState
    private let spritePipeline: MTLRenderPipelineState
    private let wideSpritePipeline: MTLRenderPipelineState
    private let finish: Finish
    private let smoke: OffscreenTarget
    private var needsSmoke = true
    private let sky: OffscreenTarget
    private let haze: OffscreenTarget
    private var hdr: MTLTexture?

    nonisolated init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        self.device = device
        // Every Apple GPU in a Mac reads its own attachments. Elsewhere such a
        // pipeline doesn't build at all.
        let readsTile = device.supportsFamily(.apple7)
        let light = MTLPixelFormat.rgba16Float
        let canvas = readsTile ? [light, pixelFormat] : [light]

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
        smokePipeline = try makeComputePipeline(device: device, library: library, function: "nebulaSmoke")
        skyPipeline = try makeComputePipeline(device: device, library: library, function: "nebulaSky")
        glowPipeline = try adding("nebulaGlowVertex", "nebulaGlowFragment", to: [light])
        scopeGlowPipeline = try adding("nebulaScopeGlowVertex", "nebulaGlowFragment", to: [light])
        starPipeline = try adding("nebulaStarVertex", "nebulaSoftFragment", to: canvas)
        scopePipeline = try adding("nebulaScopeVertex", "nebulaSoftFragment", to: canvas)
        spritePipeline = try adding("nebulaSpriteVertex", "nebulaSpriteFragment", to: canvas)
        wideSpritePipeline = try adding("nebulaWideSpriteVertex", "nebulaSpriteFragment", to: [light])
        finish =
            readsTile
            ? .inTile(
                haze: try filling("nebulaHazeFragment", [light]),
                resolve: try filling("nebulaResolveFragment", canvas))
            : .plain(try filling("nebulaPlainFragment", [pixelFormat]))
        smoke = OffscreenTarget(
            device: device, format: .r16Float, usage: [.shaderWrite, .shaderRead], label: "Nebula smoke")
        sky = OffscreenTarget(
            device: device, format: light, usage: [.shaderWrite, .shaderRead], label: "Nebula sky")
        haze = OffscreenTarget(device: device, format: light, label: "Nebula haze")
        particles = try GPUParticleSystem(
            device: device, library: library,
            capacity: cloud.seeds.count,
            stateStride: Self.particleStride,
            spriteStride: Self.moteStride,
            seedFunction: "nebulaSeed",
            stepFunction: "nebulaStep")
    }

    func draw(
        in view: MTKView,
        commandBuffer: MTLCommandBuffer,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        let width = Int(view.drawableSize.width)
        let height = Int(view.drawableSize.height)
        guard width > 0, height > 0 else { return }
        let rows = min(Self.skyRows, height)
        guard let smoke = smoke.sized(Self.smokeSide, Self.smokeSide),
            let sky = sky.sized(rows * width / height, rows),
            let haze = haze.sized(
                (width + Self.hazeDivisor - 1) / Self.hazeDivisor,
                (height + Self.hazeDivisor - 1) / Self.hazeDivisor),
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
        particles.step(on: compute, count: weights.count, uniforms: uniforms, snapshot: snapshot)
        // The tile of smoke never changes, so the first frame fills it.
        if needsSmoke {
            compute.setTexture(smoke, index: 0)
            compute.dispatch(smokePipeline, width: smoke.width, height: smoke.height)
            compute.memoryBarrier(resources: [smoke])
            needsSmoke = false
        }
        compute.setInputs(uniforms, snapshot)
        compute.setTexture(sky, index: 0)
        compute.setTexture(smoke, index: 1)
        compute.dispatch(skyPipeline, width: sky.width, height: sky.height)
        compute.endEncoding()

        // The glows, and where a tile can be read back, the sky behind them and
        // the wide sprites on top.
        guard
            let glows = commandBuffer.makeRenderCommandEncoder(
                descriptor: .offscreen([haze], clear: MTLClearColor()))
        else { return }
        bindVertexInputs(uniforms, snapshot, to: glows)
        glows.setRenderPipelineState(glowPipeline)
        particles.encodeSprites(into: glows, count: weights.count)
        encodeScope(scopeGlowPipeline, into: glows)
        if case .inTile(let hazePipeline, _) = finish {
            glows.setFragmentInputs(uniforms, snapshot)
            glows.setFragmentTexture(sky, index: 0)
            glows.drawFullscreen(hazePipeline)
            encodeWideSprites(into: glows)
        }
        glows.endEncoding()

        // The view's drawable comes last: asking for it blocks until Core
        // Animation has one to spare, and there are only a few.
        switch finish {
        case .inTile(_, let resolvePipeline):
            guard let drawable = view.currentRenderPassDescriptor?.colorAttachments[0].texture else { return }
            let pass = MTLRenderPassDescriptor.offscreen([hdr, drawable], clear: MTLClearColor())
            pass.colorAttachments[0].storeAction = .dontCare
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encodeLight(uniforms, snapshot, into: encoder)
            encoder.setFragmentInputs(uniforms, snapshot)
            encoder.setFragmentTexture(haze, index: 0)
            encoder.drawFullscreen(resolvePipeline)
            encoder.endEncoding()
        case .plain(let pipeline):
            guard
                let lights = commandBuffer.makeRenderCommandEncoder(
                    descriptor: .offscreen([hdr], clear: MTLClearColor()))
            else { return }
            encodeLight(uniforms, snapshot, into: lights)
            // The glows are still on their own here, so there is no haze for the
            // wide sprites to go into.
            encodeWideSprites(into: lights)
            lights.endEncoding()
            guard let pass = view.currentRenderPassDescriptor,
                let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
            else { return }
            encoder.setFragmentInputs(uniforms, snapshot)
            encoder.setFragmentTextures([haze, sky, hdr], range: 0..<3)
            encoder.drawFullscreen(pipeline)
            encoder.endEncoding()
        }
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
        encoder.setRenderPipelineState(starPipeline)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4,
            instanceCount: Int(Float(Self.starCount) * min(aspect / 2, 1)))
        encodeScope(scopePipeline, into: encoder)
        encoder.setRenderPipelineState(spritePipeline)
        particles.encodeSprites(into: encoder, count: weights.count)
    }

    /// The sprites that `encodeLight` leaves out.
    private func encodeWideSprites(into encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(wideSpritePipeline)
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

    /// The target the light is added up in, at the canvas's size. In tile
    /// memory alone where the pass that fills it also reads it.
    private func hdrTarget(_ width: Int, _ height: Int) -> MTLTexture? {
        if let hdr, hdr.width == width, hdr.height == height { return hdr }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        switch finish {
        case .inTile:
            descriptor.usage = .renderTarget
            descriptor.storageMode = .memoryless
        case .plain:
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
        }
        hdr = device.makeTexture(descriptor: descriptor)
        hdr?.label = "Nebula light"
        return hdr
    }
}
