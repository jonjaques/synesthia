import Foundation
import Metal
import simd

/// A machine for measuring sound, photographed at night: a display with a column for every band, two needles
/// for left and right, a scope, and lamps that count the bar.
///
/// It is the instrument among the visualizers. **A bar shows its band, exactly**, and that comes before every
/// idea about the picture. `MeterBridge` moves what its instruments show, `Faceplate` says where they are,
/// and `Engraving` writes on it. The comment at the top of Bars.metal walks through the passes.
final class BarsVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. Bars.metal reads one of them itself, `kBarsPeaks`.
    enum Opt {
        static let columns = 0
        static let segments = 1
        static let peaks = 2
        static let display = 3
        static let showDesk = 4
        static let finish = 5
    }

    static let descriptor = VisualizerDescriptor(
        id: "bars",
        name: "Bars",
        tagline: "A hi-fi spectrum analyzer with needles, at night",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.10, 0.68, 0.74), SIMD3(0.55, 1.00, 0.93), SIMD3(1.00, 0.80, 0.52),
            SIMD3(1.00, 0.42, 0.14),
        ],
        energy: 0.2...1, isBright: false,
        options: [
            VisualizerOption(
                id: "columns", name: "Columns", range: 8...64, defaultValue: 40, slot: Opt.columns),
            VisualizerOption(
                id: "segments", name: "LED Segments", range: 0...40, defaultValue: 22, slot: Opt.segments),
            VisualizerOption(id: "peaks", name: "Peak Hold", range: 0...2, defaultValue: 1, slot: Opt.peaks),
            .choice(id: "display", name: "Display", choices: MeterBridge.layouts, slot: Opt.display),
            .choice(id: "finish", name: "Finish", choices: MeterBridge.finishes, slot: Opt.finish),
            .toggle(id: "deskPanel", name: "Show Desk Panel", defaultOn: true, slot: Opt.showDesk),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// As many columns as there are bands, and as many rows as a tube has steps. The shader knows it as 64.
    nonisolated static let mostRows = 64
    /// Points around the outline of a solid. Mirrored by `kBarsOutline`.
    private nonisolated static let outline = 96

    /// A part of the machine. Mirrored by `BarsSolid` in Bars.metal.
    nonisolated struct Solid: Equatable {
        /// What is stepped around its outline, in the order of `kBarsFirstRing`, and in how many parts.
        enum Profile: Int {
            case body, plate, frame, glass, knob, screw, socket
            var parts: Int { [1, 2, 5, 2, 5, 2, 4][rawValue] }
        }

        var box: SIMD4<Float>
        /// The radius of its corners, its number, how tall it is (or how high a flat one lies), and its
        /// profile.
        var shape: SIMD4<Float>

        init(
            _ box: Faceplate.Box, corner: Float, number: Int = 0, tall: Float = 0, _ profile: Profile = .body
        ) {
            self.box = box.floats
            shape = SIMD4(corner, Float(number), tall, Float(profile.rawValue))
        }

        init(_ disc: Faceplate.Disc, number: Int = 0, tall: Float = 0, _ profile: Profile = .body) {
            self.init(disc.box, corner: disc.radius, number: number, tall: tall, profile)
        }
    }

    /// All parts of a machine, which stay the same until the window or an option changes.
    nonisolated struct Machine {
        let plate: Faceplate
        let body, front, glass: [Solid]
        /// The openings: the needles and the scope. And the frames around them.
        let meters, scopes, frames: [Solid]
        let sockets, lamps, row, screws, knobs: [Solid]
        /// Where the light of a lamp lies on the metal.
        let halos: [Solid]
        /// Everything that stands on the front and throws a shadow on it. The largest first, because the
        /// front isn't drawn underneath.
        let tall: [Solid]
        /// Everything that gives off light on it, and so onto the metal, the glass and the desk. A new lamp
        /// has to be in here too. The shader knows them by their numbers: 0 is the display, 1 and 2 the
        /// needles, 3 the scope, 4 to 7 the lamps of the bar, and from 8 on those of the row.
        let lights: [Solid]
        let engraved, printed: [Engraving.Label]

        init(_ plate: Faceplate, _ engraving: Engraving, pixels: Float, rate: Double = 48_000) {
            self.plate = plate
            // The opening is smaller than its frame by what the frame's profile goes in.
            let rim: Float = 0.0118
            func within(_ box: Faceplate.Box) -> Faceplate.Box {
                Faceplate.Box(box.middle.x, box.middle.y, box.half.x - rim, box.half.y - rim)
            }
            body = [Solid(plate.plate, corner: 0.012, .body)]
            front = [Solid(plate.plate, corner: 0.010, .plate)]
            glass = [Solid(plate.display, corner: 0.012, tall: 0.015, .glass)]
            meters = plate.meters.enumerated().map { Solid(within($1), corner: 0.006, number: $0 + 1) }
            let round = plate.scope.map { [$0] } ?? []
            scopes = round.map { Solid(Faceplate.Disc($0.middle.x, $0.middle.y, $0.radius - rim), number: 3) }
            frames =
                plate.meters.map { Solid($0, corner: 0.016, tall: 0.010, .frame) }
                + round.map { Solid($0, tall: 0.010, .frame) }
            let bulbs = (0..<4).map {
                Faceplate.Disc(
                    plate.lamps.middle.x + (Float($0) - 1.5) * plate.lamps.pitch, plate.lamps.middle.y,
                    plate.lamps.radius)
            }
            sockets = bulbs.map {
                Solid(Faceplate.Disc($0.middle.x, $0.middle.y, $0.radius + 0.0038), tall: 0.007, .socket)
            }
            lamps = bulbs.enumerated().map { Solid($1, number: $0 + 4, tall: 0.003) }
            row = [Float(-1), 1].flatMap { side in
                (0..<MeterBridge.rowLamps).map {
                    let x = side * plate.rowLamp($0, of: MeterBridge.rowLamps)
                    return Solid(
                        Faceplate.Disc(plate.row.middle.x + x, plate.row.middle.y, 0.0062), number: $0 + 8,
                        tall: 0.002)
                }
            }
            let (x, y) = (plate.plate.half.x - 0.0165, plate.plate.half.y - 0.0165)
            screws = [(-x, -y), (x, -y), (-x, y), (x, y)].map {
                Solid(Faceplate.Disc($0.0, $0.1, 0.0078), number: 2, tall: 0.004, .screw)
            }
            knobs = plate.knobs.enumerated().map { Solid($1, number: $0, tall: 0.056, .knob) }
            tall = glass + frames + knobs + sockets + screws
            lights =
                [Solid(plate.field, corner: 0)] + meters + scopes
                + lamps + row
            halos = (lamps + row).map {
                var halo = $0
                halo.box += SIMD4(0, 0, 0.024, 0.030)
                halo.shape.z = 0
                return halo
            }
            let labels = engraving.labels(on: plate, pixels: pixels, rate: rate)
            (engraved, printed) = (labels.filter { $0.look.x < 0.5 }, labels.filter { $0.look.x > 0.5 })
        }
    }

    private enum Binding {
        static let frame = 3
        static let solids = 4
        static let columns = 5
        static let count = 6
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let wear: any MTLComputePipelineState
        fileprivate let matrix, fade, trace, light, lens: any MTLRenderPipelineState
        fileprivate let room, body, plate, plateTop, frame, rim, glass: any MTLRenderPipelineState
        fileprivate let meter, scope, halo, lamp, row, knob, turned, label: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ vertex: String, _ fragment: String, _ format: MTLPixelFormat = HDRFinish.format,
                samples: Int = 1,
                _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: [format],
                    samples: samples, blend: blend)
            }
            func part(
                _ vertex: String, _ fragment: String, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try pipeline(vertex, fragment, samples: BarsVisualizer.samples, blend)
            }
            let over = Blend(source: .one, destination: .oneMinusSourceAlpha)
            wear = try makeComputePipeline(device: device, library: library, function: "barsWear")
            matrix = try pipeline("fullscreenVertex", "barsMatrixFragment")
            fade = try pipeline(
                "fullscreenVertex", "barsFadeFragment", BarsVisualizer.phosphorFormat,
                Blend(source: .zero, destination: .sourceColor))
            trace = try pipeline(
                "barsTraceVertex", "barsTraceFragment", BarsVisualizer.phosphorFormat, .additive)
            light = try pipeline("barsLightVertex", "barsLightFragment")
            lens = try pipeline("fullscreenVertex", "barsLensFragment")
            room = try part("fullscreenVertex", "barsRoomFragment")
            body = try part("barsSolidVertex", "barsCaseFragment")
            plate = try part("barsSolidVertex", "barsPlateFragment")
            plateTop = try part("barsTopVertex", "barsPlateFragment")
            frame = try part("barsSolidVertex", "barsFrameFragment")
            rim = try part("barsSolidVertex", "barsRimFragment")
            glass = try part("barsTopVertex", "barsGlassFragment")
            meter = try part("barsQuadVertex", "barsMeterFragment")
            scope = try part("barsQuadVertex", "barsScopeFragment")
            halo = try part("barsQuadVertex", "barsHaloFragment", .additive)
            lamp = try part("barsQuadVertex", "barsLampFragment")
            row = try part("barsQuadVertex", "barsRowFragment", over)
            knob = try part("barsSolidVertex", "barsKnobFragment")
            turned = try part("barsTopVertex", "barsTurnedFragment")
            label = try part("barsLabelVertex", "barsLabelFragment", over)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try BarsVisualizer(self, device: device, width: width, height: height)
        }
    }

    fileprivate nonisolated static let samples = 4
    fileprivate nonisolated static let phosphorFormat = MTLPixelFormat.r16Float
    private nonisolated static let phosphorSize = 384
    private nonisolated static let wearSize = 1024

    private let device: any MTLDevice
    private let pipelines: Pipelines
    private let finish: HDRFinish
    private nonisolated(unsafe) let engraving: Engraving
    private nonisolated(unsafe) let wear: any MTLTexture
    private let matrix, phosphor, smooth, photo: OffscreenTarget
    /// The light that the front gives off, with all its smaller sizes. A very wide one gets a wider picture.
    private nonisolated(unsafe) var map: any MTLTexture
    private var machine: Machine?
    private var made: (width: Int, height: Int, hasDesk: Bool, rate: Double)?
    private var bridge = MeterBridge()

    private nonisolated static func mapWidth(_ plate: Faceplate) -> Int { plate.form == .wide ? 2048 : 1024 }

    private nonisolated static func map(width: Int, _ device: any MTLDevice) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: HDRFinish.format, width: width, height: 512, mipmapped: true)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw VisualizerError.allocationFailed("The light of Bars")
        }
        texture.label = "Light of the front"
        return texture
    }

    /// Off the main actor. It writes the letters and waits for the GPU, a few hundredths of a second.
    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        (self.device, self.pipelines) = (device, pipelines)
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        matrix = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Segments", width: Self.mostRows,
            height: Self.mostRows)
        phosphor = try OffscreenTarget(
            device: device, format: Self.phosphorFormat, label: "Phosphor", width: Self.phosphorSize,
            height: Self.phosphorSize)
        smooth = try OffscreenTarget(
            device: device, format: HDRFinish.format, samples: Self.samples, label: "Bars, all samples",
            width: width,
            height: height)
        photo = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Bars, all of it sharp", width: width,
            height: height)
        let aspect = Float(max(width, 1)) / Float(max(height, 1))
        map = try Self.map(width: Self.mapWidth(Faceplate(aspect: aspect, hasDesk: true)), device)

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: Self.wearSize, height: Self.wearSize, mipmapped: true)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let queue = device.makeCommandQueue(), let wear = device.makeTexture(descriptor: descriptor),
            let commands = queue.makeCommandBuffer(), let phosphor = phosphor.texture
        else { throw VisualizerError.allocationFailed("Bars") }
        wear.label = "Wear"
        self.wear = wear
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.setTexture(wear, index: 0)
            encoder.dispatch(pipelines.wear, width: wear.width, height: wear.height)
            encoder.endEncoding()
        }
        if let encoder = commands.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: wear)
            encoder.endEncoding()
        }
        let dark = MTLRenderPassDescriptor()
        dark.colorAttachments[0].texture = phosphor
        dark.colorAttachments[0].loadAction = .clear
        dark.colorAttachments[0].storeAction = .store
        commands.makeRenderCommandEncoder(descriptor: dark)?.endEncoding()
        commands.commit()
        engraving = try Engraving(device: device, queue: queue)
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw VisualizerError.allocationFailed("Bars") }
    }

    /// The machine for a canvas of this size and a sound with so many samples a second, which is what its
    /// scale goes by.
    private func machine(_ width: Int, _ height: Int, hasDesk: Bool, rate: Double) -> Machine {
        if let machine, let made, made == (width, height, hasDesk, rate) { return machine }
        let plate = Faceplate(aspect: Float(max(width, 1)) / Float(max(height, 1)), hasDesk: hasDesk)
        let machine = Machine(plate, engraving, pixels: Float(height), rate: rate)
        if map.width != Self.mapWidth(plate), let wider = try? Self.map(width: Self.mapWidth(plate), device) {
            map = wider
        }
        (self.machine, made) = (machine, (width, height, hasDesk, rate))
        return machine
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let machine = machine(
            width, height, hasDesk: frame.uniforms[parameter: Opt.showDesk] > 0.5,
            rate: frame.snapshot.sampleRate)
        let now = bridge.advance(frame.uniforms, frame.snapshot, on: machine.plate, now: frame.music.now)
        guard let scene = finish.scene(for: frame.target), let photo = photo.sized(width, height),
            let smooth = smooth.sized(width, height), let matrix = matrix.sized(Self.mostRows, Self.mostRows),
            let phosphor = phosphor.sized(Self.phosphorSize, Self.phosphorSize)
        else { return }
        let commands = frame.commandBuffer

        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([matrix])) {
            encoder.label = "Bars, segments"
            encoder.setFragmentInputs(MeterBridge.exact(frame.uniforms), frame.snapshot)
            encoder.setFragmentBytes(of: now, index: Binding.frame)
            encoder.setFragmentBytes(of: bridge.columns.map(\.floats), index: Binding.columns)
            encoder.setFragmentTexture(frame.music.past, index: 0)
            encoder.drawFullscreen(pipelines.matrix)
            encoder.endEncoding()
        }
        if machine.plate.scope != nil { trace(frame, onto: phosphor) }
        illuminate(frame, machine, now, matrix)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = smooth
        pass.colorAttachments[0].resolveTexture = photo
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .multisampleResolve
        if let encoder = commands.makeRenderCommandEncoder(descriptor: pass) {
            encoder.label = "Bars"
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
            encoder.setVertexBytes(of: now, index: Binding.frame)
            encoder.setFragmentBytes(of: now, index: Binding.frame)
            build(machine, encoder, matrix, phosphor)
            encoder.endEncoding()
        }
        if let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Bars, lens"
            encoder.setFragmentBytes(of: now, index: Binding.frame)
            encoder.setFragmentTexture(photo, index: 0)
            encoder.drawFullscreen(pipelines.lens)
            encoder.endEncoding()
        }
        finish.draw(frame, HDRFinish.Look(exposure: 1.0 * frame.uniforms.intro, bloom: 0.22, vignette: 0.34))
    }

    private func trace(_ frame: VisualizerFrame, onto phosphor: any MTLTexture) {
        let trace = bridge.trace(frame.snapshot, dt: frame.uniforms.dt)
        let pass = MTLRenderPassDescriptor.offscreen([phosphor])
        pass.colorAttachments[0].loadAction = .load
        guard let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Bars, scope"
        encoder.setFragmentBytes(of: trace.keep, index: 0)
        encoder.drawFullscreen(pipelines.fade)
        if trace.points.count > 1 {
            encoder.setRenderPipelineState(pipelines.trace)
            encoder.setVertexBytes(of: trace.look, index: 0)
            encoder.setVertexBytes(of: trace.points, index: 1)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: trace.points.count - 1)
        }
        encoder.endEncoding()
    }

    private func illuminate(
        _ frame: VisualizerFrame, _ machine: Machine, _ now: MeterBridge.Frame, _ matrix: any MTLTexture
    ) {
        let pass = MTLRenderPassDescriptor.offscreen(
            [map], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1))
        guard let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Bars, light"
        encoder.setRenderPipelineState(pipelines.light)
        encoder.setVertexBytes(of: now, index: Binding.frame)
        encoder.setVertexBytes(of: machine.lights, index: Binding.solids)
        encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
        encoder.setFragmentBytes(of: now, index: Binding.frame)
        encoder.setFragmentTexture(matrix, index: 0)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: machine.lights.count)
        encoder.endEncoding()
        if let encoder = frame.commandBuffer.makeBlitCommandEncoder() {
            encoder.label = "Bars, light from farther away"
            encoder.generateMipmaps(for: map)
            encoder.endEncoding()
        }
    }

    /// From the back to the front, each over what is behind it.
    private func build(
        _ machine: Machine, _ encoder: any MTLRenderCommandEncoder, _ matrix: any MTLTexture,
        _ phosphor: any MTLTexture
    ) {
        func sides(_ solids: [Solid], _ pipeline: any MTLRenderPipelineState, _ profile: Solid.Profile) {
            guard !solids.isEmpty else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(of: solids, index: Binding.solids)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (Self.outline + 1),
                instanceCount: solids.count * profile.parts)
        }
        func tops(_ solids: [Solid], _ pipeline: any MTLRenderPipelineState) {
            guard !solids.isEmpty else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(of: solids, index: Binding.solids)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: Self.outline, instanceCount: solids.count)
        }
        func quads(_ solids: [Solid], _ pipeline: any MTLRenderPipelineState) {
            guard !solids.isEmpty else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(of: solids, index: Binding.solids)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: solids.count)
        }
        func write(_ labels: [Engraving.Label]) {
            guard !labels.isEmpty else { return }
            encoder.setRenderPipelineState(pipelines.label)
            encoder.setVertexBytes(of: labels, index: Binding.solids)
            encoder.setFragmentTexture(engraving.letters, index: 0)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: labels.count)
            encoder.setFragmentTexture(map, index: 0)
        }
        encoder.setFragmentTexture(map, index: 0)
        encoder.setFragmentTexture(wear, index: 1)
        encoder.drawFullscreen(pipelines.room)

        encoder.setCullMode(.back)
        encoder.setFrontFacing(.clockwise)
        sides(machine.body, pipelines.body, .body)
        encoder.setFragmentBytes(of: machine.tall, index: Binding.solids)
        encoder.setFragmentBytes(of: Int32(machine.tall.count), index: Binding.count)
        sides(machine.front, pipelines.plate, .plate)
        encoder.setCullMode(.none)
        tops(machine.front, pipelines.plateTop)
        quads(machine.halos, pipelines.halo)

        encoder.setFragmentTexture(engraving.dial, index: 2)
        quads(machine.meters, pipelines.meter)
        encoder.setFragmentTexture(phosphor, index: 0)
        quads(machine.scopes, pipelines.scope)
        encoder.setFragmentTexture(map, index: 0)
        encoder.setCullMode(.back)
        sides(machine.frames, pipelines.frame, .frame)
        encoder.setCullMode(.none)
        quads(machine.lamps, pipelines.lamp)
        encoder.setCullMode(.back)
        sides(machine.sockets, pipelines.frame, .socket)
        sides(machine.screws, pipelines.frame, .screw)
        encoder.setCullMode(.none)
        tops(machine.screws, pipelines.turned)
        quads(machine.row, pipelines.row)
        write(machine.engraved)

        encoder.setCullMode(.back)
        sides(machine.glass, pipelines.rim, .glass)
        encoder.setCullMode(.none)
        encoder.setFragmentTexture(matrix, index: 2)
        tops(machine.glass, pipelines.glass)
        write(machine.printed)

        encoder.setCullMode(.back)
        sides(machine.knobs, pipelines.knob, .knob)
        encoder.setCullMode(.none)
        tops(machine.knobs, pipelines.turned)
    }
}
