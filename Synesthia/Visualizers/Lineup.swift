import Metal

/// The visualizers that are alive, and which of them draw.
///
/// Nearly always that is one. A second draws while one fades into the other, and in
/// the last seconds before the Director brings it on. Then it draws into a texture that
/// nobody sees, so that it comes in as if it had been on for a while: a simulation
/// has run up, and a picture that feeds on its last frame is full. Somebody who picks
/// one by hand is waiting for it, so that one comes in as soon as it is built.
///
/// This knows how to get a visualizer onto the canvas and leaves it to others when: the
/// `Director` says which one is next, in about how many seconds, and whether with a Crossfade
/// or a Cut, and the user picks whenever they like. It takes the clock and the canvas as values,
/// so the tests can run one with made-up visualizers.
final class Lineup {
    /// A visualizer that has been built, and what it takes to draw it.
    struct Act {
        let descriptor: VisualizerDescriptor
        let visualizer: any Visualizer
        /// When its `intro` began. One that fades in from another has none, and one
        /// that nobody sees yet has nothing to show it to.
        fileprivate(set) var enteredAt = -Double.infinity
        /// Seconds it has drawn unseen.
        fileprivate(set) var drawnAlong = 0.0
        var id: String { descriptor.id }
    }

    /// Seconds the next one draws along unseen before the Director brings it on.
    static let secondsUnseen = 5.0
    /// How much earlier than that it starts. The moment is an estimate, and a bar line
    /// that comes a little early mustn't find it a few frames short.
    static let margin = 0.5

    /// What is on the canvas, and during a crossfade what is on its way out.
    private(set) var current: Act?
    private(set) var leaving: Act?
    private(set) var fade: Crossfade?
    /// Built and waiting: for its moment, or for a fade to end.
    private(set) var next: Act?
    /// Nil until it is built. Without it one visualizer replaces another at once.
    var crossfader: CrossfadeRenderer?

    /// Goes up whenever another visualizer has the canvas to itself, or the same one
    /// built anew. What was measured before that doesn't count anymore.
    private(set) var turn = 0

    private let find: (String) -> VisualizerDescriptor?
    private let make: (VisualizerDescriptor, _ width: Int, _ height: Int) async -> (any Visualizer)?
    /// The one that comes next by itself, and in how many seconds, more or less.
    private var upcoming: (id: String, seconds: Double)?
    /// The one being built. When that fails it stays set for another second, so a
    /// failure isn't retried on every frame.
    private var pendingID: String?
    /// Who couldn't be built, until somebody else is. The Director picks another one then.
    private var failedID: String?
    /// Lets a build that somebody has since switched away from notice.
    private var builds = 0
    /// The last one, for the tests to wait for.
    private(set) var building: Task<Void, Never>?
    /// Whether a frame of the current one was lost, whether that is being put right,
    /// and when it last was.
    private var hasLostFrame = false
    private var needsRebuild = false
    private var lastRepair = -Double.infinity
    private var dt = 0.0

    /// `find` gets asked anew every time, because a plugin may be registered later.
    init(
        find: @escaping (String) -> VisualizerDescriptor?,
        make: @escaping (VisualizerDescriptor, _ width: Int, _ height: Int) async -> (any Visualizer)?
    ) {
        self.find = find
        self.make = make
    }

    /// Whether this one is on the canvas with nothing else going on. The Director waits
    /// for that, and so does building anything for it. Otherwise, on a Mac where macOS turns
    /// down every frame after too many hangs, the next one would be built and lost again
    /// without end.
    func isSettled(on id: String) -> Bool {
        current?.id == id && fade == nil && !hasLostFrame
    }

    /// Whether the next one has drawn for long enough to come on by itself. Without a
    /// crossfader there is no texture to draw along in, and then it needn't have.
    private var isReady: Bool {
        next.map { $0.drawnAlong >= Self.secondsUnseen || crossfader == nil } ?? false
    }

    /// What the Director goes by, with this one selected.
    func canvas(selected: String, isBusy: Bool, silence: Double) -> Director.Canvas {
        Director.Canvas(
            current: selected, isSettled: isSettled(on: selected), isBusy: isBusy, silence: silence,
            ready: isReady ? next?.id : nil, failed: failedID)
    }

    /// Whether two of them draw in this frame.
    var isShared: Bool { fade != nil || next.map(drawsAlong) ?? false }

    /// The start of every frame, `dt` seconds after the last one, on a canvas of this
    /// size. Gets the `selected` visualizer onto it, or the one that the Director brings on
    /// in this very frame. That one is returned, for the caller to select. `step` is what the
    /// Director says about this frame.
    func advance(
        _ selected: String, at now: Double, by dt: Double, width: Int, height: Int, isCalm: Bool,
        hasLostFrame: Bool, step: Director.Step
    ) -> String? {
        self.dt = dt
        recover(hasLostFrame: hasLostFrame, at: now)
        if case .fade(let id, let seconds) = step, id == current?.id, id == selected {
            fade?.advance(by: dt, left: seconds)
        } else {
            fade?.advance(by: dt)
        }
        if fade?.isOver == true { endFade() }
        // A frame can have been lost since the Director looked. And with two windows, whoever it brings on can be
        // selected already, because the other one has drawn first.
        let isFree = current.map { isSettled(on: $0.id) } ?? false
        let isMeant = selected == current?.id || selected == step.arriving
        let successor = follow(isFree && isMeant ? step : .stay)
        bringOn(
            successor?.id ?? selected, at: now, width: width, height: height,
            fade: successor?.isCut == true ? nil : Crossfade(isCalm: isCalm, lands: successor?.lands ?? false)
        )
        return successor?.id
    }

