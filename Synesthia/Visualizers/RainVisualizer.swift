import Foundation
import Metal
import Synchronization
import simd

/// A street at night behind a wet window, for the quiet end of the evening.
///
/// The street is the spectrum: bass is in the large lamps next to the window, treble in the small lights far
/// away. Drops land and slide on the beat, and light runs down the street with it. In a Build it rains harder
/// and the glass mists up, and the gust of a Drop sweeps it clear, so that for a bar or two the street is in
/// focus.
///
/// `RainStreet` is what stands out there, `RainNight` what happens there, and `RainPane` the water on the
/// glass. `RainEvening` has them all go on together. The comment at the top of Rain.metal walks through the passes.
final class RainVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kRain…` constants in Rain.metal.
    enum Opt {
        static let rain = 0
        static let mist = 1
        static let lights = 2
        static let wind = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "rain",
        name: "Rain",
        tagline: "City lights through a wet window",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.62, 0.22), SIMD3(1.00, 0.20, 0.42), SIMD3(0.16, 0.30, 0.72),
            SIMD3(0.30, 0.78, 1.00),
        ],
        energy: 0.0...0.55, isBright: false,
        options: [
            VisualizerOption(id: "rain", name: "Rain", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.rain),
            VisualizerOption(id: "mist", name: "Mist", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.mist),
            VisualizerOption(
                id: "lights", name: "Lights", range: 0.5...1.6, defaultValue: 1.0, slot: Opt.lights),
            VisualizerOption(id: "wind", name: "Wind", range: -1.0...1.0, defaultValue: 0.2, slot: Opt.wind),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Mirrored by `RainView` in Rain.metal.
    nonisolated struct View {
        var aspect: Float
        var pixel: Float
        var blur: Float
        var isSmall: Float = 0
    }

    /// The picture of the street, which is drawn once, and how high the small one is that the drops show.
    private nonisolated static let streetSize = SIMD2(3000, 1500)
    private nonisolated static let littleHeight = 320
    /// What `set…Bytes` takes at once.
    private nonisolated static let mostBytes = 4096
    private nonisolated static let heightFormat = MTLPixelFormat.rg16Float
    /// Where something has slid, and where a drop lies.
    private nonisolated static let wipedFormat = MTLPixelFormat.rg8Unorm

    private enum Binding {
        static let frame = 3
        static let view = 4
        static let list = 5
        static let count = 6
        /// The bands of this very moment.
        static let quick = 7
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let street: any MTLRenderPipelineState
        fileprivate let scene: any MTLRenderPipelineState
        fileprivate let mirror: any MTLRenderPipelineState
        fileprivate let light: any MTLRenderPipelineState
        fileprivate let fall: any MTLRenderPipelineState
        fileprivate let track: any MTLRenderPipelineState
        fileprivate let under: any MTLRenderPipelineState
        fileprivate let bead: any MTLRenderPipelineState
        fileprivate let drop: any MTLRenderPipelineState
        fileprivate let copy: any MTLRenderPipelineState
        fileprivate let veil: any MTLRenderPipelineState
        fileprivate let glass: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ vertex: String, _ fragment: String, _ format: MTLPixelFormat = HDRFinish.format,
                _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment, pixelFormat: format,
                    blend: blend)
            }
            let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
            street = try pipeline("fullscreenVertex", "rainStreetFragment", .rgba8Unorm)
            scene = try pipeline("rainSceneVertex", "rainSceneFragment")
            mirror = try pipeline("rainMirrorVertex", "rainMirrorFragment", HDRFinish.format, over)
            light = try pipeline("rainLightVertex", "rainLightFragment", HDRFinish.format, over)
            fall = try pipeline("rainFallVertex", "rainFallFragment", HDRFinish.format, .additive)
            let atMost = Blend(source: .one, destination: .oneMinusSourceColor)
            track = try pipeline("rainTrackVertex", "rainTrackFragment", RainVisualizer.wipedFormat, atMost)
            under = try pipeline("rainDropVertex", "rainUnderFragment", RainVisualizer.wipedFormat, atMost)
            bead = try pipeline("rainBeadVertex", "rainDropFragment", RainVisualizer.heightFormat, over)
            drop = try pipeline("rainDropVertex", "rainDropFragment", RainVisualizer.heightFormat, over)
            copy = try pipeline("fullscreenVertex", "rainCopyFragment")
            veil = try pipeline("fullscreenVertex", "rainVeilFragment")
            glass = try pipeline("fullscreenVertex", "rainGlassFragment", HDRFinish.format, over)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            let isDealt = Dealing.isOn.load(ordering: .relaxed)
            return try prepare(
                evening: isDealt ? .random(in: 0..<65_536) : 0, device: device, width: width, height: height)
        }

        func prepare(
            evening: Int, device: any MTLDevice, width: Int, height: Int
        ) throws -> any Visualizer {
            try RainVisualizer(
                self, RainEvening(evening), device: device, width: width, height: height)
        }
    }

    /// A texture with mipmaps that follows the canvas.
    private final class Layered {
        private let device: any MTLDevice
        private let label: String
        private(set) nonisolated(unsafe) var texture: (any MTLTexture)?

        nonisolated init(device: any MTLDevice, label: String, size: (Int, Int)) throws {
            self.device = device
            self.label = label
            texture = try RainVisualizer.mipmapped(device, HDRFinish.format, size.0, size.1, label)
        }

        func sized(_ size: (Int, Int)) -> (any MTLTexture)? {
            if texture?.width != size.0 || texture?.height != size.1 {
                texture = try? RainVisualizer.mipmapped(device, HDRFinish.format, size.0, size.1, label)
            }
            return texture
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    /// Unsafe only to the compiler, as in `OffscreenTarget`.
    private nonisolated(unsafe) let street: any MTLTexture
    private nonisolated(unsafe) let lights: any MTLBuffer
    private let lightCount: Int
    private let lamps: [RainStreet.Light]
    private let soft: Layered
    private let little: Layered
    private let water: OffscreenTarget
    private let wiped: OffscreenTarget
    private let veil: OffscreenTarget
    private var evening: RainEvening
    private var afterglow = Afterglow()

    private nonisolated init(
        _ pipelines: Pipelines, _ evening: RainEvening, device: any MTLDevice, width: Int, height: Int
    ) throws {
        self.pipelines = pipelines
        self.evening = evening
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        let plan = RainStreet(seed: evening.street)
        street = try Self.drawn(plan, pipelines.street, device)
        (lightCount, lamps) = (plan.lights.count, plan.lamps)
        let bytes = plan.lights.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count)
        }
        guard let bytes else { throw VisualizerError.allocationFailed("Rain lights") }
        lights = bytes
        lights.label = "Rain lights"
        soft = try Layered(device: device, label: "Rain, softer", size: Self.halfSize(width, height))
        little = try Layered(
            device: device, label: "Rain, in the drops", size: Self.littleSize(width, height))
        water = try OffscreenTarget(
            device: device, format: Self.heightFormat, label: "Rain water", width: width / 2,
            height: height / 2)
        wiped = try OffscreenTarget(
            device: device, format: RainVisualizer.wipedFormat, label: "Rain, wiped", width: width / 2,
            height: height / 2)
        veil = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Rain, mist", width: width / 4,
            height: height / 4)
    }

    /// Never without a second mipmap, which Metal insists on.
    private nonisolated static func halfSize(_ width: Int, _ height: Int) -> (Int, Int) {
        (max(width / 2, 2), max(height / 2, 2))
    }

    private nonisolated static func littleSize(_ width: Int, _ height: Int) -> (Int, Int) {
        (min(max(littleHeight * width / max(height, 1), 1), 1600), littleHeight)
    }

    private nonisolated static func mipmapped(
        _ device: any MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ label: String
    ) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: true)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw VisualizerError.allocationFailed(label)
        }
        texture.label = label
        return texture
    }

    /// The street without its lights, once, on the workshop's queue. The canvas can have any size after that. It takes
    /// an M6 36 ms, so it is drawn in strips, or whoever is on the canvas meanwhile would stand still for that long.
    private nonisolated static func drawn(
        _ plan: RainStreet, _ pipeline: any MTLRenderPipelineState, _ device: any MTLDevice
    ) throws -> any MTLTexture {
        let texture = try mipmapped(device, .rgba8Unorm, streetSize.x, streetSize.y, "Rain street")
        guard let queue = device.makeCommandQueue() else {
            throw VisualizerError.allocationFailed("Rain street")
        }
        let strips = 10
        for strip in 0..<strips {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = strip == 0 ? .dontCare : .load
            pass.colorAttachments[0].storeAction = .store
            guard let commands = queue.makeCommandBuffer(),
                let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
            else { throw VisualizerError.allocationFailed("Rain street") }
            func set<Value>(_ values: [Value], _ index: Int) {
                values.withUnsafeBytes {
                    encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: index)
                }
            }
            set(plan.houses, 0)
            set(plan.towers, 1)
            set([SIMD2(Int32(plan.houses.count), Int32(plan.towers.count))], 2)
            set([1 / SIMD2<Float>(streetSize)], 3)
            set(plan.wires, 4)
            encoder.setRenderPipelineState(pipeline)
            let width = streetSize.x / strips
            encoder.setScissorRect(MTLScissorRect(x: strip * width, y: 0, width: width, height: streetSize.y))
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            commands.commit()
        }
        guard let last = queue.makeCommandBuffer(), let blit = last.makeBlitCommandEncoder() else {
            throw VisualizerError.allocationFailed("Rain street")
        }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        last.commit()
        last.waitUntilCompleted()
        return texture
    }

    // MARK: - Drawing

    func draw(_ frame: VisualizerFrame) {
        let u = frame.uniforms
        let (width, height) = (frame.target.width, frame.target.height)
        guard let scene = finish.scene(for: frame.target),
            let soft = soft.sized(Self.halfSize(width, height)),
            let little = little.sized(Self.littleSize(width, height)),
            let water = water.sized(width / 2, height / 2),
            let wiped = wiped.sized(width / 2, height / 2),
            let veil = veil.sized(width / 4, height / 4)
        else { return }

        let aspect = Float(width) / Float(max(height, 1))
        let now = evening.advance(u)

        // Whatever is large follows the music slowly, and the windows of the towers every hi-hat. A Sensitivity above
        // 1 is in both, as `Afterglow` puts it there.
        let slow = afterglow.soften(frame)
        let gain = max(u.sensitivity, 1)
        let quick = frame.snapshot.bands.map { max($0, $0 * gain / (1 + $0 * (gain - 1))) }
        let commands = frame.commandBuffer
        let (traffic, drops) = (evening.night.traffic(lamps), evening.pane.shapes(shake: now.shake))

        func pass(
            _ label: String, _ descriptor: MTLRenderPassDescriptor, _ view: View,
            _ draw: (any MTLRenderCommandEncoder) -> Void
        ) {
            guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            encoder.label = label
            encoder.setVertexInputs(slow.uniforms, slow.snapshot)
            encoder.setFragmentInputs(slow.uniforms, slow.snapshot)
            encoder.setVertexBytes(of: now, index: Binding.frame)
            encoder.setFragmentBytes(of: now, index: Binding.frame)
            encoder.setVertexBytes(of: quick, index: Binding.quick)
            encoder.setVertexBytes(of: view, index: Binding.view)
            encoder.setFragmentBytes(of: view, index: Binding.view)
            draw(encoder)
            encoder.endEncoding()
        }
        /// The street with its lights. Those that never move come first, because nothing of the traffic stands
        /// behind one.
        func street(_ encoder: any MTLRenderCommandEncoder) {
            encoder.setFragmentTexture(self.street, index: 0)
            encoder.drawFullscreen(pipelines.scene)
            for pipeline in [pipelines.mirror, pipelines.light] {
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBuffer(lights, offset: 0, index: Binding.list)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: lightCount)
                quads(encoder, traffic)
            }
        }

        let view = View(aspect: aspect, pixel: 1 / Float(height), blur: now.blur)
        let small = View(aspect: aspect, pixel: 1 / Float(little.height), blur: 0, isSmall: 1)
        pass("Rain, in the drops", .offscreen([little]), small) { street($0) }
        let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let half = View(aspect: aspect, pixel: 2 / Float(height), blur: now.blur)
        pass("Rain, wiped", .offscreen([wiped], clear: black), half) { encoder in
            encoder.setRenderPipelineState(pipelines.track)
            for strip in evening.pane.strips() {
                encoder.setVertexBytes(of: strip, index: Binding.list)
                encoder.setVertexBytes(of: Int32(strip.count), index: Binding.count)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * strip.count)
            }
            encoder.setRenderPipelineState(pipelines.under)
            quads(encoder, drops)
        }
        pass("Rain water", .offscreen([water], clear: black), half) { encoder in
            // Counted from the middle, so that each bead stays the same one, in the same place, when the window gets
            // wider or the canvas another size.
            let pitch = 0.021 * now.grain
            let (columns, rows) = (
                2 * (0.5 * aspect / pitch).rounded(.up) + 3, 2 * (0.5 / pitch).rounded(.up) + 3
            )
            encoder.setRenderPipelineState(pipelines.bead)
            encoder.setVertexBytes(of: SIMD4(columns, rows, pitch, 0.0062 * now.scale), index: Binding.list)
            encoder.setVertexTexture(wiped, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(columns * rows))
            encoder.setRenderPipelineState(pipelines.drop)
            quads(encoder, drops)
        }
        pass("Rain", .offscreen([scene]), view) { encoder in
            street(encoder)
            guard now.blur < 0.5 else { return }
            encoder.setRenderPipelineState(pipelines.fall)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(420 * now.fall))
        }
        pass("Rain, softer", .offscreen([soft]), view) { encoder in
            encoder.setFragmentTexture(scene, index: 0)
            encoder.drawFullscreen(pipelines.copy)
        }
        if let blit = commands.makeBlitCommandEncoder() {
            blit.label = "Rain, softer"
            blit.generateMipmaps(for: little)
            blit.generateMipmaps(for: soft)
            blit.endEncoding()
        }
        pass("Rain, mist", .offscreen([veil]), view) { encoder in
            encoder.setFragmentTexture(soft, index: 0)
            encoder.drawFullscreen(pipelines.veil)
        }
        let onto = MTLRenderPassDescriptor.offscreen([scene])
        onto.colorAttachments[0].loadAction = .load
        pass("Rain on the glass", onto, view) { encoder in
            encoder.setFragmentTextures([water, wiped, soft, little, veil], range: 0..<5)
            encoder.drawFullscreen(pipelines.glass)
        }
        finish.draw(
            frame,
            HDRFinish.Look(
                exposure: simd_smoothstep(0, 1, u.intro), bloom: 0.30 + 0.16 * max(1 - now.blur, 0),
                vignette: 0.34))
    }

    /// Two triangles for each of these.
    private func quads<Value: BitwiseCopyable>(_ encoder: any MTLRenderCommandEncoder, _ values: [Value]) {
        let most = Self.mostBytes / MemoryLayout<Value>.stride
        for start in stride(from: 0, to: values.count, by: most) {
            let some = Array(values[start..<min(start + most, values.count)])
            encoder.setVertexBytes(of: some, index: Binding.list)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: some.count)
        }
    }
}
