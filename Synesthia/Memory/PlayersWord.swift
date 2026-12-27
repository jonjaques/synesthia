// Only local builds remember songs, so none of this folder is in an app that ships.
// docs/adr/0005-player-integration-in-local-builds.md says why, and 0007 what is kept.
#if PLAYER_INTEGRATION

import Foundation

/// One notification of a Player's, with what the badge has no use for: how long the Track is and where in it the music is.
/// Or its answer when it was asked what is playing, which has neither.
nonisolated struct PlayerReport: Equatable, Sendable {
    var update: PlayerUpdate
    var isAnswer: Bool
    /// Of the whole Track, in seconds. Nil if the Player doesn't say.
    var length: Double?
    /// In seconds from its start. Music doesn't say.
    var position: Double?
    /// When it came in, in host time.
    var time: Double

    init(
        _ update: PlayerUpdate, length: Double? = nil, position: Double? = nil, at time: Double,
        isAnswer: Bool = false
    ) {
        (self.update, self.length, self.position, self.time) = (update, length, position, time)
        self.isAnswer = isAnswer
    }

    /// Nil if it isn't about a Track.
    init?(_ userInfo: [AnyHashable: Any]?, at time: Double) {
        guard let userInfo, let update = NowPlayingObserver.update(from: userInfo) else { return nil }
        self.init(
            update, length: Self.length(userInfo["Total Time"] ?? userInfo["Duration"]),
            position: Self.number(userInfo["Playback Position"]), at: time)
    }

    /// Both Players are said to give milliseconds, and a number too small for that can only be seconds. For Music that is
    /// what one notification had on macOS 26.5, the one in `NowPlayingTests`. For Spotify it comes from other people's
    /// notes, and so does its position. If songs never get counted in Settings, look here first.
    private static func length(_ value: Any?) -> Double? {
        number(value).flatMap { $0 > 0 ? $0 >= 10_000 ? $0 / 1_000 : $0 : nil }
    }

    private static func number(_ value: Any?) -> Double? {
        let number = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        return number.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

/// What all the Players have said, and what follows from it: which Track is playing by itself, where in it the music is,
/// and whether a Track that has just ended was played from its start to its end.
///
/// It is told everything, the time as well, and does nothing but decide. All times are host time, in seconds.
///
/// Players say something when a Track begins, is paused or goes on. That says nothing about a jump. So a Track counts as
/// played whole when it took as long as it is, and one that is connected to the app also has its position asked about.
nonisolated struct PlayersWord: Sendable {
    /// How far off a Player's word may be, in seconds. A notification comes a moment after the music.
    static let tolerance = 2.0
    /// A connected Player knows its position better than that. More than this is a jump.
    private static let jump = 1.0
    /// Music says everything twice, right after one another.
    private static let echo = 1.0
    /// A Track that goes on from before this has been waiting at its start.
    private static let atStart = 0.5

    /// A Track that one Player alone has been playing since it came on, without anything in between.
    struct Play: Sendable, Equatable {
        let player: MediaPlayer.ID
        /// Nil if the Player hasn't said.
        let length: Double?
        /// The host time at which the Track was at its very start.
        let start: Double

        /// Whether it took as long as it is, if it is over at the host time `time`.
        func isWhole(at time: Double) -> Bool {
            length.map { abs(time - start - $0) <= PlayersWord.tolerance } ?? false
        }
    }

    /// What has changed.
    struct News: Sendable, Equatable {
        /// This Track has just ended, and all of it was played.
        var ended: Play?
        /// This one has just begun.
        var began: Play?
        /// The music isn't where it would have been, or there is none any more.
        var isElsewhere = false
    }

    private struct Player: Sendable {
        /// Nil once it has stopped.
        var track: NowPlayingTrack?
        var length: Double?
        /// Nil if nobody has said.
        var place: SongPlace?
        /// Of its last report.
        var time: Double

        var isPlaying: Bool { track?.isPlaying ?? false }

        func position(at time: Double) -> Double? {
            place.map { isPlaying ? $0.position + time - $0.time : $0.position }
        }
    }

    private var players: [MediaPlayer.ID: Player] = [:]
    /// Nil as soon as something has come between.
    private(set) var play: Play?

    /// How many of them say that they are playing. With two of them nobody knows what is heard.
    var playing: Int { players.values.count(where: \.isPlaying) }
    /// The one that plays, if it is the only one.
    private var only: MediaPlayer.ID? { playing == 1 ? players.first { $0.value.isPlaying }?.key : nil }

    /// Where the music is in its Track, as far as the Player that plays it has said.
    func position(at time: Double) -> Double? { only.flatMap { players[$0]?.position(at: time) } }
    /// What that Track is called.
    var names: [String]? { only.flatMap { players[$0]?.track?.names } }
    /// How long that Track is.
    var length: Double? { only.flatMap { players[$0]?.length } }

    // MARK: - What they say

    /// A Player has said something. `asked` is where the one that plays was when it was last asked, if it is connected.
    mutating func hear(_ report: PlayerReport, from id: MediaPlayer.ID, asked: SongPlace? = nil) -> News {
        let (time, before) = (report.time, players[id])
        guard !report.isAnswer else { return hear(answer: report, from: id) }
        guard case .track(let track) = report.update else {
            players[id] = Player(track: nil, time: time)
            return before?.isPlaying == true ? end(of: id, at: time) : News()
        }
        let isSame = before?.track?.names == track.names
        let expected = isSame ? before?.position(at: time) : nil
        var now = Player(track: track, length: report.length, time: time)
        if isSame { now.length = now.length ?? before?.length }
        func stand(at position: Double?) { now.place = position.map { SongPlace(position: $0, time: time) } }

        guard track.isPlaying else {
            stand(at: report.position ?? expected ?? (isSame || before == nil ? nil : 0))
            players[id] = now
            return before?.isPlaying == true ? end(of: id, at: time) : News()
        }
        guard isSame, let before, before.isPlaying else {
            // It comes on or goes on. If this is the first that anybody hears of the Player, the Track may have been
            // going on for a while.
            let position = report.position ?? expected ?? (isSame || before == nil ? nil : 0)
            stand(at: position)
            var news = before?.isPlaying == true ? end(of: id, at: time) : News()
            players[id] = now
            let latest = isSame ? Self.atStart : Self.tolerance
            begin(id, at: time, from: position, latest: latest, &news)
            return news
        }
        // It says that it is playing the same Track as before. Music doesn't say where in it, but if it is connected, it was
        // asked a moment ago. That doesn't help if the Track is over by now, because then it is on again from its start.
        let isOver = play.map { $0.player == id && $0.isWhole(at: time) } ?? false
        let answer = asked.flatMap { only == id && !isOver && $0.time > before.time ? $0 : nil }
        let position = report.position ?? answer.map { $0.position + time - $0.time }
        let isWhereItWas = position.map { abs($0 - (expected ?? $0)) <= Self.jump }
        guard !(isWhereItWas ?? (time - before.time < Self.echo)) else {
            stand(at: expected)
            players[id] = now
            if let position { place(id, at: position, time) }
            return News()
        }
        // All of it again, a jump, or somebody has gone back to the start. Without a position nobody knows which.
        var news = end(of: id, at: time)
        let start = position ?? (news.ended == nil ? nil : 0)
        stand(at: start)
        players[id] = now
        begin(id, at: time, from: start, latest: Self.tolerance, &news)
        return news
    }

    /// A connected Player was asked what is playing, which only matters if it has said nothing by itself so far. The app has
    /// just started then, in the middle of a Track that nobody knows the beginning of.
    ///
    /// After that its notifications know better. Such an answer can be older than the last of them, and would then bring
    /// back a Track that is over.
    private mutating func hear(answer: PlayerReport, from id: MediaPlayer.ID) -> News {
        guard players[id] == nil else { return News() }
        guard case .track(let track) = answer.update else {
            players[id] = Player(track: nil, time: answer.time)
            return News()
        }
        players[id] = Player(track: track, time: answer.time)
        // The music hasn't gone anywhere because of that. But what the other one plays wasn't alone.
        guard track.isPlaying, playing > 1 else { return News() }
        play = nil
        return News(isElsewhere: true)
    }

    /// The Player that is playing is connected, and was asked at the host time `time` where it is. If it has said something
    /// by itself since, that is out of date.
    mutating func hear(position: Double, at time: Double) -> News {
        guard let id = only, let player = players[id], time > player.time else { return News() }
        guard let expected = player.position(at: time), abs(position - expected) > Self.jump else {
            place(id, at: position, time)
            return News()
        }
        var news = end(of: id, at: time)
        place(id, at: position, time)
        // Back to the start, or round and round.
        begin(id, at: time, from: position, latest: Self.tolerance, &news)
        return news
    }

    /// The sound says so, and the Player hasn't.
    mutating func correct(_ position: Double, at time: Double) {
        if let id = only { place(id, at: position, time) }
    }

    /// The app itself has sent a Player that is paused somewhere else. It doesn't say so, and nobody asks it until it goes
    /// on, which would then be from the old place.
    mutating func hasMoved(_ id: MediaPlayer.ID, to place: SongPlace) {
        guard let player = players[id], !player.isPlaying else { return }
        players[id]?.place = place
    }

    private mutating func place(_ id: MediaPlayer.ID, at position: Double, _ time: Double) {
        players[id]?.place = SongPlace(position: position, time: time)
        // Many small jumps are one as well.
        if let play, abs(time - play.start - position) > Self.tolerance { self.play = nil }
    }

    // MARK: -

    private mutating func end(of id: MediaPlayer.ID, at time: Double) -> News {
        defer { if play?.player == id { play = nil } }
        let ended = play.flatMap { $0.player == id && $0.isWhole(at: time) ? $0 : nil }
        return News(ended: ended, isElsewhere: true)
    }

    private mutating func begin(
        _ id: MediaPlayer.ID, at time: Double, from position: Double?, latest: Double, _ news: inout News
    ) {
        news.isElsewhere = true
        // Two at once, and neither is heard alone.
        guard only == id, position ?? 0 <= latest else {
            play = nil
            return
        }
        play = Play(player: id, length: players[id]?.length, start: time - (position ?? 0))
        news.began = play
    }
}

#endif
