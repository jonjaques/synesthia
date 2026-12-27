import Metal
import Testing

@testable import Synesthia

/// Tests for how a visualizer gets onto the canvas.
///
/// Whether the next one has been drawing unseen for five seconds can't be told by
/// looking, and neither can what it cost when it turned out not to be needed.
@MainActor
struct LineupTests {

    // MARK: - An automatic switch

    /// In a song at any speed it has drawn for five seconds, comes in on a kick, and
    /// doesn't let the kick go by that it was due on.
    @Test(arguments: [0.35, 0.5, 0.73, 1, 2, 5])
    func beforeAnAutomaticSwitchTheNextOneHasDrawnForFiveSeconds(pace: Double) async throws {
        let stage = try Rehearsal(secondsPerBeat: pace, buildTime: 0.5)
        let began = try await stage.settle(on: "a")
        try await stage.run { stage.lineup.current?.id == "b" }

        let next = try #require(stage.built.last)
        #expect(next.id == "b")
        // The frame it comes in on is its first in the crossfade.
        let unseen = Double(next.frames - 1) / Rehearsal.fps
        #expect(unseen >= 5)
        // A beat more where the last of the ten seconds falls right on a kick.
        #expect(unseen < 5.6 + pace)
        #expect(stage.lineup.fade != nil)
        #expect(stage.lineup.current?.enteredAt == -.infinity, "the fade is its entrance")
        #expect(stage.isOnBeat)

        // 16 kicks and 10 seconds, whichever takes longer, and then the next kick.
        #expect(stage.now - began >= 10)
        #expect(stage.beats >= 16)
        #expect(stage.now - began < max(15 * pace, 10) + pace + 0.1)
        #expect(stage.selected == "b")
    }

