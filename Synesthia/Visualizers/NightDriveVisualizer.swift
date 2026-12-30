import Foundation
import Metal
import simd

/// A drive at night: a wet road that runs one row of its grid per beat, hills made of the last
/// beats of the spectrum, and a striped sun that sinks before a Drop and is back with it.
///
/// Bass raises the ridge beside the road, the slopes behind it are the middle, and the peaks and
/// the fences of light along the road are treble. The newest sound stands next to you and runs off
/// to the horizon. The comment at the top of NightDrive.metal walks through the passes, and
/// `NightRide` knows where the car is.
final class NightDriveVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kNight…` constants in
    /// NightDrive.metal.
    enum Opt {
        static let hills = 0
        static let sun = 1
        static let haze = 2
        static let grid = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "night-drive",
        name: "Night Drive",
        tagline: "An endless road into the sun, through hills the music raises",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.03, 0.62, 1.00), SIMD3(0.45, 0.12, 0.90), SIMD3(1.00, 0.10, 0.55),
            SIMD3(1.00, 0.62, 0.18),
        ],
        energy: 0.2...0.85, isBright: false,
        options: [
            VisualizerOption(
                id: "hills", name: "Hills", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.hills),
            VisualizerOption(id: "sun", name: "Sun", range: 0.5...1.6, defaultValue: 1.0, slot: Opt.sun),
            VisualizerOption(id: "haze", name: "Haze", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.haze),
            VisualizerOption(id: "grid", name: "Grid", range: 0.2...2.0, defaultValue: 1.0, slot: Opt.grid),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Samples per pixel of the world, for the edges of the hills. Everything thin smooths itself.
    private nonisolated static let samples = 4
    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float
    /// The air is drawn at a quarter of the size.
    private nonisolated static let airScale = 4

    private enum Binding {
        static let frame = 3
        static let past = 0
        static let air = 1
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let air: any MTLRenderPipelineState
        fileprivate let land: any MTLRenderPipelineState
        fileprivate let sky: any MTLRenderPipelineState
        fileprivate let fence: any MTLRenderPipelineState
        fileprivate let gate: any MTLRenderPipelineState
        fileprivate let writesDepth: any MTLDepthStencilState
        fileprivate let readsDepth: any MTLDepthStencilState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func world(
                _ vertex: String, _ fragment: String, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], depthFormat: NightDriveVisualizer.depthFormat,
                    samples: NightDriveVisualizer.samples, blend: blend)
            }
            air = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex", fragment: "nightAirFragment",
                pixelFormat: HDRFinish.format)
            land = try world("nightLandVertex", "nightLandFragment")
            sky = try world("nightSkyVertex", "nightSkyFragment")
            fence = try world("nightFenceVertex", "nightFenceFragment", .additive)
            gate = try world("nightGateVertex", "nightGateFragment", .additive)
            func depth(writes: Bool) throws -> any MTLDepthStencilState {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = .greaterEqual
                descriptor.isDepthWriteEnabled = writes
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    throw VisualizerError.allocationFailed("Night Drive depth")
                }
                return state
            }
            writesDepth = try depth(writes: true)
            readsDepth = try depth(writes: false)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try NightDriveVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let air: OffscreenTarget
    private let color: OffscreenTarget
    private let depth: OffscreenTarget
    private var ride = NightRide()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        air = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Night air",
            width: width / Self.airScale, height: height / Self.airScale)
        color = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Night samples",
            width: width, height: height)
        depth = try OffscreenTarget(
            device: device, format: Self.depthFormat, samples: Self.samples, label: "Night depth",
            width: width, height: height)
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let ride = ride.advance(frame.uniforms, now: frame.music.now)
        guard let scene = finish.scene(for: frame.target),
            let air = air.sized(width / Self.airScale, height / Self.airScale),
            let color = color.sized(width, height),
            let depth = depth.sized(width, height)
        else { return }

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([air])) {
            encoder.label = "Night air"
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentBytes(of: ride, index: Binding.frame)
            encoder.drawFullscreen(pipelines.air)
            encoder.endEncoding()
        }

        let world = MTLRenderPassDescriptor()
        world.colorAttachments[0].texture = color
        world.colorAttachments[0].resolveTexture = scene
        world.colorAttachments[0].loadAction = .dontCare
        world.colorAttachments[0].storeAction = .multisampleResolve
        world.depthAttachment.texture = depth
        world.depthAttachment.loadAction = .clear
        world.depthAttachment.clearDepth = 0
        world.depthAttachment.storeAction = .dontCare
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: world) {
            encoder.label = "Night Drive"
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            encoder.setVertexBytes(of: ride, index: Binding.frame)
            encoder.setFragmentBytes(of: ride, index: Binding.frame)
            encoder.setVertexTexture(frame.music.past, index: Binding.past)
            encoder.setFragmentTexture(frame.music.past, index: Binding.past)
            encoder.setFragmentTexture(air, index: Binding.air)

            encoder.setDepthStencilState(pipelines.writesDepth)
            encoder.setRenderPipelineState(pipelines.land)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (2 * Int(ride.columns) + 1),
                instanceCount: ride.rows)
            encoder.setDepthStencilState(pipelines.readsDepth)
            encoder.drawFullscreen(pipelines.sky)
            encoder.setRenderPipelineState(pipelines.fence)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 96, instanceCount: 2)
            if ride.gateLight > 0 {
                encoder.setRenderPipelineState(pipelines.gate)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 2)
            }
            encoder.endEncoding()
        }

        finish.draw(frame, HDRFinish.Look(exposure: 0.95 * simd_smoothstep(0, 1, frame.uniforms.intro)))
    }
}
