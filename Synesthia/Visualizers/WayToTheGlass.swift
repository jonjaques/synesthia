import Metal
import Synchronization

/// How long it takes from the moment a frame is drawn until somebody can see it: a refresh or two, and more on some
/// displays.
///
/// The display itself says when it showed a frame, on a thread of its own and a moment later. The answer is the median
/// of the last 60 frames, so that one that was late doesn't count. With another frame rate or canvas it is found out
/// anew. Until then the last answer counts, or the picture would leap every time somebody goes to another app and
/// back. On another display that one is worth nothing. What a television does to a picture after it has got it, no
/// Mac knows. That is what the slider in Settings is for (see `PictureDelaySection`).
nonisolated final class WayToTheGlass: Sendable {
    /// How many frames count.
    static let window = 60
    /// After so few it is only a guess.
    private static let least = 5
    /// No display takes longer, in seconds. A frame from before the Mac went to sleep would say it did.
    private static let most = 0.25

    private struct State {
        /// Frames from before the last `startOver` can still come in.
        var round = 0
        /// How long the display shows a picture.
        var refresh = 1.0 / 60
        /// What there was before that.
        var last: Double?
        var ways: [Double] = []
        var next = 0
        var median: Double?

        mutating func startOver(keeping last: Double?) {
            self = State(round: round + 1, refresh: refresh, last: last)
        }
    }
    private let state = Mutex(State())

    /// In seconds. As long as nobody knows, two refreshes of the display, however many of them a frame stays for.
    var seconds: Double { state.withLock { $0.median ?? $0.last ?? 2 * $0.refresh } }
    /// Whether that has been measured, with things as they are now.
    var isKnown: Bool { state.withLock { $0.median != nil } }

    /// The frame rate or the size of the canvas is another one, or nobody has seen it for a while.
    func startOver() { state.withLock { $0.startOver(keeping: $0.median ?? $0.last) } }

    /// The canvas is on another display.
    func forget() { state.withLock { $0.startOver(keeping: nil) } }

    /// The display shows another picture every `refresh` seconds. If that is new, it is another one, or as good as.
    func follow(refresh: Double) {
        state.withLock { state in
            guard abs(refresh - state.refresh) > 0.01 * state.refresh else { return }
            state.startOver(keeping: nil)
            state.refresh = refresh
        }
    }

    /// Has the display say when it showed the frame that was drawn at the host time `now`. Before it is presented.
    func watch(_ drawable: any MTLDrawable, drawnAt now: Double) {
        drawable.addPresentedHandler(handler(drawnAt: now))
    }

    /// Not a closure in `watch`'s caller, which would belong to the main actor and trap on Metal's thread.
    private func handler(drawnAt now: Double) -> @Sendable (any MTLDrawable) -> Void {
        let round = round
        return { [weak self] in self?.note(drawnAt: now, shownAt: $0.presentedTime, round: round) }
    }

    /// Which frames count at the moment. Another number after every new beginning.
    var round: Int { state.withLock { $0.round } }

    /// A frame that was drawn at `now` was seen at `shown`. That is 0 if it never was, because the display was asleep
    /// or another frame came sooner.
    func note(drawnAt now: Double, shownAt shown: Double, round: Int) {
        let way = shown - now
        guard shown > 0, way > 0, way < Self.most else { return }
        state.withLock { state in
            guard round == state.round else { return }
            if state.ways.count < Self.window {
                state.ways.append(way)
            } else {
                state.ways[state.next] = way
                state.next = (state.next + 1) % Self.window
            }
            guard state.ways.count >= Self.least else { return }
            state.median = state.ways.sorted()[state.ways.count / 2]
        }
    }
}
