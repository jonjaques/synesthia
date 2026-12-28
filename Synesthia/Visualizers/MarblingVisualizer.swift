import Foundation
import Metal
import Synchronization
import simd

/// Marbled paper. Paint falls into a bath on every beat and pushes aside what is there, and a comb that is
/// drawn through it bar by bar makes feathers and peacocks' eyes of it.
final class MarblingVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. The shader reads only `grain` itself.
    enum Opt {
        static let drops = 0
        static let comb = 1
        static let grain = 2
        static let paper = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "marbling",
        name: "Marbling",
        tagline: "Paint on water, dropped on the beat and combed",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.15, 0.25, 0.58), SIMD3(0.90, 0.40, 0.28), SIMD3(0.92, 0.68, 0.24),
            SIMD3(0.10, 0.50, 0.50),
        ],
        energy: 0.2...0.8, isBright: true,
        options: [
            VisualizerOption(
                id: "drops", name: "Drop Size", range: 0.6...1.5, defaultValue: 1.0, slot: Opt.drops),
            VisualizerOption(id: "comb", name: "Comb", range: 0.0...1.6, defaultValue: 1.0, slot: Opt.comb),
            VisualizerOption(
                id: "grain", name: "Grain", range: 0.0...2.5, defaultValue: 1.0, slot: Opt.grain),
            .choice(
                id: "paper", name: "Paper", choices: ["Cream", "White", "Blue", "Kraft"], slot: Opt.paper),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Which paint, which are next to it and where the edges run.
    private nonisolated static let sheetFormat = MTLPixelFormat.r32Uint
    private nonisolated static let paperSize = 1024
    /// Frames that can be on their way to the display at once, and one more.
    private nonisolated static let turns = 4
    private nonisolated static let mostOps = 512
    /// How far beyond the page the sheet goes, because combs pull paint in from there.
    private nonisolated static let margin: Float = 0.26
    /// So many texels of a sheet can say which paint is at each of sixteen places, as in Marbling.metal. In
    /// the test songs 1 to 2 % of them did, and a small window can have more.
    private nonisolated static let closeUps = 1 << 20
    /// A threadgroup of the sheet is so many texels wide and high.
    private nonisolated static let crew = 16
    /// Pixels from one knot of the net to the next, as in Marbling.metal.
    private nonisolated static let mesh = 4
    /// Seconds that a sheet takes.
    private nonisolated static let sheetTakes: Float = 0.7
    /// The pages that it can open with. Nobody should get to know the first one by heart, and what falls on
    /// it afterwards is another one each time as well. How much that flashes is a matter of chance, so all of
    /// these have been looked at and measured. The tool and the tests always get the first.
    nonisolated static let openings = 0..<12

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let sheet: any MTLComputePipelineState
        fileprivate let paper: any MTLComputePipelineState
        fileprivate let net: any MTLComputePipelineState
        fileprivate let show: any MTLRenderPipelineState

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            sheet = try makeComputePipeline(device: device, library: library, function: "marblingSheetKernel")
            paper = try makeComputePipeline(device: device, library: library, function: "marblingPaperKernel")
            net = try makeComputePipeline(device: device, library: library, function: "marblingNetKernel")
            show = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "marblingShowFragment", pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            let isDealt = Dealing.isOn.load(ordering: .relaxed)
            return try prepare(
                opening: isDealt ? .random(in: MarblingVisualizer.openings) : 0, device: device, width: width,
                height: height)
        }

        func prepare(opening: Int, device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try MarblingVisualizer(self, opening: opening, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    /// The one that is shown, and the one that is drawn meanwhile.
    private let sheets: [OffscreenTarget]
    /// What the texels say that see more than two edges, and how many of those there are so far.
    private nonisolated(unsafe) let closeUps: [any MTLBuffer]
    private nonisolated(unsafe) let taken: [any MTLBuffer]
    private let paper: OffscreenTarget
    /// Where on the sheet every fourth pixel looks.
    private let net: OffscreenTarget
    /// What has been done to the bath, and as much of it as is on the next sheet.
    private nonisolated(unsafe) let lists: [any MTLBuffer]
    private nonisolated(unsafe) let sheetLists: [any MTLBuffer]
    private(set) var bath: MarblingBath
    private(set) var table = MarblingTable()
    private var rise = Rise()
    private var turn = 0
    private var shown = 0
    /// Half of what each sheet covers of the page that it was drawn for.
    private var covers: [SIMD2<Float>]
    /// The next row of the sheet that is being drawn, and whether that was the last one.
    private var row = 0
    private var isDrawn = false

    private nonisolated init(
        _ pipelines: Pipelines, opening: Int, device: any MTLDevice, width: Int, height: Int
    ) throws {
        self.pipelines = pipelines
        let resolution = SIMD2(Float(max(width, 1)), Float(max(height, 1)))
        let (size, covers) = Self.sheet(for: resolution)
        sheets = try (0..<2).map { _ in
            try OffscreenTarget(
                device: device, format: Self.sheetFormat, usage: [.shaderRead, .shaderWrite],
                label: "Marbling sheet", width: size.x, height: size.y)
        }
        self.covers = [covers, covers]
        paper = try OffscreenTarget(
            device: device, format: .rgba8Unorm, usage: [.shaderRead, .shaderWrite], label: "Marbling paper",
            width: Self.paperSize, height: Self.paperSize)
        let knots = Self.knots(width, height)
        net = try OffscreenTarget(
            device: device, format: .rgba32Uint, usage: [.shaderRead, .shaderWrite], label: "Marbling net",
            width: knots.x, height: knots.y)
        let length = Self.mostOps * MemoryLayout<MarblingBath.Op>.stride
        func buffers() -> [any MTLBuffer] {
            (0..<Self.turns).compactMap { _ in device.makeBuffer(length: length, options: .storageModeShared)
            }
        }
        (lists, sheetLists) = (buffers(), buffers())
        closeUps = (0..<2).compactMap { _ in
            device.makeBuffer(length: Self.closeUps * 8, options: .storageModePrivate)
        }
        taken = (0..<2).compactMap { _ in device.makeBuffer(length: 4, options: .storageModeShared) }
        // The first frame has a finished sheet, which was marbled here.
        var bath = MarblingBath(opening: opening)
        bath.rehearse(resolution)
        guard lists.count + sheetLists.count == 2 * Self.turns, closeUps.count + taken.count == 4,
            let first = sheets[0].texture, let paper = paper.texture,
            let commands = device.makeCommandQueue()?.makeCommandBuffer(),
            let encoder = commands.makeComputeCommandEncoder(), bath.beginSheet()
        else { throw VisualizerError.allocationFailed("Marbling") }
        encoder.setTexture(paper, index: 0)
        encoder.dispatch(pipelines.paper, width: Self.paperSize, height: Self.paperSize)
        let count = Self.write(bath.sheetOps, to: sheetLists[0])
        Self.draw(
            encoder, pipelines.sheet, count, sheetLists[0], covers: covers, onto: first, closeUps[0],
            taken[0],
            rows: 0..<first.height)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else {
            throw VisualizerError.allocationFailed("Marbling's first sheet")
        }
        bath.endSheet()
        self.bath = bath
    }

    /// Half of the page that is on the sheet that is shown, and whether some of it isn't.
    var covered: SIMD2<Float> { covers[shown] }
    var isOutgrown: Bool { any(bath.half .> covered) }

    /// How large a sheet is in texels for a canvas of this size, and half of what it covers.
    private nonisolated static func sheet(
        for resolution: SIMD2<Float>
    ) -> (size: SIMD2<Int>, covers: SIMD2<Float>) {
        let shorter = min(resolution.x, resolution.y)
        let covers = resolution / shorter + margin
        // The edges on it are lines and not steps, so a very large canvas can do with fewer texels.
        let scale = min(shorter, 1800) / 2
        let size = SIMD2(Int((2 * covers.x * scale).rounded()), Int((2 * covers.y * scale).rounded()))
        return (size, covers)
    }

    private nonisolated static func knots(_ width: Int, _ height: Int) -> SIMD2<Int> {
        SIMD2((width + mesh - 1) / mesh + 1, (height + mesh - 1) / mesh + 1)
    }

    /// Says how many there was room for, which is all of them.
    private nonisolated static func write(_ ops: [MarblingBath.Op], to buffer: any MTLBuffer) -> Int {
        ops.prefix(mostOps).withUnsafeBytes { bytes in
            if let from = bytes.baseAddress {
                buffer.contents().copyMemory(from: from, byteCount: bytes.count)
            }
        }
        return min(ops.count, mostOps)
    }

    private nonisolated static func draw(
        _ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState,
        _ count: Int, _ list: any MTLBuffer, covers: SIMD2<Float>, onto sheet: any MTLTexture,
        _ closeUps: any MTLBuffer, _ taken: any MTLBuffer, rows: Range<Int>
    ) {
        encoder.label = "Marbling sheet"
        var frame = MarblingBath.Frame()
        frame.live = Float(count)
        encoder.setBytes(of: frame, index: 0)
        encoder.setBuffer(list, offset: 0, index: 1)
        encoder.setBytes(of: UInt32(rows.lowerBound), index: 2)
        encoder.setBytes(of: covers, index: 3)
        encoder.setBuffer(closeUps, offset: 0, index: 4)
        encoder.setBuffer(taken, offset: 0, index: 5)
        encoder.setTexture(sheet, index: 0)
        encoder.setComputePipelineState(pipeline)
        // A `MarblingTexel`, its close-up and a line on the list for each of them.
        let all = crew * crew
        encoder.setThreadgroupMemoryLength(all * 96, index: 0)
        encoder.setThreadgroupMemoryLength(all * 8, index: 1)
        encoder.setThreadgroupMemoryLength(all * 2, index: 2)
        encoder.dispatchThreads(
            MTLSize(width: sheet.width, height: rows.count, depth: 1),
            threadsPerThreadgroup: MTLSize(width: crew, height: crew, depth: 1))
    }

    static func moment(_ u: VizUniforms, bands: [Float], beats: Double, isRise: Bool) -> MarblingBath.Moment {
        MarblingBath.Moment(
            resolution: u.resolution, dt: u.dt, beat: u.beat, isBeat: u.beatHit > 0.5,
            isHat: u.trebleHit > 0.5, hasClock: u.clockConfidence > 0,
            beatPhase: u.beatPhase, beatInBar: Int(u.beatInBar), beatsPerBar: Int(u.beatsPerBar),
            bar: Int(u.bar),
            bpm: u.bpm, energy: u.energy, build: u.build, sinceDrop: u.sinceDrop, toDrop: u.toDrop,
            isRise: isRise, section: Int(u.section), speed: u.speed, isCalm: u.reduceMotion > 0.5,
            drops: u.p0, comb: u.p1, bands: bands.map { HorizonFlight.heard($0, u) }, beats: beats)
    }

    func draw(_ frame: VisualizerFrame) {
        let u = frame.uniforms, commands = frame.commandBuffer
        if isDrawn {
            bath.endSheet()
            (shown, isDrawn) = (1 - shown, false)
        }
        let isRise = rise.comes(u, u.dt) && u.clockConfidence == 0
        bath.advance(
            Self.moment(u, bands: frame.snapshot.bands, beats: frame.music.beats, isRise: isRise))

        let next = 1 - shown
        // Every pixel beyond the sheet goes down the whole list, which costs eight times as much as the
        // others do. So a window that has outgrown it gets another one at once, whether something has come to
        // rest or not, and doesn't wait for one that is no larger. While somebody drags its corner, though,
        // each has to be finished, or there would be none until they let go.
        if isOutgrown, bath.inNext == nil || !any(covers[next] .> covered) { bath.abandonSheet() }
        if bath.beginSheet() {
            let (size, covers) = Self.sheet(for: u.resolution)
            _ = sheets[next].sized(size.x, size.y)
            self.covers[next] = covers
            row = 0
            if let encoder = commands.makeBlitCommandEncoder() {
                encoder.fill(buffer: taken[next], range: 0..<4, value: 0)
                encoder.endEncoding()
            }
        }
        turn = (turn + 1) % Self.turns
        let list = lists[turn], ops = bath.ops
        let count = Self.write(ops, to: list)
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        if bath.inNext != nil, let sheet = sheets[next].texture {
            let count = Self.write(bath.sheetOps, to: sheetLists[turn])
            let takes = isOutgrown ? 0.15 : Self.sheetTakes
            let rows = max(Int((Float(sheet.height) * u.dt / takes).rounded(.up)), 1)
            let end = min(row + rows, sheet.height)
            Self.draw(
                encoder, pipelines.sheet, count, sheetLists[turn], covers: covers[next], onto: sheet,
                closeUps[next], taken[next], rows: row..<end)
            row = end
            isDrawn = row == sheet.height
        }

        let knots = Self.knots(Int(u.resolution.x), Int(u.resolution.y))
        guard let sheet = sheets[shown].texture, let paper = paper.texture,
            let net = net.sized(knots.x, knots.y)
        else { return encoder.endEncoding() }
        var seen = MarblingBath.Frame()
        seen.page = bath.half
        seen.covers = covered
        seen.count = Float(count)
        seen.live = Float(bath.inSheet)
        seen.drift = Float(bath.drift.truncatingRemainder(dividingBy: 20 * .pi))
        seen.sway = bath.sway
        encoder.setBytes(of: u, index: 0)
        encoder.setBytes(of: seen, index: 1)
        encoder.setBuffer(list, offset: 0, index: 2)
        encoder.setTexture(sheet, index: 0)
        encoder.setTexture(net, index: 1)
        encoder.dispatch(pipelines.net, width: knots.x, height: knots.y)
        encoder.endEncoding()

        guard let pass = frame.target.pass(clear: false),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.label = "Marbling"
        encoder.setFragmentBytes(of: u, index: 0)
        encoder.setFragmentBytes(of: seen, index: 1)
        encoder.setFragmentBuffer(list, offset: 0, index: 2)
        let paints = MarblingPaints(
            isOwn: Int(u.palette + 0.5) == Palettes.own, palette: u.paletteWave, paper: Int(u.p3 + 0.5))
        table.follow(paints, sets: bath.sets, u.dt)
        encoder.setFragmentBytes(of: table.shown(simd_smoothstep(0, 1, u.intro)), index: 3)
        encoder.setFragmentBuffer(closeUps[shown], offset: 0, index: 4)
        encoder.setFragmentTexture(sheet, index: 0)
        encoder.setFragmentTexture(paper, index: 1)
        encoder.setFragmentTexture(net, index: 2)
        encoder.drawFullscreen(pipelines.show)
        encoder.endEncoding()
    }
}

/// The paints as light, or rather the roots of it: the paper, and then those of all sets that can be in the
/// bath at once, in the order of `MarblingBath.Paint`.
nonisolated struct MarblingPaints: Equatable {
    var isOwn: Bool
    var palette: PaletteWave
    var paper: Int

    private static func color(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }

    private static let papers: [SIMD3<Float>] = [0xF1E6D0, 0xF3F2EE, 0xB4C8D8, 0xCDA574].map(color)

    /// Ink, deep, cool, warm and gold.
    private static let own: [[SIMD3<Float>]] = [
        // Florence
        [0x141A33, 0x25408F, 0x1C8480, 0xDF5C3E, 0xE6AA35].map(color),
        // Roses
        [0x2A1524, 0x7D2444, 0x5F9268, 0xE2747E, 0xEDBE5C].map(color),
        // The sea
        [0x0C2434, 0x0E5273, 0x2C9C90, 0xEA7350, 0xF1C96F].map(color),
        // Autumn
        [0x2B1A16, 0x2C5B50, 0xA9502F, 0xDF8A35, 0xEBC465].map(color),
        // Iris
        [0x1E1A3C, 0x47399A, 0x2F8AA8, 0xDB5C80, 0xF3C05A].map(color),
        // Indigo, with the red of a seal
        [0x10203A, 0x1F4079, 0x6491B6, 0xCB553C, 0xDBC28E].map(color),
    ]

    /// How light each of them is in OKLab, and how colorful at the most. All of them are far enough apart to
    /// be told from one another in Mono as well. And a deep blue that is nothing but blue is a lamp and no
    /// paint.
    private static let lights: [Float] = [0.24, 0.41, 0.55, 0.68, 0.83]
    private static let chromas: [Float] = [0.05, 0.135, 0.115, 0.165, 0.14]

    /// Four colors of the Palette that are as unlike as it has them, one of them from here. Each gets the
    /// place that it is light enough for by nature: yellow is brown where it has to be dark, and blue is gray
    /// where it has to be light.
    private func colors(from t: Float) -> [SIMD3<Float>] {
        let all = (0..<16).map { step -> SIMD3<Float> in
            let color = palette.color(t + Float(step) / 16)
            let lab = OKLab.from(sRGB: simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1)))
            // What is dark has less color than it would have in the light.
            let more: Float = min(0.6 / max(lab.x, 0.25), 1.6)
            return SIMD3(lab.x, lab.y * more, lab.z * more)
        }
        func way(_ lab: SIMD3<Float>) -> SIMD2<Float> { SIMD2(lab.y, lab.z) }
        var picked = [all[0]]
        while picked.count < 4 {
            picked.append(
                all.max { one, two in
                    func room(_ lab: SIMD3<Float>) -> Float {
                        picked.map { simd_distance(way($0), way(lab)) }.min()! + 0.25 * OKLab.chroma(lab)
                    }
                    return room(one) < room(two)
                }!)
        }
        // Yellow is the lightest hue there is, and blue the darkest.
        return picked.sorted { $0.z + 0.35 * $0.x < $1.z + 0.35 * $1.x }
    }

    private func set(_ number: Int) -> [SIMD3<Float>] {
        if isOwn { return Self.own[number % Self.own.count] }
        let four = colors(from: Float(number % 100) * 0.19)
        return ([four[0]] + four).enumerated().map { index, lab in
            let chroma = max(OKLab.chroma(lab), 1e-4)
            let much = min(chroma * (index == 0 ? 0.35 : 1), Self.chromas[index]) / chroma
            return OKLab.sRGB(from: SIMD3(Self.lights[index], lab.y * much, lab.z * much))
        }
    }

    func table(_ sets: SIMD3<Int>) -> [SIMD4<Float>] {
        func light(_ color: SIMD3<Float>) -> SIMD3<Float> {
            func channel(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return SIMD3(channel(color.x), channel(color.y), channel(color.z))
        }
        let sheet = light(Self.papers[min(max(paper, 0), Self.papers.count - 1)])
        var paints = [sheet]
        for bank in 0..<MarblingBath.banks {
            // They are glazes, and all of them have a little of the paper's color.
            for color in set(sets[bank]) { paints.append(light(color) * (0.55 + 0.45 * sheet)) }
        }
        return paints.map { SIMD4($0.squareRoot(), 1) }
    }
}

