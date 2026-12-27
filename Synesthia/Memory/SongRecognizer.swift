#if PLAYER_INTEGRATION

import Foundation

/// Decides from one lookup after the other whether a song is one that is remembered, and where in it the music is.
///
/// One lookup proves nothing. Songs repeat, so it can find the right song at a wrong place, and now and then it finds
/// a wrong song. Several in a row have to agree: they name the same song, at places that are as far apart as the lookups
/// were. Two will do if everything else agrees as well: the Player says that the music is there, the Track is as long as
/// the song, and the last Reading has heard its beats. Otherwise it takes four. If nobody knows how long the Track is,
/// that isn't held against the song.
///
/// Among 163 songs, two in a row at the Player's place were never other music, but 21 of 2,025 times another cut of the
/// same recording. That is why the length counts here. More numbers are in part 5 of `docs/audio-pipeline.md`.
///
/// It is told everything and does nothing but decide.
nonisolated struct SongRecognizer: Sendable {
    /// In seconds. The right places are at most 10 ms off.
    private static let tolerance = 0.2
    /// Two learnings of the same song can differ by as much as a Player's word, one to either side.
    private static let sameLength = 2 * PlayersWord.tolerance
    private static let ifAllAgree = 2
    private static let alone = 4

    /// What else is known at the time of a lookup.
    struct Situation: Sendable {
        /// Where the Player says that the music is, if it says so.
        var position: Double?
        /// How long it says that the Track is.
        var length: Double?
        /// The song whose map is going along, and where in it the music would be.
        var current: (song: UUID, position: Double)?
    }

    private struct Row: Sendable {
        var last: Sighting
        /// The position less the time, of the last few. They are a few milliseconds off, each to another side.
        var offsets: [Double]
        var count = 1

        init(_ sighting: Sighting) { (last, offsets) = (sighting, [sighting.position - sighting.time]) }

        mutating func add(_ sighting: Sighting) {
            last = sighting
            offsets = offsets.suffix(3) + [sighting.position - sighting.time]
            count += 1
        }

        func isFollowed(by next: Sighting) -> Bool {
            next.song == last.song
                && abs(next.position - last.position - (next.time - last.time)) <= SongRecognizer.tolerance
        }

        var place: Sighting {
            var place = last
            place.position = last.time + offsets.reduce(0, +) / Double(offsets.count)
            return place
        }
    }

    /// One for each song that the last lookup found.
    private var rows: [Row] = []

    /// The music is somewhere else now, or it is other music.
    mutating func startOver() { rows = [] }

    /// Takes in what a lookup has found, the likeliest first, and nothing is an answer too. `length` says how long a
    /// remembered song is.
    ///
    /// Returns the song and the place, once they are certain, and again with every lookup that says the same.
    mutating func take(
        _ sightings: [Sighting], amid now: Situation, length: (UUID) -> Double?
    ) -> Sighting? {
        rows = sightings.map { sighting in
            guard var row = rows.first(where: { $0.isFollowed(by: sighting) }) else { return Row(sighting) }
            row.add(sighting)
            return row
        }
        func isWhereThePlayerSays(_ position: Double) -> Bool {
            now.position.map { abs(position - $0) <= PlayersWord.tolerance } ?? false
        }
        // The song that is known goes on, whatever else sounds like it.
        if let current = now.current {
            let same = rows.first {
                $0.last.song == current.song && abs($0.last.position - current.position) <= Self.tolerance
            }
            if let same { return same.count >= Self.ifAllAgree ? same.place : nil }
        }
        let isSettled = now.current.map { isWhereThePlayerSays($0.position) } ?? false
        let certain = rows.filter { row in
            // There can be a longer version of the song, and the Player means that one.
            let isThisOne = Self.isTheLength(length(row.last.song), of: now.length)
            let allAgree = isWhereThePlayerSays(row.last.position) && isThisOne && row.last.hasTheBeat
            return row.count >= (allAgree && !isSettled ? Self.ifAllAgree : Self.alone)
        }
        // Two cuts of the same recording sound alike until one of them goes on differently.
        func difference(_ row: Row) -> Double {
            guard let song = length(row.last.song), let track = now.length else { return 0 }
            return abs(song - track)
        }
        return certain.min { difference($0) < difference($1) }?.place
    }

    /// Whether a remembered song that is so long can be the Track that is so long. Not knowing doesn't speak against it.
    static func isTheLength(_ song: Double?, of track: Double?) -> Bool {
        guard let song, let track else { return true }
        return abs(song - track) <= sameLength
    }
}

#endif
