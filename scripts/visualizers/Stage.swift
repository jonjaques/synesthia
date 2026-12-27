import Foundation
import Metal

/// The GPU, and the shaders that `build.sh` compiled.
struct Studio {
    let device: MTLDevice
    let queue: MTLCommandQueue
    /// What the app's default library has in it.
    let library: MTLLibrary
    /// The strobes and pulses that check the check.
    let controls: MTLLibrary

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Complaint("There is no GPU here to draw with.")
        }
        self.device = device
        self.queue = queue
        library = try device.makeLibrary(URL: Repository.tool.appending(path: "app.metallib"))
        controls = try device.makeLibrary(URL: Repository.tool.appending(path: "controls.metallib"))
    }
}

/// Draws one visualizer frame by frame, as the canvas does. But the clock is handed in, and every frame is
/// finished before the next one begins. So a picture depends on nothing but what is given here.
final class Stage {
    let width: Int
    let height: Int
    var tuning: VisualizerTuning
    var reduceMotion = false
    var cover: CoverColors?
    /// Milliseconds the GPU spent on the last frame.
    private(set) var cost = 0.0

    private let studio: Studio
    private let descriptor: VisualizerDescriptor
    private let visualizer: any Visualizer
    private var composer = FrameComposer()
    private let music: MusicTextures
    private let canvas: MTLTexture
    private let copy: MTLBuffer
    private var bytes: [UInt8]

    /// What the canvas has.
    static let format = MTLPixelFormat.bgra8Unorm

    init(_ descriptor: VisualizerDescriptor, _ width: Int, _ height: Int, studio: Studio) throws {
        (self.studio, self.descriptor, self.width, self.height) = (studio, descriptor, width, height)
        tuning = .defaults(for: descriptor)
        music = try MusicTextures(device: studio.device)
        let library = Controls.all.contains { $0.id == descriptor.id } ? studio.controls : studio.library
        visualizer = try descriptor.make(studio.device, library, Self.format)
            .prepare(device: studio.device, width: width, height: height)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.format, width: width, height: height, mipmapped: false)
        size.usage = [.renderTarget, .shaderRead]
        size.storageMode = .private
        guard let canvas = studio.device.makeTexture(descriptor: size),
            let copy = studio.device.makeBuffer(length: width * height * 4, options: .storageModeShared)
        else { throw Complaint("There is no memory for a canvas of \(width) × \(height).") }
        (self.canvas, self.copy) = (canvas, copy)
        bytes = [UInt8](repeating: 0, count: copy.length)
    }

    /// Draws the frame of one moment and waits for it. `time` is in seconds and only ever goes up.
    func draw(
        time: Double, dt: Double, _ snapshot: AudioSnapshot, _ moment: SongMoment
    ) throws {
        guard let commandBuffer = studio.queue.makeCommandBuffer() else {
            throw Complaint("Metal has no command buffer to give.")
        }
        composer.advance(
            snapshot: snapshot, moment: moment, cover: cover, time: Float(time),
            dt: Float(dt), reduceMotion: reduceMotion, music: music)
        let uniforms = composer.uniforms(
            tuning: tuning, descriptor: descriptor,
            resolution: SIMD2(Float(width), Float(height)), sinceBuild: .infinity)
        visualizer.draw(
            VisualizerFrame(
                target: FrameTarget(canvas), commandBuffer: commandBuffer, uniforms: uniforms,
                snapshot: snapshot, music: music))
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw Complaint("The GPU gave up on \(descriptor.id): \(error.localizedDescription)")
        }
        cost = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
    }

    /// Draws every frame from one moment of a song to another, and calls `each` with the moment after each.
    /// `lap` is how often all of it has been played already, for a song that plays again and again, and `after`
    /// how many seconds the app has been running when the song begins.
    func play(
        _ hearing: Hearing, _ timeline: Timeline, from start: Double, to end: Double, rate: Double = 60,
        lap: Int = 0, after: Double = 0, each: (Double) throws -> Void = { _ in }
    ) throws {
        for frame in 0..<Int(((end - start) * rate).rounded()) {
            let time = start + Double(frame) / rate
            try autoreleasepool {
                try draw(
                    time: after + Double(lap) * (end - start) + time, dt: 1 / rate,
                    hearing.snapshot(at: time),
                    timeline.at(time, lap: lap))
                try each(time)
            }
        }
    }

    /// The last frame as BGRA bytes, from the top left. In a command buffer of its own, so that it doesn't count
    /// toward the cost.
    func picture() throws -> [UInt8] {
        guard let commandBuffer = studio.queue.makeCommandBuffer(),
            let encoder = commandBuffer.makeBlitCommandEncoder()
        else { throw Complaint("Metal has no command buffer to give.") }
        encoder.copy(
            from: canvas, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: copy, destinationOffset: 0, destinationBytesPerRow: width * 4,
            destinationBytesPerImage: copy.length)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        // Always the same array, because a new one of this size costs more than drawing the frame.
        bytes.withUnsafeMutableBytes {
            $0.copyMemory(from: UnsafeRawBufferPointer(start: copy.contents(), count: copy.length))
        }
        return bytes
    }
}

/// Something that ends the run, in words for whoever started it.
struct Complaint: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}
