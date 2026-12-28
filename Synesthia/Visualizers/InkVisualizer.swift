import Foundation
import Metal
import simd

/// Watercolor on wet paper. Five brushes paint it, each with a part of the spectrum of its own, and on every beat
/// the water surges and a blot falls into it.
final class InkVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. The shader reads only `paper` itself, the others go through
    /// InkHand.
    enum Opt {
        static let flow = 0
        static let pigment = 1
        static let paper = 2
        static let swirl = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "ink",
        name: "Ink",
        tagline: "Watercolor that five brushes paint on wet paper",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.10, 0.25, 0.45), SIMD3(0.10, 0.60, 0.65), SIMD3(0.85, 0.25, 0.45),
            SIMD3(0.92, 0.65, 0.15),
        ],
        energy: 0.1...0.7, isBright: true,
        options: [
            VisualizerOption(id: "flow", name: "Flow", range: 0.3...1.4, defaultValue: 1.0, slot: Opt.flow),
            VisualizerOption(
                id: "pigment", name: "Pigment", range: 0.3...2.0, defaultValue: 1.0, slot: Opt.pigment),
            VisualizerOption(
                id: "paper", name: "Paper", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.paper),
            VisualizerOption(
                id: "swirl", name: "Swirl", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.swirl),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Four numbers a texel, and more of them than eight bits can tell apart: a stain takes ten seconds and more to go.
    private nonisolated static let layerFormat = MTLPixelFormat.rgba16Float
    private nonisolated static let waterFormat = MTLPixelFormat.rg16Float
    private nonisolated static let pressureFormat = MTLPixelFormat.r16Float
    private nonisolated static let paperFormat = MTLPixelFormat.rgba8Unorm
    /// Looks at the pressure per step. Each hands it on by two cells, and begins with what the one before found.
    private nonisolated static let looks = 8

    /// How large everything is that isn't as large as the canvas.
    nonisolated struct Sizes: Equatable {
        /// The canvas in pixels.
        var canvas: SIMD2<Int>
        /// The cells of the water, which are square.
        var grid: SIMD2<Int>
        /// The two layers of pigment.
        var layer: SIMD2<Int>

        init(_ width: Int, _ height: Int) {
            canvas = SIMD2(max(width, 1), max(height, 1))
            let shorter = canvas.min()
            // Two thirds of the canvas are sharp enough for wet paint. A small window gets all of its pixels, and a
            // very large one no more than anybody sees.
            let edge = min(shorter, max(shorter * 2 / 3, 720), 1200)
            grid = SIMD2(canvas.x * 216 / shorter, canvas.y * 216 / shorter)
            layer = SIMD2(canvas.x * edge / shorter, canvas.y * edge / shorter)
        }

        /// The page, with a shorter side of 1.
        var page: SIMD2<Float> { SIMD2<Float>(canvas) / Float(canvas.min()) }
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let push: any MTLComputePipelineState
        fileprivate let piles: any MTLComputePipelineState
        fileprivate let pressure: any MTLComputePipelineState
        fileprivate let even: any MTLComputePipelineState
        fileprivate let flow: any MTLRenderPipelineState
        fileprivate let mark: any MTLRenderPipelineState
        fileprivate let paper: any MTLRenderPipelineState
        fileprivate let carryLayer: any MTLRenderPipelineState
        fileprivate let carryWater: any MTLRenderPipelineState
        fileprivate let show: any MTLRenderPipelineState

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func kernel(_ name: String) throws -> any MTLComputePipelineState {
                try makeComputePipeline(device: device, library: library, function: name)
            }
            func fullscreen(
                _ fragment: String, _ formats: MTLPixelFormat...
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormats: formats)
            }
            push = try kernel("inkPushKernel")
            piles = try kernel("inkPilesKernel")
            pressure = try kernel("inkPressureKernel")
            even = try kernel("inkEvenKernel")
            flow = try fullscreen("inkFlowFragment", InkVisualizer.layerFormat, InkVisualizer.layerFormat)
            mark = try makeRenderPipeline(
                device: device, library: library, vertex: "inkMarkVertex", fragment: "inkMarkFragment",
                pixelFormats: [InkVisualizer.layerFormat, InkVisualizer.layerFormat], blend: .additive)
            paper = try fullscreen("inkPaperFragment", InkVisualizer.paperFormat)
            carryLayer = try fullscreen("inkCarryFragment", InkVisualizer.layerFormat)
            carryWater = try fullscreen("inkCarryFragment", InkVisualizer.waterFormat)
            show = try fullscreen("inkShowFragment", pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try InkVisualizer(self, device: device, width: width, height: height)
        }
    }

    /// Everything that has to follow the canvas, at one size of it.
    private struct Textures {
        let water: [any MTLTexture]
        let pressure: [any MTLTexture]
        let piles: any MTLTexture
        let wet: [any MTLTexture]
        let stain: [any MTLTexture]
        let paper: any MTLTexture
    }

    private let pipelines: Pipelines
    private let water: [OffscreenTarget]
    private let pressure: [OffscreenTarget]
    private let piles: OffscreenTarget
    private let wet: [OffscreenTarget]
    private let stain: [OffscreenTarget]
    private let paper: OffscreenTarget

    private var hand = InkHand()
    /// What the hand has done and the canvas hasn't seen.
    private var due: [InkHand.Turn] = []
    /// The last five seconds of it, which are the strongest part of a page. A pale wash can be older, and is given up
    /// when the page is painted again: for all of them that would take twice as long.
    private var past: [InkHand.Turn] = []
    private var paints: InkHand.Paints?
    /// The Palette is changing. That of a cover takes most of a second.
    private var isTurning = false
    private var step = InkHand.Step()
    /// Which of the two waters, wets and stains is the current one.
    private var turn = 0
    /// The size that the textures were painted at. Nil until there is something in them.
    private var painted: Sizes?

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        let sizes = Sizes(width, height)
        func target(
            _ format: MTLPixelFormat, _ size: SIMD2<Int>, _ usage: MTLTextureUsage, _ label: String
        ) throws -> OffscreenTarget {
            try OffscreenTarget(
                device: device, format: format, usage: usage, label: label, width: size.x, height: size.y)
        }
        let drawn: MTLTextureUsage = [.renderTarget, .shaderRead]
        let computed: MTLTextureUsage = [.renderTarget, .shaderRead, .shaderWrite]
        water = try (0..<2).map { _ in try target(Self.waterFormat, sizes.grid, computed, "Ink water") }
        pressure = try (0..<2).map { _ in
            try target(Self.pressureFormat, sizes.grid, computed, "Ink pressure")
        }
        piles = try target(Self.pressureFormat, sizes.grid, computed, "Ink piles")
        wet = try (0..<2).map { _ in try target(Self.layerFormat, sizes.layer, drawn, "Ink wet") }
        stain = try (0..<2).map { _ in try target(Self.layerFormat, sizes.layer, drawn, "Ink stain") }
        paper = try target(Self.paperFormat, sizes.canvas, drawn, "Ink paper")
    }

    func draw(_ frame: VisualizerFrame) {
        let commands = frame.commandBuffer
        let sizes = Sizes(frame.target.width, frame.target.height)
        let before = [wet[turn].texture, stain[turn].texture, water[0].texture]
        guard let textures = textures(at: sizes) else { return }
        let paints = InkHand.Paints(
            isOwn: Int(frame.uniforms.palette + 0.5) == Palettes.own, palette: frame.uniforms.paletteWave)

        if painted?.canvas != sizes.canvas { bakePaper(textures, sizes, commands) }
        if let painted, painted != sizes { carry(before, from: painted, into: textures, sizes, commands) }
        // Another Palette is another sheet, or the colors of two songs would be on this one for ten seconds and more.
        // What was on it last is painted again, and that is over before anybody has understood what they see.
        let isAnother = self.paints.map { $0 != paints } ?? false
        if painted == nil || isTurning && !isAnother {
            for texture in textures.water + textures.pressure + textures.wet + textures.stain {
                clear(texture, commands)
            }
            // Nobody wants to watch an empty page fill up, so the first one begins with what would be there by now.
            if painted == nil { past = hand.rehearse(frame.uniforms) }
            due = past
        }
        (self.paints, isTurning, painted) = (paints, isAnother, sizes)

        let turns = hand.advance(frame.uniforms, frame.snapshot.bands)
        due += turns
        past += turns
        past.removeFirst(max(past.count - 300, 0))
        let count = Self.steps(of: due.count, in: frame.uniforms.dt)
        for next in due.prefix(count) { paint(next, paints, textures, sizes, commands) }
        due.removeFirst(count)
        step.ahead = hand.ahead

        guard let pass = frame.target.pass(clear: false),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.label = "Ink"
        encoder.setFragmentInputs(frame.uniforms, frame.snapshot)
        encoder.setFragmentBytes(of: step, index: 3)
        encoder.setFragmentTexture(textures.wet[turn], index: 0)
        encoder.setFragmentTexture(textures.stain[turn], index: 1)
        encoder.setFragmentTexture(textures.water[0], index: 2)
        encoder.setFragmentTexture(textures.paper, index: 3)
        encoder.drawFullscreen(pipelines.show)
        encoder.endEncoding()
    }

    /// How many steps to paint in a frame when so many are due. Eight in a sixtieth of a second, and never more than
    /// 24: after a very late frame a page that is painted again would make the next one late as well. `advance` gives
    /// six at most, so they don't pile up.
    nonisolated static func steps(of due: Int, in dt: Float) -> Int {
        min(due, max(Int((min(dt, 1 / 20) * 480).rounded()), 1))
    }

    private func textures(at sizes: Sizes) -> Textures? {
        func sized(_ target: OffscreenTarget, _ size: SIMD2<Int>) -> (any MTLTexture)? {
            target.sized(size.x, size.y)
        }
        guard let piles = sized(piles, sizes.grid), let paper = sized(paper, sizes.canvas) else { return nil }
        let textures = Textures(
            water: water.compactMap { sized($0, sizes.grid) },
            pressure: pressure.compactMap { sized($0, sizes.grid) }, piles: piles,
            wet: wet.compactMap { sized($0, sizes.layer) },
            stain: stain.compactMap { sized($0, sizes.layer) },
            paper: paper)
        let pairs = [textures.water, textures.pressure, textures.wet, textures.stain]
        return pairs.allSatisfy { $0.count == 2 } ? textures : nil
    }

    /// One step: the water, what it carries along, and what the hand adds.
    private func paint(
        _ next: InkHand.Turn, _ paints: InkHand.Paints, _ textures: Textures, _ sizes: Sizes,
        _ commands: any MTLCommandBuffer
    ) {
        step = next.step
        // One that is painted again may be of a page that had another shape.
        step.page = sizes.page
        let marks = next.marks(in: paints)
        let (from, to) = (turn, 1 - turn)
        if let encoder = commands.makeComputeCommandEncoder() {
            encoder.label = "Ink water"
            encoder.setBytes(of: step, index: 0)
            encoder.setBytes(of: next.pushes, index: 1)
            func run(_ pipeline: any MTLComputePipelineState, _ inOut: any MTLTexture...) {
                for (index, texture) in inOut.enumerated() { encoder.setTexture(texture, index: index) }
                encoder.dispatch(pipeline, width: sizes.grid.x, height: sizes.grid.y)
            }
            run(pipelines.push, textures.water[0], textures.water[1])
            run(pipelines.piles, textures.water[1], textures.piles)
            // An even number of them, so that the last one ends in the first texture.
            for look in 0..<Self.looks {
                run(
                    pipelines.pressure, textures.pressure[look % 2], textures.piles,
                    textures.pressure[1 - look % 2])
            }
            run(pipelines.even, textures.water[1], textures.pressure[0], textures.water[0])
            encoder.endEncoding()
        }
        let pass = MTLRenderPassDescriptor.offscreen([textures.wet[to], textures.stain[to]])
        if let encoder = commands.makeRenderCommandEncoder(descriptor: pass) {
            encoder.label = "Ink pigment"
            encoder.setFragmentBytes(of: step, index: 0)
            encoder.setFragmentTexture(textures.wet[from], index: 0)
            encoder.setFragmentTexture(textures.stain[from], index: 1)
            encoder.setFragmentTexture(textures.water[0], index: 2)
            encoder.setFragmentTexture(textures.paper, index: 3)
            encoder.drawFullscreen(pipelines.flow)
            if !marks.isEmpty {
                encoder.setVertexBytes(of: step, index: 0)
                encoder.setVertexBytes(of: marks, index: 1)
                encoder.setVertexTexture(textures.water[0], index: 0)
                encoder.setFragmentBytes(of: marks, index: 1)
                encoder.setRenderPipelineState(pipelines.mark)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: marks.count)
            }
            encoder.endEncoding()
        }
        turn = to
    }

    private func bakePaper(_ textures: Textures, _ sizes: Sizes, _ commands: any MTLCommandBuffer) {
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([textures.paper])) else {
            return
        }
        encoder.label = "Ink paper"
        encoder.setFragmentBytes(
            of: SIMD4(lowHalf: SIMD2<Float>(sizes.canvas), highHalf: sizes.page), index: 0)
        // The grain has a size of its own. In a small window it would be finer than a pixel.
        encoder.setFragmentBytes(of: max(Float(sizes.canvas.min()) / 560, 1.6), index: 1)
        encoder.drawFullscreen(pipelines.paper)
        encoder.endEncoding()
    }

    private func clear(_ texture: any MTLTexture, _ commands: any MTLCommandBuffer) {
        let empty = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        commands.makeRenderCommandEncoder(descriptor: .offscreen([texture], clear: empty))?.endEncoding()
    }

    /// Paints what is there once more into textures of another size, from the middle out and as large as it was.
    /// The window can change its shape on every frame, and Render Scale the number of pixels.
    private func carry(
        _ old: [(any MTLTexture)?], from: Sizes, into textures: Textures, _ sizes: Sizes,
        _ commands: any MTLCommandBuffer
    ) {
        let new = [textures.wet[turn], textures.stain[turn], textures.water[0]]
        for (old, new) in zip(old, new) where old !== new {
            guard let old, let encoder = commands.makeRenderCommandEncoder(descriptor: .offscreen([new]))
            else { continue }
            encoder.label = "Ink carried over"
            encoder.setFragmentBytes(of: SIMD4(lowHalf: sizes.page, highHalf: from.page), index: 0)
            encoder.setFragmentBytes(of: SIMD2(Float(new.width), Float(new.height)), index: 1)
            encoder.setFragmentTexture(old, index: 0)
            encoder.drawFullscreen(
                new.pixelFormat == Self.waterFormat ? pipelines.carryWater : pipelines.carryLayer)
            encoder.endEncoding()
        }
        // The next step finds the pressure anew.
        if from.grid != sizes.grid { for texture in textures.pressure { clear(texture, commands) } }
    }
}