    /// Nobody pays for two visualizers for longer than it takes.
    @Test func twoDrawNoLongerThanTheyHaveTo() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run(seconds: 60)
        let switches = stage.built.count - 1
        #expect(switches >= 3)
        // Six seconds and a crossfade for each.
        #expect(stage.framesOfTwo / Rehearsal.fps < Double(switches + 1) * (6.1 + Crossfade.duration))
    }

    /// Ambient music has a kick now and then, or a few in a row and then none for a while.
    /// Nobody can guess the moment there. It switches all the same, on a kick, with one
    /// that has had its five seconds, and two don't draw all the time.
    @Test(arguments: [
        (gaps: [12], atLeast: 3), (gaps: [15], atLeast: 2), (gaps: [13, 11.5, 17], atLeast: 2),
        (gaps: [0.5, 0.5, 10], atLeast: 8), (gaps: [0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 9], atLeast: 15),
    ])
    func withFewKicksItSwitchesToo(gaps: [Double], atLeast: Int) async throws {
        let stage = try Rehearsal(gaps: gaps, buildTime: 0.5)
        stage.rules.beats = 8
        var switches = 0
        try await stage.run(limit: 301) {
            if stage.hasSwitched {
                switches += 1
                #expect(stage.isOnBeat)
                let frames = (stage.lineup.current?.visualizer as? Rehearsal.Counter)?.frames ?? 0
                #expect(Double(frames - 1) / Rehearsal.fps >= 5)
            }
            return stage.now >= 300
        }
        #expect(switches >= atLeast)
        // The first one, and perhaps the next.
        #expect(stage.built.count <= switches + 2, "one was thrown away")
        #expect(stage.framesOfTwo / Rehearsal.fps < Double(16 * (switches + 1)))
    }

    /// The kicks stop two seconds before the switch, for half a minute. The next one
    /// gets the rest of its five seconds, waits, and is there when the music goes on.
    @Test func inABreakTheNextOneRests() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > Int(3 * Rehearsal.fps) }
        stage.hasBeat = false
        try await stage.run(seconds: 10)
        let next = try #require(stage.next)
        let frames = next.frames
        #expect(Double(frames) / Rehearsal.fps >= 5)
        #expect(!stage.lineup.isShared)
        #expect(stage.lineup.crossfader?.isEmpty == true, "it holds a canvas of memory for nobody")

        try await stage.run(seconds: 20)
        #expect(stage.lineup.current?.id == "a")
        #expect(next.frames == frames, "drew for nobody through all of the break")

        stage.hasBeat = true
        let resumed = stage.now
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.lineup.current?.visualizer === next)
        #expect(stage.now - resumed < 3)
    }

    /// Somebody has the options open. The canvas stays as it is under their hand, and
    /// doesn't change the moment they are done.
    @Test func nothingSwitchesWhileSomebodyIsTuning() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > Int(3 * Rehearsal.fps) }
        stage.isTuning = true
        try await stage.run(seconds: 20)
        #expect(stage.lineup.current?.id == "a")
        #expect(!stage.lineup.isShared)

        stage.isTuning = false
        let done = stage.now
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.now - done >= 5)
    }

    /// Off, or with Reduce Motion on.
    @Test func whereItIsOffNothingIsBuiltAhead() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        stage.rules.isOn = false
        try await stage.run(seconds: 30)
        #expect(stage.built.map(\.id) == ["a"])
        #expect(stage.framesOfTwo == 0)
    }

    @Test func turnedOffHalfwayTheNextOneIsLetGo() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        #expect(stage.lineup.crossfader?.isEmpty == false)
        stage.rules.isOn = false
        try await stage.run(seconds: 1 / Rehearsal.fps)
        #expect(stage.lineup.next == nil)
        #expect(!stage.lineup.isShared)
        #expect(stage.lineup.crossfader?.isEmpty == true, "nobody lets go of its texture")
    }

    // MARK: - A pick by hand

    /// It is on the canvas in the first frame after it is built, and that is the first
    /// frame it draws.
    @Test func onePickedByHandComesInAsSoonAsItIsReady() async throws {
        let stage = try Rehearsal(buildTime: 0.5)
        try await stage.settle(on: "a")
        stage.selected = "c"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "c" }
        #expect(abs(stage.now - picked - 0.5) < 2.5 / Rehearsal.fps)
        #expect(stage.built.last?.frames == 1)
        #expect(stage.lineup.leaving?.id == "a", "it is still there to fade from")
    }

    /// The one that is drawing along at the time is there already.
    @Test func pickingTheOneThatDrawsAlongBringsItInAtOnce() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5, buildTime: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        stage.selected = "b"
        try await stage.run(seconds: 1 / Rehearsal.fps)
        #expect(stage.lineup.current?.id == "b")
        #expect(stage.built.map(\.id) == ["a", "b"])
    }

    /// Any other takes its place, and isn't held up by it.
    @Test func pickingAnotherEndsTheDrawingAlong() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5, buildTime: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let unwanted = try #require(stage.next)
        let frames = unwanted.frames
        stage.selected = "d"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "d" }
        #expect(stage.now - picked < 0.6)
        #expect(unwanted.frames == frames)
    }

    /// Never three at a time, so the fade under way has to end first. It hurries.
    @Test func aThirdPickWaitsForTheFade() async throws {
        let stage = try Rehearsal()
        try await stage.settle(on: "a")
        stage.selected = "b"
        try await stage.run { stage.lineup.fade != nil }
        stage.selected = "c"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "c" }
        #expect(stage.now - picked < 0.4)
        #expect(stage.lineup.leaving?.id == "b")
    }

    @Test func aPickThatIsTakenBackChangesNothing() async throws {
        let stage = try Rehearsal(buildTime: 0.5)
        try await stage.settle(on: "a")
        stage.selected = "c"
        try await stage.run(seconds: 0.2)
        stage.selected = "a"
        try await stage.run(seconds: 2)
        #expect(stage.lineup.current?.id == "a")
        #expect(stage.lineup.next == nil)
        #expect(stage.framesOfTwo == 0)
    }

    /// Flipping through them, the first of two picks can be the last to be ready. Nobody
    /// wants it anymore by then, and it doesn't take the place of the second.
    @Test func whatIsBuiltTooLateIsDropped() async throws {
        var benches: [String: CheckedContinuation<Void, Never>] = [:]
        let lineup = Lineup(find: Rehearsal.descriptor) { descriptor, width, height in
            await withCheckedContinuation { benches[descriptor.id] = $0 }
            return Rehearsal.Counter(descriptor.id, madeFor: SIMD2(width, height))
        }
        var builds: [Task<Void, Never>?] = []
        for id in ["a", "b"] {
            lineup.advance(id)
            builds.append(lineup.building)
            for _ in 0..<1000 where benches[id] == nil { await Task.yield() }
        }
        try #require(benches["b"]).resume()
        await builds[1]?.value
        try #require(benches["a"]).resume()
        await builds[0]?.value
        #expect(lineup.next?.id == "b")
        lineup.advance("b")
        #expect(lineup.current?.id == "b")
    }

    // MARK: - Its entrance

    /// With Reduce Motion the pictures dissolve in place, and no wave runs over them.
    @Test(arguments: [true, false])
    func theFadeKnowsAboutReduceMotion(isCalm: Bool) async throws {
        let stage = try Rehearsal()
        stage.isCalm = isCalm
        try await stage.settle(on: "a")
        stage.selected = "b"
        try await stage.run { stage.lineup.fade != nil }
        #expect(stage.lineup.fade?.isCalm == isCalm)
    }

    /// At launch there is nothing to fade from, and after a lost frame there isn't either.
    /// So `intro` begins with its first frame.
    @Test func withNothingToFadeFromItsIntroBegins() async throws {
        let stage = try Rehearsal(buildTime: 0.5)
        let launched = try await stage.settle(on: "a")
        #expect(stage.lineup.current?.enteredAt == launched)
        stage.losesFrame = true
        let repaired = try await stage.settle(on: "a")
        #expect(repaired > launched)
        #expect(stage.lineup.current?.enteredAt == repaired)
        #expect(stage.built.count == 2)
    }

    /// For a moment after launch there is no crossfader. One replaces another at once
    /// then, and an automatic switch doesn't wait for seconds that nobody can draw.
    @Test func withoutACrossfaderOneReplacesAnotherAtOnce() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        stage.lineup.crossfader = nil
        try await stage.settle(on: "a")
        let turn = stage.lineup.turn
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.hasSwitched)
        #expect(stage.lineup.fade == nil)
        #expect(stage.lineup.current?.enteredAt == stage.now)
        #expect(stage.lineup.turn == turn + 1)
        #expect(stage.framesOfTwo == 0)
    }

    // MARK: - What can happen meanwhile

    /// The window is dragged larger while the next one draws along. Both are told.
    @Test func aNewCanvasSizeReachesBoth() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        try stage.resize(width: 96, height: 48)
        try await stage.run(seconds: 1 / Rehearsal.fps)
        #expect(stage.next?.size == SIMD2(96, 48))
        #expect(stage.built.first?.size == SIMD2(96, 48))
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.built.count == 2, "and it goes on as if nothing had happened")

        // Whatever is built from here on is made for the canvas as it is now.
        try await stage.run { stage.built.count == 3 }
        #expect(stage.built.map(\.madeFor) == [SIMD2(64, 40), SIMD2(64, 40), SIMD2(96, 48)])
    }

    /// The GPU hung while both were drawing. What the next one has drawn may be gone,
    /// so it is built again and has its five seconds again.
    @Test func aLostFrameSpoilsBoth() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > Int(4 * Rehearsal.fps) }
        stage.losesFrame = true
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.built.map(\.id) == ["a", "b", "a", "b"])
        #expect(Double(try #require(stage.built.last).frames - 1) / Rehearsal.fps >= 5)
    }

    /// The same, and in that very frame somebody picks the one that was drawing along.
    @Test func oneThatHasLostAFrameNeverComesOn() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let spoilt = try #require(stage.next)
        stage.losesFrame = true
        stage.selected = "b"
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.lineup.current?.visualizer !== spoilt)
    }

    /// Too many hangs, and macOS turns down every frame. Building something in each of
    /// them would only make that worse.
    @Test func whenEveryFrameIsLostItBuildsOnceASecond() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let before = stage.built.count
        for _ in 0..<Int(10 * Rehearsal.fps) {
            stage.losesFrame = true
            try await stage.run(seconds: 1 / Rehearsal.fps)
        }
        #expect(stage.built.count - before <= 11)
        #expect(stage.lineup.current?.id == "a")
    }

    /// One that can't be built, a plugin with a typo, say. It fails quickly, and trying it
    /// again in every frame would keep the workshop busy for nothing.
    @Test func whatCannotBeBuiltIsNotTriedInEveryFrame() async {
        var tries = 0
        let lineup = Lineup(find: Rehearsal.descriptor) { _, _, _ in
            tries += 1
            return nil
        }
        let began = ContinuousClock.now
        for _ in 0..<60 {
            lineup.advance("a")
            await Task.yield()
        }
        // One, and one for each second that a busy Mac takes over this.
        let seconds = (ContinuousClock.now - began) / .seconds(1)
        #expect(tries >= 1 && tries <= 2 + Int(seconds))
        #expect(lineup.current == nil)
    }

    /// Whoever measures the canvas starts over when another visualizer has it alone.
    @Test func eachTimeOneHasTheCanvasToItselfIsANewTurn() async throws {
        let stage = try Rehearsal(secondsPerBeat: 0.5)
        try await stage.settle(on: "a")
        let turn = stage.lineup.turn
        try await stage.run { stage.lineup.fade != nil }
        #expect(stage.lineup.turn == turn, "drawing along isn't one")
        #expect(stage.lineup.isShared)
        try await stage.run { stage.lineup.fade == nil }
        #expect(stage.lineup.turn == turn + 1)
        #expect(!stage.lineup.isShared)
    }
}

