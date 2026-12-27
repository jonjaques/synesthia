import Foundation

/// Where the music is at every moment of a test song, as `FrameComposer` gets it from the app.
struct Timeline {
    enum Kind {
        /// What `scripts/songs/first_play.py` made of the stored Readings, which includes the energy, the Builds and
        /// the Drops. A Pulse is as strong as the energy lets it be.
        case clock
        /// The same with every Pulse as strong as any can get. Another song may have that much energy all the way
        /// through, so flashing is looked for here.
        case strongest
        /// The app's own `SongClock` as a shipped build has it for system audio, where only the Hits lead.
        case hits
    }

    /// 120 a second, which has the moments of every frame rate that is looked at.
    private static let rate = 120.0
    private let steps: [SongMoment]

    /// Nobody listens, so only the Hits count.
    init(hits hearing: Hearing, seconds: Double) {
        let clock = SongClock(source: .systemAudio, playerIntegration: false, dimsFlashing: { false })
        steps = (0..<Int(seconds * Self.rate)).map { step in
            let time = Double(step) / Self.rate
            return clock.advance(to: time, hearing: hearing.snapshot(at: time))
        }
    }

    /// `play` is a song's `-first.json`, 60 values a second.
    init(firstPlay play: StoredFirstPlay, isStrongest: Bool, hearing: Hearing) {
        var pulse = Pulse()
        var (beat, kick) = (0.0, Float(0))
        steps = (0..<(play.beats.count * 2 - 2)).map { step in
            // The values between two of the file's are needed for the Count alone. The others change on a beat
            // or slowly.
            let (row, passed) = (step / 2, 1 / Self.rate)
            var moment = play.moment(row)
            if isStrongest, moment.strength > 0 { moment.strength = 1 }
            if !step.isMultiple(of: 2) { moment.beats = (moment.beats + play.beats[row + 1]) / 2 }
            let snapshot = hearing.snapshot(at: Double(step) / Self.rate)
            let isHit = snapshot.hasHit(since: kick)
            kick = snapshot.beat
            let isBeat = moment.beats.rounded(.down) > beat
            beat = moment.beats.rounded(.down)
            // As in `SongClock.follow`: the Hits set off the Pulses until the first beat that is known.
            if moment.strength > 0 {
                pulse.step(
                    passed: passed, start: isBeat ? moment.beatPhase * moment.period : nil,
                    strength: moment.strength)
            } else {
                pulse.step(passed: passed, start: isHit ? 0 : nil, strength: 1)
            }
            (moment.pulses, moment.sincePulse, moment.pulseStrength) = (
                pulse.count, pulse.age, pulse.strength
            )
            return moment
        }
    }

    /// `lap` is how often the song has been over already. The Count goes on then, as it does in the app.
    func at(_ time: Double, lap: Int = 0) -> SongMoment {
        let last = steps[steps.count - 1]
        var step = steps[min(max(Int(time * Self.rate + 0.001), 0), steps.count - 1)]
        step.beats += Double(lap) * last.beats.rounded(.up)
        step.bar += lap * (last.bar + 1)
        step.section += lap * (last.section + 1)
        step.pulses += lap * last.pulses
        return step
    }

    static let silence = Timeline(hits: .silence, seconds: 20)
}

/// The columns of a song's `-first.json`.
struct StoredFirstPlay: Decodable {
    let beats: [Double]
    private let period, bar, beatInBar, beatsPerBar, confidence, strength, sinceDrop, section,
        sectionPhase: [Double]
    private let energy, build, vocal, drum, bass, other: [Double]

    private enum CodingKeys: String, CodingKey {
        case beats, period, bar, confidence, strength, section, energy, build, vocal, drum, bass, other
        case beatInBar = "beat_in_bar"
        case beatsPerBar = "beats_per_bar"
        case sinceDrop = "since_drop"
        case sectionPhase = "section_phase"
    }

    /// Everything but the Pulse.
    func moment(_ row: Int) -> SongMoment {
        var moment = SongMoment()
        moment.beats = beats[row]
        moment.beatInBar = Int(beatInBar[row])
        moment.beatsPerBar = Int(beatsPerBar[row])
        moment.bar = Int(bar[row])
        moment.section = Int(section[row])
        moment.period = period[row]
        moment.confidence = confidence[row]
        // The clock runs without any confidence at first, and a beat has some strength from the first one on.
        moment.hasGrid = strength[row] > 0
        moment.strength = strength[row]
        (moment.energy, moment.build, moment.sectionPhase) = (energy[row], build[row], sectionPhase[row])
        // Seconds there, and 99 of them are the same as never.
        if sinceDrop[row] < 99 { moment.sinceDrop = sinceDrop[row] / period[row] }
        (moment.vocal, moment.drum, moment.bassLine, moment.other) = (
            vocal[row], drum[row], bass[row], other[row]
        )
        return moment
    }
}
