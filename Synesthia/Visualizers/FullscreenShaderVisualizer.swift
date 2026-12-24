import Metal
import MetalKit

/// A visualizer that is nothing but one fullscreen fragment shader, fed the
/// standard three bindings: uniforms at 0, the 64-band array at 1, the
/// waveform at 2.
///
/// This is where a new visualizer starts: name your function in the
/// descriptor's `make` and there is no other Swift to write (see "Adding a
/// visualizer" in docs/visualizers.md). It also keeps the one ordering rule for
/// you, which is to take the drawable as *late* as possible, because
/// `currentRenderPassDescriptor` blocks until Core Animation hands one over.
///
/// None of the built-ins is this simple. Working out every pixel from scratch is
/// the slowest way to draw a picture, and each of them does most of its math
/// somewhere that runs less often ("Keeping it cheap" in docs/rendering.md).
final class FullscreenShaderVisualizer: Visualizer {
    private let pipeline: MTLRenderPipelineState

    /// - Parameter fragment: the MSL function name in `Shaders.metal`. A typo
    ///   here is a *runtime* failure, not a build one — `makeRenderPipeline`
    ///   throws `VisualizerError.missingFunction`, the host logs it, and the
    ///   visualizer you came from stays on the canvas. At launch there is none,
    ///   and the canvas is black.
    nonisolated init(
        fragment: String,
        device: MTLDevice,
        library: MTLLibrary,
        pixelFormat: MTLPixelFormat
    ) throws {
        pipeline = try makeRenderPipeline(
            device: device, library: library,
            vertex: "fullscreenVertex", fragment: fragment,
            pixelFormat: pixelFormat)
    }

    func draw(
        in view: MTKView,
        commandBuffer: MTLCommandBuffer,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        guard let pass = view.currentRenderPassDescriptor,
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.setFragmentInputs(uniforms, snapshot)
        encoder.drawFullscreen(pipeline)
        encoder.endEncoding()
    }
}