    /// Takes in what the Director says about this frame. Returns the one to select, if it is
    /// time and that one is ready. If it isn't, the Director sees in the next frame that nothing
    /// has happened.
    private func follow(_ step: Director.Step) -> (id: String, isCut: Bool, lands: Bool)? {
        switch step {
        case .stay:
            upcoming = nil
        case .prepare(let id, let seconds):
            upcoming = (id, seconds)
        case .fade(let id, let seconds) where id != current?.id:
            upcoming = (id, 0)
            if isReady, next?.id == id { return (id, false, seconds != nil) }
        case .cut(let id) where id != current?.id:
            upcoming = (id, 0)
            if isReady, next?.id == id { return (id, true, false) }
        case .fade, .cut:
            // It has just got there.
            upcoming = nil
        }
        return nil
    }

    /// Gets the selected visualizer onto the canvas, with this `fade` or, if that is nil, with
    /// a Cut.
    ///
    /// Visualizers are built when they are needed, and only the selected one holds
    /// GPU resources, apart from the one it takes over from and the one that comes
    /// next. Until the new one is built, the old one goes on drawing as if nothing
    /// had happened.
    private func bringOn(_ selected: String, at now: Double, width: Int, height: Int, fade: Crossfade?) {
        guard selected != current?.id || needsRebuild else {
            if let upcoming {
                build(upcoming.id, width, height)
            } else {
                // Picked and then un-picked, or no longer due.
                (next, pendingID) = (nil, nil)
            }
            return
        }
        build(selected, width, height)
        guard var arriving = next, arriving.id == selected else { return }
        // One at a time: see `Crossfade`.
        guard self.fade == nil else {
            self.fade?.finishSoon()
            return
        }
        next = nil
        if let fade, let current, current.id != selected, crossfader != nil {
            (leaving, self.fade) = (current, fade)
        } else {
            // After a Cut it is there at once, as it has been drawing all along.
            if arriving.drawnAlong < Self.secondsUnseen { arriving.enteredAt = now }
            turn += 1
        }
        current = arriving
        (hasLostFrame, needsRebuild) = (false, false)
    }

    /// Has everybody draw who should, through `draw`, and the canvas in the end. After
    /// `advance`, in the same frame.
    func draw(
        into canvas: FrameTarget, commandBuffer: MTLCommandBuffer, _ draw: (Act, FrameTarget) -> Void
    ) {
        guard let current else { return }
        if let fade, let leaving, let crossfader,
            let targets = crossfader.targets(width: canvas.width, height: canvas.height)
        {
            draw(leaving, targets.leaving)
            draw(current, targets.arriving)
            crossfader.draw(fade, into: canvas, commandBuffer: commandBuffer)
            return
        }
        if let next, drawsAlong(next), let crossfader {
            // Before the one on the canvas, whose drawable comes last. Without the
            // memory for a texture it can't draw, and that mustn't hold up the switch
            // forever, so the seconds count all the same.
            if let target = crossfader.arriving(width: canvas.width, height: canvas.height) {
                draw(next, target)
            }
            self.next?.drawnAlong += dt
        } else if fade == nil {
            crossfader?.release()
        }
        draw(current, canvas)
    }

    /// It begins shortly before the switch, and then gets all of its seconds whatever
    /// becomes of the estimate. If the switch is still far off after them, because the
    /// music has stopped, say, it rests until the time comes closer again. It keeps what
    /// it has drawn, so the first kick can bring it in.
    private func drawsAlong(_ act: Act) -> Bool {
        guard crossfader != nil, fade == nil, let upcoming, upcoming.id == act.id else { return false }
        let isPartway = act.drawnAlong > 0 && act.drawnAlong < Self.secondsUnseen
        return isPartway || upcoming.seconds <= Self.secondsUnseen + Self.margin
    }

    /// When the GPU hangs, macOS throws away the frames it was given, and the hang can
    /// be another app's doing. A lost frame may have held a texture that is drawn once,
    /// or a simulation's first state. Nothing would draw those again, so whoever drew
    /// is built anew.
    private func recover(hasLostFrame isLost: Bool, at now: Double) {
        if isLost {
            hasLostFrame = true
            // It starts over once the one on the canvas is all right again. One that
            // hasn't drawn yet has nothing to lose.
            if let next, next.drawnAlong > 0 { self.next = nil }
        }
        // At most once a second, because after too many hangs macOS turns down every
        // frame of an app.
        guard hasLostFrame, now - lastRepair > 1 else { return }
        lastRepair = now
        needsRebuild = true
        // Whatever is on its way out has lost as much, and isn't worth rebuilding.
        endFade()
    }

    private func endFade() {
        guard fade != nil else { return }
        (fade, leaving) = (nil, nil)
        crossfader?.release()
        turn += 1
    }

    /// Has a visualizer built in the background, unless it is there or on its way
    /// already.
    private func build(_ id: String, _ width: Int, _ height: Int) {
        guard next?.id != id, pendingID != id, let descriptor = find(id) else { return }
        (next, pendingID, failedID) = (nil, id, nil)
        builds += 1
        let number = builds
        building = Task {
            let visualizer = await make(descriptor, width, height)
            if visualizer == nil {
                if number == builds { failedID = id }
                try? await Task.sleep(for: .seconds(1))
            }
            guard pendingID == id, number == builds else { return }
            pendingID = nil
            if let visualizer { next = Act(descriptor: descriptor, visualizer: visualizer) }
        }
    }
}
