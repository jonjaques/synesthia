import Metal
import simd

/// How far one visualizer has given way to another.
///
/// It starts when the new one comes on, and lasts a second or so. After a pick by
/// hand that is as soon as it is built. One that the Director brings on has been ready for
/// a while. That fade begins a second or so before a bar line and is over on it. Both
/// visualizers draw every frame until then. Never more than two: if a third is picked in the
/// meantime, the fade under way is hurried to its end first, so that nothing pops off the
/// canvas half faded.
///
/// A plain value that is told how much time has passed, so the tests can run it.
struct Crossfade: Equatable {
    /// Seconds from one picture to the other. The calm fade is shorter because a
    /// dissolve has no wave to follow across the canvas.
    static let duration = 1.3
    static let calmDuration = 0.9
    /// The least it takes to follow the wave across the canvas. One that has to be over at a
    /// certain time can start so late.
    static let shortest = 1.0
    /// How much faster it goes once somebody is waiting for the next one.
    static let hurry = 5.0

    /// With Reduce Motion the picture dissolves in place. Otherwise the new one
    /// comes in behind a wave from the middle.
    let isCalm: Bool
    /// Whether it leads up to a bar line. The wave gathers then and sweeps over the corners
    /// with the beat. Otherwise it is like one that a kick has launched, and slows down.
    let lands: Bool
    private(set) var progress = 0.0
    private var pace = 1.0

    init(isCalm: Bool, lands: Bool = false) {
        self.isCalm = isCalm
        self.lands = lands
    }

    var isOver: Bool { progress >= 1 }

    /// Goes on by so many seconds. `left` is how many there still are after them, where somebody
    /// else knows when it has to be over, and that may be another time in every frame.
    mutating func advance(by seconds: Double, left: Double? = nil) {
        let step =
            if let left, pace == 1 {
                (1 - progress) * seconds / max(seconds + left, 1e-6)
            } else {
                seconds * pace / (isCalm ? Self.calmDuration : Self.duration)
            }
        progress = left == 0 ? 1 : min(progress + max(step, 0), 1)
    }

    mutating func finishSoon() {
        pace = Self.hurry
    }
}

/// Puts the two pictures of a crossfade together: `crossfadeFragment` in
/// Shared.metal, and the textures the two visualizers draw into meanwhile. The one
/// that is coming in may have drawn into its own for a while, see `Lineup`.
final class CrossfadeRenderer {
    /// What the shader is told, mirrored by `CrossfadeFrame` in Shared.metal.
    struct Frame {
        /// The middle to the right and to the top edge, in units of the middle to
        /// a corner, so that a corner is at distance 1 on any canvas.
        var reach: SIMD2<Float>
        var progress: Float
        /// 1 for the dissolve.
        var isCalm: Float
        /// 1 for a wave that lands on a bar line.
        var lands: Float
        private let padding: Float = 0

        init(_ fade: Crossfade, width: Int, height: Int) {
            reach = simd_normalize(SIMD2(Float(max(width, 1)), Float(max(height, 1))))
            progress = Float(fade.progress)
            isCalm = fade.isCalm ? 1 : 0
            lands = fade.lands ? 1 : 0
        }
    }

    private let pipeline: MTLRenderPipelineState
    private let leaving: OffscreenTarget
    private let arriving: OffscreenTarget

    nonisolated init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        pipeline = try makeRenderPipeline(
            device: device, library: library, vertex: "fullscreenVertex", fragment: "crossfadeFragment",
            pixelFormat: pixelFormat)
        leaving = OffscreenTarget(device: device, format: pixelFormat, label: "Crossfade out")
        arriving = OffscreenTarget(device: device, format: pixelFormat, label: "Crossfade in")
    }

    /// Where the two visualizers draw this frame, for a canvas of this size. Nil
    /// only if there is no memory for that.
    func targets(width: Int, height: Int) -> (leaving: FrameTarget, arriving: FrameTarget)? {
        guard let old = leaving.sized(width, height), let new = arriving(width: width, height: height) else {
            return nil
        }
        return (FrameTarget(old), new)
    }

    /// The second of them alone.
    func arriving(width: Int, height: Int) -> FrameTarget? {
        arriving.sized(width, height).map { FrameTarget($0) }
    }

    /// Draws the canvas from what the two have drawn.
    func draw(_ fade: Crossfade, into target: FrameTarget, commandBuffer: MTLCommandBuffer) {
        // The drawable comes last, as in every visualizer.
        guard let old = leaving.texture, let new = arriving.texture,
            let pass = target.pass(clear: false),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.label = "Crossfade"
        encoder.setFragmentBytes(of: Frame(fade, width: target.width, height: target.height), index: 0)
        encoder.setFragmentTextures([old, new], range: 0..<2)
        encoder.drawFullscreen(pipeline)
        encoder.endEncoding()
    }

    /// Whether it holds no texture.
    var isEmpty: Bool { leaving.texture == nil && arriving.texture == nil }

    /// Lets go of the textures, which are up to two more canvases' worth of memory. The
    /// command buffers still drawing with them hold on to them until they are done.
    func release() {
        leaving.release()
        arriving.release()
    }
}
