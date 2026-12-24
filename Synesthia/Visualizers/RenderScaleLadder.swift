import CoreGraphics

/// The adaptive-resolution decision, on its own.
///
/// Dynamic resolution scaling is the trick console engines use to hold frame
/// rate: when the GPU can't finish the frames in time, shrink the drawable
/// instead of dropping them. Most of what a large canvas costs scales with its
/// area, and the soft, glowing imagery survives upscaling far better than it
/// survives stutter.
///
/// GPU time per frame is the obvious thing to steer by, and it doesn't work.
/// macOS lowers the GPU's clock until even a light load fills most of the
/// refresh, so 5 ms of work measures 11 to 14 ms at 60 Hz, work that really is
/// too much measures little more, and drawing fewer pixels only lowers the
/// clock further. What tells them apart is two facts that mean little alone:
/// refreshes went by while a draw waited for the GPU, and the GPU was still
/// busy with the last frame when the next was ready. A main thread stuck in a
/// menu loses refreshes too, but not inside a draw. A GPU idling along at a low
/// clock can finish late at 120 Hz and lose nothing. So:
///
/// - **Down** when both happened in the same window.
/// - **Up** as a bet, because nothing says what the next rung would cost. It
///   is placed after a calm spell, and losing it doubles the wait before the
///   next bet on that rung. That is what keeps a Mac that can't manage a rung
///   from flicking between two sizes.
///
/// The coordinator keeps one of these per frame rate, since a size that fits at
/// 30 fps says nothing about full speed.
struct RenderScaleLadder {
    /// The drawable renders at this fraction of the display's pixels per axis,
    /// so the bottom rung has a quarter of the top one's pixels. It costs a
    /// quarter at best, because part of a frame is the same on any canvas: the
    /// light on Spectrum Tunnel's wall, for one.
    static let scales: [CGFloat] = [0.5, 0.625, 0.75, 0.875, 1.0]

    /// Calm windows before a climb: at first, and at most, once lost bets have
    /// stretched it. The coordinator closes a window every half second.
    static let patience = 4...120
    /// A climb that lasts this many windows has paid off.
    static let trialLength = 20
    /// Fewer frames than this are noise. A Mac too slow to draw them in one
    /// window gets a longer window, not a pass.
    static let minimumFrames = 10
    /// Frames not counted after a change of size, while the queue works off
    /// what the last size left behind.
    static let settlingFrames = 5

    private(set) var index = Self.scales.count - 1 {
        didSet { if index != oldValue { settling = Self.settlingFrames } }
    }

    private var settling = 0
    private var frames = 0
    private var lateFrames = 0
    /// Refreshes those frames took, each counted from the one before it.
    private var refreshes = 0.0
    private var calmWindows = 0
    /// Calm windows before the next bet on each rung.
    private var waits = [Int](repeating: Self.patience.lowerBound, count: Self.scales.count)
    /// Windows since the last climb, while it could still turn out badly.
    private var trial: Int?

    var scale: CGFloat { Self.scales[index] }

    /// One frame ready for the GPU, `interval` seconds after the one before
    /// it, with a refresh every `period`. The draw before this one took
    /// `lastDraw` seconds, and `late` means the GPU hadn't finished it yet.
    mutating func record(interval: Double, lastDraw: Double, late: Bool, period: Double) {
        guard settling == 0 else {
            settling -= 1
            return
        }
        // A GPU that is behind holds up the draw itself. Whole refreshes that
        // went by outside it are a busy main thread, or a window nobody could
        // see.
        let elsewhere = ((interval - max(period, lastDraw)) / period + 0.1).rounded(.down)
        frames += 1
        refreshes += interval / period - max(elsewhere, 0)
        if late { lateFrames += 1 }
    }

    /// Closes a window and acts on it.
    mutating func adjust() {
        guard frames >= Self.minimumFrames else { return }
        // On a real screen at 60 Hz, windows that lost nothing read up to 0.3
        // lost, because draws don't start exactly on the refresh, and the
        // mildest overload read 0.9. A busy main thread left up to 15% of the
        // frames late, and that overload 28%.
        let overloaded = refreshes - Double(frames) > 0.5 && lateFrames * 4 > frames
        frames = 0
        lateFrames = 0
        refreshes = 0

        if overloaded {
            // Only a climb still on trial was a bad bet.
            if trial != nil { waits[index] = min(waits[index] * 2, Self.patience.upperBound) }
            trial = nil
            calmWindows = 0
            index = max(index - 1, 0)
            return
        }

        if let age = trial {
            trial = age < Self.trialLength ? age + 1 : nil
            // It held. Whatever made this rung and the ones below fail is over.
            if trial == nil { for rung in 0...index { waits[rung] = Self.patience.lowerBound } }
        }
        guard index < Self.scales.count - 1 else { return }
        calmWindows += 1
        if calmWindows >= waits[index + 1] {
            index += 1
            calmWindows = 0
            trial = 0
        }
    }
}
