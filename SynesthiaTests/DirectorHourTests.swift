import Foundation
import Testing

@testable import Synesthia

/// An hour of songs past the Director, some of them known and the others heard for the first time. Everything but the
/// sound and the visualizers is the app's own.
@MainActor
@Suite(.takesTurns)
struct DirectorHourTests {

    // MARK: - The songs

    /// The three test songs both ways, one whose second Drop comes 15 seconds after the first, and as many as it takes
    /// that nobody has written.
    private nonisolated static func songs(seconds: Double, dice: inout Dice) throws -> [Playlist.Song] {
        typealias Song = Playlist.Song
        var songs = try TestSong.all.flatMap {
            [try Song($0, isKnown: true), try Song($0, isKnown: false)]
        }
        // At 128 beats a minute eight bars are 15 seconds.
        songs.append(
            try Song(
                "two Drops", bpm: 128,
                [
                    .init(bars: 16, level: -4), .init(bars: 8, level: -12, drum: 0, hasBass: false),
                    .init(bars: 8, isDrop: true), .init(bars: 32, isDrop: true), .init(bars: 16, level: -6),
                ], isKnown: true))
        while songs.reduce(0, { $0 + $1.length }) < seconds {
            songs.append(try madeUp("made up \(songs.count)", isKnown: songs.count.isMultiple(of: 2), &dice))
        }
        return songs.shuffled(using: &dice)
    }

    /// Verses, breaks and what comes after them, at any tempo. Some of it is played without a click.
    private nonisolated static func madeUp(
        _ name: String, isKnown: Bool, _ dice: inout Dice
    ) throws -> Playlist.Song {
        let (bpm, beatsPerBar) = (Double.random(in: 72...176, using: &dice), dice.roll() < 0.75 ? 4 : 3)
        var (parts, seconds) = ([Playlist.Song.Part](), 0.0)
        while seconds < 200 {
            let before = parts.count
            switch dice.roll() {
            case ..<0.5:
                let bars = [8, 12, 16, 16, 24, 80].randomElement(using: &dice)!
                parts.append(.init(bars: bars, level: .random(in: -8 ... -2, using: &dice)))
            case ..<0.9:
                let bars = [4, 8, 16].randomElement(using: &dice)!
                parts.append(.init(bars: bars, level: -14, drum: 0.05, hasBass: false))
                parts.append(.init(bars: [8, 16, 32].randomElement(using: &dice)!, drum: 0.9, isDrop: true))
            default:
                parts.append(.init(bars: 16, level: -20, drum: 0))
            }
            let bars = parts[before...].reduce(0) { $0 + $1.bars }
            seconds += Double(bars * beatsPerBar) * 60 / bpm
        }
        // A Beat Clock that hears it every six seconds can't follow as well as a map.
        let sway = [0, 0, 0.01, isKnown ? 0.03 : 0.01].randomElement(using: &dice)!
        return try .init(name, bpm: bpm, beatsPerBar: beatsPerBar, sway: sway, parts, isKnown: isKnown)
    }

    // MARK: - The hour

    /// What went by in one.
    private struct Tally {
        var (fades, cuts, onDrops) = (0, 0, 0)
        /// How long each of them had the canvas to itself, in seconds.
        var stays: [Double] = []
        var average: Double { stays.reduce(0, +) / Double(max(stays.count, 1)) }
    }

