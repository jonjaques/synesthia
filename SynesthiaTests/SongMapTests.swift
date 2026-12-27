import AVFAudio
import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// What is in a Song Map, and what a song looks like whose map is known.
nonisolated struct SongMapTests {
    // MARK: - Made from the test songs

    /// The map has every Drop of the song and no other, on its beat, and each of them begins a Section. The beats, bars
    /// and Sections are the song's own.
    @Test(arguments: TestSong.all)
    func itHasWhatIsInTheSong(song: TestSong) throws {
        let (map, truth) = try (song.map(), song.truth())
        #expect(map.drops.count == truth.drops.count)
        for (drop, written) in zip(map.drops, truth.drops) { #expect(abs(drop - written) < 0.005) }
        #expect(map.drops.allSatisfy(map.sections.contains))
        #expect(map.sections.allSatisfy(map.bars.contains) && map.bars.allSatisfy(map.beats.contains))
        #expect(map.sections.count >= 6 && map.sections[0] == map.bars[0])
        // It counts on while the last note fades.
        for (heard, written) in [(map.beats, truth.beats), (map.bars, truth.bars)] {
            let last = try #require(written.last)
            for time in heard where time < last + 0.1 { #expect(written.contains { abs($0 - time) < 0.005 }) }
        }
        #expect(map.beats.allSatisfy { $0 < map.length } && map.loudness.count == map.beats.count)
        #expect(abs(Double(map.playing.count) / 4 / SongMap.playingRate - map.length) < 0.2)
    }

    /// Each of them comes at the end of a Build that begins where the bass goes away, four to 16 bars before.
    @Test(arguments: [("house", [22.9, 52.9]), ("drum-and-bass", [21.97, 54.33]), ("waltz", [45.83])])
    func aBuildBeginsWhereTheBassGoesAway(name: String, builds: [Double]) throws {
        let map = try TestSong(name: name).map()
        #expect(map.builds.count == builds.count)
        for (build, expected) in zip(map.builds, builds) { #expect(abs(build - expected) < 0.01) }
        for (build, drop) in zip(map.builds, map.drops) {
            #expect(map.situation(at: build).build == 0 && map.situation(at: build - 1).build == 0)
            #expect(abs(map.situation(at: (build + drop) / 2).build - 0.5) < 1e-6)
            #expect(map.situation(at: drop - 0.001).build > 0.999 && map.situation(at: drop).build == 0)
        }
    }

    /// Both ways, a Drop is far away until it is known, and on it both are 0.
    @Test func itSaysHowFarADropIs() throws {
        let map = try TestSong(name: "house").map()
        #expect(map.situation(at: 0).sinceDrop == nil && map.situation(at: 80).toDrop == nil)
        let (drop, period) = (map.drops[0], 60 / 128.0)
        for beats in [32.0, 4, 0.5] {
            #expect(try abs(#require(map.situation(at: drop - beats * period).toDrop) - beats) < 0.02)
            #expect(try abs(#require(map.situation(at: drop + beats * period).sinceDrop) - beats) < 0.02)
        }
        #expect(map.situation(at: drop).sinceDrop == 0)
    }

    /// Energy is against the whole song, so that its first notes aren't the loudest there are. It is all there is at a
    /// Drop, and less where the bass and the drums are gone.
    @Test func itKnowsWhatIsLoud() throws {
        let map = try TestSong(name: "house").map()
        let (intro, verse, away, drop) = (
            map.situation(at: 5), map.situation(at: 15), map.situation(at: 28), map.situation(at: 38)
        )
        #expect(drop.energy > 0.95 && verse.energy > away.energy + 0.1 && verse.energy > intro.energy)
        #expect(verse.playing.drum > away.playing.drum + 0.2 && verse.playing.vocal < 0.1)
        for time in stride(from: -1, to: 92, by: 0.1) {
            let now = map.situation(at: time)
            #expect(now.energy >= 0 && now.energy <= 1 && (0..<1).contains(now.sectionPhase))
        }
    }

    /// Energy belongs to its Section. It neither fades in from the one before nor out into the next one.
    @Test func energyBeginsWithTheSection() throws {
        let beats = Array(stride(from: 0.0, to: 40, by: 0.5))
        // From 20 seconds on it is loud, and somebody drums.
        let map = try #require(
            SongMap(
                length: 40, beats: beats, bars: Array(stride(from: 0, to: 40, by: 2)), sections: [0, 20],
                drops: [], builds: [],
                playing: Data((0..<800).flatMap { [0, $0 < 400 ? 0 : 255, 0, 0] as [UInt8] }),
                loudness: beats.map { $0 < 20 ? -30 : -10 }))
        #expect(map.situation(at: 19.99).energy == 0 && map.situation(at: 20).energy == 1)
        #expect(map.sectionEnergies == [0, 1])
    }

    /// How much goes on after a Drop is what the song has there. That everything counts as full for four bars is for
    /// the moment, and would make every Drop look the same beforehand.
    @Test func whatComesAfterADropIsKnownBefore() throws {
        let map = try TestSong(name: "house").map()
        let energies = zip(map.drops, map.dropEnergies)
        #expect(map.dropEnergies.count == 2)
        for (drop, energy) in energies {
            #expect(map.situation(at: drop + 1).energy > 0.8)
            #expect(energy > 0.4 && energy < 0.95)
            let index = try #require(map.sections.firstIndex { abs($0 - drop) < 0.01 })
            #expect(map.sectionEnergies[index] == energy)
        }
        // The way up to the Drop has less.
        #expect(map.sectionEnergies.min()! < map.dropEnergies.min()! - 0.2)
    }

    /// Every beat is a few milliseconds off, and the tempo doesn't tremble with it.
    @Test func aTempoIsThatOfEightBeats() throws {
        let beats = Self.beats.enumerated().map { $1 + ($0.isMultiple(of: 3) ? 0.004 : 0) }
        let map = try made(.init(beats: beats))
        for beat in stride(from: 8.0, to: 100, by: 0.5) { #expect(abs(map.period(at: beat) - 0.5) < 0.0006) }
    }

    // MARK: - The rules

    /// A song without any sound, whose beats are half a second apart unless something else is said.
    private func made(
        _ analysis: SongAnalysis, length: Double = 60, levels: Levels = Levels()
    ) throws -> SongMap { try #require(SongMapper.map(of: analysis, levels: levels, length: length)) }

    private static let beats = Array(stride(from: 0.5, to: 60, by: 0.5))

    /// Music Understanding puts a Section anywhere, and it begins on the bar line next to that. The first one begins
    /// with the song, and two can't begin on the same line. What is left of the last note isn't one.
    @Test func aSectionBeginsOnABarLine() throws {
        let bars = stride(from: 0.5, to: 60, by: 2)
        let map = try made(
            .init(beats: Self.beats, bars: Array(bars), sections: [8.1, 17.4, 21.7, 22.9, 59.2]))
        #expect(map.sections == [0.5, 8.5, 16.5, 22.5])
        #expect(map.situation(at: 0).section == 0 && map.situation(at: 8.49).section == 0)
        #expect(map.situation(at: 8.5).section == 1 && map.situation(at: 8.5).sectionPhase == 0)
        #expect(abs(map.situation(at: 12.5).sectionPhase - 0.5) < 1e-9)
    }

    /// If it found none, there is one, or as many as there are Drops.
    @Test func withoutSectionsTheDropsHaveToDo() throws {
        #expect(try made(.init(beats: Self.beats, bars: [0.5, 2.5])).sections == [0.5])
        let levels = bass([(22.5, -20), (32.5, -40), (60, -20)])
        let map = try made(.init(beats: Self.beats, bars: [0.5, 2.5]), levels: levels)
        #expect(map.drops == [32.5] && map.builds == [22.5] && map.sections == [0.5, 32.5])
        // The bass has nothing to do with how loud a beat is.
        #expect(map.loudness.allSatisfy { abs($0 + 10) < 0.01 })
    }

    /// How loud the bass is until each of these times, in seconds and dB. Everything else is always as loud.
    private func bass(_ parts: [(until: Double, level: Double)]) -> Levels {
        var (levels, start) = (Levels(), 0.0)
        for (end, level) in parts {
            let step = LevelMeter.Step(all: 0.1, bass: pow(10, level / 10))
            levels.append(
                .init(repeating: step, count: Int((end - start) * 1_000)), rate: 1_000, until: end)
            start = end
        }
        return levels
    }

    /// The map knows how loud the bass gets later on. On a First Play this one would be a Drop, because nobody can know
    /// that yet.
    @Test func aDropIsHeldAgainstTheWholeSong() throws {
        let bars = Array(stride(from: 0.5, to: 60, by: 2))
        for (first, drops) in [(-20.0, [40.5]), (-16, [20.5, 40.5])] {
            let levels = bass([(20.5, -60), (30.5, first), (40.5, -60), (60, -10)])
            #expect(try made(.init(beats: Self.beats, bars: bars), levels: levels).drops == drops)
        }
    }

    /// It begins where the bass goes away, but 16 bars before the Drop at most. If the bass goes in two steps, it can be
    /// less than four bars, and the four stay, because all of them had less than the Drop has.
    @Test func aBuildTakesFourTo16Bars() throws {
        let bars = Array(stride(from: 0.5, to: 60, by: 2))
        for (parts, build) in [
            ([(10.5, -10), (50.5, -60), (60, -10)], 18.5), ([(30.5, -10), (50.5, -60), (60, -10)], 30.5),
            ([(42.5, -10), (46.5, -17), (50.5, -60), (60, -10)], 42.5),
        ] as [([(until: Double, level: Double)], Double)] {
            let map = try made(.init(beats: Self.beats, bars: bars), levels: bass(parts))
            #expect(map.drops == [50.5] && map.builds == [build])
        }
    }

    /// Where nobody drums it loses count. Then the bars go on as they were, also to both ends, and one that is longer
    /// or shorter by a beat stays.
    @Test func itFillsInTheBarsThatAreMissing() throws {
        func line(_ beat: Int) -> Double { Self.beats[beat] }
        let map = try made(.init(beats: Self.beats, bars: [6, 10, 14, 19, 23, 24, 39, 43].map(line)))
        let heard = map.bars.compactMap { map.beats.firstIndex(of: $0) }
        #expect(heard.prefix(11) == [2, 6, 10, 14, 19, 23, 27, 31, 35, 39, 43] && heard.last == 115)
        #expect(map.beginsBar(-2) && !map.beginsBar(0) && map.beginsBar(119) && !map.beginsBar(18))
        #expect(map.beatsPerBar(at: 15.5) == 5 && map.beatsPerBar(at: 19) == 4 && map.beatsPerBar(at: 0) == 4)
        // Without a single one, it counts from the first beat.
        #expect(try made(.init(beats: Self.beats)).bars.prefix(2) == [0.5, 2.5])
    }

    /// More than three pulses in a second would be flashing. Of every two beats it keeps the one with the bar lines.
    @Test func aFastSongIsCountedAtHalf() throws {
        let beats = Array(stride(from: 0.3, to: 60, by: 0.3))
        let map = try made(
            .init(beats: beats, bars: stride(from: 1, to: beats.count, by: 8).map { beats[$0] }))
        #expect(abs(map.period(at: 20) - 0.6) < 1e-9 && map.beats[0] == beats[1])
        #expect(map.beginsBar(0) && map.beginsBar(4) && map.beatsPerBar(at: 0) == 4)
    }

    /// The same for a part of a song. Whatever is slower keeps all of its beats.
    @Test func onlyWhatIsFastIsCountedAtHalf() throws {
        let slow = Array(stride(from: 0.6, to: 60.0, by: 0.6))
        let fast = Array(stride(from: 60.0, to: 120, by: 60 / 185.0))
        let end = Array(stride(from: 120.0, to: 180, by: 0.6))
        let beats = slow + fast + end
        let map = try made(
            .init(beats: beats, bars: stride(from: 0, to: beats.count, by: 4).map { beats[$0] }), length: 180)
        for (beat, next) in zip(map.beats, map.beats.dropFirst()) {
            #expect(next - beat > 0.32 && next - beat < 1.0, "\(beat)")
        }
        #expect(map.beats.count { $0 < 59 } == slow.count { $0 < 59 })
        #expect(map.beats.count { $0 > 121 } == end.count { $0 > 121 })
        #expect(abs(map.period(at: map.beat(at: 90)) - 120 / 185.0) < 1e-6)
        // The count keeps up with it.
        let song = KnownSong(map, number: 1, at: SongPlace(position: 0, time: 0), repeats: false)
        var (count, before) = (BeatCount(), 0.0)
        for time in stride(from: 1 / 60.0, to: 178, by: 1 / 60) {
            defer { before = time }
            guard let late = count.follow(song, to: time, passed: time - before), time > 2 else { continue }
            #expect(map.beats.contains { abs($0 - time + late) < 0.05 }, "\(time)")
        }
    }

    /// One around 176 BPM isn't a patchwork of the two.
    @Test(arguments: [0.3395, 0.3405])
    func aSongAtTheLimitIsCountedOneWay(step: Double) throws {
        let beats = (0..<300).map { 0.5 + Double($0) * step + ($0.isMultiple(of: 3) ? 0.002 : -0.001) }
        let map = try made(.init(beats: beats), length: 110)
        #expect(map.beats.count == (step < BeatClock.shortest ? 150 : 300))
    }

    /// A few beats can be found in anything, and none of them may come after the end.
    @Test func itTakesABeat() {
        #expect(SongMapper.map(of: .init(), levels: Levels(), length: 60) == nil)
        let few = SongAnalysis(beats: Array(Self.beats.prefix(7)))
        #expect(SongMapper.map(of: few, levels: Levels(), length: 60) == nil)
        #expect(SongMapper.map(of: .init(beats: Self.beats), levels: Levels(), length: 4) == nil)
        #expect(SongMapper.map(of: .init(beats: Self.beats), levels: Levels(), length: 10)?.beats.last == 9.5)
    }

    /// A loop is cut on a beat. Heard at its end, that one is the first of the next round, and a song that goes round
    /// has it already. If the loop begins with something else, it hasn't.
    @Test(arguments: [59.9999, 60.0001, 59.97])
    func aLoopDoesNotEndWithItsFirstBeat(end: Double) throws {
        let beats = Array(stride(from: 0, to: 59.9, by: 0.5))
        let bars = Array(stride(from: 0, to: 59.9, by: 2))
        let map = try made(.init(beats: beats + [end], bars: bars + [end]))
        #expect(map.beats == beats && map.bars == bars)
        let song = KnownSong(map, number: 1, at: SongPlace(position: 0, time: 0), repeats: true)
        #expect(try abs(#require(song.when(119.5, near: 59.9)) - 59.75) < 1e-9)
        #expect(try abs(#require(song.beat(at: 60.25)) - 0.5) < 1e-9)

        let late = beats.map { $0 + 0.25 }.filter { $0 < 59.8 }
        #expect(try made(.init(beats: late + [59.95])).beats == late + [59.95])
    }

    /// Two analyses of one file are never quite the same, and it is one song all the same.
    @Test func itKnowsItself() throws {
        let analysis = SongAnalysis(beats: Self.beats)
        let map = try made(analysis)
        var levels = Levels()
        levels.append(.init(repeating: .init(all: 0.1, bass: 0), count: 60_000), rate: 1_000, until: 60)
        let again = try made(.init(beats: Self.beats.map { $0 + 0.0003 }), levels: levels)
        #expect(again != map && again.isOfTheSameSong(as: map))
        #expect(try !made(.init(beats: Self.beats.map { $0 + 0.2 })).isOfTheSameSong(as: map))
        #expect(try !made(analysis, length: 50).isOfTheSameSong(as: map))
    }

    // MARK: - As a file

    @Test(arguments: TestSong.all)
    func itIsTheSameAfterItWasStored(song: TestSong) throws {
        let map = try song.map()
        let data = try map.propertyList()
        #expect(try SongMap(propertyList: data) == map)
        // 20 KB for three minutes.
        #expect(Double(data.count) / map.length < 140 && data.prefix(6) == Data("bplist".utf8))
    }

    /// Other rules make another map, so an old one is worth nothing.
    @Test(arguments: ["version", "drops", "beats", "loudness"])
    func oneThatDoesNotFitIsThrownAway(part: String) throws {
        let data = try TestSong(name: "house").map().propertyList()
        var parts = try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        switch part {
        case "version": parts[part] = SongMap.version - 1
        case "drops": parts[part] = [1.234]
        case "beats": parts[part] = try Array(#require(parts[part] as? [Double]).reversed())
        default: parts[part] = [Double.nan]
        }
        let changed = try PropertyListSerialization.data(fromPropertyList: parts, format: .binary, options: 0)
        #expect(throws: DecodingError.self) { try SongMap(propertyList: changed) }
    }

    // MARK: - Files

    /// Notes which files it was asked about. It says the same about all of them, or refuses them.
    private nonisolated final class Witness: SongAnalyst {
        private let asked = Mutex(0)
        let analysis: SongAnalysis?
        var count: Int { asked.withLock { $0 } }

        init(_ analysis: SongAnalysis? = nil) { self.analysis = analysis }

        func analyze(_ file: URL) async throws -> SongAnalysis {
            asked.withLock { $0 += 1 }
            guard let analysis else { throw CancellationError() }
            return analysis
        }
    }

    /// A file of 32-bit floats, 8,000 in a second.
    private func file(_ samples: [Float]) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = buffer.frameCapacity
        try #require(buffer.floatChannelData)[0].update(from: samples, count: samples.count)
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return file
    }

    /// Nobody asks about a DJ set, and whatever is refused has no map.
    @Test(arguments: [899, 901])
    func aLongFileHasNoMap(length: Int) async throws {
        let file = try file(.init(repeating: 0.1, count: length * 8_000))
        defer { try? FileManager.default.removeItem(at: file) }
        let refusal = Witness()
        #expect(await SongMapper(analyst: refusal).map(of: file) == nil)
        #expect(refusal.count == (length > 900 ? 0 : 1))
        #expect(await SongMapper(analyst: refusal).map(of: file.appending(path: "gone")) == nil)
    }

    /// Music Understanding hears a beat in silence too, and that is none. One sample that isn't a number leaves the rest
    /// of a song as it is.
    @Test func aFileCanHaveAnythingInIt() async throws {
        let mapper = SongMapper(analyst: Witness(.init(beats: Self.beats)))
        func map(_ samples: [Float]) async throws -> SongMap? {
            let file = try file(samples)
            defer { try? FileManager.default.removeItem(at: file) }
            return await mapper.map(of: file)
        }
        var samples = [Float](repeating: 0, count: 60 * 8_000)
        #expect(try await map(samples) == nil)
        samples = samples.indices.map { Float(0.3 * sin(Double($0) / 20)) }
        let whole = try #require(try await map(samples))
        samples[100_007] = .nan
        let broken = try #require(try await map(samples))
        for (now, before) in zip(broken.loudness, whole.loudness) { #expect(abs(now - before) < 0.1) }
    }

    /// The app can bring the map of a song along. That goes for its own songs only.
    @Test func aSongOfTheAppHasItsMapNextToIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let map = try TestSong(name: "waltz").map()
        try map.propertyList().write(to: folder.appending(path: "Song.\(SongMapper.suffix)"))
        let (song, other) = (folder.appending(path: "Song.m4a"), folder.appending(path: "Other.m4a"))
        #expect(SongMapper(app: folder.path).bundledMap(of: song) == map)
        #expect(SongMapper(app: folder.path).bundledMap(of: other) == nil)
        #expect(SongMapper().bundledMap(of: song) == nil)
    }

    /// All the others would pass if it had stopped answering, or did it differently for a whole song. A runner on CI
    /// would have to prepare the models every time.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["CI"] == nil),
        arguments: ["house", "waltz"])
    func musicUnderstandingStillSaysSo(name: String) async throws {
        let song = TestSong(name: name)
        let map = try #require(await SongMapper().map(of: song.file()))
        let expected = try song.map()
        #expect(map.sections.count == expected.sections.count && map.drops.count == expected.drops.count)
        for (now, before) in zip(map.beats, expected.beats) { #expect(abs(now - before) < 0.01) }
        for (now, before) in zip(map.sections, expected.sections) { #expect(abs(now - before) < 0.01) }
        for (now, before) in zip(map.drops, expected.drops) { #expect(abs(now - before) < 0.01) }
        // Voice, drums, bass and the rest, each in its place.
        #expect(map.playing.count == expected.playing.count)
        let apart = zip(map.playing, expected.playing).count { abs(Int($0) - Int($1)) > 13 }
        #expect(apart < expected.playing.count / 100, "\(apart)")
    }
}
