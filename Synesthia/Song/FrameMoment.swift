import Foundation

/// The moment that one frame is about: the sound that is heard when the frame is seen.
///
/// A frame isn't on the glass until a refresh or two after it was drawn, and a sound isn't at the ear until the
/// speakers have played it. The first takes about 30 milliseconds. The second takes ten in a Mac's own speakers, two
/// hundred over Bluetooth and two seconds over AirPlay. So the sound that belongs to a frame can be one from two
/// seconds ago or one that hasn't been played yet, and everything in the frame has to be about the same one: the
/// Count, the Song Map, `energy`, Drops, the Snapshot and its waveform.
nonisolated struct FrameMoment: Sendable, Equatable {
    /// How long ago it can be, in seconds. Whoever is asked about one remembers what was so far back.
    static let memory = 3.0

    /// The host time of that sound.
    var time: Double
    /// When the frame is drawn, on the same clock.
    var now: Double
    /// For how long the frames have been about the same moment, in seconds, because the sound is late all of a sudden
    /// and nobody hears any. See `FrameTimer`.
    var standing = 0.0

    /// As if a picture was seen and a sound heard as soon as there is one. That is how a song is drawn into a file.
    init(time: Double, now: Double? = nil, standing: Double = 0) {
        (self.time, self.now, self.standing) = (time, now ?? time, standing)
    }

    /// Up to when anybody can say whether there has been sound. What hasn't been played yet isn't missing.
    var known: Double { min(time, now) }
}

/// Finds out for every frame which moment it is about. That one goes on evenly and never goes back.
///
/// The way to the ear changes when somebody puts on headphones or moves the slider, and the way to the glass with the
/// display. Then time would leap for the picture. If that is only by a little, it runs a quarter faster or slower until
/// it is right, like the Count. If the new moment is far ahead, it goes there at once, because what lies in between has
/// been heard. If it is far behind, it stands still until the sound has caught up. That is what the ear hears too: over
/// AirPlay a song goes on two seconds after somebody has chosen the speaker, and until then there is nothing.
///
/// Every canvas has its own, because each can be on another display.
nonisolated struct FrameTimer: Sendable {
    /// Less than this is made up for on the way, in seconds.
    private static let little = 0.05
    /// How much faster or slower that is.
    private static let bend = 0.25

    private var last: FrameMoment?

    /// Goes on to a frame that is drawn at the host time `now`. `glass` and `ear` are how long a picture and a sound
    /// take from now, in seconds.
    mutating func advance(to now: Double, glass: Double, ear: Double) -> FrameMoment {
        let target = now + glass - ear
        guard let last else {
            let first = FrameMoment(time: target, now: now)
            last = first
            return first
        }
        let passed = max(now - last.now, 0)
        let off = target - last.time - passed
        let step =
            if off > Self.little {
                passed + off
            } else if off > -Self.little {
                passed + min(max(off, -Self.bend * passed), Self.bend * passed)
            } else {
                0.0
            }
        let frame = FrameMoment(
            time: last.time + step, now: max(now, last.now), standing: step > 0 ? 0 : last.standing + passed)
        self.last = frame
        return frame
    }
}
