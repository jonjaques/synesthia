/// Notices finished frames piling up in front of the display, and says when to
/// leave one out.
///
/// The display takes one frame per refresh and the canvas makes one, so a queue
/// that fills during a stall (a menu opening is enough) stays full. From then
/// on every frame waits most of a refresh for a drawable to come free. It waits
/// on the main thread, where the controls live, and what it draws reaches the
/// screen up to two refreshes behind the music.
///
/// Leaving one frame out takes one off the queue. Nobody sees it, because there
/// is always another waiting to be shown. A display that takes fewer frames than the
/// canvas makes would only fill it up again, and that is for `DisplayPace`.
struct FrameBacklog {
    /// Waits in a row before a frame is left out: at first, and at most. It
    /// doubles each time, so a display that always makes the canvas wait costs
    /// a few frames and not a steady share of them.
    static let patience = 3...3600
    /// Frames in a row that didn't wait for the display before that count starts
    /// over.
    static let calmFrames = 120

    private var patience = Self.patience.lowerBound
    private var waits = 0
    private var calm = 0
    private var isSkipDue = false

    /// One frame, `waited` seconds in the making. `late` means the GPU hadn't
    /// finished the one before it: then the wait is for the GPU, and leaving
    /// frames out would only lose them.
    mutating func record(waited: Double, late: Bool, period: Double) {
        guard waited > period / 2, !late else {
            waits = 0
            calm += 1
            if calm >= Self.calmFrames { patience = Self.patience.lowerBound }
            return
        }
        calm = 0
        waits += 1
        guard waits >= patience else { return }
        waits = 0
        patience = min(patience * 2, Self.patience.upperBound)
        isSkipDue = true
    }

    /// Whether to leave out the frame about to be drawn. True once per skip.
    mutating func takeSkip() -> Bool {
        defer { isSkipDue = false }
        return isSkipDue
    }
}
