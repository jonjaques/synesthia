import Foundation
import Metal
import simd

/// A black hole with a thin, blazing disk around it, and light bent the way it really is.
final class EventHorizonVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kHorizon…` constants in
    /// EventHorizon.metal.
    enum Opt {
        static let tilt = 0
        static let disk = 1
        static let stars = 2
        static let rings = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "event-horizon",
        name: "Event Horizon",
        tagline: "A black hole that bends the light of its burning disk",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.95, 0.86), SIMD3(1.00, 0.66, 0.24), SIMD3(0.90, 0.24, 0.05),
            SIMD3(0.16, 0.12, 0.42),
        ],
        energy: 0.15...0.9, isBright: false,
        options: [
            VisualizerOption(id: "tilt", name: "Tilt", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.tilt),
            VisualizerOption(
                id: "disk", name: "Disk Size", range: 0.5...1.5, defaultValue: 1.0, slot: Opt.disk),
            VisualizerOption(
                id: "stars", name: "Stars", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.stars),
            VisualizerOption(
                id: "rings", name: "Ring Strength", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.rings),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    private nonisolated static let paths = (width: 1024, height: 512)
    private nonisolated static let circles = (width: 512, height: 256)
    private nonisolated static let radii = 1024
    private nonisolated static let skySize = 1024
    /// Circles of gas that the shaders keep count of: the last of `kHorizonRows`, which a test compares.
    nonisolated static let rows = 1280

    private enum Binding {
        static let frame = 3
        static let rows = 4
        static let paths = 0
        static let ends = 1
        static let grain = 2
        static let past = 3
        static let sky = 4
        static let radii = 5
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let paths: any MTLComputePipelineState
        fileprivate let radii: any MTLComputePipelineState
        fileprivate let orbits: any MTLComputePipelineState
        fileprivate let sky: any MTLComputePipelineState
        fileprivate let picture: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            paths = try makeComputePipeline(device: device, library: library, function: "horizonPaths")
            radii = try makeComputePipeline(device: device, library: library, function: "horizonRadii")
            orbits = try makeComputePipeline(device: device, library: library, function: "horizonOrbits")
            sky = try makeComputePipeline(device: device, library: library, function: "horizonSky")
            picture = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex", fragment: "horizonFragment",
                pixelFormat: HDRFinish.format)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try EventHorizonVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    // Unsafe only to the compiler, as in `OffscreenTarget`: `init` runs off the main actor.
    private nonisolated(unsafe) let paths: any MTLTexture
    private nonisolated(unsafe) let ends: any MTLTexture
    private nonisolated(unsafe) let radii: any MTLTexture
    private nonisolated(unsafe) let rows: any MTLBuffer
    private nonisolated(unsafe) let grain: any MTLTexture
    private nonisolated(unsafe) let sky: any MTLTexture
    /// Sides of the sky that are there. Each of the first frames draws one, because all of them take so long that the
    /// canvas would stop for a moment.
    private var skySides = 0
    private var flight = HorizonFlight()
    private var afterglow = Afterglow()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func texture(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ usage: MTLTextureUsage,
            _ storage: MTLStorageMode = .private, mipmapped: Bool = false
        ) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: mipmapped)
            (descriptor.usage, descriptor.storageMode) = (usage, storage)
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed(label)
            }
            texture.label = label
            return texture
        }
        paths = try texture(
            "Horizon paths", .r16Unorm, Self.paths.width, Self.paths.height, [.shaderRead, .shaderWrite])
        ends = try texture("Horizon ends", .r16Unorm, Self.paths.width, 1, [.shaderRead, .shaderWrite])
        radii = try texture(
            "Horizon radii", .rgba16Float, Self.radii, 1, [.shaderRead, .shaderWrite], mipmapped: true)
        guard
            let rows = device.makeBuffer(
                length: Self.rows * MemoryLayout<SIMD2<Float>>.stride, options: .storageModePrivate)
        else { throw VisualizerError.allocationFailed("Horizon orbits") }
        rows.label = "Horizon orbits"
        self.rows = rows
        grain = try texture(
            "Horizon grain", .r8Unorm, Self.circles.width, Self.circles.height, .shaderRead, .shared)
        Self.fill(grain)
        let cube = MTLTextureDescriptor.textureCubeDescriptor(
            pixelFormat: .rg8Unorm, size: Self.skySize, mipmapped: true)
        (cube.usage, cube.storageMode) = ([.shaderRead, .shaderWrite], .private)
        guard let sky = device.makeTexture(descriptor: cube) else {
            throw VisualizerError.allocationFailed("Horizon sky")
        }
        sky.label = "Horizon sky"
        self.sky = sky
    }

    /// Every row is a circle of gas by itself, and has nothing to do with the rows next to it.
    private nonisolated static func fill(_ texture: any MTLTexture) {
        var numbers = SystemOfNumbers()
        let (width, height) = circles
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            var row = [Float](repeating: 0, count: width)
            var share: Float = 1
            for cells in [6, 13, 29, 61] {
                let values = (0..<cells).map { _ in numbers.next() - 0.5 }
                for x in 0..<width {
                    let place = Float(x) / Float(width) * Float(cells)
                    let cell = Int(place)
                    let f = place - Float(cell)
                    row[x] += share * simd_mix(values[cell], values[(cell + 1) % cells], f * f * (3 - 2 * f))
                }
                share *= 0.72
            }
            for x in 0..<width { bytes[y * width + x] = UInt8(simd_clamp(0.5 + 0.62 * row[x], 0, 1) * 255) }
        }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width
        )
    }

    func draw(_ frame: VisualizerFrame) {
        let (uniforms, snapshot) = afterglow.soften(frame)
        let flight = flight.advance(frame.uniforms, now: frame.music.now)
        guard let scene = finish.scene(for: frame.target),
            let compute = frame.commandBuffer.makeComputeCommandEncoder()
        else { return }
        compute.label = "Horizon paths"
        compute.setBytes(of: flight, index: Binding.frame)
        compute.setTexture(paths, index: 0)
        compute.setTexture(ends, index: 1)
        compute.dispatch(pipelines.paths, width: Self.paths.width)
        compute.setBytes(of: uniforms, index: 0)
        compute.setBytes(of: snapshot.bands, index: 1)
        compute.setBuffer(rows, offset: 0, index: Binding.rows)
        compute.setTexture(radii, index: 0)
        compute.dispatch(pipelines.radii, width: Self.radii)
        compute.dispatch(pipelines.orbits, width: Self.rows)
        let drawsSky = skySides < 6
        if drawsSky {
            compute.setBytes(of: UInt32(skySides), index: 0)
            compute.setTexture(sky, index: 0)
            compute.setComputePipelineState(pipelines.sky)
            compute.dispatchThreads(
                MTLSize(width: Self.skySize, height: Self.skySize, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            skySides += 1
        }
        compute.endEncoding()
        guard let blit = frame.commandBuffer.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: radii)
        if drawsSky { blit.generateMipmaps(for: sky) }
        blit.endEncoding()

        guard let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene]))
        else {
            return
        }
        encoder.label = "Event Horizon"
        // Without the Afterglow: all that this pass hears itself is the treble, from before the Sensitivity.
        encoder.setFragmentInputs(frame.uniforms, snapshot)
        encoder.setFragmentBytes(of: flight, index: Binding.frame)
        encoder.setFragmentTexture(paths, index: Binding.paths)
        encoder.setFragmentTexture(ends, index: Binding.ends)
        encoder.setFragmentTexture(grain, index: Binding.grain)
        encoder.setFragmentTexture(frame.music.past, index: Binding.past)
        encoder.setFragmentTexture(sky, index: Binding.sky)
        encoder.setFragmentTexture(radii, index: Binding.radii)
        encoder.setFragmentBuffer(rows, offset: 0, index: Binding.rows)
        encoder.drawFullscreen(pipelines.picture)
        encoder.endEncoding()
        let exposure =
            HorizonFlight.exposure(above: flight.away.y) * simd_smoothstep(0, 1, frame.uniforms.intro)
        finish.draw(frame, HDRFinish.Look(exposure: exposure, bloom: 0.10))
    }
}

/// The same numbers every time.
private nonisolated struct SystemOfNumbers {
    private var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / Float(1 << 24)
    }
}
