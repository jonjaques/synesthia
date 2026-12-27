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
    /// The Source whose sound this is about.
    private(set) var source: AudioSourceKind
    /// What it said last.
    var moment: SongMoment { follower.moment }
    #if DEBUG
    var refreshes = RefreshLog()
    #endif

    private let playerIntegration: Bool
    private let dimsFlashing: () -> Bool
    private var follower = SongFollower()
    /// What a Player played last, whether the app was listening to it or not: its title, artist and album.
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
        return SoundIntake(analyzer: analyzer, listener: listens ? listener : nil)
    }

    /// Another Source plays another song, and its Hits have nothing to do with those of the last one.
    func change(to source: AudioSourceKind, at time: Double = CACurrentMediaTime()) {
        self.source = source
        follower.startOver()
        listener.startOver(at: time)
    }

    /// A Player says what it is playing. Another Track is another song, but pausing one and going on with it
    /// isn't. Neither is a paused one that nobody hears yet.
    ///
    /// The Player's own id for the Track doesn't count, because it isn't always the same in what a Player broadcasts
    /// and in what it answers when it is asked. Neither do spaces, which only the broadcast has lost.
    func playerReports(_ track: NowPlayingTrack, at time: Double = CACurrentMediaTime()) {
        let name = [track.title, track.artist, track.album].map { $0.trimmingCharacters(in: .whitespaces) }
        guard track.isPlaying else {
            if self.track == nil { self.track = name }
            return
        }
        guard name != self.track else { return }
        self.track = name
        if source == .systemAudio { listener.startOver(at: time) }
    }

    // MARK: - Once per frame

    /// Goes on to the host time `time`. `snapshot` is what the Analyzer says then.
    @discardableResult
    func advance(to time: Double, hearing snapshot: AudioSnapshot) -> SongMoment {
        let heard =
            listens ? SongFollower.Heard(state: listener.state(at: time), levels: listener.levels) : nil
        // System Settings can ask apps to dim flashing lights.
        follower.advance(to: time, hearing: snapshot, of: heard, most: dimsFlashing() ? 0.25 : 1)
        return moment
    }
}
