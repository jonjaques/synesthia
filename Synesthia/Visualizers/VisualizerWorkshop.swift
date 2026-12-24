import Dispatch
import Metal
import os

/// Builds visualizers off the main thread.
///
/// The first time a Mac meets a shader it has to compile it for its own GPU,
/// and for the shaders of one visualizer that takes up to half a second. Done
/// inside `draw` the whole app stands still for that long. macOS keeps the
/// result, so every later build takes a millisecond or so, until an update of
/// the app or of macOS makes it all new again.
///
/// Hence the visualizer somebody just picked is built here while the old one
/// keeps drawing, and the rest are built once and thrown away, which leaves
/// their pipelines in that cache.
nonisolated final class VisualizerWorkshop: Sendable {
    // A queue rather than detached tasks: a compile blocks its thread, and
    // Swift's shared pool is no place to do that.
    //
    // The spares get the same priority as the pick. Metal compiles a pipeline
    // only once, so whoever picks the visualizer being warmed up waits for that
    // compile, and at a lower priority a busy Mac takes seconds over it.
    private let queue = DispatchQueue(
        label: "visualizers", qos: .userInitiated, attributes: .concurrent)
    private let log = Logger(subsystem: "com.jonjaques.Synesthia", category: "visualizers")

    private let device: MTLDevice
    private let library: MTLLibrary
    private let pixelFormat: MTLPixelFormat

    init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) {
        self.device = device
        self.library = library
        self.pixelFormat = pixelFormat
    }

    /// nil when the `init` throws. The old visualizer, if there is one, then
    /// stays on the canvas, and the log says what was missing.
    func build<Built: Sendable>(
        _ make: @escaping @Sendable (MTLDevice, MTLLibrary, MTLPixelFormat) throws -> Built
    ) async -> Built? {
        await withCheckedContinuation { continuation in
            queue.async { [device, library, pixelFormat, log] in
                do {
                    continuation.resume(returning: try make(device, library, pixelFormat))
                } catch {
                    log.error("\(Built.self) not built: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    func warmUp(_ makes: [VisualizerDescriptor.Make]) {
        queue.async { [device, library, pixelFormat] in
            for make in makes { _ = try? make(device, library, pixelFormat) }
        }
    }
}
