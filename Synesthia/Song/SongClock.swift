import Foundation
import MediaAccessibility
import QuartzCore

/// Where the music is at one moment, for the picture that is drawn of it.
nonisolated struct SongMoment: Sendable, Equatable {
    /// The Count: beats so far, with the way to the next one behind the point. It never jumps or goes back.
    var beats = 0.0
    /// Which one of its bar this beat is, from 0.
    var beatInBar = 0
    var beatsPerBar = 4
    var bar = 0
    /// Goes up when a new song begins, and without the Beat Clock with the first Hit after 30 seconds.
    var section = 0
    /// Seconds per beat.
    var period = 0.5
    /// How many of the last three Readings fit, from 0 to 1.
    var confidence = 0.0
    /// Whether the Beat Clock knows the beat.
    var hasGrid = false
    /// How strong anything may be that a beat sets off. At 0 there is no beat to go by. It only changes when one
    /// begins.
    var strength = 0.0
    /// How many Pulses there have been. One more than in the frame before means that one starts in this frame.
    /// It isn't a flag, because with two windows only the first to ask would see that.
    var pulses = 0
    var sincePulse = Double.infinity
    var pulseStrength = 0.0

    var beatPhase: Double { beats - beats.rounded(.down) }
    var barPhase: Double { min((Double(beatInBar) + beatPhase) / Double(beatsPerBar), 0.999) }
    var bpm: Double { 60 / period }
    /// How far up a Pulse is. It falls to a third within 0.16 seconds.
    var pulse: Double { pulseStrength * exp(-7 * sincePulse) }
}

/// Says where the music is, once per frame.
///
/// Where the app listens for the beat, the Count follows the Beat Clock. Until that knows the beat, and while it
/// has lost it, the Count runs on at the last tempo, and Hits set off the Pulses. With system audio only a local
/// build listens (see `PlayerIntegration`). In the others the Count goes by the Hits alone.
///
/// The app has one of them, and only the main thread asks it. It belongs to no actor, so that a test can play a
/// song through it while the app draws.
nonisolated final class SongClock {
    let listener: SongListener
    /// The Source whose sound this is about.
    private(set) var source: AudioSourceKind
    /// What it said last.
    private(set) var moment = SongMoment()
    #if DEBUG
    var refreshes = RefreshLog()
    #endif

    private let playerIntegration: Bool
    private let dimsFlashing: () -> Bool
    private var count = BeatCount()
    private var hits = HitCount()
    private var pulse = Pulse()
    private var strength = 0.0
    private var section = 0
    /// The song that the last frame belonged to, as the listener numbers them.
    private var song = 0
    private var previousBeat: Float = 0
    private var last: Double?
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
        hits = HitCount()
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
        let passed = max(0, time - (last ?? time))
        last = max(time, last ?? time)
        let hit = snapshot.hasHit(since: previousBeat)
        previousBeat = snapshot.beat
        // System Settings can ask apps to dim flashing lights.
        let most = dimsFlashing() ? 0.25 : 1
        moment.beatsPerBar = 4
        (moment.confidence, moment.hasGrid) = (0, false)
        if listens {
            follow(listener.state(at: time), hit: hit, passed: passed, most: most)
        } else {
            if hits.lead(&count, hit: hit, passed: passed) { section += 1 }
            strength = hits.hasHits ? most : 0
            pulse.step(passed: passed, start: hit ? 0 : nil, strength: most)
        }
        (moment.beats, moment.beatInBar, moment.bar) = (count.beats, count.beatInBar, count.bar)
        (moment.period, moment.section, moment.strength) = (count.period, section, strength)
        (moment.pulses, moment.sincePulse, moment.pulseStrength) = (pulse.count, pulse.age, pulse.strength)
        return moment
    }

    private func follow(_ state: SongListener.State, hit: Bool, passed: Double, most: Double) {
        let clock = state.clock
        if state.song != song {
            song = state.song
            count.beginSection()
            section += 1
        }
        let beat = count.follow(clock, to: last ?? 0, passed: passed)
        // Before three Readings agree it may be the wrong beat.
        if beat != nil { strength = clock.isRunning ? (clock.confidence == 1 ? most : most / 2) : 0 }
        // It stays with the Hits until the first beat that is known.
        let start = strength > 0 ? beat : hit ? 0 : nil
        pulse.step(passed: passed, start: start, strength: strength > 0 ? strength : most)
        if clock.isRunning { moment.beatsPerBar = clock.beatsPerBar }
        (moment.confidence, moment.hasGrid) = (clock.confidence, clock.isRunning)
    }
}
