import Metal
import Testing

@testable import Synesthia

/// A canvas without a window: the Director and the `Lineup` with made-up visualizers, and frames whose clock, music
/// and mishaps are up to the test. The music comes as `SongMoment`s, from `MadeUpMusic` or a `Playlist`.
@MainActor
final class CanvasRehearsal {
    /// Counts the frames it has drawn, and notes what into.
    final class Counter: Visualizer {
        let id: String
        /// The canvas it was made for.
        let madeFor: SIMD2<Int>
        private(set) var frames = 0
        private(set) var size = SIMD2(0, 0)

        init(_ id: String, madeFor: SIMD2<Int>) {
            self.id = id
            self.madeFor = madeFor
        }

        func draw(_ frame: VisualizerFrame) {
            frames += 1
            size = SIMD2(frame.target.width, frame.target.height)
        }
    }

    /// The Director brought on another one.
    struct Switch: CustomStringConvertible {
        let id: String
        /// When there was something to see of it, and when it had the canvas to itself.
        let began: Double
        fileprivate(set) var ended = Double.infinity
        let isCut: Bool
        /// Seconds that the one before had had the canvas to itself.
        let after: Double
        /// Seconds it had drawn unseen.
        let unseen: Double
        /// The music when it began and when it was over, each with the frame before.
        let start: (before: SongMoment, now: SongMoment)
        fileprivate(set) var end = (before: SongMoment(), now: SongMoment())

        /// Whether the Count began a bar in the frame in which it was over.
        var isOnBarLine: Bool { Self.beginsBar(end) }

        var description: String {
            "\(isCut ? "Cut" : "Crossfade") from \(began) to \(ended), \(after) s after the last one"
        }

        fileprivate static func beginsBar(_ frames: (before: SongMoment, now: SongMoment)) -> Bool {
            frames.now.beatInBar == 0 && Int(frames.now.beats) > Int(frames.before.beats)
        }
    }

    let fps: Double
    let lineup: Lineup
    /// What is heard at a time since the start.
    var music: (Double) -> SongMoment
    var cast = Cast(all: ["a", "b", "c", "d"].map { CanvasRehearsal.descriptor($0) }, month: 6)
    var isOn = true
    var selected = "a"
    /// The options are open.
    var isTuning = false
    /// Somebody has paused the music.
    var isPaused = false
    /// Reduce Motion.
    var isCalm = false
    /// Has the next frame find that an earlier one was lost.
    var losesFrame = false
    var buildTime: Double
    /// Nobody can build these.
    var broken: Set<String> {
        get { bench.broken }
        set { bench.broken = newValue }
    }
    /// Every one that was built, in order.
    private(set) var built: [Counter] = []
    private(set) var switches: [Switch] = []
    private(set) var now = 0.0
    private(set) var framesOfTwo = 0.0

    private let context: MetalRenderContext
    private let textures: MusicTextures
    private let director: SharedDirector
    private var canvas: MTLTexture
    private let bench = Bench()
    private var building: Task<Void, Never>?
    private var isDueAt = Double.infinity
    private var frames = 0
    private var last = SongMoment()
    private var hasSettledAt = 0.0
    private var lastSound = 0.0

    /// Where whatever is being built waits until its time is over.
    private final class Bench {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var built: (Counter) -> Void = { _ in }
        var broken: Set<String> = []
        private(set) var tries = 0

        func build(_ id: String, _ width: Int, _ height: Int) async -> Counter? {
            tries += 1
            if broken.contains(id) { return nil }
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
            let counter = Counter(id, madeFor: SIMD2(width, height))
            built(counter)
            return counter
        }
    }

    /// With these `dice` a, b, c and d take turns. Two windows have the same `director`.
    init(
        to music: @escaping (Double) -> SongMoment, buildTime: Double = 0, fps: Double = 60,
        dice: @escaping () -> Double = { 0 }, director: SharedDirector? = nil
    ) throws {
        context = try #require(MetalRenderContext.shared)
        textures = try MusicTextures(device: context.device)
        (self.music, self.buildTime, self.fps) = (music, buildTime, fps)
        self.director = director ?? SharedDirector(Director(dice: dice))
        canvas = try Self.texture(context.device, 64, 40)
        lineup = Lineup(find: Self.descriptor, make: { [bench] in await bench.build($0.id, $1, $2) })
        lineup.crossfader = try CrossfadeRenderer(
            device: context.device, library: context.library, pixelFormat: canvas.pixelFormat)
        bench.built = { [unowned self] in built.append($0) }
    }

    convenience init(to music: MadeUpMusic = MadeUpMusic(), buildTime: Double = 0, fps: Double = 60) throws {
        try self.init(to: music.moment, buildTime: buildTime, fps: fps)
    }

