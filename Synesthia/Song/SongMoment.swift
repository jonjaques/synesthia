import Foundation

/// Where the music is at one moment, for the picture that is drawn of it.
///
/// Visualizers get the same values whether the app hears a song for the first time or has its Song Map, and also
/// where nobody listens. What isn't known is at rest, as it is in a new one of these.
nonisolated struct SongMoment: Sendable, Equatable {
    /// What nobody knows is far away, so that a shader needs no second case for it.
    static let farAway = 1_000.0

    /// The Count: beats so far, with the way to the next one behind the point. It never jumps or goes back.
    var beats = 0.0
    /// Which one of its bar this beat is, from 0.
    var beatInBar = 0
    var beatsPerBar = 4
    var bar = 0
    /// Goes up when a Section begins: one of the song's own if there is a Song Map, and otherwise a new song, a
    /// Drop, or 16 bars. Where nobody listens it is the first Hit after 30 seconds.
    var section = 0
    /// The way through this Section, from 0 to just under 1.
    var sectionPhase = 0.0
    /// Seconds per beat.
    var period = 0.5
    /// How many of the last three Readings fit, from 0 to 1. With a Song Map it is 1 from the start, and two thirds as long
    /// as the last one doesn't fit.
    var confidence = 0.0
    /// Whether somebody listens for the beat. Where nobody does, there are only the Hits, and `energy` is how loud it is
    /// and nothing else.
    var isListenedTo = false
    /// Whether anybody knows the beat. The Count can still be on its way there, see `isOnTheBeat`.
    var hasGrid = false
    /// How strong anything may be that a beat sets off. At 0 there is no beat to go by. It changes when one begins and
    /// with a Drop, and is back at 0 as soon as another song or Source begins, also in the middle of a beat.
    var strength = 0.0
    /// How many Pulses there have been. One more than in the frame before means that one starts in this frame.
    /// It isn't a flag, because with two windows only the first to ask would see that.
    var pulses = 0
    var sincePulse = Double.infinity
    var pulseStrength = 0.0

    /// How much is going on, from 0 to 1.
    var energy = 0.0
    /// How far the song has got in a Build, from 0 to 1 at the Drop. Without a Song Map it can only guess and stays under
    /// 0.6.
    var build = 0.0
    /// Beats since the last Drop, and until the next one.
    var sinceDrop = farAway
    var toDrop = farAway
    /// Beats until the next bar line of the Count. That line can still move on the way there, so ask in every frame.
    var toBar = 4.0
    /// For whoever has to begin something before its time, such as a Crossfade that is over on a bar line.
    var ahead = Ahead()
    /// How much each of them is playing, from 0 to 1.
    var vocal = 0.0
    var drum = 0.0
    var bassLine = 0.0
    var other = 0.0

    /// What is known to come. In seconds, because the beats of a live drummer aren't all as long as this one.
    struct Ahead: Sendable, Equatable {
        /// The next Section, and the one after it. On a First Play only the next one is known. It begins after 16 bars,
        /// unless a Drop comes first. While nobody knows the beat there is none.
        var sections: [Event] = []
        /// Only a Song Map knows one.
        var drop: Event?

        struct Event: Sendable, Equatable {
            /// Until then.
            var seconds: Double
            /// How much goes on after it, as `energy` has it. Nil without a Song Map.
            var energy: Double?
        }
    }

    /// Whether there is a beat to go by. When somebody finds it, that begins with the Count's first beat there, a beat and a
    /// third later at most, and it ends as soon as nobody knows the beat any more. The rest of the time the Hits set off the
    /// Pulses. Visualizers are told by `clockConfidence`.
    var isOnTheBeat: Bool { hasGrid && strength > 0 }

    var beatPhase: Double { beats - beats.rounded(.down) }
    var barPhase: Double { min((Double(beatInBar) + beatPhase) / Double(beatsPerBar), 0.999) }
    var bpm: Double { 60 / period }
    /// How far up a Pulse is. It falls to a third within 0.16 seconds.
    var pulse: Double { pulseStrength * exp(-7 * sincePulse) }
    /// 1 on a Drop, and a third 1.2 seconds later.
    var drop: Double { exp(-0.9 * sinceDrop * period) }

    /// Whether there was a Drop between two frames, by the `sinceDrop` of this one and of the one before.
    ///
    /// It is heard a moment late, or a map tells of it. After a jump in the song it can be long ago. And it can seem
    /// a little less long ago without a new one, when a map finds out better where in the song the music is.
    static func isDrop<Beats: BinaryFloatingPoint>(_ sinceDrop: Beats, after before: Beats) -> Bool {
        sinceDrop < 2 && sinceDrop < before - 0.5
    }
}
