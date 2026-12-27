import Foundation

/// What the app knows about a whole song: its beats, bar lines, Sections and Drops, who plays, and how loud it is.
///
/// It is stored as a binary property list of about 20 KB. All times are seconds from the start of the song. Where in it
/// the music is, a map can't say, and is worth nothing without (see `KnownSong`). Phrases aren't in it, because they
/// are two and four bars long, and the count knows that by itself.
nonisolated struct SongMap: Sendable, Equatable {
    /// Of the rules by which it was made. A map with an older one is thrown away, so count this up when `SongMapper`
    /// changes its mind about anything. `make demo-map` then makes the one that the app brings along again.
    static let version = 2
    /// How often `playing` says who plays, in a second.
    static let playingRate = 20.0

    /// Of the sound, in seconds.
    let length: Double
    /// At least two.
    let beats: [Double]
    /// Each of them is one of the beats, and there is one in every seven beats or fewer.
    let bars: [Double]
    /// When each Section begins, which is on a bar line.
    let sections: [Double]
    let drops: [Double]
    /// When the way up to each of the Drops begins.
    let builds: [Double]
    /// Voice, drums, bass and the rest, one byte each, 20 times a second.
    let playing: Data
    /// Of every beat, in dB.
    let loudness: [Float]

    // What follows is worked out when a map is made or read.

    /// The same as above in numbers of beats, from 0.
    private let barNumbers: [Int]
    private let sectionNumbers: [Int]
    private let dropNumbers: [Int]
    /// Of the loudest beat.
    private let loudest: Double
    /// How much goes on after the beginning of each Section, and after each Drop: the average over eight bars.
    private(set) var sectionEnergies: [Double] = []
    private(set) var dropEnergies: [Double] = []

    /// Nil if it makes no sense, which only one that somebody else has written can do.
    init?(
        length: Double, beats: [Double], bars: [Double], sections: [Double], drops: [Double],
        builds: [Double],
        playing: Data, loudness: [Float]
    ) {
        func rises(_ times: [Double]) -> Bool { zip(times, times.dropFirst()).allSatisfy { $0 < $1 } }
        func numbers(_ times: [Double]) -> [Int]? {
            let numbers = times.compactMap { beats.firstIndex(notBefore: $0 - 0.001) }
                .filter { $0 < beats.count }
            return numbers.count == times.count && rises(times) ? numbers : nil
        }
        guard beats.count >= 2, rises(beats), length > 0, loudness.count == beats.count,
            builds.count == drops.count, zip(builds, drops).allSatisfy({ $0 < $1 }),
            let barNumbers = numbers(bars), let sectionNumbers = numbers(sections),
            let dropNumbers = numbers(drops), !bars.isEmpty, !sections.isEmpty,
            loudness.allSatisfy(\.isFinite)
        else { return nil }
        (self.length, self.beats, self.bars) = (length, beats, bars)
        (self.sections, self.drops, self.builds) = (sections, drops, builds)
        (self.playing, self.loudness) = (playing, loudness)
        (self.barNumbers, self.sectionNumbers, self.dropNumbers) = (barNumbers, sectionNumbers, dropNumbers)
        loudest = Double(loudness.max() ?? 0)
        sectionEnergies = sectionNumbers.map(energy(from:))
        dropEnergies = dropNumbers.map(energy(from:))
    }

    /// Whether it is about the same sound. The beats of two analyses are never quite the same, and neither is how loud
    /// they are, because Apple's decoder can differ in the last bit.
    func isOfTheSameSong(as other: SongMap) -> Bool {
        beats.count == other.beats.count && zip(beats, other.beats).allSatisfy { abs($0 - $1) < 0.01 }
    }

    // MARK: - Beats and bars

    /// The number of the beat at `position`, from 0, with the way to the next one behind the point. Before the first
    /// and after the last they go on at the same pace.
    func beat(at position: Double) -> Double {
        let index = min(
            max((beats.firstIndex(notBefore: position.nextUp) ?? beats.count) - 1, 0), beats.count - 2)
        return Double(index) + (position - beats[index]) / (beats[index + 1] - beats[index])
    }

    /// Where that beat is.
    func position(of beat: Double) -> Double {
        let index = min(max(Int(beat.rounded(.down)), 0), beats.count - 2)
        return beats[index] + (beat - Double(index)) * (beats[index + 1] - beats[index])
    }

    /// Seconds per beat around there: over eight beats, because each of them is a millisecond off.
    func period(at beat: Double) -> Double {
        let index = min(max(Int(beat.rounded(.down)), 0), beats.count - 1)
        let (first, last) = (max(index - 4, 0), min(index + 4, beats.count - 1))
        return (beats[last] - beats[first]) / Double(last - first)
    }

    func beginsBar(_ beat: Int) -> Bool {
        let (line, length) = bar(of: beat)
        return (beat - line) % length == 0
    }

    func beatsPerBar(at beat: Double) -> Int { bar(of: Int(beat.rounded(.down))).length }

    /// The bar line before a beat, and how many beats there are to the next one. The first and the last bar repeat to both
    /// sides.
    private func bar(of beat: Int) -> (line: Int, length: Int) {
        guard barNumbers.count > 1 else { return (barNumbers[0], 4) }
        let index = min(
            max((barNumbers.firstIndex(notBefore: beat + 1) ?? barNumbers.count) - 1, 0), barNumbers.count - 2
        )
        return (barNumbers[index], barNumbers[index + 1] - barNumbers[index])
    }

    // MARK: - One moment

    /// What is going on at one place in the song.
    struct Situation: Sendable, Equatable {
        /// Which of the Sections this is, from 0, and the way through it.
        var section = 0
        var sectionPhase = 0.0
        /// From 0 to 1, at the Drop.
        var build = 0.0
        var energy = 0.0
        /// In beats. Nil if there is none.
        var sinceDrop: Double?
        var toDrop: Double?
        var playing = Reading.Playing()
    }

    /// The number of the Section that is on there, from 0.
    func section(at position: Double) -> Int {
        max((sections.firstIndex(notBefore: position.nextUp) ?? sections.count) - 1, 0)
    }

    func situation(at position: Double) -> Situation {
        let beat = beat(at: position)
        var situation = Situation()
        situation.section = section(at: position)
        let begins = sectionNumbers[situation.section]
        let isLast = situation.section == sections.count - 1
        let ends = isLast ? self.beat(at: length) : Double(sectionNumbers[situation.section + 1])
        situation.sectionPhase = min(max((beat - Double(begins)) / max(ends - Double(begins), 1), 0), 0.999)

        let next = drops.firstIndex(notBefore: position.nextUp) ?? drops.count
        if next > 0 { situation.sinceDrop = beat - Double(dropNumbers[next - 1]) }
        if next < drops.count {
            situation.toDrop = Double(dropNumbers[next]) - beat
            situation.build = max((position - builds[next]) / (drops[next] - builds[next]), 0)
        }

        // Who plays comes and goes with every beat, so it is what they do within a quarter of a second to both sides.
        situation.playing = playing(from: position - 0.25, to: position + 0.25)
        situation.energy = energy(
            at: position, beat: beat, section: situation.section, sinceDrop: situation.sinceDrop)
        return situation
    }

    /// It belongs to its Section, and neither fades in from the one before nor out into the next one.
    private func energy(at position: Double, beat: Double, section: Int, sinceDrop: Double?) -> Double {
        let (begins, isLast) = (sectionNumbers[section], section == sections.count - 1)
        let (first, last) = (sections[section], isLast ? length : sections[section + 1])
        let drums = playing(from: max(position - 1, first), to: min(position + 1, last)).drum
        let (current, bar) = (min(max(Int(beat.rounded(.down)), 0), beats.count - 1), beatsPerBar(at: beat))
        let earliest = max(current - 2 * bar + 1, min(begins, current), 0)
        let power = loudness[earliest...current].reduce(0) { $0 + pow(10, Double($1) / 10) }
        return Energy.of(
            10 * log10(max(power / Double(current - earliest + 1), 1e-9)), loudest: loudest, drums: drums,
            barsSinceDrop: (sinceDrop ?? .infinity) / Double(bar))
    }

    /// On average over eight bars from a beat on, or as many as there are. The four bars in which a Drop counts for
    /// more than there is don't count here.
    private func energy(from beat: Int) -> Double {
        let end = min(beat + 8 * beatsPerBar(at: Double(beat)), beats.count)
        return (beat..<end).reduce(0) {
            $0
                + energy(
                    at: beats[$1], beat: Double($1), section: section(at: beats[$1]), sinceDrop: nil)
        } / Double(end - beat)
    }

    /// How much each of them plays on average.
    private func playing(from start: Double, to end: Double) -> Reading.Playing {
        let count = playing.count / 4
        let first = min(max(Int((start * Self.playingRate).rounded()), 0), count)
        let last = min(max(Int((end * Self.playingRate).rounded()), first), count)
        guard last > first else { return .init() }
        var sums = [0, 0, 0, 0]
        for index in 4 * first..<4 * last { sums[index % 4] += Int(playing[playing.startIndex + index]) }
        let parts = sums.map { Double($0) / Double(255 * (last - first)) }
        return .init(vocal: parts[0], drum: parts[1], bass: parts[2], other: parts[3])
    }
}

