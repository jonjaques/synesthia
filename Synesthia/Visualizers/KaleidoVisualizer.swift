import Foundation
import Metal
import simd

/// A mandala out of video feedback: every beat it grows by one ring of petals, and what was in the middle is
/// on the way to the corners.
///
/// Bass, middle and treble are wavy circles, one inside the other, that leave their light in it. A Build
/// draws everything together, a Drop throws it apart and turns the zoom around, and every Section folds it
/// another number of times. The comment at the top of Kaleido.metal walks through the passes, `KaleidoScope`
/// knows where the figures are, and `KaleidoColors` has the colors.
final class KaleidoVisualizer: Visualizer {
    /// Slots of the options. No shader reads them: `KaleidoScope` makes something else of each.
    enum Opt {
        static let folds = 0
        static let zoom = 1
        static let trails = 2
        static let spokes = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "kaleido",
        name: "Kaleido",
        tagline: "A mandala that grows another ring of petals on every beat",
        palette: Palettes.own,
        ownColors: KaleidoColors.own,
        energy: 0.3...0.9, isBright: false,
        options: [
            .choice(
                id: "folds", name: "Folds",
                choices: KaleidoScope.Options.folds.map { $0 == 0 ? "With the Song" : "\(Int($0))" },
                slot: Opt.folds),
            VisualizerOption(id: "zoom", name: "Zoom", range: 0.4...2.0, defaultValue: 1.0, slot: Opt.zoom),
            VisualizerOption(
                id: "trails", name: "Trails", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.trails),
            VisualizerOption(
                id: "spokes", name: "Spokes", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.spokes),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Of the picture, see the top of Kaleido.metal. With eight folds both are as fine as the canvas of a
    /// 14-inch MacBook Pro is at its upper edge.
    private nonisolated static let width = 384
    private nonisolated static let height = 5230

    private enum Binding {
        static let uniforms = 0
        static let frame = 3
        static let figures = 4
        static let figuresBefore = 5
        static let colors = 4
        static let colorsBefore = 5
        static let picture = 0
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let step: any MTLRenderPipelineState
        fileprivate let show: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: HDRFinish.format)
            }
            step = try pipeline("fullscreenVertex", "kaleidoStepFragment")
            show = try pipeline("fullscreenVertex", "kaleidoShowFragment")
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try KaleidoVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    private var scope = KaleidoScope()
    /// The picture, and the one to draw the next into. Unsafe only to the compiler, as in `OffscreenTarget`.
    private nonisolated(unsafe) var pictures: [any MTLTexture]
    /// Beats that have been drawn ahead of the first frame, see `begin`.
    private var begun = 0

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        pictures = try (0..<2).map { _ in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: HDRFinish.format, width: Self.width, height: Self.height, mipmapped: true)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed("Kaleido's picture")
            }
            texture.label = "Kaleido"
            return texture
        }
    }

    func draw(_ frame: VisualizerFrame) {
        let colors = KaleidoColors.five(frame.uniforms)
        let now: KaleidoScope.Frame
        if begun < Self.beatsAhead {
            now = begin(frame, colors)
        } else {
            now = scope.advance(frame.uniforms, options(frame.uniforms), colors: colors)
            step(frame, now)
        }
        if let blit = frame.commandBuffer.makeBlitCommandEncoder() {
            blit.label = "Kaleido mipmaps"
            blit.generateMipmaps(for: pictures[0])
            blit.endEncoding()
        }
        guard let scene = finish.scene(for: frame.target),
            let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene]))
        else { return }
        encoder.label = "Kaleido"
        encoder.setFragmentBytes(of: frame.uniforms, index: Binding.uniforms)
        encoder.setFragmentBytes(of: now, index: Binding.frame)
        encoder.setFragmentBytes(
            of: KaleidoColors.lights(colors, first: scope.color), index: Binding.colors)
        encoder.setFragmentBytes(
            of: KaleidoColors.lights(colors, first: scope.colorBefore), index: Binding.colorsBefore)
        encoder.setFragmentTexture(pictures[0], index: Binding.picture)
        encoder.drawFullscreen(pipelines.show)
        encoder.endEncoding()
        finish.draw(frame, HDRFinish.Look(exposure: simd_smoothstep(0, 1, frame.uniforms.intro)))
    }

    /// The picture one frame later.
    private func step(_ frame: VisualizerFrame, _ now: KaleidoScope.Frame) {
        guard
            let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([pictures[1]]))
        else { return }
        encoder.label = "Kaleido step"
        encoder.setFragmentBytes(of: now, index: Binding.frame)
        encoder.setFragmentBytes(of: scope.figures, index: Binding.figures)
        encoder.setFragmentBytes(of: scope.before, index: Binding.figuresBefore)
        encoder.setFragmentTexture(pictures[0], index: Binding.picture)
        encoder.drawFullscreen(pipelines.step)
        encoder.endEncoding()
        pictures.swapAt(0, 1)
    }

    /// A picture that is made of the last ones would begin as a dot and take seconds to get to the corners.
    /// So the first frames draw the nine beats before them, with the sound that there is now.
    ///
    /// One pass is enough for a beat, because every line is drawn along its whole way. And no frame draws
    /// more than three of them: with all nine, other visualizers that are on at that time lost frames.
    private static let beatsAhead = 9
    private func begin(_ frame: VisualizerFrame, _ colors: [SIMD3<Float>]) -> KaleidoScope.Frame {
        var now = KaleidoScope.Frame()
        for _ in 0..<3 {
            begun += 1
            var u = frame.uniforms
            u.beats -= Float(Self.beatsAhead - begun)
            u.dt = 60 / u.bpm
            u.beatHit = 1
            now = scope.advance(u, options(u), colors: colors)
            now.isFresh = begun == 1 ? 1 : 0
            step(frame, now)
        }
        return now
    }

    private func options(_ u: VizUniforms) -> KaleidoScope.Options {
        let folds = KaleidoScope.Options.folds
        return KaleidoScope.Options(
            folds: folds[min(max(Int(u[parameter: Opt.folds] + 0.5), 0), folds.count - 1)],
            zoom: u[parameter: Opt.zoom], trails: u[parameter: Opt.trails], spokes: u[parameter: Opt.spokes])
    }
}
