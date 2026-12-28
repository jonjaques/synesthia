import Foundation

/// Hears the bass come back after a quieter stretch, which is what a Drop looks like where nobody knows of one: with
/// system audio in a shipped app there are only the Hits.
///
/// What a visualizer makes of it has to be gentler than a Drop out of a Build, because the picture isn't dark and narrow
/// before it. In Silk it flashed as long as it was as fast.
///
/// `FrameComposer` has one for each canvas and tells every visualizer (`riseHit`), so one that the Director has just
/// brought on knows of the seconds before it.
nonisolated struct Rise {
    /// Seconds between two of them, at the least.
    static let distance: Float = 10

    /// What it is now, and on average over the last six seconds.
    private var bass: (now: Float, usual: Float) = (0, 0)
    /// The least Energy lately. It comes up to 1 within 20 seconds.
    private var least: Float = 1
    private var since = Self.distance
    /// How long this has been listening, up to those six seconds.
    private var age: Float = 0
    /// How long the bass hasn't been louder than usual. With every kick it is and then isn't, so half a second of that
    /// means nothing.
    private var quiet: Float = 0

    /// Whether it comes in this frame, which is 0.1 to 0.3 s after the first kick. In the three test songs that is at
    /// every Drop, and nowhere else but where a song begins. A canvas that came up shortly before a Drop hears it too
    /// if it has heard at least 1.5 s of a part with much less bass. In the house that is some seconds of a Build that
    /// has nearly as much. With 0.15 in place of 0.17 it hears that one as well, but also a swell of the bass two
    /// seconds before a Drop in the drum and bass, and then the Drop comes too soon after it.
    ///
    /// `energy` is that of the `SongMoment`, and `heard` the bass as the Analyzer has it. With Reduce Motion the one in
    /// the uniforms is too slow for anybody to hear it come back.
    mutating func comes(_ heard: Float, energy: Float, _ dt: Float) -> Bool {
        // The average begins with what is playing. With nothing in it, whatever plays sounded like the bass coming back.
        if age == 0 { bass = (heard, heard) }
        age = min(age + dt, 6)
        bass.now += (heard - bass.now) * (1 - exp(-dt / 0.12))
        bass.usual += (heard - bass.usual) * (1 - exp(-dt / max(age, 0.5)))
        least = min(energy, least + dt / 20)
        since += dt
        quiet += dt
        guard least < 0.75, energy > least + 0.04, bass.now > bass.usual + 0.17 else { return false }
        let isBack = quiet > 1.5 && since > Self.distance
        quiet = 0
        // The quiet part before this one doesn't count for the next.
        if isBack { (since, least) = (0, 1) }
        return isBack
    }
}
