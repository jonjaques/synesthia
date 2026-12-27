// Only local builds remember songs. docs/adr/0005-player-integration-in-local-builds.md says why.
#if PLAYER_INTEGRATION

import Foundation

/// Keeps the map of a Track on the timeline while it is paused, and for as long as it takes to recognize it again after
/// that. The canvas lets go of a map as soon as the music isn't where it was, because it would draw the wrong beat. A
/// timeline that comes and goes with every pause would only be in the way.
///
/// It is told everything, the time as well, and does nothing but decide.
nonisolated struct TrackOnTimeline: Sendable {
    /// What a Player says about the Track in the badge.
    struct Word: Sendable {
        /// Title, artist, album and so on, to tell one Track from another.
        var names: [String]
        var isPlaying: Bool
        /// Where the music is right now, if it says so.
        var position: Double?
        /// When it was asked, if that was after the last sound.
        var time: Double
    }

    private struct Held {
        let names: [String]
        let map: SongMap
        /// Where the music was when somebody last knew, on its way out of the Player.
        var place: SongPlace
        /// From where in the song it last went on. Nil if nobody has seen that.
        var began: Double?

        /// What is heard meanwhile, with a way to the ear that takes so many seconds. Nothing from before the place where
        /// it went on, or whoever goes to a Drop would see the line stop in front of it first.
        mutating func heard(_ way: Double) -> Double {
            // It has gone back by itself since.
            if let start = began, place.position < start - PlayersWord.tolerance { began = nil }
            let earliest = min(place.position, began ?? 0)
            return min(max(place.position - way, earliest), map.length)
        }
    }

    private var held: Held?

    /// `known` is the map that the canvas goes by, if it does, and `way` how long the sound takes to the ear.
    ///
    /// Returns the map of the Track and where in it the music is that is heard. Nil if nobody knows, or if it is another
    /// Track.
    mutating func look(
        at time: Double, known: KnownSong?, word: Word?, way: Double = 0
    ) -> (map: SongMap, position: Double)? {
        guard let word else {
            held = nil
            return nil
        }
        let isSame = held?.names == word.names
        if let known, word.isPlaying {
            let place = SongPlace(position: known.position(at: time), time: time)
            held = Held(
                names: word.names, map: known.map, place: place, began: isSame ? held?.began : nil)
            return (known.map, held!.heard(way))
        }
        guard isSame, var now = held else {
            held = nil
            return nil
        }
        defer { held = now }
        let isNews = word.position != nil && (word.isPlaying || word.time >= now.place.time)
        if isNews, let position = word.position { now.place = SongPlace(position: position, time: time) }
        guard word.isPlaying else {
            // It stands still, for the ear as well.
            now.began = now.place.position
            return (now.map, now.place.position)
        }
        // It goes on, and nobody can say from where.
        return isNews ? (now.map, now.heard(way)) : nil
    }

    /// The app itself has sent the Player there.
    mutating func go(to place: SongPlace) {
        held?.place = place
        held?.began = place.position
    }
}

#endif
