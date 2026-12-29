import Metal
import simd

/// A fire in a fireplace on Christmas Eve, with lights in the garland above it, a tree beside it, and snow outside.
///
/// `HearthRoom` has painted the room, `HearthGas` burns, and `HearthFire` says how, by the music. Holidays.metal puts
/// them together, frame by frame, and goes through it part by part.
final class HolidaysVisualizer: Visualizer {
    /// Mirrored by `HearthFrame` in Holidays.metal.
    struct Frame {
        var canvas: HearthRoom.View
        var plate: HearthRoom.View
        var flames = HearthGas.view
        var logs: [8 of SIMD4<Float>]
        var wires: [4 of SIMD4<Float>]
        var candles: SIMD4<Float>
        var wave: SIMD2<Float>
        var glow: Float
        var swell: Float
        var time: Float
        var pixel: Float
    }

    /// The slots, mirrored by the `kHolidays…` constants in Holidays.metal where a shader reads them.
    private enum Slot {
        static let flameColor = 0
        static let flameHeight = 1
        static let snow = 2
        static let sparks = 3
        static let decorations = 5
    }

    /// In the order of `hearthHue` in Holidays.metal. Settings store the index, so a new one goes at the end.
    static let flameColors = [
        "Natural", "Red & Green", "Blue & Silver", "Green", "Violet", "Match Palette",
    ]

    /// The four wires of the chain, as one buys them.
    private static let bulbs: [SIMD3<Float>] = [
        [1.00, 0.16, 0.10], [1.00, 0.66, 0.14], [0.10, 0.82, 0.24], [0.16, 0.42, 1.00], [1.00, 0.16, 0.10],
    ]

