import Foundation
import MediaAccessibility
import QuartzCore

/// Says where the music is, once per frame.
///
/// Where the app listens for the beat, the Count follows the Song Map, if there is one, and otherwise the Beat Clock.
/// Until that knows the beat, and while it has lost it, the Count runs on at the last tempo, and Hits set off the
/// Pulses. With system audio only a local build listens (see `PlayerIntegration`). In the others the Count goes by the
/// Hits alone. `SongFollower` works all of that out.
///
/// The app has one of them, and only the main thread asks it. It belongs to no actor, so that a test can play a
/// song through it while the app draws.
nonisolated final class SongClock {
    let listener: SongListener
    #if PLAYER_INTEGRATION
    /// For `SongMemory`, which tells it when to keep the sound of a Track.
    let recorder = TrackRecorder()
    #endif
    /// The Source whose sound this is about.
    private(set) var source: AudioSourceKind
    /// What it said last about the music.
    var moment: SongMoment { follower.moment }
    /// Which frame that was for, and so which moment it was about.
    private(set) var frame: FrameMoment?
    #if DEBUG
    var refreshes = RefreshLog()
    /// How long the last frame took to the glass, and whether that has been measured, for the overlay.
    var glass = (seconds: 0.0, isKnown: false)
    #endif

    private let playerIntegration: Bool
    private let dimsFlashing: () -> Bool
    private var follower = SongFollower()
    /// What a Player played last, whether the app was listening to it or not.
    private var track: [String]?

    /// `playerIntegration` is whether the app may listen for the beat in system audio.
    init(
        source: AudioSourceKind, listener: SongListener = SongListener(),
        playerIntegration: Bool = PlayerIntegration.isOn,
        dimsFlashing: @escaping () -> Bool = MADimFlashingLightsEnabled
    ) {
        self.source = source
        self.listener = listener
        self.playerIntegration = playerIntegration
        self.dimsFlashing = dimsFlashing
    }

    // MARK: - Who is heard

    static func listens(to source: AudioSourceKind, playerIntegration: Bool) -> Bool {
        source != .systemAudio || playerIntegration
    }

    /// Whether the app listens for the beat in what is playing now.
    var listens: Bool { Self.listens(to: source, playerIntegration: playerIntegration) }

    /// Where a Source puts its sound. Without the listener in it, no sound can get there by mistake.
    func intake(for source: AudioSourceKind, analyzer: AudioAnalyzer) -> SoundIntake {
        let listens = Self.listens(to: source, playerIntegration: playerIntegration)
        var intake = SoundIntake(analyzer: analyzer, listener: listens ? listener : nil)
        #if PLAYER_INTEGRATION
        // Songs are learned from system audio and from nothing else.
        if source == .systemAudio, playerIntegration { intake.recorder = recorder }
        #endif
        return intake
    }

    /// Another Source plays another song, and its Hits have nothing to do with those of the last one.
    func change(to source: AudioSourceKind, at time: Double = CACurrentMediaTime()) {
        self.source = source
        follower.startOver()
        listener.startOver(at: time, isElsewhere: true)
    }

    /// A Player says what it is playing. Another Track is another song, but pausing one and going on with it
    /// isn't. Neither is a paused one that nobody hears yet.
    func playerReports(_ track: NowPlayingTrack, at time: Double = CACurrentMediaTime()) {
        guard track.isPlaying else {
            if self.track == nil { self.track = track.names }
            return
        }
        guard track.names != self.track else { return }
        self.track = track.names
        if source == .systemAudio { listener.startOver(at: time) }
    }

    // MARK: - Once per frame

    /// Everything about the sound that a frame is drawn from: what the Analyzer says and where the music is, both at the
    /// moment that the frame is about.
    func look(
        at frame: FrameMoment, through analyzer: AudioAnalyzer
    ) -> (snapshot: AudioSnapshot, song: SongMoment) {
        let snapshot = analyzer.latest(at: frame)
        return (snapshot, advance(to: frame, hearing: snapshot))
    }

    /// Goes on to the moment that a frame is about. `snapshot` is what the Analyzer says about it.
    @discardableResult
    func advance(to frame: FrameMoment, hearing snapshot: AudioSnapshot) -> SongMoment {
        self.frame = frame
        let heard =
            listens
            ? SongFollower.Heard(state: listener.state(at: frame.known), levels: listener.levels) : nil
        // System Settings can ask apps to dim flashing lights.
        follower.advance(to: frame, hearing: snapshot, of: heard, most: dimsFlashing() ? 0.25 : 1)
        return moment
    }

    /// The same for the host time `time`, where the ear and the eye are both there at once.
    @discardableResult
    func advance(to time: Double, hearing snapshot: AudioSnapshot) -> SongMoment {
        advance(to: FrameMoment(time: time), hearing: snapshot)
    }
}