// MARK: - As a file

nonisolated extension SongMap: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, length, beats, bars, sections, drops, builds, playing, loudness
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func broken(_ key: CodingKeys, _ what: String) -> DecodingError {
            .dataCorruptedError(forKey: key, in: values, debugDescription: what)
        }
        let version = try values.decode(Int.self, forKey: .version)
        guard version == Self.version else {
            throw broken(.version, "made by the rules \(version), and these are \(Self.version)")
        }
        let map = try SongMap(
            length: values.decode(Double.self, forKey: .length),
            beats: values.decode([Double].self, forKey: .beats),
            bars: values.decode([Double].self, forKey: .bars),
            sections: values.decode([Double].self, forKey: .sections),
            drops: values.decode([Double].self, forKey: .drops),
            builds: values.decode([Double].self, forKey: .builds),
            playing: values.decode(Data.self, forKey: .playing),
            loudness: values.decode([Float].self, forKey: .loudness))
        guard let map else { throw broken(.beats, "doesn't fit together") }
        self = map
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.version, forKey: .version)
        try values.encode(length, forKey: .length)
        try values.encode(beats, forKey: .beats)
        try values.encode(bars, forKey: .bars)
        try values.encode(sections, forKey: .sections)
        try values.encode(drops, forKey: .drops)
        try values.encode(builds, forKey: .builds)
        try values.encode(playing, forKey: .playing)
        try values.encode(loudness, forKey: .loudness)
    }

    init(propertyList data: Data) throws { self = try PropertyListDecoder().decode(SongMap.self, from: data) }

    func propertyList() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }
}

nonisolated extension Array where Element: Comparable {
    /// The first that is as large or larger, in an array that rises. Nil if there is none.
    func firstIndex(notBefore value: Element) -> Int? {
        var (low, high) = (0, count)
        while low < high {
            let middle = (low + high) / 2
            if self[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low < count ? low : nil
    }
}
