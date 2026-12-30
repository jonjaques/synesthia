import Foundation
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// The rule of two or four in a row. A lookup comes every six seconds, and the songs are only names here.
struct SongRecognizerTests {
    private nonisolated static let song = UUID()
    private nonisolated static let other = UUID()

    /// Somebody who looks a song up every six seconds and goes along with what comes of it.
    private struct Play {
        var recognizer = SongRecognizer()
        /// Where the music really is at time 0.
        var start = 0.0
        /// How far off the Player's word is. Nil if it says nothing.
        var playerIsOff: Double? = 0
        var length: Double? = 200
        var lengths = [song: 200.5, other: 199]
        /// Whether the last Reading has heard the beats of what is found.
        var hasTheBeat = true
        var time = 0.0
        var current: Sighting?
        /// After which lookup it was certain, and where.
        var taken: [(lookup: Int, place: Sighting)] = []
        private var lookups = 0

        /// What a lookup finds is a song and how far off the place is.
        mutating func look(_ found: (song: UUID, off: Double)...) {
            (time, lookups) = (time + 6, lookups + 1)
            let place = start + time
            let now = SongRecognizer.Situation(
                position: playerIsOff.map { place + $0 }, length: length,
                current: current.map { ($0.song, $0.position + time - $0.time) })
            let sightings = found.map {
                Sighting(song: $0.song, position: place + $0.off, time: time, hasTheBeat: hasTheBeat)
            }
            let taken = recognizer.take(sightings, amid: now, length: { lengths[$0] })
            if let taken {
                current = taken
                self.taken.append((lookups, taken))
            }
        }

        /// How far off the map that goes along is.
        var off: Double? { current.map { $0.position - $0.time - start } }
    }

    // MARK: - Two, or four

    @Test(arguments: [(0.0, 2), (1.9, 2), (-1.9, 2), (2.1, 4), (-60, 4), (nil, 4)] as [(Double?, Int)])
    func itTakesTwoIfThePlayerAgreesAndFourIfNot(playerIsOff: Double?, count: Int) throws {
        var play = Play(start: 30, playerIsOff: playerIsOff)
        for _ in 1..<count {
            play.look((Self.song, 0))
            #expect(play.taken.isEmpty)
        }
        play.look((Self.song, 0))
        #expect(play.taken.map(\.lookup) == [count] && play.current?.song == Self.song)
        #expect(abs(try #require(play.off)) < 0.001)
        // From then on every lookup says so again.
        play.look((Self.song, 0.004))
        #expect(play.taken.count == 2)
    }

    /// They have to be next to each other, name the same song, and be as far apart as the time is.
    @Test(arguments: ["nothing", "another song", "another place", "a place that is 0.21 s off"])
    func nothingMayComeBetween(what: String) {
        var play = Play()
        for _ in 0..<5 {
            play.look((Self.song, 0))
            switch what {
            case "nothing": play.look()
            case "another song": play.look((Self.other, 0))
            case "another place": play.look((Self.song, 16))
            default: play.look((Self.song, 0.21))
            }
        }
        #expect(play.taken.isEmpty)
    }

    /// The places are a few milliseconds off, each to another side.
    @Test func thePlaceIsTheMeanOfWhatWasFound() throws {
        var play = Play(playerIsOff: nil)
        for off in [0.004, -0.004, 0.005, -0.003] { play.look((Self.song, off)) }
        #expect(abs(try #require(play.off)) < 0.001)
    }

    @Test func aFreshStartForgetsWhatWasFound() {
        var play = Play()
        play.look((Self.song, 0))
        play.recognizer.startOver()
        play.look((Self.song, 0))
        #expect(play.taken.isEmpty)
        play.look((Self.song, 0))
        #expect(play.taken.count == 1)
    }

    // MARK: - Wrong ones

    /// A verse later, say. Whether anything is known already or not, the Player's word counts for more, and where it
    /// says nothing it takes one more than three.
    @Test(arguments: [0, nil] as [Double?], [true, false])
    func threeInARowOnAWrongPlaceChangeNothing(playerIsOff: Double?, isKnown: Bool) {
        var play = Play(start: 20, playerIsOff: playerIsOff)
        if isKnown { for _ in 0..<4 { play.look((Self.song, 0)) } }
        let before = play.taken.count
        for _ in 0..<3 { play.look((Self.song, 32)) }
        #expect(play.taken.count == before)
        play.look((Self.song, 0))
        for _ in 0..<3 { play.look((Self.other, 32)) }
        #expect(play.current?.song == (isKnown ? Self.song : nil))
        for _ in 0..<4 { play.look((Self.song, 0)) }
        #expect(play.current?.song == Self.song && abs(play.off ?? 1) < 0.001)
    }

