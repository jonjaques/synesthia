import Foundation

/// Works out where the music is, frame by frame, from what the listener knows and what the Analyzer says.
///
/// It is told the time and who is heard, so a test or a tool can play a song through it without an app. What it says
/// belongs to exactly the moment that it is asked about, which can be a little ahead of the sound or seconds behind it.
nonisolated struct SongFollower: Sendable {
    /// What a listener knows at one moment, and how loud the last 16 seconds were.
    struct Heard {
        var state: SongListener.State
        var levels: HeardLevels
    }

    /// What it said last.
    private(set) var moment = SongMoment()

    private var count = BeatCount()
    private var pulse = Pulse()
    private var energy = Energy()
    private var last: FrameMoment?
    private var previousBeat: Float = 0

    // Where nobody listens.
    private var hits = HitCount()
    /// How loud it was, as the Analyzer has it.
    private var loudness = Levels(seconds: 8)

    // Where somebody does.
    /// The song that the last frame belonged to, as the listener numbers them, and how long ago it began.
    private var song = 0
    private var sinceSong = 0.0
    private var firstPlay = FirstPlay()
    /// The count at the last Drop.
    private var dropAt = -Double.infinity
    /// The bar in which this Section began.
    private var sectionBar = 0
    /// Which of a Song Map's Sections the picture is in.
    private var knownSection: KnownSong.SectionID?

    /// Another Source plays another song, and its Hits have nothing to do with those of the last one.
    mutating func startOver() {
        (hits, energy, loudness) = (HitCount(), Energy(), Levels(seconds: 8))
        moment.strength = 0
    }

    /// The same where the ear and the eye are both there at once.
    mutating func advance(to time: Double, hearing snapshot: AudioSnapshot, of heard: Heard?, most: Double) {
        advance(to: FrameMoment(time: time), hearing: snapshot, of: heard, most: most)
    }

    /// Goes on to the moment that `frame` is about. `snapshot` is what the Analyzer says about it, and `heard` is nil
    /// where nobody listens. `most` is how strong a Pulse may be.
    ///
    /// A Pulse fades by the time that goes by for whoever is looking. While the moment stands still because no sound
    /// gets to the ear, it would stay bright otherwise. And if the moment leaps, two flashes could be too close.
    mutating func advance(
        to frame: FrameMoment, hearing snapshot: AudioSnapshot, of heard: Heard?, most: Double
    ) {
        let before = last ?? frame
        let (time, now) = (max(frame.time, before.time), max(frame.now, before.now))
        let (passed, seen) = (time - before.time, now - before.now)
        last = FrameMoment(time: time, now: now)
        let hit = snapshot.hasHit(since: previousBeat)
        previousBeat = snapshot.lastEnvelope(snapshot.beat, after: previousBeat)
        if let heard {
            follow(heard, hit: hit, to: time, passed: passed, seen: seen, most: most)
        } else {
            followHits(hit, loudness: snapshot.loudness, passed: passed, seen: seen, most: most)
        }
        (moment.beats, moment.beatInBar, moment.bar) = (count.beats, count.beatInBar, count.bar)
        moment.period = count.period
        (moment.pulses, moment.sincePulse, moment.pulseStrength) = (pulse.count, pulse.age, pulse.strength)
    }

    // MARK: - Where nobody listens

    /// There is no beat to go by, no Drop to be heard and no way to tell who plays. There is only how loud it is.
    private mutating func followHits(
        _ hit: Bool, loudness decibels: Float, passed: Double, seen: Double, most: Double
    ) {
        let beginsSection = hits.lead(&count, hit: hit, passed: passed)
        pulse.step(passed: seen, start: hit ? 0 : nil, strength: most)

        let end = max(loudness.end, 0) + passed
        let step = LevelMeter.Step(all: pow(10, Double(decibels) / 10), bass: 0)
        loudness.append(.init(repeating: step, count: Int(min(passed, 8) * 1_000)), rate: 1_000, until: end)
        let level = loudness.loudness(from: end - 8 * count.period, to: end)
        let target = energy.now(level, drums: nil, barsSinceDrop: .infinity, passed: passed)

        let before = moment
        moment = SongMoment()
        moment.strength = hits.hasHits ? most : 0
        moment.toBar = count.toBar
        moment.section = before.section + (beginsSection ? 1 : 0)
        moment.sectionPhase = hits.sectionPhase
        moment.energy = Self.ease(before.energy, to: target, passed: passed, within: 0.4)
    }

    // MARK: - Where somebody listens

    private mutating func follow(
        _ heard: Heard, hit: Bool, to time: Double, passed: Double, seen: Double, most: Double
    ) {
        sinceSong += passed
        if heard.state.song != song {
            // The count goes on. Whatever else was known about the old song goes, and so does its beat, or no Hit could
            // set off a Pulse before the count gets to its next one.
            (song, sinceSong) = (heard.state.song, 0)
            (firstPlay, energy, dropAt, knownSection) = (FirstPlay(), Energy(), -.infinity, nil)
            moment.strength = 0
            beginSection()
        }
        let beat: Double?
        if let song = heard.state.known {
            beat = follow(song, heard: heard, to: time, passed: passed, most: most)
        } else {
            beat = followClock(heard, to: time, passed: passed, most: most)
        }
        // While nobody knows the beat, the Hits set off the Pulses. On a new grid they go on doing so until the Count gets to
        // its first beat there, a beat and a third at most. Without that a song whose map is there from its first moment
        // begins with no Pulse on its first kick, and often with one between two beats instead.
        let start = moment.strength > 0 ? beat : hit ? 0 : nil
        pulse.step(passed: seen, start: start, strength: moment.strength > 0 ? moment.strength : most)
    }

    private mutating func beginSection() {
        count.beginSection()
        sectionBar = count.bar
        moment.section += 1
    }

    /// Hears how loud it is and whether this is a Drop. The Drop and `energy` are those of a First Play.
    private mutating func hear(
        _ heard: Heard, on grid: some BeatGrid, bar: Int, to time: Double, passed: Double
    ) -> (isDrop: Bool, energy: Double) {
        heard.levels.read(at: time) { levels in
            let drop = firstPlay.hear(levels, on: grid, to: time)
            if let drop { dropAt = count.beats - drop }
            // After a gap the levels begin anew, and a frame can come while there are none.
            let now = levels.end.isFinite ? min(time, levels.end) : time
            // At no tempo in particular while nobody knows it. The count still has that of the song before.
            let twoBars = 2 * Double(bar) * (grid.period(at: now) ?? 0.5)
            let level = levels.loudness(from: now - twoBars, to: now)
            let energy = energy.now(
                level, drums: heard.state.playing.drum, barsSinceDrop: (count.beats - dropAt) / Double(bar),
                passed: passed)
            return (drop != nil, energy)
        }
    }

    /// What `listen` in `scripts/songs/first_play.py` does in every frame. Says when a beat began, if one did.
    private mutating func followClock(
        _ heard: Heard, to time: Double, passed: Double, most: Double
    ) -> Double? {
        let clock = heard.state.clock
        let beat = count.follow(clock, to: time, passed: passed)
        let bar = clock.isRunning ? clock.beatsPerBar : 4
        let (isDrop, energy) = hear(heard, on: clock, bar: bar, to: time, passed: passed)
        // One starts at every Drop, or after 16 bars. The Drop is known a little late, so it can find that one has just
        // begun on its bar line. That one is its own.
        if isDrop && count.bar > sectionBar || count.bar - sectionBar >= 16 { beginSection() }
        knownSection = nil

        let tau = isDrop || count.beats - dropAt < Double(bar) || sinceSong < 1 ? 0.05 : 0.4
        ease(to: energy, playing: heard.state.playing, passed: passed, within: tau)
        let build = firstPlay.build(on: clock, at: time)
        moment.build = Self.ease(moment.build, to: build, passed: passed, within: tau)
        if beat != nil || isDrop {
            // Before three Readings agree it may be the wrong beat.
            let sure = !clock.isRunning ? 0 : clock.confidence == 1 ? most : most / 2
            moment.strength = sure * (0.3 + 0.7 * (isDrop ? 1 : moment.energy))
        }
        (moment.confidence, moment.hasGrid, moment.beatsPerBar) = (clock.confidence, clock.isRunning, bar)
        (moment.sinceDrop, moment.toDrop) = (
            min(count.beats - dropAt, SongMoment.farAway), SongMoment.farAway
        )
        moment.sectionPhase = min((Double(count.bar - sectionBar) + count.through(bar)) / 16, 0.999)
        moment.toBar = count.toBar(on: clock, at: time)
        let toSection = moment.toBar + Double((15 - count.bar + sectionBar) * bar)
        moment.ahead = .init(sections: clock.isRunning ? [.init(seconds: toSection * count.period)] : [])
        return beat
    }

    /// With a map all of that is known, and what comes next is too.
    private mutating func follow(
        _ song: KnownSong, heard: Heard, to time: Double, passed: Double, most: Double
    ) -> Double? {
        let beat = count.follow(song, to: time, passed: passed)
        let bar = song.beatsPerBar(at: time)
        // Nobody asks what the ear says. But it knows the song then, should the map be put aside.
        _ = hear(heard, on: song, bar: bar, to: time, passed: passed)
        let situation = song.situation(at: time)
        moment.sinceDrop = min(situation.sinceDrop ?? SongMoment.farAway, SongMoment.farAway)
        moment.toDrop = min(situation.toDrop ?? SongMoment.farAway, SongMoment.farAway)
        (moment.toBar, moment.ahead) = (count.toBar(on: song, at: time), song.ahead(of: time))
        dropAt = count.beats - (situation.sinceDrop ?? .infinity)

        // A Section begins on the count's bar line, which can be there a moment before the map's. If the map comes in
        // the middle of a song, the picture is in one already.
        let (section, next) = (song.section(at: time), song.section(at: time + 0.05))
        if knownSection == nil {
            knownSection = section
        } else if next != knownSection, beat != nil, count.beatInBar == 0 {
            knownSection = next
            beginSection()
        }
        moment.sectionPhase =
            section == knownSection ? situation.sectionPhase : next == knownSection ? 0 : 0.999

        let tau = moment.sinceDrop < Double(bar) || sinceSong < 1 ? 0.05 : 0.4
        ease(to: situation.energy, playing: situation.playing, passed: passed, within: tau)
        // It gets to 1 with the Drop and not a moment later. Only a map that has just come needs half a second.
        moment.build =
            situation.build > moment.build
            ? min(situation.build, moment.build + 2 * passed)
            : Self.ease(moment.build, to: situation.build, passed: passed, within: 0.05)
        if beat != nil {
            let isDrop = min(moment.sinceDrop, moment.toDrop) < 0.25
            moment.strength =
                (song.confidence < 1 ? most / 2 : most) * (0.3 + 0.7 * (isDrop ? 1 : moment.energy))
        }
        (moment.confidence, moment.hasGrid, moment.beatsPerBar) = (song.confidence, true, bar)
        return beat
    }

    // MARK: - Smoothly

    private mutating func ease(
        to energy: Double, playing: Reading.Playing, passed: Double, within tau: Double
    ) {
        func ease(_ value: inout Double, _ target: Double) {
            value = Self.ease(value, to: target, passed: passed, within: tau)
        }
        ease(&moment.energy, energy)
        ease(&moment.vocal, playing.vocal)
        ease(&moment.drum, playing.drum)
        ease(&moment.bassLine, playing.bass)
        ease(&moment.other, playing.other)
    }

    /// Two thirds of the way in `tau` seconds, however many frames there are in them.
    private static func ease(
        _ value: Double, to target: Double, passed: Double, within tau: Double
    ) -> Double { value + (target - value) * (1 - exp(-passed / tau)) }
}
