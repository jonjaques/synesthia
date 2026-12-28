import Foundation

/// Hears the bass come back after a quieter stretch, which is what a Drop looks like where nobody knows of one: with
/// system audio in a shipped app there are only the Hits.
///
/// Event Horizon, Silk and Laser Show make something of it. That has to be gentler than what they do on a Drop out of a
/// Build, because the picture isn't dark and narrow before it. In Silk it flashed as long as it was as fast.
nonisolated struct Rise {
    /// Seconds between two of them, at the least.
    static let distance: Float = 10

    private var bass: (now: Float, usual: Float)?
    /// The least `energy` lately. It comes up to 1 within 20 seconds.
    private var least: Float = 1
    private var since: Float = 0
    /// How long it wasn't loud. With every kick it is and then isn't, so half a second of that means nothing.
    private var quiet: Float = 0

    /// Whether it comes in this frame, which is 0.1 to 0.3 s after the first kick. In the three test songs that is at
    /// every Drop and nowhere else but where a song begins anew. What was loud already when this began, or came too
    /// soon after that, isn't kept for later.
    mutating func comes(_ u: VizUniforms, _ dt: Float) -> Bool {
        var bass = bass ?? (u.bass, u.bass)
        bass.now += (u.bass - bass.now) * (1 - exp(-dt / 0.12))
        bass.usual += (u.bass - bass.usual) * (1 - exp(-dt / 6))
        self.bass = bass
        least = min(u.energy, least + dt / 20)
        since += dt
        quiet += dt
        guard least < 0.75, u.energy > least + 0.04, bass.now > bass.usual + 0.17 else { return false }
        let isBack = quiet > 1.5 && since > Self.distance
        quiet = 0
        if isBack { since = 0 }
        return isBack
    }
}
