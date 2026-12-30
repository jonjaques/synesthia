import Foundation

/// Where in a song the music is at one moment: at `position`, in seconds from its start, at the host time `time`.
///
/// A file that plays round and round goes on counting, so that its position is always as far on as the time is.
nonisolated struct SongPlace: Sendable, Equatable {
    var position: Double
    var time: Double
}

/// A song that has a map, and where in it the music is. It is a grid like the Beat Clock's, only that it knows
/// everything that is to come.
///
/// A map can be wrong: it may be that of another recording, or not begin where the song does. So whoever has one goes on
/// asking for Readings and holds them against it, and also listens whether the Drops come that it has promised.
///
/// But so can a Reading. Over the first seconds of a song, before the drums come in, Music Understanding often hears
/// beats where there are none, and of 156 pieces of music 36 lost a map by them, nearly all of those a right one. So a
/// map that doesn't fit is only doubted, and Readings can bring it back.
nonisolated struct KnownSong: Sendable {
    enum Standing: Sendable {
        case trusted
        /// Readings don't fit. It goes along unseen, and is trusted again when three in a row do.
        case doubted
        /// One of its Drops didn't come. The beats may all be right, so no Reading makes up for that.
        case refuted
    }

    let map: SongMap
    /// Every one of them has another number, so that nobody takes the beats of one for those of another.
    let number: Int
    /// Whether it goes round and round.
    let repeats: Bool
    private(set) var place: SongPlace
    /// How often the music has gone on somewhere else than it was.
    private(set) var leaps = 0

    private(set) var standing: Standing
    /// Readings that fit since it has been trusted or doubted, and those in a row that don't, up to now.
    private(set) var fitting = 0
    private(set) var misses = 0
    /// Since when the music is where the place says. What was heard before may be from somewhere else.
    private var since: Double
    /// Up to when the Drops have been listened for.
    private var checked: Double

    init(
        _ map: SongMap, number: Int, at place: SongPlace, repeats: Bool, standing: Standing = .trusted
    ) {
        (self.map, self.number, self.place, self.repeats) = (map, number, place, repeats)
        (self.standing, since, checked) = (standing, place.time, place.time)
    }

    // MARK: - Where it is

    /// Somebody says where the music is again. A few milliseconds are what their clock is off by. More is a leap, and
    /// then the beats are somewhere else.
    ///
    /// It gets another chance there, because it may have been the place that was wrong and not the map. But if Readings
    /// didn't fit before, the next one has to, or a map that leaps all the time would never be put aside.
    mutating func move(to place: SongPlace) {
        if abs(place.position - distance(at: place.time)) > 0.05 {
            leaps += 1
            (since, checked) = (place.time, place.time)
            (standing, misses) = (.trusted, min(misses, 1))
        }
        self.place = place
    }

    /// Without going round.
    private func distance(at time: Double) -> Double { place.position + time - place.time }

    /// In seconds from the start of the song.
    func position(at time: Double) -> Double { spot(at: time).position }

    /// How often it has gone round by then, and where in the map that is.
    private func spot(at time: Double) -> (round: Int, position: Double) {
        let position = distance(at: time)
        guard repeats, position >= map.length else { return (0, position) }
        let round = (position / map.length).rounded(.down)
        return (Int(round), position - round * map.length)
    }

    /// The host time of a place in the map, in the round of the host time `time`.
    private func time(of position: Double, near time: Double) -> Double {
        time + position - spot(at: time).position
    }

    // MARK: - What there is to see

    /// Which Section this is, so that it differs from all the others.
    struct SectionID: Sendable, Equatable {
        var leaps: Int
        var round: Int
        var section: Int
    }

    func section(at time: Double) -> SectionID {
        let (round, position) = spot(at: time)
        return SectionID(leaps: leaps, round: round, section: map.section(at: position))
    }

    /// What the map says about the host time `time`. In a loop the Drops of the next round are known too, and those of
    /// the last one haven't been forgotten.
    func situation(at time: Double) -> SongMap.Situation {
        let (round, position) = spot(at: time)
        var situation = map.situation(at: position)
        guard repeats, let first = map.drops.first, let last = map.drops.last else { return situation }
        let (beat, start, end) = (map.beat(at: position), map.beat(at: 0), map.beat(at: map.length))
        if situation.toDrop == nil { situation.toDrop = end - beat + map.beat(at: first) - start }
        if situation.sinceDrop == nil, round > 0 {
            situation.sinceDrop = beat - start + end - map.beat(at: last)
        }
        return situation
    }

    /// The host time of the next Drop after `time`. Nil if none comes.
    func nextDrop(after time: Double) -> Double? { next(of: map.drops, after: time)?.time }

    /// What comes after `time`: the next Drop and the next two Sections, and how much goes on after each.
    func ahead(of time: Double) -> SongMoment.Ahead {
        func event(_ times: [Double], _ energies: [Double], after start: Double) -> SongMoment.Ahead.Event? {
            next(of: times, after: start).map { .init(seconds: $0.time - time, energy: energies[$0.index]) }
        }
        let section = event(map.sections, map.sectionEnergies, after: time)
        // A Section is longer than a tenth of a second, and a sum of times is never quite exact.
        let another = section.flatMap {
            event(map.sections, map.sectionEnergies, after: time + $0.seconds + 0.1)
        }
        return .init(
            sections: [section, another].compactMap { $0 },
            drop: event(map.drops, map.dropEnergies, after: time))
    }

    private func next(of times: [Double], after time: Double) -> (index: Int, time: Double)? {
        let position = spot(at: time).position
        if let next = times.firstIndex(notBefore: position.nextUp) {
            return (next, time + times[next] - position)
        }
        return repeats ? times.first.map { (0, time + map.length - position + $0) } : nil
    }

    // MARK: - Whether it is right

    enum Verdict: Sendable {
        case fits, misses
    }

    /// Up to 1, and less while there is doubt.
    var confidence: Double { misses == 0 ? 1 : 2.0 / 3 }

    /// Holds the beats of a Reading against the map, and says what comes of it. Nil if there are too few.
    ///
    /// Two in a row that don't fit are enough if the Beat Clock has found a beat in them, or if no more than two have
    /// fitted so far. In a long break without a beat Music Understanding hears something else every time, and then it
    /// takes four.
    @discardableResult
    mutating func hold(_ beats: [Double], clockFits: Bool) -> Verdict? {
        guard let fits = fits(beats) else { return nil }
        if fits {
            (fitting, misses) = (fitting + 1, 0)
            if standing == .doubted, fitting >= 3 { standing = .trusted }
        } else {
            misses += 1
            if standing == .doubted { fitting = 0 }
            if standing == .trusted, misses >= (clockFits || fitting < 3 ? 2 : 4) {
                (standing, fitting) = (.doubted, 0)
            }
        }
        return fits ? .fits : .misses
    }

    /// One of the two can count twice as fast, so this goes by the beats of the slower one.
    private func fits(_ beats: [Double]) -> Bool? {
        guard let round = beats.last.map({ spot(at: $0).round }) else { return nil }
        // Not those from before the last leap, and in a loop only those on this side of the end.
        let heard = beats.map { (time: $0, spot: spot(at: $0)) }
            .filter { $0.time >= since && $0.spot.round == round }.map(\.spot.position)
        guard heard.count >= 6 else { return nil }
        let mapped = map.beats.filter { $0 > heard[0] - 0.05 && $0 < heard[heard.count - 1] + 0.05 }
        guard mapped.count >= 3 else { return nil }
        let isFaster = Double(heard.count) > 1.4 * Double(mapped.count)
        let (few, many) = isFaster ? (mapped, heard) : (heard, map.beats)
        let off = few.map { beat in
            let next = many.firstIndex(notBefore: beat) ?? many.count
            return [next - 1, next].filter(many.indices.contains).map { abs(many[$0] - beat) }.min() ?? 1
        }.sorted()
        return off[off.count / 2] <= 0.035
    }

    /// Listens whether a Drop that has gone by since the last time has come.
    mutating func check(_ levels: Levels) {
        if !keepsItsPromises(levels) { standing = .refuted }
    }

    /// The map only has Drops on which the bass was at least 6 dB louder than on any beat of the four bars before, so 3
    /// have to be left of that. It takes the same measure, or a right map would fail at its own Drops.
    private mutating func keepsItsPromises(_ levels: Levels) -> Bool {
        guard let drop = nextDrop(after: checked) else { return true }
        // In between, a beat may be a bit off.
        let position = spot(at: drop + 0.001).position
        let number = map.beat(at: position).rounded()
        let period = map.period(at: number)
        guard levels.end > drop + period else { return true }
        checked = drop + 0.1
        // Somebody has turned it all the way down before the beat was over. Nobody has heard then whether the bass came.
        let quarters = (0..<4).map { drop + Double($0) / 4 * period }
        guard quarters.allSatisfy({ levels.loudness(from: $0, to: $0 + period / 4) > Energy.silence }) else {
            return true
        }
        /// The bass of the beat that is so many before the Drop.
        func bass(_ before: Int) -> BeatBass {
            let beat = drop + map.position(of: number - Double(before)) - position
            let end = drop + map.position(of: number - Double(before) + 1) - position
            return BeatBass(of: levels, from: beat, to: end)
        }
        let beats = 4 * map.beatsPerBar(at: number)
        let start = drop + map.position(of: number - Double(beats)) - position
        // Whoever has only just come in can't tell.
        guard start >= max(levels.start, since) else { return true }
        return bass(0).rise(over: (1...beats).map(bass)) >= 3
    }
}

nonisolated extension KnownSong: BeatGrid {
    func id(at time: Double) -> GridID { .map(number: number, leaps: leaps, round: spot(at: time).round) }

    func period(at time: Double) -> Double? { map.period(at: map.beat(at: spot(at: time).position)) }

    func beat(at time: Double) -> Double? { map.beat(at: spot(at: time).position) }

    func when(_ beat: Double, near time: Double) -> Double? {
        self.time(of: map.position(of: beat), near: time)
    }

    func beginsBar(_ beat: Int) -> Bool { map.beginsBar(beat) }

    func beatsPerBar(at time: Double) -> Int { map.beatsPerBar(at: map.beat(at: spot(at: time).position)) }
}
