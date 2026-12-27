import Metal
import MetalKit

/// A GPU-resident particle simulation: the particles live in device-private
/// memory the CPU never touches, one compute kernel seeds them and another
/// advances every one of them in parallel each frame.
///
/// This is the plumbing half of a compute visualizer, deliberately empty of
/// physics — it owns the buffers, the ping-pong, the dispatch sizing, and the
/// binding convention; the visualizer owns the state layout and the two
/// kernels. Nebula is the first client (see `NebulaVisualizer` and the
/// `nebulaSeed`/`nebulaStep` kernels in Nebula.metal); a flocking or fluid
/// visualizer would supply a different layout and different kernels and reuse
/// everything here.
///
/// ### Why the CPU never touches a particle
///
/// A simulation in Swift would cost main-thread time for every particle inside
/// the frame, and its buffers would have to be triple-buffered with a semaphore
/// so the CPU can't overwrite a frame the GPU is still reading. A kernel has
/// neither problem: every particle is a thread of its own, the buffers can be
/// `.storageModePrivate` (fastest GPU memory, no CPU visibility at all), and
/// the render thread does nothing but encode a dispatch.
///
/// ### Ping-pong
///
/// The step kernel reads one buffer and writes the other, then the two swap.
/// Read-only-in/write-only-out is the shape a neighbor-reading kernel requires
/// (flocking, SPH, any sim where particle A looks at particle B, as Nebula's
/// heaviest ones do), and it costs one extra buffer. Both buffers are seeded
/// over the full capacity on the first step, so every slot holds valid state
/// even before a density control reaches it.
///
/// ### Sprite records
///
/// The vertex shader can draw straight from the state. When it would only repeat
/// work for each corner of the quad, or needs a few bytes of a large state, pass
/// a `spriteStride`: the step kernel then also leaves one record per particle at
/// `Binding.sprites`, and the draw reads those instead.
final class GPUParticleSystem {
    /// Buffer indices the simulation kernels bind. Fixed by convention so the
    /// kernels of different visualizers read the same way, and so this class
    /// can bind the shared ones without knowing anything about the caller.
    enum Binding {
        /// Previous frame's state — read-only in the step kernel.
        static let stateIn = 0
        /// This frame's state — written by both kernels.
        static let stateOut = 1
        static let uniforms = 2
        /// The 64-band spectrum.
        static let bands = 3
        /// The 256-point waveform.
        static let waveform = 4
        /// This frame's sprite records, in a system that has them — written by
        /// the step kernel.
        static let sprites = 5
        /// First index a visualizer may bind its own per-frame constants to.
        static let custom = 6
    }

    /// Vertex-stage indices for the sprite draw (see `encodeSprites`).
    enum VertexBinding {
        /// The sprite records, or the state in a system without them.
        static let sprites = 0
        static let uniforms = 1
        /// First index a visualizer may use for its own vertex-stage data.
        static let custom = 2
    }

    /// The two kernels, which a visualizer makes with its other pipelines.
    nonisolated struct Kernels: Sendable {
        fileprivate let seed, step: MTLComputePipelineState

        /// - Parameters:
        ///   - seed: the kernel that fills a fresh particle at `stateOut`. Runs
        ///     once, over the whole capacity, into both buffers.
        ///   - step: the kernel that advances one particle from `stateIn` to
        ///     `stateOut`.
        init(device: MTLDevice, library: MTLLibrary, seed: String, step: String) throws {
            self.seed = try makeComputePipeline(device: device, library: library, function: seed)
            self.step = try makeComputePipeline(device: device, library: library, function: step)
        }
    }

    /// How many particles the buffers hold. The count actually simulated is
    /// per-frame (a density control), never more than this.
    let capacity: Int

    private let kernels: Kernels
    /// `buffers[0]` is always the most recently simulated state; `buffers[1]`
    /// is the one being written this frame. `step` swaps them. Unsafe only to
    /// the compiler: `init` runs off the main actor, and the SDK doesn't mark
    /// `MTLBuffer` as `Sendable`.
    private nonisolated(unsafe) var buffers: [MTLBuffer]
    private var needsSeed = true
    /// One buffer is enough: a frame writes it and draws from it, and Metal
    /// keeps the next frame's step waiting until that draw is done. Unsafe for
    /// the same reason as `buffers`.
    private nonisolated(unsafe) let sprites: MTLBuffer?