extension Lineup {
    /// A frame with nothing else going on, for what doesn't take a clock.
    fileprivate func advance(_ selected: String) {
        _ = advance(
            selected, at: 0, by: 0, width: 64, height: 40, isCalm: false, isBusy: false, hasLostFrame: false
        ) { .stay }
    }
}

/// A canvas without a window: four made-up visualizers, and frames whose clock, kicks
/// and mishaps are up to the test.
@MainActor
private final class Rehearsal {
    static let fps = 60.0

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

    let lineup: Lineup
    var selected = "a"
    var rules = AutomaticSwitch.Rules(
        isOn: true, beats: 16, seconds: 10, order: ["a", "b", "c", "d"], excluded: [])
    var isTuning = false
    /// Reduce Motion.
    var isCalm = false
    var hasBeat = true
    /// Has the next frame find that an earlier one was lost.
    var losesFrame = false
    /// Every one that was built, in order.
    private(set) var built: [Counter] = []
    private(set) var now = 0.0
    private(set) var framesOfTwo = 0.0
    /// Kicks since the current one has had the canvas to itself, and whether the last
    /// frame had one.
    private(set) var beats = 0
    private(set) var isOnBeat = false
    /// Whether that frame brought in another one by itself.
    private(set) var hasSwitched = false

    private let context: MetalRenderContext
    private var automatic = AutomaticSwitch()
    private var canvas: MTLTexture
    /// Seconds from kick to kick, over and over again.
    private let gaps: [Double]
    private var kicks = 0
    private var sinceBeat = 0.0
    private let bench: Bench
    private let buildTime: Double
    private var building: Task<Void, Never>?
    private var isDueAt = Double.infinity

