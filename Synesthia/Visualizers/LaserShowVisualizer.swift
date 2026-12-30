import Foundation
import Metal
import simd

/// A club, seen from the crowd: lasers in fog, a wall of LEDs, somebody who plays, and people with their arms up.
///
/// The lasers from below follow the bass, those from above the treble, and the fog is the middle. On every beat they
/// sweep one step and send a shot of light along their beams. The comment at the top of LaserShow.metal walks through
/// the passes, and `LaserDesk` runs the show.
final class LaserShowVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kLaser…` constants in LaserShow.metal. `LaserDesk`
    /// reads the first.
    enum Opt {
        static let beams = 0
        static let fog = 1
        static let wall = 2
        static let crowd = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "laser-show",
        name: "Laser Show",
        tagline: "Lasers in the fog, seen from the crowd",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.04, 0.72, 1.00), SIMD3(0.42, 0.14, 1.00), SIMD3(1.00, 0.07, 0.60),
            SIMD3(1.00, 0.46, 0.06),
            SIMD3(0.08, 1.00, 0.28),
        ],
        energy: 0.5...1.0, isBright: false,
        options: [
            VisualizerOption(
                id: "beams", name: "Beams", range: 0.4...1.6, defaultValue: 1.0, slot: Opt.beams),
            VisualizerOption(id: "fog", name: "Fog", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.fog),
            VisualizerOption(id: "wall", name: "Wall", range: 0.0...1.5, defaultValue: 1.0, slot: Opt.wall),
            VisualizerOption(
                id: "crowd", name: "Crowd", range: 0.0...1.0, defaultValue: 0.8, slot: Opt.crowd),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// The haze is drawn at a quarter of the size.
    private nonisolated static let hazeScale = 4
    /// The fog is a cube with this many texels a side.
    private nonisolated static let fogSize = 96
    private nonisolated static let fogFormat = MTLPixelFormat.r8Unorm
    /// Room for as many LEDs as `LaserDesk` ever asks for.
    private nonisolated static let wallSize = SIMD2(384, 64)
    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float

    /// A row of the crowd. Mirrored by `LaserRow` in LaserShow.metal.
    struct Row {
        var away: Float
        var apart: Float
        var people: Float
        var number: Float
    }

    static let dj = Row(away: 7.9, apart: 1, people: 1, number: -1)
    /// After how many seconds nothing is left of what the jets of fog blew.
    private static let blastLasts: Float = 5

    private enum Binding {
        static let bands = 1
        static let frame = 3
        static let heads = 4
        static let count = 5
        static let fog = 0
        static let past = 1
        static let wall = 1
        static let haze = 2
        static let wave = 3
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let fog: any MTLComputePipelineState
        fileprivate let wall: any MTLRenderPipelineState
        fileprivate let haze: any MTLRenderPipelineState
        fileprivate let room: any MTLRenderPipelineState
        fileprivate let sheet: any MTLRenderPipelineState
        fileprivate let beam: any MTLRenderPipelineState
        fileprivate let dot: any MTLRenderPipelineState
        fileprivate let lamp: any MTLRenderPipelineState
        fileprivate let jet: any MTLRenderPipelineState
        fileprivate let person: any MTLRenderPipelineState
        fileprivate let core: any MTLRenderPipelineState
        fileprivate let writesDepth: any MTLDepthStencilState
        fileprivate let readsDepth: any MTLDepthStencilState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func scene(
                _ vertex: String, _ fragment: String, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [HDRFinish.format], depthFormat: LaserShowVisualizer.depthFormat,
                    blend: blend)
            }
            func flat(
                _ fragment: String, _ vertex: String = "fullscreenVertex", _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: HDRFinish.format, blend: blend)
            }
            func depth(writes: Bool) throws -> any MTLDepthStencilState {
                let descriptor = MTLDepthStencilDescriptor()
                descriptor.depthCompareFunction = .greaterEqual
                descriptor.isDepthWriteEnabled = writes
                guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                    throw VisualizerError.allocationFailed("Laser Show depth")
                }
                return state
            }
            let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
            fog = try makeComputePipeline(device: device, library: library, function: "laserFogKernel")
            wall = try flat("laserWallFragment")
            haze = try flat("laserHazeFragment")
            room = try scene("fullscreenVertex", "laserRoomFragment")
            sheet = try flat("laserSheetFragment", "laserSheetVertex", .additive)
            beam = try scene("laserBeamVertex", "laserBeamFragment", .additive)
            dot = try scene("laserDotVertex", "laserDotFragment", .additive)
            lamp = try scene("laserLampVertex", "laserLampFragment", .additive)
            jet = try scene("laserJetVertex", "laserJetFragment", over)
            person = try scene("laserPersonVertex", "laserPersonFragment", over)
            core = try scene("laserCoreVertex", "laserCoreFragment")
            writesDepth = try depth(writes: true)
            readsDepth = try depth(writes: false)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try LaserShowVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let wall: OffscreenTarget
    private let haze: OffscreenTarget
    private let depth: OffscreenTarget
    private nonisolated(unsafe) let fog: any MTLTexture
    private var hasFog = false
    private var desk = LaserDesk()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        haze = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Laser haze",
            width: width / Self.hazeScale, height: height / Self.hazeScale)
        wall = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Laser wall",
            width: Self.wallSize.x, height: Self.wallSize.y)
        depth = try OffscreenTarget(
            device: device, format: Self.depthFormat, label: "Laser depth", width: width, height: height)
        let cube = MTLTextureDescriptor()
        cube.textureType = .type3D
        cube.pixelFormat = Self.fogFormat
        (cube.width, cube.height, cube.depth) = (Self.fogSize, Self.fogSize, Self.fogSize)
        cube.usage = [.shaderRead, .shaderWrite]
        cube.storageMode = .private
        guard let fog = device.makeTexture(descriptor: cube) else {
            throw VisualizerError.allocationFailed("Laser fog")
        }
        fog.label = "Laser fog"
        self.fog = fog
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let (show, heads) = desk.advance(
            frame.uniforms, frame.snapshot.bands, frame.uniforms.paletteWave, now: frame.music.now,
            beats: frame.music.beats)
        guard let scene = finish.scene(for: frame.target),
            let haze = haze.sized(width / Self.hazeScale, height / Self.hazeScale),
            let wall = wall.texture, let depth = depth.sized(width, height)
        else { return }
        if !hasFog { makeFog(frame.commandBuffer) }

        let heard = desk.heard
        func bind(_ encoder: any MTLRenderCommandEncoder) {
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            // The bands as the lasers follow them, in place of the raw ones.
            encoder.setVertexBytes(of: heard, index: Binding.bands)
            encoder.setFragmentBytes(of: heard, index: Binding.bands)
            encoder.setVertexBytes(of: show, index: Binding.frame)
            encoder.setFragmentBytes(of: show, index: Binding.frame)
            encoder.setVertexBytes(of: heads, index: Binding.heads)
            encoder.setFragmentBytes(of: heads, index: Binding.heads)
            encoder.setFragmentBytes(of: Float(heads.count), index: Binding.count)
            encoder.setFragmentTexture(fog, index: Binding.fog)
        }

        // Only as much of it is drawn as there are LEDs, and the haze looks a little past the last one.
        let leds = MTLRenderPassDescriptor.offscreen([wall], clear: MTLClearColor())
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: leds) {
            encoder.label = "Laser wall"
            bind(encoder)
            encoder.setFragmentTexture(frame.music.past, index: Binding.past)
            encoder.setViewport(
                MTLViewport(
                    originX: 0, originY: 0, width: Double(show.ledsAcross), height: Double(show.ledsUp),
                    znear: 0,
                    zfar: 1))
            encoder.drawFullscreen(pipelines.wall)
            encoder.endEncoding()
        }

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([haze])) {
            encoder.label = "Laser haze"
            bind(encoder)
            encoder.setFragmentTexture(wall, index: Binding.wall)
            encoder.drawFullscreen(pipelines.haze)
            encoder.setRenderPipelineState(pipelines.sheet)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (LaserDesk.sheetTurns + 1),
                instanceCount: heads.count)
            encoder.endEncoding()
        }

        let world = MTLRenderPassDescriptor.offscreen([scene])
        world.depthAttachment.texture = depth
        world.depthAttachment.loadAction = .clear
        world.depthAttachment.clearDepth = 0
        world.depthAttachment.storeAction = .dontCare
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: world) {
            encoder.label = "Laser Show"
            bind(encoder)
            encoder.setVertexTexture(fog, index: Binding.fog)
            encoder.setFragmentTexture(wall, index: Binding.wall)
            encoder.setFragmentTexture(haze, index: Binding.haze)
            encoder.setFragmentTexture(frame.music.wave, index: Binding.wave)

            // What is certainly somebody's back comes first, so that nothing behind it costs anything.
            let rows = Self.rows(aspect: Float(width) / Float(max(height, 1)))
            encoder.setDepthStencilState(pipelines.writesDepth)
            encoder.setRenderPipelineState(pipelines.core)
            for row in rows.reversed() { people(encoder, row, corners: 12) }
            encoder.setDepthStencilState(pipelines.readsDepth)

            encoder.drawFullscreen(pipelines.room)
            // The beams come from in front of whoever plays, and go on toward the crowd.
            encoder.setRenderPipelineState(pipelines.person)
            people(encoder, Self.dj)
            encoder.setVertexBytes(of: heads, index: Binding.heads)
            encoder.setRenderPipelineState(pipelines.beam)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (LaserDesk.beamTurns + 1),
                instanceCount: LaserDesk.stripsEach * heads.count)
            encoder.setRenderPipelineState(pipelines.dot)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: LaserDesk.beamsEach * heads.count)
            encoder.setRenderPipelineState(pipelines.lamp)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: heads.count)

            if show.blast < Self.blastLasts {
                let jets = LaserDesk.jets(aspect: Float(width) / Float(max(height, 1)))
                encoder.setRenderPipelineState(pipelines.jet)
                encoder.setVertexBytes(of: SIMD2(Float(jets), Float(heads.count)), index: Binding.count)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: jets)
            }
            encoder.setRenderPipelineState(pipelines.person)
            for row in rows { people(encoder, row) }
            encoder.endEncoding()
        }

        finish.draw(
            frame, HDRFinish.Look(exposure: 1.0 * simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.30))
    }

    private func people(_ encoder: any MTLRenderCommandEncoder, _ row: Row, corners: Int = 4) {
        encoder.setVertexBytes(of: row, index: Binding.heads)
        encoder.drawPrimitives(
            type: corners == 4 ? .triangleStrip : .triangle, vertexStart: 0, vertexCount: corners,
            instanceCount: Int(row.people))
    }

    /// The rows of the crowd, from the one at the stage to the one in front of the camera.
    static func rows(aspect: Float) -> [Row] {
        let (near, far, count) = (Float(1.5), Float(5.9), 9)
        return (0..<count).map { index in
            let away = far * pow(near / far, Float(index) / Float(count - 1))
            let apart: Float = 0.58
            let half = aspect * away / LaserDesk.lens + 0.6 + LaserDesk.swing
            return Row(
                away: away, apart: apart, people: (2 * half / apart).rounded(.up) + 1, number: Float(index))
        }
    }

    /// Fills the cube. It takes the GPU about a millisecond, once.
    private func makeFog(_ commands: any MTLCommandBuffer) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Laser fog"
        encoder.setComputePipelineState(pipelines.fog)
        encoder.setTexture(fog, index: 0)
        encoder.dispatchThreads(
            MTLSize(width: Self.fogSize, height: Self.fogSize, depth: Self.fogSize),
            threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        encoder.endEncoding()
        hasFog = true
    }
}
