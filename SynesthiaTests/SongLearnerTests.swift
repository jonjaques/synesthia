import Foundation
import Synchronization
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// What becomes of the recording of a Track, and that nothing is learned that isn't right.
nonisolated struct SongLearnerTests {
    /// Knows the Readings of a song. Those with these numbers have gone wrong.
    private final class Reader: SoundReader {
        private let readings: [StoredReading]
        private let wrong: Set<Int>
        private let count = Mutex(0)

        init(_ readings: [StoredReading], wrong: Set<Int>) { (self.readings, self.wrong) = (readings, wrong) }

        func read(_ window: SoundWindow) async throws -> Reading {
            let number = count.withLock { count in
                defer { count += 1 }
                return count
            }
            let readings = wrong.contains(number) ? readings.map { $0.moved(by: 0.184) } : readings
            return readings.reading(of: window, from: 0) ?? Reading()
        }
    }

    /// Finds nothing, and gives a song its name for a signature.
    private struct Finder: SongFinder {
        let name: String
        func signature(of recording: Recording) throws -> Data { Data(name.utf8) }
        func catalog() -> any FinderCatalog { MadeUpFinder().catalog() }
    }

    /// A song as system audio delivers it.
    private static func record(_ sound: [Float], rate: Double) throws -> Recording {
        let (recorder, length) = (TrackRecorder(), Double(sound.count) / rate)
        recorder.begin(at: 1_000, length: length)
        for first in stride(from: 0, to: sound.count, by: 4_096) {
            let block = Array(sound[first..<min(first + 4_096, sound.count)])
            recorder.hear(
                block, count: block.count, sampleRate: rate, at: 1_000 + Double(first) / rate)
        }
        return try #require(recorder.finish(at: 1_000 + length))
    }

    private static func record(_ song: TestSong) throws -> Recording {
        let (sound, rate) = try song.sound()
        return try record(sound, rate: rate)
    }

    private static func learner(
        _ song: TestSong, _ analysis: SongAnalysis? = nil, wrong: Set<Int> = []
    ) throws -> SongLearner {
        let analysis = try analysis ?? song.analysis()
        return try SongLearner(
            analyze: { _ in analysis }, reader: Reader(song.readings(), wrong: wrong),
            finder: Finder(name: song.name))
    }

    /// It has one channel, a third of the samples and 16 bits, and still it is the map that the file would get.
    @Test(arguments: TestSong.all)
    func aTrackGetsTheMapOfItsFile(song: TestSong) async throws {
        let learned = try #require(await Self.learner(song).learn(Self.record(song)))
        let map = try song.map()
        #expect(learned.map.beats == map.beats && learned.map.bars == map.bars)
        #expect(learned.map.sections == map.sections && learned.map.drops == map.drops)
        #expect(learned.map.playing == map.playing && abs(learned.map.length - map.length) < 0.01)
        #expect(learned.signature == Data(song.name.utf8))
    }

    /// Music Understanding has done this once: every beat 184 ms late, from the first to the last.
    @Test(arguments: TestSong.all)
    func aMapThatIsOffIsNotKept(song: TestSong) async throws {
        var analysis = try song.analysis()
        analysis.beats = analysis.beats.map { $0 + 0.184 }
        analysis.bars = analysis.bars.map { $0 + 0.184 }
        let learned = try await Self.learner(song, analysis).learn(Self.record(song))
        #expect(learned == nil)
    }

    /// One Reading can be wrong as well. Two are too many.
    @Test(arguments: [([0], true), ([2], true), ([0, 1], false), ([0, 2], false)] as [(Set<Int>, Bool)])
    func aRightMapGetsOverOneWrongReading(wrong: Set<Int>, isKept: Bool) async throws {
        let song = TestSong(name: "house")
        let learned = try await Self.learner(song, wrong: wrong).learn(Self.record(song))
        #expect((learned != nil) == isKept)
    }

    /// It hears beats in silence too.
    @Test func thereIsNothingToLearnFromSilence() async throws {
        let song = TestSong(name: "waltz")
        let (sound, rate) = try song.sound()
        let silence = try Self.record([Float](repeating: 0, count: sound.count), rate: rate)
        #expect(try await Self.learner(song).learn(silence) == nil)
    }

    @Test func noAnalysisIsNoSong() async throws {
        let song = TestSong(name: "waltz")
        let recording = try Self.record(song)
        var learner = try Self.learner(song)
        learner.analyze = { _ in throw CocoaError(.featureUnsupported) }
        #expect(await learner.learn(recording) == nil)
        #expect(try await Self.learner(song, SongAnalysis()).learn(recording) == nil)
    }

    /// Whoever forgets everything erases the recording at any moment and doesn't wait.
    @Test func nothingComesOfARecordingThatIsErasedHalfwayThrough() async throws {
        let song = TestSong(name: "waltz")
        let analysis = try song.analysis()
        for isErased in [false, true] {
            let recording = try Self.record(song)
            var learner = try Self.learner(song)
            learner.analyze = {
                if isErased { $0.erase() }
                return analysis
            }
            #expect((await learner.learn(recording) == nil) == isErased)
            #expect((recording.length == 0) == isErased)
        }
    }

    // MARK: - With the real ones

    /// Music Understanding stops in the middle of ten minutes, and not when it is done with them. How long they would take
    /// depends on the Mac and on what else it does. So there is another one that nobody cancels, and that began first.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func theRealAnalysisStopsWhenItIsCancelled() async throws {
        let (part, rate) = try TestSong(name: "house").sound()
        let long = try Self.record(Array(repeatElement(part, count: 7).joined()), rate: rate)
        let isDone = Mutex(false)
        let other = Task {
            defer { isDone.withLock { $0 = true } }
            _ = try await MusicUnderstandingAnalyst().analyze(long.play())
        }
        try await Task.sleep(for: .milliseconds(300))
        let task = Task { try await MusicUnderstandingAnalyst().analyze(long.play()) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(!isDone.withLock { $0 })
        other.cancel()
        _ = await other.result
    }

    /// ShazamKit raises an exception that nobody can catch when a catalog has nothing in it, and before the first song
    /// that is so.
    @Test func anEmptyCatalogFindsNothing() async throws {
        let window = SoundWindow(samples: [Int16](repeating: 0, count: 96_000), start: 0)
        #expect(try await ShazamFinder().catalog().look(for: window).isEmpty)
    }
}

#endif
