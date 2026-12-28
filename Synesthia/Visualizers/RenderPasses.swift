import Metal
import MetalKit

// The plumbing for a visualizer that draws in more than one pass: baking the
// parts that don't move, computing smooth things at low resolution, tabulating
// what every pixel would otherwise work out for itself.

/// A texture a visualizer draws into and later samples, reallocated when the
/// size it is asked for changes.
///
/// Ask for it every frame. The canvas changes size on every frame of a live
/// resize and whenever the adaptive-resolution ladder takes a step, so the size
/// it was made with is wrong within seconds.
///
/// One with several `samples` per pixel, or for depths, is for a single pass: it stays in
/// the GPU's tile memory (`.memoryless`), costs nothing and is gone when the pass ends.
final class OffscreenTarget {
    private let device: MTLDevice
    private let format: MTLPixelFormat
    private let usage: MTLTextureUsage
    private let samples: Int
    private let label: String
    /// Unsafe only to the compiler, which doesn't take `MTLTexture` for `Sendable`:
    /// `init` runs off the main actor.
    private(set) nonisolated(unsafe) var texture: MTLTexture?

    /// Without a texture yet.
    nonisolated init(
        device: MTLDevice, format: MTLPixelFormat,
        usage: MTLTextureUsage = [.renderTarget, .shaderRead], samples: Int = 1, label: String
    ) {
        self.device = device
        self.format = format
        self.usage = usage
        self.samples = samples
        self.label = label
    }

    /// With one of this size, for `prepare`, so that the first frame finds it there.
    nonisolated convenience init(
        device: MTLDevice, format: MTLPixelFormat,
        usage: MTLTextureUsage = [.renderTarget, .shaderRead], samples: Int = 1, label: String,
        width: Int, height: Int
    ) throws {
        self.init(device: device, format: format, usage: usage, samples: samples, label: label)
        texture = made(max(width, 1), max(height, 1))
        if texture == nil { throw VisualizerError.allocationFailed("\(label), \(width) × \(height)") }
    }

    /// The texture at this size. **A new size means undefined contents**, so
    /// anything drawn once and reused has to count the size among the things
    /// that make it stale.
    func sized(_ width: Int, _ height: Int) -> MTLTexture? {
        let width = max(width, 1)
        let height = max(height, 1)
        if let texture, texture.width == width, texture.height == height { return texture }
        texture = made(width, height)
        return texture
    }

    private nonisolated func made(_ width: Int, _ height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        let isForOnePass = samples > 1 || format == .depth32Float
        if samples > 1 {
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = samples
        }
        descriptor.usage = isForOnePass ? .renderTarget : usage
        descriptor.storageMode = isForOnePass ? .memoryless : .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = label
        return texture
    }

    /// Gives the memory back, for a target that is only needed now and then.
    func release() {
        texture = nil
    }
}

extension MTLRenderPassDescriptor {
    /// A pass that writes every pixel of its targets, so there is nothing to
    /// load or clear first. Pass `clear` when it doesn't.
    static func offscreen(_ textures: [MTLTexture], clear: MTLClearColor? = nil) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        for (index, texture) in textures.enumerated() {
            let attachment = pass.colorAttachments[index]!
            attachment.texture = texture
            attachment.loadAction = clear == nil ? .dontCare : .clear
            attachment.storeAction = .store
            if let clear { attachment.clearColor = clear }
        }
        return pass
    }
}

// Metal's `set…Bytes` copies up to 4 KB into the command buffer, which is how
// everything small gets to a shader. These take a Swift value or an array of them
// and work out the length. A struct counts with the padding at its end, because
// that is how the shader's compiler sees it.

extension MTLRenderCommandEncoder {
    func setVertexBytes<Value: BitwiseCopyable>(of value: Value, index: Int) {
        withUnsafePointer(to: value) {
            setVertexBytes($0, length: MemoryLayout<Value>.stride, index: index)
        }
    }

    func setVertexBytes<Value: BitwiseCopyable>(of values: [Value], index: Int) {
        values.withUnsafeBytes { setVertexBytes($0.baseAddress!, length: $0.count, index: index) }
    }

    func setFragmentBytes<Value: BitwiseCopyable>(of value: Value, index: Int) {
        withUnsafePointer(to: value) {
            setFragmentBytes($0, length: MemoryLayout<Value>.stride, index: index)
        }
    }

    func setFragmentBytes<Value: BitwiseCopyable>(of values: [Value], index: Int) {
        values.withUnsafeBytes { setFragmentBytes($0.baseAddress!, length: $0.count, index: index) }
    }

    /// Binds what every fragment shader here can read: uniforms at 0, the
    /// 64-band array at 1, the 256-point waveform at 2.
    func setFragmentInputs(_ uniforms: VizUniforms, _ snapshot: AudioSnapshot) {
        setFragmentBytes(of: uniforms, index: 0)
        setFragmentBytes(of: snapshot.bands, index: 1)
        setFragmentBytes(of: snapshot.waveform, index: 2)
    }

    /// The same three inputs at the same three indices, for vertex shaders.
    func setVertexInputs(_ uniforms: VizUniforms, _ snapshot: AudioSnapshot) {
        setVertexBytes(of: uniforms, index: 0)
        setVertexBytes(of: snapshot.bands, index: 1)
        setVertexBytes(of: snapshot.waveform, index: 2)
    }

    /// The one triangle `fullscreenVertex` covers the target with.
    func drawFullscreen(_ pipeline: MTLRenderPipelineState) {
        setRenderPipelineState(pipeline)
        drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

extension MTLComputeCommandEncoder {
    /// `nonisolated`, as `dispatch` is, for a visualizer that computes its first state in `prepare`.
    nonisolated func setBytes<Value: BitwiseCopyable>(of value: Value, index: Int) {
        withUnsafePointer(to: value) { setBytes($0, length: MemoryLayout<Value>.stride, index: index) }
    }

    func setBytes<Value: BitwiseCopyable>(of values: [Value], index: Int) {
        values.withUnsafeBytes { setBytes($0.baseAddress!, length: $0.count, index: index) }
    }

    /// The same three inputs once more, for a kernel that tabulates something
    /// the shaders will read.
    func setInputs(_ uniforms: VizUniforms, _ snapshot: AudioSnapshot) {
        setBytes(of: uniforms, index: 0)
        setBytes(of: snapshot.bands, index: 1)
        setBytes(of: snapshot.waveform, index: 2)
    }

    /// One thread per texel of a `width` × `height` grid, or per entry of a table
    /// when `height` is 1.
    nonisolated func dispatch(_ pipeline: MTLComputePipelineState, width: Int, height: Int = 1) {
        setComputePipelineState(pipeline)
        let across = pipeline.threadExecutionWidth
        // No taller than the grid. Metal insists on that for a kernel whose
        // position is a single number.
        let down = min(max(pipeline.maxTotalThreadsPerThreadgroup / across, 1), height)
        dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: across, height: down, depth: 1))
    }
}
