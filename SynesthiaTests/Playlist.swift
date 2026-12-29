import Foundation
import Testing

@testable import Synesthia

/// Songs one after another, as the frame loop is told about them: through the app's own Beat Clock, First Play, Song
/// Maps and `SongFollower`, without any sound, and as fast as it goes.
///
/// `SongRehearsal` is closer to the app, because it has the real listener. But that needs samples, and nobody has an
/// hour of them. So `frames` does what the listener would, and a test holds the two against each other.
nonisolated struct Playlist {
    struct Song: Sendable {
        var name: String
        /// All times are seconds from its start.
        var length: Double
        /// Where its bars really begin, and its Drops.
        var bars: [Double]
        var drops: [Double]
        /// Nil on a First Play.
        var map: SongMap?
        /// What Music Understanding says, about once in a second.
        var readings: [StoredReading] = []
        /// Whether it goes round and round, for as long as `length` says.
        var repeats = false
        /// How loud it is, about a thousand times in a second.
        var steps: [LevelMeter.Step] = []
        var stepRate = 1_000.0
    }

    struct Frame: Sendable {
        var song: Int
        /// Seconds since the first song began.
        var time: Double
        var moment: SongMoment
    }

    let songs: [Song]
    let starts: [Double]
    let length: Double

    init(_ songs: [Song]) {
        self.songs = songs
        starts = songs.indices.map { songs[..<$0].reduce(0) { $0 + $1.length } }
        length = songs.reduce(0) { $0 + $1.length }
    }

    /// Every frame, the first of them one frame after the start.
    func frames(fps: Double = 60) -> [Frame] {
        // A host time is never near 0.
        let zero = 1_000.0
        var (follower, state, frames) = (SongFollower(), SongListener.State(), [Frame]())
        frames.reserveCapacity(Int(length * fps) + 1)
        for (index, song) in songs.enumerated() {
            let start = zero + starts[index]
            // From here on this is what the listener does.
            state.clock.startOver()
            (state.song, state.playing) = (index + 1, .init())
            state.known = song.map.map {
                KnownSong(
                    $0, number: index + 1, at: SongPlace(position: 0, time: start), repeats: song.repeats)
            }
            let levels = HeardLevels()
            var (heard, asked) = (0, SongListener.least)
            while true {
                let time = zero + Double(frames.count + 1) / fps
                let position = time - start
                guard position < song.length else { break }
                let steps = min(Int(position * song.stepRate), song.steps.count)
                if steps > heard {
                    levels.append(
                        Array(song.steps[heard..<steps]), rate: song.stepRate,
                        until: start + Double(steps) / song.stepRate)
                    heard = steps
                }
                if position >= asked + TimedReader.delay,
                    let reading = song.readings.last(where: { $0.end <= asked })
                {
                    let end = start + reading.end
                    state.clock.read(
                        beats: reading.beats.map { start + $0 }, bars: reading.bars.map { start + $0 },
                        end: end)
                    state.playing = reading.playing
                    asked = max(state.clock.nextReading(after: end) - start, asked + 1)
                }
                follower.advance(
                    to: time, hearing: AudioSnapshot(), of: .init(state: state, levels: levels), most: 1)
                frames.append(Frame(song: index, time: time - zero, moment: follower.moment))
            }
        }
        return frames
    }
}

nonisolated extension Playlist.Song {
    /// One of the test songs, as one that is known or as a First Play.
    init(_ song: TestSong, isKnown: Bool) throws {
        let (truth, sound) = (try song.truth(), try song.sound())
        self.init(
            name: song.name + (isKnown ? ", known" : ", heard for the first time"),
            length: Double(sound.samples.count) / sound.rate, bars: truth.bars, drops: truth.drops)
        var meter = LevelMeter(rate: sound.rate)
        steps = sound.samples.withUnsafeBufferPointer { meter.measure($0.baseAddress, count: $0.count) }
        stepRate = meter.stepRate
        map = isKnown ? try song.map() : nil
        readings = isKnown ? [] : try song.readings()
    }

    /// A few bars of a song that nobody has written.
    struct Part: Sendable {
        var bars: Int
        /// In dB, against the loudest.
        var level = 0.0
        /// How much of it drums, from 0 to 1.
        var drum = 0.8
        /// Whether its first beat is a Drop. The part before it needs to have no bass.
        var isDrop = false
        var hasBass = true
    }

    /// Whether something at this time after its start is on one of its bar lines, or on one that would follow if it went
    /// on.
    func bar(nextTo time: Double) -> Double {
        let last = bars[bars.count - 1]
        let bar = last - bars[bars.count - 2]
        let after = (1...4).map { last + Double($0) * bar }
        return (bars + after).min { abs($0 - time) < abs($1 - time) } ?? last
    }

    /// Made of parts, each of which begins a Section. `sway` is how much its tempo goes up and down by, like that of
    /// somebody who plays without a click.
    init(
        _ name: String, bpm: Double, beatsPerBar: Int = 4, sway: Double = 0, _ parts: [Part], isKnown: Bool
    ) throws {
        var (beats, bars, sections, drops) = ([Double](), [Double](), [Double](), [Double]())
        var (loudness, playing, steps) = ([Float](), Data(), [LevelMeter.Step]())
        var time = 0.4
        for part in parts {
            sections.append(time)
            if part.isDrop { drops.append(time) }
            for beat in 0..<part.bars * beatsPerBar {
                if beat % beatsPerBar == 0 { bars.append(time) }
                beats.append(time)
                loudness.append(Float(part.level - 10))
                time += 60 / bpm * (1 + sway * sin(Double(beats.count) / 11))
                let (all, bass) = (pow(10, (part.level - 10) / 10), part.hasBass ? 0.3 : 1e-5)
                steps += .init(
                    repeating: .init(all: all, bass: all * bass), count: Int(time * 1_000) - steps.count)
                let bytes = [0, UInt8(255 * part.drum), part.hasBass ? 255 : 0, 128]
                while playing.count < 4 * Int(time * SongMap.playingRate) { playing += bytes }
            }
        }
        self.init(name: name, length: time + 1, bars: bars, drops: drops)
        if isKnown {
            // Into a constant that isn't optional. Straight into `map`, `#require` lets a nil through.
            let known: SongMap = try #require(
                SongMap(
                    length: length, beats: beats, bars: bars, sections: sections, drops: drops,
                    builds: drops.map { $0 - 0.1 }, playing: playing, loudness: loudness))
            map = known
            return
        }
        self.steps = steps
        readings = stride(from: SongListener.least, to: time, by: 1).map { end in
            func heard(_ times: [Double]) -> [Double] { times.filter { $0 >= end - 16 && $0 < end } }
            let now = Int(end * SongMap.playingRate - 1) * 4
            return StoredReading(
                start: max(end - 16, 0), end: end, beats: heard(beats), bars: heard(bars), vocal: 0,
                drum: Double(playing[now + 1]) / 255, bass: Double(playing[now + 2]) / 255, other: 0.5)
        }
    }
}
