import Foundation
import Metal

/// The Yule log: a brick hearth, a stack of split logs on iron andirons, and a
/// fire that burns on the track instead of on wood.
///
/// The picture is the television tradition — one fixed shot of a fireplace —
/// so nothing here moves except the fire and what the fire lights. Every strip
/// of the flame burns on its own slice of the spectrum: the kick and the bass
/// feed the middle, where a real fire is tallest, and the registers climb
/// outward from there, alternating sides so the two halves never mirror each
/// other. Beats throw a shower of sparks off the logs, hi-hats crackle, and the
/// room around the opening is lit by whatever the fire happens to be doing.
///
/// Two controls set color, and they answer for different things. **Flame
/// color** is the fire: natural, or the chemistry-set versions (red and green,
/// blue and silver, …). The shared **Palette** is the string lights on the
/// garland, unless Flame color is set to Match Palette, in which case it is
/// both.
///
/// What makes it read as fire rather than as a bar chart is that the flame
/// carries the music *upward*. `HearthFire` remembers the last 0.8 s of fuel
/// for every strip, and the shader looks further back in that history the
/// higher up the flame it is drawing — so a kick is a bulge that leaves the
/// logs and climbs, instead of the whole flame growing at once. A fragment
/// shader has no memory, which is why that half is simulated on the CPU, the
/// same split `BarsVisualizer` makes for its meter ballistics.
///
/// The room never moves, so it is painted into textures when the canvas changes
/// size or the decorations are switched, as what each pixel does with the light
/// that falls on it. On every frame a compute pass works out the flames at low
/// resolution, and one pass over the drawable lights the room and puts the two
/// together. Holidays.metal goes through it part by part.
final class HolidaysVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kHolidays…`
    /// constants in Holidays.metal. `optionSlotsMatchTheShaderConstants` pins
    /// the two against each other.
    private enum Opt {
        static let flameColor = 0
        static let flameHeight = 1
        static let flicker = 2
        static let sparks = 3
        static let firelight = 4
        static let decorations = 5
    }

    /// The fires on offer, in the order `hearthHue` in Holidays.metal switches
    /// on. **Append only**: a tuning persists the index, so reordering these
    /// would change the color of somebody's fire on their next launch.
    static let flameColors = [
        "Natural", "Red & Green", "Blue & Silver", "Green", "Violet", "Match Palette",
    ]

    static let descriptor = VisualizerDescriptor(
        id: "holidays",
        name: "Holidays",
        tagline: "A Yule log that burns on the music, in natural or festive colors",
        energy: 0...0.5, isBright: false, month: 12,
        options: [
            .choice(
                id: "flameColor", name: "Flame color", choices: flameColors, slot: Opt.flameColor),
            VisualizerOption(
                id: "flameHeight", name: "Flame height", range: 0.4...1.6, defaultValue: 1.0,
                slot: Opt.flameHeight),
            VisualizerOption(
                id: "flicker", name: "Flicker", range: 0.0...2.0, defaultValue: 1.0,
                slot: Opt.flicker),
            VisualizerOption(
                id: "sparks", name: "Sparks", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.sparks),
            VisualizerOption(
                id: "firelight", name: "Firelight", range: 0.3...2.0, defaultValue: 1.0,
                slot: Opt.firelight),
            .toggle(
                id: "decorations", name: "Decorations", defaultOn: true, slot: Opt.decorations),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    nonisolated struct Pipelines: VisualizerPipelines {
        // In the order they run.
        fileprivate let noiseBake, roomBake, woodBake: MTLRenderPipelineState
        fileprivate let flames: MTLComputePipelineState
        fileprivate let wall, plaster, slab, box, wood: MTLRenderPipelineState
        fileprivate let arch, stocking, wax, candle, bulb, spark: MTLRenderPipelineState

        init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func offscreen(_ fragment: String, _ formats: [MTLPixelFormat]) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormats: formats)
            }
            func opaque(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: pixelFormat)
            }
            // For something drawn over the finished picture, with the share of the
            // picture that stays: all of it for a spark, `oneMinusSourceAlpha` for
            // an edge, `oneMinusSourceColor` for light (`hearthDark` in
            // Holidays.metal), and `oneMinusSource1Color` for a shader that works
            // it out per color.
            func blended(
                _ vertex: String, _ fragment: String, over share: MTLBlendFactor
            ) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: pixelFormat, blend: Blend(source: .one, destination: share))
            }

            noiseBake = try offscreen("holidaysNoiseBake", [.rgba16Snorm])
            roomBake = try offscreen("holidaysRoomBake", [.rgba8Unorm_srgb])
            woodBake = try offscreen("holidaysWoodBake", [.rgba8Unorm_srgb, .rgba8Unorm])
            flames = try makeComputePipeline(device: device, library: library, function: "holidaysFlames")
            wall = try opaque("holidaysWallVertex", "holidaysWallFragment")
            plaster = try opaque("holidaysPlasterVertex", "holidaysPlasterFragment")
            slab = try opaque("holidaysSlabVertex", "holidaysSlabFragment")
            box = try opaque("holidaysBoxVertex", "holidaysBoxFragment")
            wood = try opaque("holidaysWoodVertex", "holidaysWoodFragment")
            stocking = try blended(
                "holidaysStockingVertex", "holidaysStockingFragment", over: .oneMinusSourceAlpha)
            arch = try blended("holidaysBoxVertex", "holidaysArchFragment", over: .oneMinusSourceAlpha)
            wax = try blended("holidaysWaxVertex", "holidaysWaxFragment", over: .oneMinusSourceColor)
            candle = try blended("holidaysCandleVertex", "holidaysCandleFragment", over: .oneMinusSourceColor)
            bulb = try blended("holidaysBulbVertex", "holidaysBulbFragment", over: .oneMinusSource1Color)
            spark = try blended("holidaysSparkVertex", "holidaysSparkFragment", over: .one)
        }

        func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try HolidaysVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let device: MTLDevice
    private let pipelines: Pipelines

    private let noiseTile, roomTarget, woodLit, woodGlow: OffscreenTarget
    /// The sheets of flame, in two textures that take turns, so that one frame's
    /// can be worked out while the last frame's are still being drawn.
    private nonisolated(unsafe) var sheets: [MTLTexture?]
    private var turn = 0

    /// What the room and the wood depend on. Everything else only changes the
    /// light on them.
    struct Bake: Equatable {
        let width: Int
        let height: Int
        let decorations: Bool

        init(_ u: VizUniforms) {
            width = max(Int(u.resolution.x), 1)
            height = max(Int(u.resolution.y), 1)
            decorations = u[parameter: Opt.decorations] > 0.5
        }
    }
    private var baked: Bake?
    private var noiseBaked = false
    private var fire = HearthFire()

    private nonisolated init(_ pipelines: Pipelines, device: MTLDevice, width: Int, height: Int) throws {
        self.device = device
        self.pipelines = pipelines
        let layout = HearthLayout(width: width, height: height)
        func target(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int
        ) throws
            -> OffscreenTarget
        {
            try OffscreenTarget(device: device, format: format, label: label, width: width, height: height)
        }
        noiseTile = try target(
            "hearth noise", .rgba16Snorm, HearthLayout.noiseSize, HearthLayout.noiseSize)
        roomTarget = try target("hearth room", .rgba8Unorm_srgb, width, height)
        woodLit = try target(
            "hearth wood", .rgba8Unorm_srgb, layout.woodSize.width, layout.woodSize.height)
        woodGlow = try target("hearth embers", .rgba8Unorm, layout.woodSize.width, layout.woodSize.height)
        sheets = (0..<2).map { _ in Self.sheet(layout.sheetSize, device) }
    }

    /// The texture for this frame's flames, at this size. Its four slices are
    /// what `holidaysFlames` writes, in 16 bits to a channel: drawn out over many
    /// pixels, the steps of 8 would show in the dark above a low fire.
    private func nextSheets(_ size: (width: Int, height: Int)) -> MTLTexture? {
        turn = (turn + 1) % sheets.count
        if let texture = sheets[turn], texture.width == size.width, texture.height == size.height {
            return texture
        }
        sheets[turn] = Self.sheet(size, device)
        return sheets[turn]
    }

    private nonisolated static func sheet(
        _ size: (width: Int, height: Int), _ device: MTLDevice
    ) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size.width
        descriptor.height = size.height
        descriptor.depth = 4
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "hearth flames"
        return texture
    }

    func draw(_ frame: VisualizerFrame) {
        let (target, commandBuffer) = (frame.target, frame.commandBuffer)
        let (uniforms, snapshot) = (frame.uniforms, frame.snapshot)
        fire.advance(uniforms: uniforms, snapshot: snapshot)

        let wanted = Bake(uniforms)
        let layout = HearthLayout(width: wanted.width, height: wanted.height)
        // Before the targets change size: a new texture is empty, and if one of
        // them can't be had, the others must not pass for baked later on.
        if baked != wanted { baked = nil }
        guard let noiseTexture = noiseTile.sized(HearthLayout.noiseSize, HearthLayout.noiseSize),
            let roomTexture = roomTarget.sized(wanted.width, wanted.height),
            let woodTexture = woodLit.sized(layout.woodSize.width, layout.woodSize.height),
            let glowTexture = woodGlow.sized(layout.woodSize.width, layout.woodSize.height),
            let sheetTexture = nextSheets(layout.sheetSize)
        else { return }

        func bake(_ pipeline: MTLRenderPipelineState, into targets: [MTLTexture]) -> Bool {
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen(targets))
            else { return false }
            encoder.setFragmentInputs(uniforms, snapshot)
            encoder.setFragmentBytes(of: layout.shader, index: 4)
            encoder.drawFullscreen(pipeline)
            encoder.endEncoding()
            return true
        }
        if !noiseBaked { noiseBaked = bake(pipelines.noiseBake, into: [noiseTexture]) }
        if baked == nil, bake(pipelines.roomBake, into: [roomTexture]),
            bake(pipelines.woodBake, into: [woodTexture, glowTexture])
        {
            baked = wanted
        }

        guard noiseBaked, baked != nil, let compute = commandBuffer.makeComputeCommandEncoder()
        else { return }
        compute.setInputs(uniforms, snapshot)
        compute.setBytes(of: fire.state, index: 3)
        compute.setBytes(of: layout.shader, index: 4)
        compute.setTextures([noiseTexture, sheetTexture], range: 0..<2)
        compute.dispatch(pipelines.flames, width: layout.sheetSize.width, height: layout.sheetSize.height)
        compute.endEncoding()

        // The target comes last, because asking for it can block until Core
        // Animation hands a drawable over.
        guard let pass = target.pass(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.setVertexInputs(uniforms, snapshot)
        encoder.setVertexBytes(of: fire.state, index: 3)
        encoder.setVertexBytes(of: layout.shader, index: 4)
        encoder.setFragmentInputs(uniforms, snapshot)
        encoder.setFragmentBytes(of: fire.state, index: 3)
        encoder.setFragmentBytes(of: layout.shader, index: 4)
        let textures = [roomTexture, sheetTexture, woodTexture, glowTexture]
        encoder.setFragmentTextures(textures, range: 0..<textures.count)

        // Every part of the picture is a grid, drawn a strip to an instance.
        func mesh(_ pipeline: MTLRenderPipelineState, columns: Int, rows: Int, from first: Int = 0) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (columns + 1),
                instanceCount: rows, baseInstance: first)
        }
        func quads(_ pipeline: MTLRenderPipelineState, _ count: Int) {
            mesh(pipeline, columns: 1, rows: count)
        }
        mesh(pipelines.wall, columns: layout.columns, rows: HearthLayout.wallRows)
        mesh(pipelines.plaster, columns: layout.columns, rows: HearthLayout.plasterRows)
        mesh(pipelines.slab, columns: layout.columns, rows: HearthLayout.slabRows)
        mesh(pipelines.box, columns: HearthLayout.boxColumns, rows: HearthLayout.boxRows)
        mesh(pipelines.wood, columns: HearthLayout.woodColumns, rows: HearthLayout.woodRows)
        mesh(pipelines.arch, columns: HearthLayout.boxColumns, rows: 1, from: HearthLayout.boxRows)
        if wanted.decorations {
            mesh(
                pipelines.stocking, columns: HearthLayout.stockingColumns,
                rows: layout.stockings * HearthLayout.stockingRows)
            quads(pipelines.wax, HearthLayout.candles)
            quads(pipelines.candle, HearthLayout.candles)
            mesh(pipelines.bulb, columns: 3, rows: layout.bulbs)
        }
        // At zero the quads would all be degenerate, so don't draw them.
        if uniforms[parameter: Opt.sparks] > 0.01 { quads(pipelines.spark, HearthFire.sparkCount) }
        encoder.endEncoding()
    }
}

/// Where the fireplace lands on a canvas, and how finely everything is cut up.
///
/// The edges of the opening and of the slab are moved to the edges of pixels, so
/// that a baked texel and the triangles that read it can't disagree about which
/// side it is on. Even ones, counted from the top left, because the GPU shades
/// pixels in blocks of 2×2 and shades a block twice if an edge cuts it.
nonisolated struct HearthLayout {
    /// What the shaders need of it. Must match `HearthLayout` in Holidays.metal.
    struct Shader {
        /// The canvas pixel at the top left of the wood bake.
        var woodOrigin: SIMD2<Float>
        /// Half the width of the opening, in screen heights.
        var halfWidth: Float
        /// Height of the line between the slab and the wall.
        var floorY: Float
        /// Height of the line on the lip of the mantel where the candles' light
        /// begins.
        var shelfY: Float
        var columns: Float
        /// How far apart the stockings hang, and the string lights.
        var hookSpacing: Float = 0.20
        var bulbSpacing: Float = 0.0575
    }
    let shader: Shader
    /// Pixels the wood bake covers: the opening, from the slab to just above
    /// the andirons.
    let woodSize: (width: Int, height: Int)
    /// Texels in each of the flames' textures. Flames are drawn out upward, so
    /// they need fewer rows than columns.
    let sheetSize: (width: Int, height: Int)
    /// Cells across the room.
    let columns: Int
    /// Enough of each to fill the canvas; the shaders drop what falls outside.
    let stockings: Int
    let bulbs: Int

    // How the meshes are cut up, mirroring the `kHearth…Rows` and `…Columns`
    // constants in Holidays.metal.
    static let wallRows = 17
    static let plasterRows = 8
    static let slabRows = 16
    static let boxColumns = 32
    static let boxRows = 8
    static let woodColumns = 64
    static let woodRows = 8
    static let stockingColumns = 4
    static let stockingRows = 8
    static let candles = 6
    // Heights in the design. The first three mirror `kHearthFloor`,
    // `kHearthWoodTop` and `kHearthTop`.
    static let floorLine: Float = 0.155
    static let woodTop: Float = 0.394
    static let archTop: Float = 0.69
    static let shelfLine: Float = 0.863
    /// Texels along each side of the tile of noise the flames are cut from. It
    /// holds 32 cells of noise each way, and hardware filtering needs a good
    /// number of texels to a cell.
    static let noiseSize = 512

    init(width: Int, height: Int) {
        let w = Float(max(width, 1))
        let h = Float(max(height, 1))
        let aspect = w / h
        func even(_ pixels: Float) -> Float { 2 * (pixels / 2).rounded() }
        // The opening shrinks to fit a tall window.
        let right = even(w / 2 + min(max(0.5 * aspect - 0.045, 0.12), 0.50) * h)
        let slab = h - even(h - Self.floorLine * h)
        let woodTop = (Self.woodTop * h).rounded(.up) + 2
        columns = Int((aspect / 0.0178).rounded(.up))
        shader = Shader(
            woodOrigin: SIMD2(w - right, h - woodTop), halfWidth: (right - w / 2) / h, floorY: slab / h,
            shelfY: 1 - even(h - Self.shelfLine * h) / h, columns: Float(columns))
        woodSize = (max(Int(2 * right - w), 1), max(Int(woodTop - slab), 1))
        // Texels to a screen height: `fewest`, or more on a canvas so tall that one
        // would be drawn out over more than `stretch` pixels, because then the
        // outlines of the flames show steps. Never more of them than pixels, nor
        // than the 2048 that fit in a 3D texture.
        func texels(_ fewest: Float, stretch: Float) -> Float { min(max(fewest, h / stretch), h, 2048) }
        sheetSize = (
            max(Int((2 * shader.halfWidth * texels(450, stretch: 4)).rounded(.up)), 1),
            max(Int(((Self.archTop - shader.floorY) * texels(360, stretch: 5)).rounded(.up)), 1)
        )
        stockings = 2 * (Int(max(aspect / 2 - shader.halfWidth, 0) / shader.hookSpacing) + 1)
        bulbs = Int((aspect / shader.bulbSpacing).rounded(.up)) + 4
    }
}

/// Everything about the fire that needs memory between frames, advanced once
/// per frame and handed to the shader as one small float array.
///
/// A plain value that takes its clock from `VizUniforms.dt`, so the tests can
/// run it without a GPU.
nonisolated struct HearthFire {
    /// Strips across the fire, left to right.
    static let laneCount = 16
    /// Samples of fuel history kept per strip, and how far apart they are:
    /// 48 at 60 Hz is 0.8 s, a little longer than the tallest flame takes to
    /// climb at normal speed (`holidaysFlames` floors the climb rate so that it
    /// still about covers the flame at the slowest). Sampled on a fixed tick
    /// rather than once per frame, or the music would climb twice as fast on a
    /// 120 Hz display.
    static let historySteps = 48
    static let tick: Float = 1.0 / 60
    /// Showers in flight at once, for beats and for hi-hats separately — in one
    /// shared ring a busy hi-hat would keep evicting the beat's sparks while
    /// they were still rising.
    static let burstsPerKind = 4
    /// The slowest a shower may burn, whatever the Speed slider says. Below
    /// this a steady beat laps its ring while the first shower is still
    /// bright, and every spark in it blinks out at once.
    static let slowestShower: Float = 0.5
    /// Sparks per kind. Mirrored by the `kHearthSparks…` constants in
    /// Holidays.metal, which split the instance index up the same way.
    static let ambientSparks = 48
    static let sparksPerBeat = 36
    static let sparksPerCrackle = 10
    static let sparkCount = ambientSparks + burstsPerKind * (sparksPerBeat + sparksPerCrackle)

    /// The clock wraps here. The shaders' noise repeats every 256 cells, and every
    /// 32 in the tile the flames are cut from. Everything scrolls through it at a
    /// rate that makes 1024 a whole number of repeats, so the wrap is invisible.
    /// Without it a fire left burning all evening would run the noise out of float
    /// precision and turn to static — and a Yule log is exactly the thing that
    /// gets left burning all evening.
    static let clockPeriod: Float = 1024

    /// Offsets into `state`, in floats. Mirrored by the `kHearth…` constants in
    /// Holidays.metal — the two must stay in sync.
    enum Slot {
        /// `historySteps` rows of `laneCount` strips, newest row first.
        static let fuel = 0
        /// Eight showers of (age, seed, strength, origin x): four beats, then
        /// four crackles.
        static let bursts = HearthFire.historySteps * HearthFire.laneCount
        static let clock = bursts + 2 * HearthFire.burstsPerKind * 4
        /// How far the clock has run past the newest history row, in ticks.
        static let phase = clock + 1
        /// The Pulse, smoothed, 0…1.
        static let flare = clock + 2
        /// How much light the whole fire is giving off, 0…~1.3.
        static let glow = clock + 3
        /// How hot the coals are, 0…1; slow, so they stay lit between phrases.
        static let embers = clock + 4
        /// Where the fire's weight sits, −1 (left) … 1 (right).
        static let lean = clock + 5
        /// How fast the clock runs, see `pace`.
        static let pace = clock + 6
        static let count = clock + 7
    }

    private(set) var state = [Float](repeating: 0, count: Slot.count)
    private var lanes = [Float](repeating: 0, count: laneCount)
    /// Each strip's own slow average, so a hit is measured against what that
    /// strip has been doing rather than against silence.
    private var averages = [Float](repeating: 0, count: laneCount)
    private var sinceTick: Float = 0
    private var nextBeat = 0
    private var nextCrackle = 0
    private var showers: Float = 0

    init() {
        // No shower has happened yet; age 0 would draw one on the first frame.
        for burst in 0..<(2 * Self.burstsPerKind) {
            state[Slot.bursts + burst * 4] = Self.burstLifetime
        }
    }

    /// How fast the flames burn for what the Speed slider says. Above 1 it only
    /// adds a fifth: every tongue that passes a spot lights it once and leaves it
    /// dark once, and at three times the pace the whole fire flashed, ten times a
    /// second and more. The sparks take the slider at its word.
    static func pace(_ speed: Float) -> Float { speed < 1 ? max(speed, 0) : 1 + 0.2 * (speed - 1) }

    /// Past this age every spark in a shower has burnt out.
    static let burstLifetime: Float = 10

    /// Which slice of the spectrum strip `lane` burns: 0 is the bass, 15 the
    /// top. The bass sits in the middle and each register up alternates sides,
    /// so the fire keeps a fire's silhouette without being symmetrical.
    static func register(ofLane lane: Int) -> Int {
        let middle = laneCount / 2
        return lane >= middle ? (lane - middle) * 2 : (middle - 1 - lane) * 2 + 1
    }

    mutating func advance(uniforms u: VizUniforms, snapshot: AudioSnapshot) {
        let dt = min(max(u.dt, 0), 0.1)
        let calm = u.reduceMotion > 0.5

        // Integrated rather than `time * speed`, so moving the Speed slider
        // changes how fast the fire burns without jumping it to another frame.
        state[Slot.pace] = Self.pace(u.speed)
        state[Slot.clock] = (state[Slot.clock] + dt * state[Slot.pace])
            .truncatingRemainder(dividingBy: Self.clockPeriod)

        advanceFuel(uniforms: u, snapshot: snapshot, dt: dt, calm: calm)
        advanceShowers(uniforms: u, dt: dt, calm: calm)

        // Slow followers. The host has already damped `beat`, `level` and
        // friends when Reduce Motion is on.
        follow(Slot.flare, u.beat, dt: dt, rise: 0.02, fall: 0.22)
        let burning = lanes.reduce(0, +) / Float(Self.laneCount)
        follow(Slot.glow, 0.75 * burning + 0.45 * u.level + 0.25 * u.beat, dt: dt, rise: 0.05, fall: 0.25)
        follow(Slot.embers, min(1, u.level * 0.8 + u.subBass * 0.5), dt: dt, rise: 0.6, fall: 3.0)

        var weight: Float = 0.001
        var moment: Float = 0
        for lane in 0..<Self.laneCount {
            let x = (Float(lane) + 0.5) / Float(Self.laneCount) * 2 - 1
            weight += lanes[lane]
            moment += lanes[lane] * x
        }
        follow(Slot.lean, moment / weight, dt: dt, rise: 0.2, fall: 0.2)
    }

    private mutating func advanceFuel(
        uniforms u: VizUniforms, snapshot: AudioSnapshot, dt: Float, calm: Bool
    ) {
        // The per-band data has no damped copy in the uniforms, so Reduce
        // Motion slows the envelope here: the flames still follow the music,
        // as a swell rather than a jump.
        let attack = 1 - exp(-dt / (calm ? 0.45 : 0.025))
        let release = 1 - exp(-dt / (calm ? 0.90 : 0.20))
        let drift = 1 - exp(-dt / 1.6)
        let bandsPerLane = AudioSnapshot.bandCount / Self.laneCount

        for lane in 0..<Self.laneCount {
            let register = Self.register(ofLane: lane)
            var sum: Float = 0
            var peak: Float = 0
            for band in (register * bandsPerLane)..<((register + 1) * bandsPerLane) {
                sum += snapshot.bands[band]
                peak = max(peak, snapshot.bands[band])
            }
            // Music is pink: tilt the top of the spectrum up or the outer
            // flames never leave the logs.
            let pitch = Float(register) / Float(Self.laneCount - 1)
            let energy = (0.4 * sum / Float(bandsPerLane) + 0.6 * peak) * (1 + 0.45 * pitch) * u.sensitivity
            averages[lane] += (energy - averages[lane]) * drift
            // A dense mix sits near the top of every band. Weighting the change
            // over the level is what keeps the flames dancing through it.
            let push = u.beat * max(0, 1 - pitch * 2.2) * 0.45
            let target = min(1.35, 0.55 * energy + 1.7 * max(0, energy - averages[lane]) + push)
            lanes[lane] += (target - lanes[lane]) * (target > lanes[lane] ? attack : release)
        }

        sinceTick += dt
        let ticks = Int(sinceTick / Self.tick)
        sinceTick -= Float(ticks) * Self.tick
        if ticks > 0 {
            // Rows move toward the old end; a slow frame fills the gap it left
            // with copies of the newest row.
            let rows = min(ticks, Self.historySteps)
            let shift = rows * Self.laneCount
            for index in stride(from: Slot.bursts - 1, through: shift, by: -1) {
                state[index] = state[index - shift]
            }
            for row in 0..<rows {
                for lane in 0..<Self.laneCount {
                    state[Slot.fuel + row * Self.laneCount + lane] = lanes[lane]
                }
            }
        }
        state[Slot.phase] = sinceTick / Self.tick
    }

    private mutating func advanceShowers(uniforms u: VizUniforms, dt: Float, calm: Bool) {
        let pace = max(u.speed, Self.slowestShower)
        for burst in 0..<(2 * Self.burstsPerKind) {
            let slot = Slot.bursts + burst * 4
            state[slot] = min(state[slot] + dt * pace, Self.burstLifetime)
        }
        // A shower is a flash by construction and there is nothing in it to
        // damp, so Reduce Motion leaves only the embers that drift up anyway.
        guard !calm else { return }
        if u.beatHit > 0.5 {
            ignite(nextBeat, strength: min(1.2, 0.5 + 0.7 * u.bass * u.sensitivity), spread: 0.30)
            nextBeat = (nextBeat + 1) % Self.burstsPerKind
        }
        if u.trebleHit > 0.5 {
            ignite(
                Self.burstsPerKind + nextCrackle,
                strength: min(1, 0.4 + 0.8 * u.treble * u.sensitivity), spread: 0.62)
            nextCrackle = (nextCrackle + 1) % Self.burstsPerKind
        }
    }

    private mutating func ignite(_ burst: Int, strength: Float, spread: Float) {
        // Wrapped so the seed stays an exact integer; the golden-ratio step
        // scatters consecutive showers along the logs without a generator.
        showers = (showers + 1).truncatingRemainder(dividingBy: 4096)
        let slot = Slot.bursts + burst * 4
        state[slot] = 0
        state[slot + 1] = showers
        state[slot + 2] = strength
        state[slot + 3] = ((showers * 0.618_034).truncatingRemainder(dividingBy: 1) * 2 - 1) * spread
    }

    /// One-pole follower with separate time constants up and down.
    private mutating func follow(_ slot: Int, _ target: Float, dt: Float, rise: Float, fall: Float) {
        let value = state[slot]
        state[slot] = value + (target - value) * (1 - exp(-dt / (target > value ? rise : fall)))
    }
}
