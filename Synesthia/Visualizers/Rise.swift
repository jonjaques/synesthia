import Foundation

/// Hears the bass come back after a quieter stretch, which is what a Drop looks like where nobody knows of one: with
/// system audio in a shipped app there are only the Hits.
///
/// Event Horizon and Silk make something of it. That has to be gentler than what they do on a Drop out of a Build,
/// because the picture isn't dark and narrow before it. In Silk it flashed as long as it was as fast.
nonisolated struct Rise {
    /// Seconds between two of them, at the least.
    static let distance: Float = 10

    private var bass: (now: Float, usual: Float) = (0, 0)
    /// The least `energy` lately. It comes up to 1 within 20 seconds.
    private var least: Float = 1
    private var since: Float = 0

    /// Whether it comes in this frame. That is about 0.1 s after the first kick, on all three test songs, and nowhere
    /// else in them but where a song begins anew.
    mutating func comes(_ u: VizUniforms, _ dt: Float) -> Bool {
        bass.now += (u.bass - bass.now) * (1 - exp(-dt / 0.12))
        bass.usual += (u.bass - bass.usual) * (1 - exp(-dt / 6))
        least = min(u.energy, least + dt / 20)
        since += dt
        guard since > Self.distance, least < 0.75, u.energy > least + 0.04, bass.now > bass.usual + 0.17
        else { return false }
        since = 0
        return true
    }
}
