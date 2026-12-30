/// One Director for all windows.
///
/// They show the same visualizer, but each has a `Lineup` of its own, because a canvas has its own size and frame rate.
/// The Director goes by the frames of one of them. The others hear what it has said to that one, so they build the
/// same visualizer and have it draw along, a Cut is a Cut in all of them, and every Crossfade is over on the bar line.
final class SharedDirector {
    private var director: Director
    /// What it said last.
    private var step = Director.Step.stay
    /// Who came on with a Cut, for as long as that one is on. The Director says so for one frame, and another window
    /// may not draw in it.
    private var cut: String?
    /// The canvas that it goes by, and when that last drew.
    private weak var lead: Lineup?
    private var ledAt = -Double.infinity

    /// A window that hasn't drawn for so many seconds is closed or out of view, and the next one that draws takes over.
    /// The slowest canvas draws 15 frames a second.
    static let absence = 0.25

    init(_ director: Director = Director()) { self.director = director }

    /// What `lineup` is to do in its frame at `now`, `dt` seconds after its last. The rest is for the Director.
    func advance(
        _ lineup: Lineup, at now: Double, by dt: Double, moment: SongMoment, canvas: Director.Canvas,
        isOn: Bool, cast: () -> Cast
    ) -> Director.Step {
        if lead == nil || now - ledAt > Self.absence { lead = lineup }
        guard lineup === lead else {
            let isBehind = canvas.current == cut && lineup.current?.id != cut
            return isBehind ? .cut(to: canvas.current) : step
        }
        ledAt = now
        step = director.advance(by: dt, moment: moment, canvas: canvas, isOn: isOn, cast: cast)
        if case .cut(let id) = step { cut = id } else if canvas.current != cut { cut = nil }
        return step
    }
}
