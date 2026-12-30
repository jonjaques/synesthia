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
/// Hence the visualizer that comes next is built here, with its textures and
/// buffers, while the old one keeps drawing. All the others only have their shaders
/// compiled once, for that cache. Nothing is made for them to draw with, because
/// for twenty of them that would be hundreds of megabytes.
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

    /// A visualizer ready to draw its first frame on a canvas of this size. Nil when
    /// one of its two steps throws. The old visualizer, if there is one, then stays
    /// on the canvas, and the log says what was missing.
    func build(
        _ make: @escaping VisualizerDescriptor.Make, width: Int, height: Int
    ) async
        -> (any Visualizer)?
    {
        await build { try make($0, $1, $2).prepare(device: $0, width: width, height: height) }
    }

    /// The same for anything else that takes pipelines.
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

    /// The same without a wait, for something small that compiles nothing and belongs to the main thread.
    @MainActor func build<Built>(now make: @MainActor (MTLDevice) throws -> Built) -> Built? {
        do {
            return try make(device)
        } catch {
            log.error("\(Built.self) not built: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Compiles the shaders of all of these, one after the other, and throws the
    /// pipelines away.
    func warmUp(_ makes: [VisualizerDescriptor.Make]) async {
        await withCheckedContinuation { continuation in
            queue.async { [device, library, pixelFormat] in
                for make in makes { _ = try? make(device, library, pixelFormat) }
                continuation.resume()
            }
        }
    }
}
