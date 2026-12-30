import Metal

/// The end of a picture that is made of light: whatever is bright glows, a film curve brings
/// all of it into the range of a display, no red stays a pure one, and the last pass writes it into the canvas.
///
/// A visualizer that wants this draws into `scene` instead of the canvas. There a color is an
/// amount of light: twice as much is twice as bright, and it may go far past 1. That is how lines
/// get to look like neon and not like paint. The canvas is `bgra8Unorm`, so nobody else turns
/// light into what a display expects.
///
/// It costs a texture as large as the canvas, one pass over it and eleven small ones. Only those pay who
/// make one.
///
/// ```swift
/// guard let scene = finish.scene(for: frame.target) else { return }
/// // … draw into `scene`
/// finish.draw(frame, HDRFinish.Look(bloom: 0.3))
/// ```
///
/// A picture on paper wants neither the glow nor the curve. It draws straight into the canvas and ends its
/// fragment function with `encoded`, `mildRed` and `dithered`, in this order, as Ink and Marbling do.
final class HDRFinish {
    /// What to build the pipelines of the passes for that draw into `scene`.
    nonisolated static let format = MTLPixelFormat.rgba16Float
    /// The glow has no alpha and needs no more than this.
    private nonisolated static let glowFormat = MTLPixelFormat.rg11b10Float
    /// Each is half as large as the one before, and the first is half as large as the scene. The
    /// last is as wide as a glow gets, a good tenth of the picture's height.
    nonisolated static let levels = 6

    /// Mirrored by `HDRLook` in HDRFinish.metal.
    nonisolated struct Look: Equatable {
        /// What the light is multiplied by before the curve. 0 is black, so a picture can fade in
        /// with it.
        var exposure: Float = 0.9
        /// How much of its light a place spreads around itself.
        var bloom: Float = 0.27
        /// How much darker the corners are.
        var vignette: Float = 0.28
        /// 1 takes the purity out of a red, so that nothing here can flash in red, whatever the Palette and the sliders
        /// are. This is the strictness of `mildRed` in MildRed.h, and at 0 a red stays as it is. Anything below 1 is for
        /// red lights that are small or stay on, and has to be measured.
        var mildness: Float = 1
    }

    nonisolated struct Pipelines: Sendable {
        fileprivate let shrink: any MTLRenderPipelineState
        fileprivate let widen: any MTLRenderPipelineState
        fileprivate let finish: any MTLRenderPipelineState

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ fragment: String, _ format: MTLPixelFormat, _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: "fullscreenVertex", fragment: fragment,
                    pixelFormat: format, blend: blend)
            }
            shrink = try pipeline("hdrShrinkFragment", HDRFinish.glowFormat)
            widen = try pipeline("hdrWidenFragment", HDRFinish.glowFormat, .additive)
            finish = try pipeline("hdrFinishFragment", pixelFormat)
        }
    }

    private let pipelines: Pipelines
    private let picture: OffscreenTarget
    private let glow: [OffscreenTarget]

    nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        picture = try OffscreenTarget(
            device: device, format: Self.format, label: "HDR scene", width: width, height: height)
        glow = try (1...Self.levels).map { level in
            let (width, height) = Self.glowSize((width, height), level)
            return try OffscreenTarget(
                device: device, format: Self.glowFormat, label: "Glow \(level)", width: width, height: height)
        }
    }

    nonisolated static func glowSize(_ scene: (width: Int, height: Int), _ level: Int) -> (Int, Int) {
        (max(scene.width >> level, 1), max(scene.height >> level, 1))
    }

    /// What to draw the light into, for a canvas of this size. What was in it is gone.
    func scene(for target: FrameTarget) -> (any MTLTexture)? {
        picture.sized(target.width, target.height)
    }

    /// Puts the scene into the frame's target. It comes last, because it asks for the canvas.
    func draw(_ frame: VisualizerFrame, _ look: Look = Look()) {
        guard let scene = scene(for: frame.target) else { return }
        let size = (scene.width, scene.height)
        let glow = glow.enumerated().compactMap { index, target in
            let (width, height) = Self.glowSize(size, index + 1)
            return target.sized(width, height)
        }
        guard glow.count == Self.levels else { return }
        // All sizes arrive in the last pass as one sum.
        var look = look
        look.bloom /= Float(Self.levels)

        func pass(
            _ to: MTLRenderPassDescriptor?, _ pipeline: any MTLRenderPipelineState, _ from: [any MTLTexture]
        ) {
            guard let to, let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: to) else {
                return
            }
            encoder.label = pipeline.label
            encoder.setFragmentTextures(from, range: 0..<from.count)
            encoder.setFragmentBytes(of: look, index: 0)
            encoder.drawFullscreen(pipeline)
            encoder.endEncoding()
        }
        // Down to the smallest, and on the way back up each takes in the one below. Added in place,
        // the way up needs no textures of its own.
        for (index, target) in glow.enumerated() {
            pass(.offscreen([target]), pipelines.shrink, [index == 0 ? scene : glow[index - 1]])
        }
        for index in glow.indices.dropLast().reversed() {
            let onto = MTLRenderPassDescriptor.offscreen([glow[index]])
            onto.colorAttachments[0].loadAction = .load
            pass(onto, pipelines.widen, [glow[index + 1]])
        }
        pass(frame.target.pass(clear: false), pipelines.finish, [scene, glow[0]])
    }
}