    static let descriptor = VisualizerDescriptor(
        id: "holidays",
        name: "Holidays",
        tagline: "A log fire on Christmas Eve, with lights that run to the beat",
        palette: Palettes.own, ownColors: bulbs, energy: 0...0.5, isBright: false, month: 12,
        options: [
            .choice(id: "flameColor", name: "Flame Color", choices: flameColors, slot: Slot.flameColor),
            VisualizerOption(
                id: "flameHeight", name: "Flame Height", range: 0.4...1.6, defaultValue: 1.0,
                slot: Slot.flameHeight),
            VisualizerOption(
                id: "sparks", name: "Sparks", range: 0.0...2.0, defaultValue: 1.0, slot: Slot.sparks),
            VisualizerOption(
                id: "snow", name: "Snow", range: 0.0...1.6, defaultValue: 1.0, slot: Slot.snow),
            .toggle(id: "decorations", name: "Decorations", defaultOn: true, slot: Slot.decorations),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let paint: any MTLComputePipelineState
        fileprivate let gas: HearthGas.Pipelines
        fileprivate let room, spark, candle: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ vertex: String, _ fragment: String, _ blend: Blend?
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: HDRFinish.format, blend: blend)
            }
            paint = try makeComputePipeline(device: device, library: library, function: "holidaysRoom")
            gas = try HearthGas.Pipelines(device: device, library: library)
            room = try pipeline("fullscreenVertex", "holidaysRoomFragment", nil)
            spark = try pipeline("holidaysSparkVertex", "holidaysSparkFragment", .additive)
            candle = try pipeline("holidaysCandleVertex", "holidaysCandleFragment", .additive)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try HolidaysVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private let room: HearthRoom
    private let gas: HearthGas
    private var fire = HearthFire()
    /// Seconds, for the snow and whatever else drifts by itself. `u.time` goes on for as long as the window is open, and
    /// after a day a Float moves the snow by whole pixels. This one starts over after five hours, and then the snow
    /// jumps once. The colors of a fire in Match Palette don't, because by then they have gone around 216 times.
    private var clock = 0.0

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        room = try HearthRoom(pipelines.paint, device: device, width: width, height: height)
        gas = try HearthGas(pipelines.gas, device: device)
    }

    func draw(_ frame: VisualizerFrame) {
        let (u, commands) = (frame.uniforms, frame.commandBuffer)
        guard let scene = finish.scene(for: frame.target) else { return }
        let isDecorated = u[parameter: Slot.decorations] > 0.5
        room.keepUp(width: scene.width, height: scene.height, isDecorated: isDecorated, commands)
        let steps = fire.go(
            u, frame.snapshot, sparks: u[parameter: Slot.sparks], height: u[parameter: Slot.flameHeight])
        gas.go(steps, commands)
        gas.light(u.dt, commands)

        let (look, canvas) = (fire.look, HearthRoom.View(width: scene.width, height: scene.height))
        let colors = Self.colors(look, u)
        var wires = [4 of SIMD4<Float>](repeating: SIMD4(repeating: 0))
        for wire in 0..<4 { wires[wire] = SIMD4(colors[wire], look.wires[wire]) }
        clock = (clock + Double(u.dt)).truncatingRemainder(dividingBy: 5 * 3600)
        let scenery = Frame(
            canvas: canvas, plate: room.shown.view, logs: look.logs, wires: wires,
            candles: isDecorated ? look.candles : SIMD4(repeating: 0), wave: look.wave, glow: look.glow,
            swell: look.swell, time: Float(clock), pixel: canvas.size.y / Float(scene.height))
        gas.look(scenery, u, hasBurned: !steps.isEmpty, commands)

        guard let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([scene])) else { return }
        encoder.label = "Hearth"
        encoder.setFragmentInputs(u, frame.snapshot)
        encoder.setFragmentBytes(of: scenery, index: 3)
        encoder.setFragmentBuffer(gas.lamps, offset: 0, index: 4)
        encoder.setFragmentTextures(
            room.shown.textures + [gas.flames, gas.front, gas.even, gas.wood, gas.bed], range: 0..<10)
        encoder.drawFullscreen(pipelines.room)

        encoder.setVertexBytes(of: u, index: 0)
        encoder.setVertexBytes(of: scenery, index: 3)
        encoder.setVertexBuffer(gas.sparks, offset: 0, index: 4)
        encoder.setRenderPipelineState(pipelines.spark)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: HearthFire.sparkCount)
        if isDecorated {
            encoder.setRenderPipelineState(pipelines.candle)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 4)
        }
        encoder.endEncoding()
        finish.draw(frame, HDRFinish.Look(bloom: 0.30, vignette: 0.24, mildness: 0.45))
    }

    /// The color of each of the four wires, as light.
    static func colors(_ look: HearthFire.Look, _ u: VizUniforms) -> [SIMD3<Float>] {
        let (now, before) = (colors(of: look.scheme, u), colors(of: look.former, u))
        return (0..<4).map { simd_mix(before[$0], now[$0], SIMD3(repeating: look.turned)) }
    }

    private static func colors(of scheme: Int, _ u: VizUniforms) -> [SIMD3<Float>] {
        /// Where in the Palette the four are, and how much of them is white: warm in the even ones and cool in the odd
        /// ones, or one couldn't tell the wires of a white chain apart.
        let (places, white): ([Float], [Float]) =
            switch scheme & 3 {
            case 0: ([0, 0.25, 0.5, 0.75], [0, 0])
            case 1: ([0.25, 0.75, 0.25, 0.75], [0.72, 0.80])
            case 2: ([0, 0.5, 0, 0.5], [0, 0])
            default: ([0.75, 0.25, 0.75, 0.25], [0.1, 0.1])
            }
        let whites = [SIMD3<Float>(1, 0.58, 0.24), SIMD3<Float>(0.62, 0.80, 1)]
        let wave = u.paletteWave
        func color(_ place: Float) -> SIMD3<Float> {
            simd_clamp(wave.color(place), SIMD3(repeating: 0.004), SIMD3(repeating: 1))
        }
        return places.enumerated().map { wire, place in
            // Most Palettes are dark somewhere, and no bulb is. There it takes the color across from it, like the fire
            // in `hearthHue`.
            let near = color(place), across = color(place + 0.5)
            let one = simd_mix(across, near, SIMD3(repeating: simd_smoothstep(0.25, 0.6, near.max())))
            let light = simd_mix(
                one * one, scheme & 3 == 1 ? whites[wire & 1] : whites[0], SIMD3(repeating: white[wire & 1]))
            let most = light.max()
            return light / most * max(most, 0.6)
        }
    }
}
