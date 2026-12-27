/// When the frames of one canvas are seen, and what there is to hear then.
///
/// Both ways come together here: the display's, and that of the device the Mac plays to, with what the user has added
/// for it. The frame loop gets everything about the sound from here and from nowhere else. So do the tests, which bring
/// the time and the devices.
struct CanvasTime {
    let glass = WayToTheGlass()
    private var timer = FrameTimer()

    /// What the Analyzer says and where the music is, for a frame that is drawn at the host time `now`.
    mutating func look(
        at now: Double, ear: WayToTheEar, clock: SongClock, analyzer: AudioAnalyzer
    ) -> (snapshot: AudioSnapshot, song: SongMoment) {
        let frame = timer.advance(to: now, glass: glass.seconds, ear: ear.seconds(for: clock.source))
        #if DEBUG
        clock.glass = (glass.seconds, glass.isKnown)
        #endif
        return clock.look(at: frame, through: analyzer)
    }
}