/// The table that the picture has, which follows whatever cover, Palette or paper is on.
///
/// `FrameComposer` takes most of a second to turn one cover into the next. The four hues that are furthest
/// apart are other ones in nearly every frame of that, and all of the page jumped between them. So they are
/// picked once the cover holds still, and what lies on the page then turns into them slowly.
nonisolated struct MarblingTable {
    /// Seconds in which the page turns into other paints. All of them are there at the end, so that nothing
    /// is left of the last cover.
    private static let duration: Float = 0.4

    private var asked: MarblingPaints?
    private var picked: MarblingPaints?
    private var sets = SIMD3<Int>(repeating: 0)
    /// The paints that are on, those that the page had when they were picked, and how long ago that was.
    private var goal: [SIMD4<Float>] = []
    private var before: [SIMD4<Float>] = []
    private var sincePick: Float = 0
    private var shown: [SIMD4<Float>] = []

    /// The paints, or for 0 nothing but the paper.
    func shown(_ strength: Float) -> [SIMD4<Float>] { shown.map { shown[0] + ($0 - shown[0]) * strength } }

    mutating func follow(_ paints: MarblingPaints, sets: SIMD3<Int>, _ dt: Float) {
        let holdsStill = paints == asked, last = self.sets
        (asked, self.sets) = (paints, sets)
        let isOther = picked == nil || holdsStill && paints != picked
        if isOther { (picked, before, sincePick) = (paints, shown, 0) }
        if isOther || sets != last { goal = picked!.table(sets) }
        if before.isEmpty { before = goal }
        sincePick = min(sincePick + dt, Self.duration)
        let t = sincePick / Self.duration, share = t * t * (3 - 2 * t)
        for index in 1..<goal.count {
            // Nobody has seen the paints of a set that has just come in any other color.
            let bank = (index - 1) / MarblingBath.paints
            if sets[bank] != last[bank] { before[index] = goal[index] }
        }
        shown = zip(before, goal).map { $0 + ($1 - $0) * share }
    }
}
