/// Finds out how many frames the display really takes, and leaves out the ticks of
/// the timer that are too many.
///
/// A display can take fewer frames than it says. In Low Power Mode a ProMotion
/// panel shows 60 a second while its screen and its timer say 120, and one report
/// has macOS 26 betas holding a fullscreen app to 30. Drawing on every tick then
/// keeps the frame queue full for good. Each draw waits, on the main thread, until
/// the display takes a frame, and the picture runs three frames behind the music.
///
/// Nothing says how many it takes, but it shows. Every draw has to wait, the GPU is
/// long done (if it isn't, that's the resolution ladder's business), and there is
/// one frame for every two ticks or more. Whether the display has become faster
/// again can only be tried, by drawing on every tick for a while.
struct DisplayPace {
    /// Seconds for which every frame has to say so. That many, because a display may
    /// be slow in spells, and it's better to wait through a short one than to lose
    /// half the frames after it.
    static let evidence = 4.0
    /// Seconds that are enough in a try, with the display slow just before it. A panel
    /// that follows the app's frame rate needs some of them to speed up.
    static let confirmation = 1.0
    /// How many ticks a frame has to take, on average, before it is given more than
    /// one. A display that takes two frames in three ticks is better off with a full
    /// queue than with half the frames.
    static let slowdown = 1.75
    /// The most ticks a frame is given, and the most of its own periods it counts
    /// for. A pause isn't a slow display.
    static let mostTicks = 4
    /// Seconds between two tries at full speed: at first, and at most. It doubles
    /// each time, because the queue fills up during a try, and the picture hitches
    /// a little as it does.
    static let patience = 2.0...60
    /// Frames in a row that didn't wait for the display, at full speed, before that
    /// starts over.
    static let calmFrames = 120

    /// Ticks per frame.
    private(set) var ticks = 1

    /// When the next frame should start, if it doesn't get every tick.
    private var due = 0.0
    /// When the last frame was ready.
    private var lastReady = 0.0
    /// Frames in a row that waited for the display, and the seconds they took.
    private var held = 0
    private var span = 0.0
    private var calm = 0
    private var patience = Self.patience.lowerBound
    private var nextTry = 0.0
    private var isTrying = false

    /// Whether to draw on the timer's tick at `now`, with one every `tick` seconds.
    mutating func takes(tickAt now: Double, every tick: Double) -> Bool {
        guard ticks > 1 else { return true }
        let period = tick * Double(ticks)
        let late = now - due
        guard late > -tick / 2 else { return false }
        // Goes by the clock instead of counting, because the timer may slow down
        // together with the display. Drifts along with it, so that a late tick
        // doesn't make the next one look early. After a pause it starts over.
        due = late < period ? due + period + late / 8 : now + period
        return true
    }

    /// One frame ready for the GPU at `now`. Its drawing took `waited` seconds. `late`
    /// means the GPU hadn't finished the last one.
    mutating func record(at now: Double, waited: Double, late: Bool, tick: Double) {
        // From one finished frame to the next, so that the time of one that
        // `FrameBacklog` left out between them counts too.
        let interval = now - lastReady
        lastReady = now

        if ticks > 1, now >= nextTry {
            (ticks, isTrying) = (1, true)
            (held, span, calm) = (0, 0, 0)
            return
        }

        let period = tick * Double(ticks)
        guard waited > period / 2, !late else {
            (held, span) = (0, 0)
            calm += 1
            if ticks == 1, calm >= Self.calmFrames {
                (patience, isTrying) = (Self.patience.lowerBound, false)
            }
            return
        }
        calm = 0
        held += 1
        span += min(interval, period * Double(Self.mostTicks))
        guard span >= (isTrying ? Self.confirmation : Self.evidence) else { return }
        let ticksTaken = span / tick / Double(held)
        (held, span) = (0, 0)
        guard ticks < Self.mostTicks, ticksTaken >= Self.slowdown * Double(ticks) else { return }

        ticks = min(Int(ticksTaken.rounded()), Self.mostTicks)
        isTrying = false
        nextTry = now + patience
        patience = min(patience * 2, Self.patience.upperBound)
        // One finished frame is waiting to be shown and this one is about to join
        // it, so one can be left out.
        due = now + 2 * tick * Double(ticks)
    }
}