    /// - Parameters:
    ///   - capacity: particle count the buffers are sized for.
    ///   - stateStride: bytes of simulation state per particle. Pass
    ///     `MemoryLayout<YourMirrorStruct>.stride` rather than a literal, so
    ///     the number tracks the layout.
    ///   - spriteStride: bytes per sprite record, if the step kernel writes
    ///     them.
    nonisolated init(
        _ kernels: Kernels,
        device: MTLDevice,
        capacity: Int,
        stateStride: Int,
        spriteStride: Int? = nil
    ) throws {
        self.kernels = kernels
        self.capacity = capacity

        func allocate(_ stride: Int) throws -> MTLBuffer {
            guard let buffer = device.makeBuffer(length: capacity * stride, options: .storageModePrivate)
            else {
                throw VisualizerError.allocationFailed(
                    "\(capacity) particles (\(capacity * stride / 1_024) KB)")
            }
            return buffer
        }
        buffers = [try allocate(stateStride), try allocate(stateStride)]
        sprites = try spriteStride.map(allocate)
    }

    /// The buffer holding the most recently simulated state.
    var state: MTLBuffer { buffers[0] }

    /// Encodes one simulation step, after which `state` is the new one.
    ///
    /// The caller owns the encoder. Before this call it can bind anything else
    /// the kernels need, at `Binding.custom` and up, and in a concurrent encoder
    /// it can dispatch other work next to the simulation. End the encoder before
    /// opening the one that draws the particles: Metal allows one at a time, and
    /// its automatic hazard tracking then makes the vertex stage wait for the
    /// simulation.
    ///
    /// - Parameters:
    ///   - count: how many particles to simulate this frame, clamped to
    ///     `capacity`. Slots beyond it keep their previous state.
    func step(
        on encoder: MTLComputeCommandEncoder,
        count: Int,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        let active = min(max(count, 0), capacity)
        guard active > 0 else { return }
        encoder.setBytes(of: uniforms, index: Binding.uniforms)
        encoder.setBytes(of: snapshot.bands, index: Binding.bands)
        encoder.setBytes(of: snapshot.waveform, index: Binding.waveform)
        encoder.setBuffer(sprites, offset: 0, index: Binding.sprites)

        if needsSeed {
            // Seed both halves of the ping-pong over the whole capacity, so
            // raising the density control later activates slots that already
            // hold a plausible particle rather than uninitialized memory.
            encoder.setComputePipelineState(kernels.seed)
            for buffer in buffers {
                encoder.setBuffer(buffer, offset: 0, index: Binding.stateOut)
                dispatch(kernels.seed, threads: capacity, on: encoder)
            }
            // Only a concurrent encoder needs telling that the step comes after.
            encoder.memoryBarrier(scope: .buffers)
            needsSeed = false
        }

        encoder.setComputePipelineState(kernels.step)
        encoder.setBuffer(buffers[0], offset: 0, index: Binding.stateIn)
        encoder.setBuffer(buffers[1], offset: 0, index: Binding.stateOut)
        dispatch(kernels.step, threads: active, on: encoder)
        buffers.swapAt(0, 1)
    }

    /// The standard particle draw: one instanced quad per particle, four
    /// vertices each, reading the sprite records or, without any, the state.
    ///
    /// Quads rather than Metal point sprites, which is what Nebula used to
    /// draw. A point sprite is always an axis-aligned square, and never wider
    /// than 511 pixels, while a quad the vertex shader positions itself can be
    /// *oriented* — which is what lets a particle stretch along its own
    /// velocity into a motion-blur streak.
    ///
    /// The caller sets the pipeline and binds `VizUniforms` at
    /// `VertexBinding.uniforms` first.
    func encodeSprites(into encoder: MTLRenderCommandEncoder, count: Int) {
        let active = min(max(count, 0), capacity)
        guard active > 0 else { return }
        encoder.setVertexBuffer(sprites ?? state, offset: 0, index: VertexBinding.sprites)
        encoder.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: active)
    }

    /// One thread per particle. `dispatchThreads` (rather than
    /// `dispatchThreadgroups`) lets Metal size the ragged last threadgroup
    /// itself, so the kernel needs no bounds check and never runs on a
    /// particle that doesn't exist.
    private func dispatch(
        _ pipeline: MTLComputePipelineState,
        threads: Int,
        on encoder: MTLComputeCommandEncoder
    ) {
        // A multiple of the GPU's SIMD width, capped so a threadgroup's worth
        // of registers stays comfortable; 256 is the usual sweet spot.
        let width = min(pipeline.maxTotalThreadsPerThreadgroup, 256)
        encoder.dispatchThreads(
            MTLSize(width: threads, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: max(width, 1), height: 1, depth: 1))
    }
}