    /// Where whatever is being built waits until its time is over.
    private final class Bench {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var built: (Counter) -> Void = { _ in }

        func build(_ id: String, _ width: Int, _ height: Int) async -> Counter {
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
            let counter = Counter(id, madeFor: SIMD2(width, height))
            built(counter)
            return counter
        }
    }

    convenience init(secondsPerBeat: Double = .infinity, buildTime: Double = 0) throws {
        try self.init(gaps: [secondsPerBeat], buildTime: buildTime)
    }

    init(gaps: [Double], buildTime: Double) throws {
        context = try #require(MetalRenderContext.shared)
        self.gaps = gaps
        self.buildTime = buildTime
        canvas = try Self.texture(context.device, 64, 40)
        let bench = Bench()
        self.bench = bench
        lineup = Lineup(find: Self.descriptor, make: { await bench.build($0.id, $1, $2) })
        lineup.crossfader = try CrossfadeRenderer(
            device: context.device, library: context.library, pixelFormat: canvas.pixelFormat)
        bench.built = { [unowned self] in built.append($0) }
    }

    /// Any id will do. Its `make` is for a workshop, and there is none here.
    static func descriptor(_ id: String) -> VisualizerDescriptor {
        VisualizerDescriptor(id: id, name: id, tagline: "", energy: 0...1, isBright: false, options: []) {
            _, _, _ in
            throw VisualizerError.allocationFailed("not built this way here")
        }
    }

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

    func run(seconds: Double) async throws {
        let end = now + seconds - 0.5 / Self.fps
        try await run { self.now >= end }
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
        now += 1 / Self.fps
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

        sinceBeat = hasBeat ? sinceBeat + 1 / Self.fps : 0
        let gap = gaps[kicks % gaps.count]
        isOnBeat = sinceBeat >= gap - 1e-9
        if isOnBeat {
            sinceBeat -= gap
            kicks += 1
            if lineup.isSettled(on: selected) { beats += 1 }
        }

        let target = FrameTarget(canvas)
        let successor = lineup.advance(
            selected, at: now, by: 1 / Self.fps, width: target.width, height: target.height,
            isCalm: isCalm, isBusy: isTuning, hasLostFrame: losesFrame
        ) {
            automatic.advance(current: selected, isHit: isOnBeat, dt: 1 / Self.fps, rules: rules)
        }
        if let successor { selected = successor }
        hasSwitched = successor != nil
        losesFrame = false

        guard let commandBuffer = context.queue.makeCommandBuffer() else { return }
        let isShared = lineup.isShared
        var drawn: [String] = []
        lineup.draw(into: target, commandBuffer: commandBuffer) { act, target in
            drawn.append(act.id)
            let isOnCanvas = target.texture() === canvas
            #expect(
                isOnCanvas == (act.id == lineup.current?.id && lineup.fade == nil), "somebody sees \(act.id)")
            act.visualizer.draw(
                VisualizerFrame(
                    target: target, commandBuffer: commandBuffer, uniforms: VizUniforms(),
                    snapshot: AudioSnapshot()))
        }
        commandBuffer.commit()
        if drawn.count == 2 { framesOfTwo += 1 }
        #expect(drawn.count == (isShared ? 2 : 1) || lineup.current == nil)
        #expect(drawn.last == lineup.current?.id, "whatever is on the canvas draws in every frame")
    }

    private static func texture(_ device: MTLDevice, _ width: Int, _ height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        return try #require(device.makeTexture(descriptor: descriptor))
    }
}
