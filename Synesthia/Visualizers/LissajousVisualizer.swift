import Foundation
import Metal
import simd

/// An old oscilloscope with three beams, one for each third of the spectrum. Each draws the figure of the
/// interval that is being played there: one note moves it from side to side, the other up and down. In the
/// middle and the treble both channels of the sound shake it as well.
///
/// Left against right by themselves draw a scribble with most music. Only the bass of a song is ever a figure
/// that way.
///
/// The comment at the top of Lissajous.metal walks through the passes. `Intervals` hears which notes there
/// are, and `Oscilloscope` knows what stands on the tube.
final class LissajousVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kScope…` constants in Lissajous.metal.
    enum Opt {
        static let tube = 0
        static let afterglow = 1
        static let focus = 2
        static let grid = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "lissajous",
        name: "Lissajous",
        tagline: "An old oscilloscope that draws every interval as a figure",
        palette: Palettes.own,
        ownColors: [
            SIMD3(0.10, 1.00, 0.46), SIMD3(0.70, 0.95, 0.30), SIMD3(1.00, 0.56, 0.10),
            SIMD3(0.20, 0.62, 1.00),
        ],
        energy: 0.1...0.8, isBright: false,
        options: [
            VisualizerOption(id: "tube", name: "Tube", range: 0...2, defaultValue: 1, slot: Opt.tube),
            VisualizerOption(
                id: "afterglow", name: "Afterglow", range: 0.3...3, defaultValue: 1, slot: Opt.afterglow),
            VisualizerOption(id: "focus", name: "Focus", range: 0.5...2.5, defaultValue: 1, slot: Opt.focus),
            VisualizerOption(id: "grid", name: "Grid", range: 0...2, defaultValue: 1, slot: Opt.grid),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// The pieces that three beams are drawn in, and those of the ring: `kScopeFirst` and `kScopeRing`.
    static let pieces = 1700
    static let ringPieces = 300

    private enum Binding {
        static let frame = 3
        static let figures = 4
        static let frameBefore = 5
        static let figuresBefore = 6
        static let stereo = 0
        static let phosphor = 0
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let keep: any MTLRenderPipelineState
        fileprivate let burn: any MTLRenderPipelineState
        fileprivate let copy: any MTLRenderPipelineState
        fileprivate let glass: any MTLRenderPipelineState
        fileprivate let trace: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ vertex: String, _ fragment: String, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormat: HDRFinish.format, blend: blend)
            }
            // What is there times what comes in.
            keep = try pipeline(
                "fullscreenVertex", "scopeKeepFragment", Blend(source: .zero, destination: .sourceColor))
            burn = try pipeline("scopeBeamVertex", "scopeBurnFragment", .additive)
            copy = try pipeline("fullscreenVertex", "scopeCopyFragment")
            glass = try pipeline("scopeGlassVertex", "scopeGlassFragment")
            trace = try pipeline("scopeBeamVertex", "scopeTraceFragment", .additive)
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try LissajousVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    /// Half as wide and half as high as the picture. What glows on in it is soft anyway.
    private let phosphor: OffscreenTarget
    /// The one that has something in it. After a change of size that isn't the one to draw into.
    private var lit: (any MTLTexture)?
    private var scope = Oscilloscope()
    private var intervals = Intervals()
    private var afterglow = Afterglow()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        phosphor = try OffscreenTarget(
            device: device, format: HDRFinish.format, label: "Phosphor", width: Self.half(width),
            height: Self.half(height))
    }

    private nonisolated static func half(_ length: Int) -> Int { max((length + 1) / 2, 1) }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let snapshot = frame.snapshot
        let pairs = intervals.listen(to: snapshot.stereo, rate: snapshot.stereoRate)
        scope.advance(
            frame.uniforms, slow: afterglow.soften(frame).uniforms, pairs: pairs, rate: snapshot.stereoRate,
            afterglow: frame.uniforms[parameter: Opt.afterglow], crest: intervals.crest)
        let tube = scope.now.frame
        guard let scene = finish.scene(for: frame.target),
            let phosphor = phosphor.sized(Self.half(width), Self.half(height))
        else { return }

        /// Draws the beams, and between where they were a frame ago and where they are now.
        func draw(
            _ now: Oscilloscope.Picture, since before: Oscilloscope.Picture, height: Int,
            _ pipeline: any MTLRenderPipelineState, _ encoder: any MTLRenderCommandEncoder
        ) {
            var tube = now.frame
            tube.pixel = 2 / Float(max(height, 1))
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexInputs(frame.uniforms, snapshot)
            encoder.setVertexBytes(of: tube, index: Binding.frame)
            encoder.setVertexBytes(of: now.figures, index: Binding.figures)
            encoder.setVertexBytes(of: before.frame, index: Binding.frameBefore)
            encoder.setVertexBytes(of: before.figures, index: Binding.figuresBefore)
            encoder.setVertexTexture(frame.music.stereo, index: Binding.stereo)
            // Three beams, their twins, and the ring.
            let hasRing = tube.light.w > 0
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: Self.pieces * (hasRing || tube.twin > 0.01 ? 2 : 1)
                    + (hasRing ? Self.ringPieces : 0))
        }

        // What the phosphor remembers.
        let burn = MTLRenderPassDescriptor.offscreen([phosphor])
        let isNew = lit !== phosphor
        burn.colorAttachments[0].loadAction = isNew ? .clear : .load
        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: burn) {
            encoder.label = "Phosphor"
            if isNew, let lit {
                encoder.setFragmentTexture(lit, index: Binding.phosphor)
                encoder.drawFullscreen(pipelines.copy)
            }
            encoder.setFragmentInputs(frame.uniforms, snapshot)
            encoder.setFragmentBytes(of: tube, index: Binding.frame)
            encoder.drawFullscreen(pipelines.keep)
            draw(scope.now, since: scope.before, height: phosphor.height, pipelines.burn, encoder)
            if let leaving = scope.leaving {
                draw(leaving, since: leaving, height: phosphor.height, pipelines.burn, encoder)
            }
            encoder.endEncoding()
        }
        lit = phosphor

        if let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([scene])) {
            encoder.label = "Tube"
            encoder.setVertexInputs(frame.uniforms, snapshot)
            encoder.setVertexBytes(of: tube, index: Binding.frame)
            encoder.setFragmentInputs(frame.uniforms, snapshot)
            encoder.setFragmentBytes(of: tube, index: Binding.frame)
            encoder.setFragmentTexture(phosphor, index: Binding.phosphor)
            encoder.drawFullscreen(pipelines.glass)
            draw(scope.now, since: scope.now, height: height, pipelines.trace, encoder)
            if let leaving = scope.leaving {
                draw(leaving, since: leaving, height: height, pipelines.trace, encoder)
            }
            encoder.endEncoding()
        }
        finish.draw(
            frame,
            HDRFinish.Look(
                exposure: simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.6, vignette: 0.2))
    }
}
