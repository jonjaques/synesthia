import Metal

/// A visualizer that is nothing but one fullscreen fragment shader, fed the
/// standard three bindings: uniforms at 0, the 64-band array at 1, the
/// waveform at 2.
///
/// This is where a new visualizer starts: name your function in the
/// descriptor's `make` and there is no other Swift to write (see "Adding a
/// visualizer" in docs/visualizers.md). It also keeps the one ordering rule for
/// you, which is to ask for the target's pass as *late* as possible, because
/// that can block until Core Animation hands a drawable over.
///
/// None of the built-ins is this simple. Working out every pixel from scratch is
/// the slowest way to draw a picture, and each of them does most of its math
/// somewhere that runs less often ("Keeping it cheap" in docs/rendering.md).
final class FullscreenShaderVisualizer: Visualizer {
    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let picture: MTLRenderPipelineState

        /// - Parameter fragment: the name of an MSL function. A typo here is a
        ///   *runtime* failure, not a build one. `makeRenderPipeline` throws
        ///   `VisualizerError.missingFunction`, the workshop logs it, and the
        ///   visualizer you came from stays on the canvas. At launch there is
        ///   none, and the canvas is black.
        init(fragment: String, device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            picture = try makeRenderPipeline(
                device: device, library: library,
                vertex: "fullscreenVertex", fragment: fragment,
                pixelFormat: pixelFormat)
        }

        func prepare(device: MTLDevice, width: Int, height: Int) -> any Visualizer {
            FullscreenShaderVisualizer(self)
        }
    }

    private let pipelines: Pipelines

    private nonisolated init(_ pipelines: Pipelines) {
        self.pipelines = pipelines
    }

    func draw(
        into target: FrameTarget,
        commandBuffer: MTLCommandBuffer,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        guard let pass = target.pass(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.setFragmentInputs(uniforms, snapshot)
        encoder.drawFullscreen(pipelines.picture)
        encoder.endEncoding()
    }
}
