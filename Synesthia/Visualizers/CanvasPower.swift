/// What the canvas may spend, going by whether anybody is likely to be looking.
///
/// It gets everything the display has while the app is in front and music is
/// playing. Behind another app, or with nothing to show, it gets a good deal less.
/// (Where it can't be seen at all it isn't drawn: see `updatePauseState` in
/// `MetalVisualizerView`.)
enum CanvasPower {
    /// Seconds without a sound before the canvas counts as idle. Longer than the
    /// gap between two songs. A Source can be Live and silent for hours, because
    /// listening to the Mac's sound goes on when the music has stopped.
    static let quietAfter = 10.0
    /// Seconds without a sound before the display may go to sleep again.
    static let sleepAfter = 120.0

    /// Whether anything is playing, by the loudness of what comes in. A microphone
    /// always hears something, so there it takes as much as the Analyzer needs to
    /// call it more than background noise. Everything else is silent to the last
    /// bit when nothing plays, and may be very quiet when something does.
    nonisolated static func isAudible(_ loudness: Float, from source: AudioSourceKind) -> Bool {
        loudness > (source == .inputDevice ? AudioAnalyzer.agcGateDB : -90)
    }

    /// Frames per second to ask for on a display that can show `displayMax`.
    ///
    /// The 30 behind other apps is on purpose, fullscreen on a second display
    /// included. It costs a fraction of the full rate, and a picture out of the
    /// corner of an eye doesn't need more.
    static func frameRate(
        displayMax: Int, isActive: Bool, isLive: Bool, silence: Double, isFading: Bool
    ) -> Int {
        let isPlaying = isLive && silence < quietAfter
        switch (isActive, isPlaying) {
        case (true, true): return displayMax
        // Somebody has just picked another visualizer, and is watching it arrive.
        case (true, false): return isFading ? displayMax : min(30, displayMax)
        case (false, true): return min(30, displayMax)
        case (false, false): return min(isFading ? 30 : 15, displayMax)
        }
    }

    /// Whether the display should be kept from going to sleep for this canvas.
    static func keepsDisplayAwake(isVisible: Bool, silence: Double) -> Bool {
        isVisible && silence < sleepAfter
    }
}