    /// Any id will do. Its `make` is for a workshop, and there is none here.
    static func descriptor(_ id: String) -> VisualizerDescriptor { descriptor(id, energy: 0...1) }

    static func descriptor(_ id: String, energy: ClosedRange<Double>) -> VisualizerDescriptor {
        VisualizerDescriptor(id: id, name: id, tagline: "", energy: energy, isBright: false, options: []) {
            _, _, _ in
            throw VisualizerError.allocationFailed("not built this way here")
        }
    }

    /// How often somebody has asked for one to be built.
    var tries: Int { bench.tries }

    /// The one that isn't on the canvas yet.
    var next: Counter? { lineup.next?.visualizer as? Counter }

    func resize(width: Int, height: Int) throws {
        canvas = try Self.texture(context.device, width, height)
    }

    /// Frames until this one has the canvas to itself, and when that was.
    @discardableResult
    func settle(on id: String) async throws -> Double {
        try await run { self.lineup.isSettled(on: id) }
        return now
    }

    /// The window is only opened then.
    func skip(to time: Double) { frames = Int((time * fps).rounded()) }

    func run(seconds: Double) async throws { try await run(until: now + seconds) }

    func run(until end: Double) async throws {
        try await run(limit: .infinity) { self.now >= end - 0.5 / self.fps }
    }

    /// Frames until something is the case, two minutes at the most.
    func run(limit: Double = 120, until isDone: () -> Bool) async throws {
        let start = now
        repeat {
            try #require(now - start < limit, "it never happened")
            try await frame()
        } while !isDone()
    }

    private func frame() async throws {
        frames += 1
        now = Double(frames) / fps
        // Other tests wait for this actor.
        if frames.isMultiple(of: 60) { await Task.yield() }
        // What is built comes in between two frames.
        if lineup.building != building {
            building = lineup.building
            isDueAt = now + buildTime
        }
        if now >= isDueAt {
            isDueAt = .infinity
            bench.isOpen = true
            for build in bench.waiting { build.resume() }
            bench.waiting = []
            await building?.value
            bench.isOpen = false
        }

        if !isPaused { lastSound = now }
        let (moment, target) = (music(now), FrameTarget(canvas))
        let step = director.advance(
            lineup, at: now, by: 1 / fps, moment: moment,
            canvas: lineup.canvas(selected: selected, isBusy: isTuning, silence: now - lastSound),
            isOn: isOn, cast: { cast })
        let (wasFading, unseen) = (lineup.fade != nil, lineup.next?.drawnAlong ?? 0)
        let wasSettled = lineup.isSettled(on: selected)
        let successor = lineup.advance(
            selected, at: now, by: 1 / fps, width: target.width, height: target.height,
            isCalm: isCalm, hasLostFrame: losesFrame, step: step)
        losesFrame = false
        if let successor {
            selected = successor
            let isCut = lineup.fade == nil
            switches.append(
                Switch(
                    id: successor, began: now, isCut: isCut, after: now - hasSettledAt, unseen: unseen,
                    start: (last, moment)))
            if isCut {
                (switches[switches.count - 1].ended, switches[switches.count - 1].end) = (now, (last, moment))
                hasSettledAt = now
            }
        } else if wasFading, lineup.fade == nil, switches.last?.ended == .infinity {
            (switches[switches.count - 1].ended, switches[switches.count - 1].end) = (now, (last, moment))
            hasSettledAt = now
        } else if !wasSettled, lineup.isSettled(on: selected) {
            hasSettledAt = now
        }
        last = moment
        try draw(into: target)
    }

    private func draw(into target: FrameTarget) throws {
        let isShared = lineup.isShared
        let commandBuffer = try #require(context.queue.makeCommandBuffer())
        var drawn: [String] = []
        lineup.draw(into: target, commandBuffer: commandBuffer) { act, target in
            drawn.append(act.id)
            let isOnCanvas = target.texture() === canvas
            // Not `#expect` for each of a hundred thousand frames.
            if isOnCanvas != (act.id == lineup.current?.id && lineup.fade == nil) {
                Issue.record("somebody sees \(act.id)")
            }
            act.visualizer.draw(
                VisualizerFrame(
                    target: target, commandBuffer: commandBuffer, uniforms: VizUniforms(),
                    snapshot: AudioSnapshot(), music: textures))
        }
        commandBuffer.commit()
        if drawn.count == 2 { framesOfTwo += 1 }
        if lineup.current != nil, drawn.count != (isShared ? 2 : 1) { Issue.record("\(drawn) drew") }
        // Whatever is on the canvas draws in every frame.
        if drawn.last != lineup.current?.id { Issue.record("\(drawn) drew") }
    }

    private static func texture(_ device: MTLDevice, _ width: Int, _ height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return try #require(device.makeTexture(descriptor: descriptor))
    }
}
