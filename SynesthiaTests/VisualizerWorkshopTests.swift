import Foundation
import Metal
import Synchronization
import Testing

@testable import Synesthia

/// Tests for building a visualizer in two steps.
///
/// After launch the first step runs for every visualizer there is, and nobody would
/// notice if one of them made its textures there. With twenty of them the app would
/// only take hundreds of megabytes for a moment.
@MainActor
struct VisualizerWorkshopTests {

    @Test func theWarmUpMakesNoTextureAndNoBuffer() async throws {
        let context = try #require(MetalRenderContext.shared)
        for descriptor in VisualizerRegistry.shared.all {
            let device = WatchedDevice(context.device)
            let workshop = VisualizerWorkshop(
                device: device.standIn, library: context.library, pixelFormat: .bgra8Unorm)
            await workshop.warmUp([descriptor.make])
            #expect(
                device.asked.contains { $0.contains("PipelineState") }, "\(descriptor.id) compiled nothing")
            #expect(device.memory == [], "\(descriptor.id)")
        }
    }

    /// The check on the check: a texture and a buffer do show up. It takes a made-up
    /// visualizer, because a real one that is a single fragment function needs neither.
    @Test func theStandInNoticesATextureAndABuffer() throws {
        let context = try #require(MetalRenderContext.shared)
        let device = WatchedDevice(context.device)
        let pipelines = MadeUp.Pipelines {}
        #expect(device.memory == [])
        _ = pipelines.prepare(device: device.standIn, width: 320, height: 200)
        #expect(device.memory.count == 2)
    }

    /// The first can take half a second and the second may fill tens of megabytes. On the
    /// main thread the whole app would stand still for that.
    @Test func neitherStepRunsOnTheMainThread() async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let onMain = Mutex<[Bool]>([])
        let make: VisualizerDescriptor.Make = { _, _, _ in
            MadeUp.Pipelines { onMain.withLock { $0.append(Thread.isMainThread) } }
        }
        #expect(await workshop.build(make, width: 320, height: 200) != nil)
        #expect(onMain.withLock { $0 } == [false, false])
        await workshop.warmUp([make])
        #expect(onMain.withLock { $0 } == [false, false, false])
    }

    /// Whatever the first frame needs is there when it is drawn. Otherwise the main
    /// thread would make it, in the middle of a switch.
    @Test func theFirstFrameMakesNothingNew() async throws {
        let context = try #require(MetalRenderContext.shared)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 320, height: 200, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .private
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        for descriptor in VisualizerRegistry.shared.all {
            let device = WatchedDevice(context.device)
            let workshop = VisualizerWorkshop(
                device: device.standIn, library: context.library, pixelFormat: canvas.pixelFormat)
            let visualizer = try #require(
                await workshop.build(descriptor.make, width: canvas.width, height: canvas.height))
            let prepared = device.memory

            let commandBuffer = try #require(context.queue.makeCommandBuffer())
            var uniforms = VizUniforms()
            uniforms.resolution = SIMD2(Float(canvas.width), Float(canvas.height))
            visualizer.draw(
                into: FrameTarget(canvas), commandBuffer: commandBuffer, uniforms: uniforms,
                snapshot: AudioSnapshot())
            commandBuffer.commit()
            #expect(device.memory == prepared, "\(descriptor.id)")
        }
    }

    @Test func oneThatCannotBeBuiltIsNil() async throws {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let make: VisualizerDescriptor.Make = {
            try FullscreenShaderVisualizer.Pipelines(
                fragment: "noSuchFunction", device: $0, library: $1, pixelFormat: $2)
        }
        #expect(await workshop.build(make, width: 320, height: 200) == nil)
        // And the warm-up goes on to the next.
        await workshop.warmUp([make, make])
    }
}

/// Draws nothing. The second step asks for a texture and a buffer, and both steps say
/// when they run.
private final class MadeUp: Visualizer {
    nonisolated struct Pipelines: VisualizerPipelines {
        private let step: @Sendable () -> Void

        init(_ step: @escaping @Sendable () -> Void) {
            self.step = step
            step()
        }

        func prepare(device: MTLDevice, width: Int, height: Int) -> any Visualizer {
            step()
            _ = device.makeTexture(descriptor: MTLTextureDescriptor())
            _ = device.makeBuffer(length: 16)
            return MadeUp()
        }
    }

    private nonisolated init() {}

    func draw(
        into target: FrameTarget, commandBuffer: MTLCommandBuffer, uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {}
}

/// Stands in for the GPU, passes everything on to the real one and writes down what it
/// was asked for.
private nonisolated final class WatchedDevice: NSObject, @unchecked Sendable {
    private let device: any MTLDevice
    private let lock = NSLock()
    private var selectors: [String] = []

    init(_ device: any MTLDevice) {
        self.device = device
    }

    /// It answers to every message a device does, which is all that Objective-C asks
    /// of one.
    var standIn: any MTLDevice { unsafeBitCast(self, to: (any MTLDevice).self) }

    var asked: [String] { lock.withLock { selectors } }

    /// What takes up memory of its own.
    var memory: [String] {
        asked.filter { selector in
            selector.hasPrefix("new") && ["Texture", "Buffer", "Heap"].contains { selector.contains($0) }
        }
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        lock.withLock { selectors.append(NSStringFromSelector(selector)) }
        return device
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || device.responds(to: selector)
    }
}
