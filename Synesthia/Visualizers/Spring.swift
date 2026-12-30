import Foundation

/// A value on a spring: it goes after a target, overshoots it if it is let to, and takes a push.
///
/// Every step is the exact motion for as long as it lasts, so it doesn't matter how many of them a
/// second has. With the usual sum of small steps the same bounce would be higher at 30 frames a
/// second than at 120.
nonisolated struct Spring: Equatable {
    var value: Float
    /// Per second. Add to it for a push.
    var velocity: Float = 0

    /// `pace` is how fast it goes, in radians per second: one swing back and forth takes 6.3 / pace
    /// seconds. With a `damping` of 1 it goes straight to its target, and with less it overshoots.
    mutating func go(to target: Float, pace: Float, damping: Float = 1, dt: Float) {
        guard dt > 0, pace > 0 else { return }
        let damping = min(max(damping, 0), 1)
        let away = value - target
        let fade = exp(-damping * pace * dt)
        // How fast it would be if it went straight to its target.
        let push = velocity + damping * pace * away
        let swing = pace * (1 - damping * damping).squareRoot()
        // Without a swing left, the sine over its frequency is just the time.
        let (c, s) = swing > 1e-3 ? (cos(swing * dt), sin(swing * dt) / swing) : (1, dt)
        value = target + fade * (away * c + push * s)
        velocity = fade * (push * c - swing * swing * away * s) - damping * pace * (value - target)
    }
}