    /// The song that goes along is where the Player says that the music is, so no other one is better there.
    @Test func aWrongSongAtALikelyPlaceChangesNothing() {
        var play = Play()
        play.look((Self.other, 0))
        play.look((Self.song, 0))
        #expect(play.taken.isEmpty)
        play.look((Self.song, 0))
        #expect(play.current?.song == Self.song)
        for _ in 0..<3 { play.look((Self.other, 0.5)) }
        #expect(play.current?.song == Self.song && play.taken.count == 1)
        // Even if ShazamKit finds it likelier than the right one.
        for _ in 0..<10 { play.look((Self.other, 0.5), (Self.song, 0)) }
        #expect(play.current?.song == Self.song)
    }

    /// It is as long as the Track and where the Player says that the music is. But its beats aren't what is heard.
    @Test func aSongWithOtherBeatsTakesFour() {
        var play = Play(hasTheBeat: false)
        for _ in 0..<3 { play.look((Self.other, 0)) }
        #expect(play.taken.isEmpty)
        // In a beginning without drums a Reading can be wrong about the right song too. One that fits is enough.
        play.hasTheBeat = true
        for _ in 0..<2 { play.look((Self.song, 0)) }
        #expect(play.taken.map(\.lookup) == [5] && play.current?.song == Self.song)
        play = Play(hasTheBeat: false)
        for _ in 0..<4 { play.look((Self.song, 0)) }
        #expect(play.taken.map(\.lookup) == [4])
    }

    /// A single has the same beginning as the version on the album. Its map is good for as long as the two are alike, but
    /// two lookups aren't enough for that.
    @Test func aSongThatIsTooShortForTheTrackTakesFour() {
        var play = Play(length: 260)
        for count in 1...4 {
            play.look((Self.song, 0))
            #expect(play.taken.isEmpty == (count < 4))
        }
        // The right one comes along with it, once it has been learned as well.
        play = Play(length: 260)
        play.lengths[Self.other] = 259
        play.look((Self.song, 0), (Self.other, 0))
        play.look((Self.song, 0), (Self.other, 0))
        #expect(play.current?.song == Self.other)
    }

    /// Both would do, and are in the same place until one of them goes on differently.
    @Test func ofTwoCutsItIsTheOneThatIsAsLongAsTheTrack() {
        var play = Play(length: 203)
        play.lengths = [Self.song: 200, Self.other: 203.4]
        for _ in 0..<2 { play.look((Self.song, 0), (Self.other, 0)) }
        #expect(play.current?.song == Self.other)
    }

    // MARK: - After a jump

    /// The Player is where it says, and the map isn't any more.
    @Test func ifThePlayerSaysThatItHasJumpedTwoWillDo() {
        var play = Play()
        for _ in 0..<2 { play.look((Self.song, 0)) }
        play.start = 90
        play.look((Self.song, 0))
        #expect(abs((play.off ?? 0) + 90) < 0.001)
        play.look((Self.song, 0))
        #expect(abs(play.off ?? 1) < 0.001 && play.taken.count == 2)
    }

    /// The Player says nothing, so its word is as wrong as the map is.
    @Test func ifItDoesNotSayItTakesFour() {
        var play = Play()
        for _ in 0..<2 { play.look((Self.song, 0)) }
        (play.start, play.playerIsOff) = (90, -90)
        for _ in 0..<3 { play.look((Self.song, 0)) }
        #expect(abs((play.off ?? 0) + 90) < 0.001)
        play.look((Self.song, 0))
        #expect(abs(play.off ?? 1) < 0.001)
    }

    @Test func aLengthIsTheSameWithinFourSeconds() {
        #expect(SongRecognizer.isTheLength(200, of: 204) && !SongRecognizer.isTheLength(200, of: 204.1))
        #expect(SongRecognizer.isTheLength(nil, of: 204) && SongRecognizer.isTheLength(200, of: nil))
    }
}

#endif