    /// Nothing stands in the way, and the next one is always built in time.
    @Test(arguments: [(60.0, 3_600.0), (30, 1_200)])
    func anHourOfSongs(fps: Double, seconds: Double) async throws {
        let dice = Dice(UInt64(fps))
        let (stage, playlist, frames) = try await Self.rehearsal(fps: fps, seconds: seconds, dice: dice)
        stage.buildTime = 0.5
        try await stage.run(until: Double(frames.count) / fps)
        let tally = try check(stage, frames, of: playlist)
        checkSections(stage, playlist)
        let followed = checkWhatFollowsDrops(stage, frames)
        // Every Drop that is known has its Cut, if the one that was on has had its 20 seconds.
        for (song, start) in zip(playlist.songs, playlist.starts) where song.map != nil {
            for drop in song.drops.map({ start + $0 }) {
                let since = drop - (stage.switches.last { $0.ended < drop - 0.1 }?.ended ?? 0)
                let cut = stage.switches.first { abs($0.began - drop) < 1 / fps + 0.001 }
                #expect(
                    (cut?.isCut ?? false) == (since > Director.least),
                    "\(song.name) at \(drop - start), \(since) s after the last one")
            }
        }
        // Not so that it all went well because nothing happened.
        #expect(playlist.songs.count { $0.map == nil } >= 4)
        #expect(tally.fades > Int(seconds / 90) && tally.cuts > Int(seconds / 150))
        #expect(tally.onDrops > Int(seconds / 250) && tally.average > 25 && tally.average < 45)
        #expect(followed > Int(seconds / 250))
    }

    /// What somebody sees who starts Synesthia for the first time and lets it play. In the first round the Cuts are on
    /// both Drops, and it goes on with the last Section.
    @Test func theDemoTrackShowsWhatItCanDo() async throws {
        let file = try #require(DemoTrack.url)
        let map = try #require(SongMapper().bundledMap(of: file))
        let song = Playlist.Song(
            name: "Demo Track", length: 2 * map.length, bars: map.bars, drops: map.drops, map: map,
            repeats: true)
        let frames = Playlist([song]).frames()
        let stage = try CanvasRehearsal(to: { time in
            frames[min(Int((time * 60).rounded()), frames.count) - 1].moment
        })
        try await stage.run(until: map.length)
        #expect(stage.switches.map { Int($0.ended) } == [30, 76, 106])
        #expect(stage.switches.map(\.isCut) == [true, true, false])
        try await stage.run(until: song.length)
        #expect(stage.switches.allSatisfy { $0.isOnBarLine })
        #expect(stage.switches.count { $0.isCut } >= 3 && stage.switches.count <= 8)
    }

    /// Some take their time to be built, somebody opens a menu every now and then, and hides one while it draws along.
    /// Whatever comes on does it as it should all the same.
    @Test func withALotInTheWay() async throws {
        var dice = Dice(1)
        let (stage, playlist, frames) = try await Self.rehearsal(fps: 60, seconds: 1_800, dice: dice)
        let end = Double(frames.count) / 60
        while stage.now < end - 60 {
            stage.buildTime = dice.roll() * 14
            if let next = stage.next?.id, dice.roll() < 0.3 { stage.cast.hidden = [next] }
            try await stage.run(seconds: 10 + dice.roll() * 50)
            let before = stage.switches.count
            stage.isTuning = true
            try await stage.run(seconds: dice.roll() * 12)
            stage.isTuning = false
            #expect(stage.switches.count == before, "under somebody's hand")
        }
        let tally = try check(stage, frames, of: playlist)
        #expect(tally.fades > 15 && tally.cuts > 3 && tally.average < 60)
    }

    /// Not on the main actor, which has enough to do with the canvas.
    @concurrent private static func playlist(
        fps: Double, seconds: Double, dice: Dice
    ) async throws -> (Playlist, [Playlist.Frame], Dice) {
        var dice = dice
        let playlist = Playlist(try songs(seconds: seconds, dice: &dice))
        return (playlist, playlist.frames(fps: fps), dice)
    }

    private static func rehearsal(
        fps: Double, seconds: Double, dice: Dice
    ) async throws -> (CanvasRehearsal, Playlist, [Playlist.Frame]) {
        var (playlist, frames, dice) = try await playlist(fps: fps, seconds: seconds, dice: dice)
        let stage = try CanvasRehearsal(
            to: { frames[min(Int(($0 * fps).rounded()), frames.count) - 1].moment }, fps: fps,
            dice: { dice.roll() })
        return (stage, playlist, frames)
    }

    /// What has to hold whatever happens.
    private func check(
        _ stage: CanvasRehearsal, _ frames: [Playlist.Frame], of playlist: Playlist
    ) throws -> Tally {
        var tally = Tally()
        for change in stage.switches where change.ended < .infinity {
            let (first, last) = (
                frames[Int((change.began * stage.fps).rounded()) - 1],
                frames[Int((change.ended * stage.fps).rounded()) - 1]
            )
            let (song, start) = (playlist.songs[last.song], playlist.starts[last.song])
            let place = "\(song.name) from \(start), over at \(change.ended - start): \(change)"
            // Not a frame beside it.
            #expect(change.isOnBarLine || change.isCut && change.start.now.sinceDrop < 0.1, "\(place)")
            #expect(change.after > Director.least - 0.02 && change.unseen >= Lineup.secondsUnseen, "\(place)")
            if first.song == last.song {
                // It is a real one, too. Heard for the first time it can only be as good as the Beat Clock, and that is
                // never half a beat off.
                let off = abs(song.bar(nextTo: change.ended - start) - (change.ended - start))
                #expect(off < (song.map == nil ? last.moment.period / 2 : 0.02 + 1 / stage.fps), "\(place)")
            }
            let isOnDrop = change.isCut && change.start.now.sinceDrop < 0.1
            if song.map != nil, first.song == last.song, !isOnDrop {
                let next = song.drops.map { start + $0 - change.ended }.first { $0 > 0 } ?? .infinity
                #expect(next > Director.least, "\(place)")
            }
            if isOnDrop { tally.onDrops += 1 }
            if change.isCut { tally.cuts += 1 } else { tally.fades += 1 }
            tally.stays.append(change.after)
        }
        return tally
    }

    /// In a song that is known, a Crossfade is over where a Section begins. In one that goes on for minutes it can be
    /// anywhere, and then no other begins near there.
    private func checkSections(_ stage: CanvasRehearsal, _ playlist: Playlist) {
        for (song, start) in zip(playlist.songs, playlist.starts) {
            guard let map = song.map else { continue }
            let bar = song.length / Double(song.bars.count)
            for change in stage.switches where !change.isCut {
                let time = change.ended - start
                // Into another song it goes at short notice.
                guard time > Director.headStart + 2 * bar, time < song.length else { continue }
                let off = map.sections.map { abs($0 - time) }.min() ?? .infinity
                #expect(
                    off < 2 / stage.fps || off > 8 * bar, "\(song.name) at \(time), \(off) s beside a Section"
                )
            }
        }
    }

    /// The visualizer that is on plays a Drop that nobody has expected, and one that comes too soon. Then there is a Cut
    /// after four bars, or after as many more fours as it takes to have its 20 seconds. Says how often.
    private func checkWhatFollowsDrops(_ stage: CanvasRehearsal, _ frames: [Playlist.Frame]) -> Int {
        var (followed, before) = (0, SongMoment())
        for (index, frame) in frames.enumerated() {
            defer { before = frame.moment }
            guard frame.moment.hasGrid, frame.moment.sinceDrop < min(before.sinceDrop, 2) else { continue }
            let last = stage.switches.last { $0.began < frame.time + 0.5 / stage.fps }
            if let last, last.isCut, last.began > frame.time - 0.5 / stage.fps { continue }
            let next = stage.switches.first { $0.began > frame.time + 0.5 / stage.fps }

            let beat = frame.moment.beats - frame.moment.sinceDrop
            var (bars, previous) = (0, frame)
            for now in frames[(index + 1)...] {
                // Neither with another song nor after another Drop.
                guard now.song == frame.song, now.moment.hasGrid,
                    now.moment.sinceDrop > previous.moment.sinceDrop
                else { break }
                let isBarLine =
                    now.moment.beatInBar == 0 && Int(now.moment.beats) > Int(previous.moment.beats)
                previous = now
                guard isBarLine, now.moment.beats > beat + 0.5 else { continue }
                bars += 1
                guard bars.isMultiple(of: Director.barsAfterDrop) else { continue }
                guard now.time - (last?.ended ?? 0) > Director.least - 0.02 else { continue }
                // The next Drop is known, and waited for.
                if let drop = now.moment.ahead.drop, drop.seconds < Director.least + 0.6 { break }
                // In a fast song four bars are over before anybody can be ready.
                let bar = Double(now.moment.beatsPerBar) * now.moment.period
                let latest = max(now.time, frame.time + Director.shortNotice + bar) + 1 / stage.fps
                let place = "\(frame.time) in song \(frame.song), due at \(now.time)"
                #expect(next?.isCut == true, "after the Drop at \(place)")
                #expect(
                    (now.time - 0.5 / stage.fps..<latest).contains(next?.began ?? 0),
                    "after the Drop at \(place)")
                followed += 1
                break
            }
        }
        return followed
    }

    // MARK: - Whether that hour is like a real one

    /// `Playlist` does by hand what the listener does. This is the same song through the listener itself: the same bar
    /// lines, the same Drops, and as much going on.
    @Test(arguments: TestSong.all, [true, false])
    @concurrent func aPlaylistIsLikeTheListener(song: TestSong, isKnown: Bool) async throws {
        let (samples, rate) = try song.sound()
        let real = try await SongRehearsal(
            samples, rate: rate, readings: song.readings(), map: isKnown ? song.map() : nil
        ).moments
        let made = try Playlist([.init(song, isKnown: isKnown)]).frames().map(\.moment)
        #expect(abs(real.count - made.count) <= 1)
        // By then the Beat Clock has all the sound that it goes by. Before, one of them can know the beat a moment
        // sooner.
        let frames = (isKnown ? 60 : 16 * 60)..<min(real.count, made.count)
        var (off, energy) = (0.0, 0.0)
        for (real, made) in zip(real[frames], made[frames]) {
            // Just before a bar line and just after it is nearly the same.
            let beats = abs(real.toBar - made.toBar)
            off = max(off, min(beats, Double(real.beatsPerBar) - beats))
            energy += abs(real.energy - made.energy) / Double(frames.count)
            if real.hasGrid != made.hasGrid { Issue.record("only one of them knows the beat") }
        }
        #expect(off < 0.05 && energy < 0.02, "\(off) beats, \(energy)")

        func drops(_ moments: [SongMoment]) -> [Int] {
            zip(moments, moments.dropFirst()).enumerated().filter { $1.1.sinceDrop < min($1.0.sinceDrop, 2) }
                .map(\.offset)
        }
        let (heard, expected) = (drops(made), drops(real))
        #expect(!heard.isEmpty && heard.count == expected.count)
        #expect(zip(heard, expected).allSatisfy { abs($0 - $1) <= 1 }, "\(heard), \(expected)")
    }
}
