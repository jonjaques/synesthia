import AVFAudio
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import Synesthia

/// A file that is opened gets its Song Map and says where in it the music is, over loops, jumps and pauses.
///
/// The engine draws into memory here, as fast as it can, so none of this needs speakers or makes a sound. The time is
/// made up as well, and goes on with every frame that is drawn.
struct FileSourceTests {
    /// Goes on by a frame, 60 times a second, however long that takes.
    private nonisolated final class FrameTime: Sendable {
        static let start = 1_000.0
        private let frames = Atomic(0)
        var frame: Int { frames.load(ordering: .relaxed) }
        var now: Double { Self.start + Double(frame) / 60 }
        func goOn() { frames.add(1, ordering: .relaxed) }
    }

    private final class Deck {
        let source: FileSource
        let listener: SongListener
        let clock: SongClock
        /// The host time at which the engine began.
        let base = FrameTime.start
        private let engine = AVAudioEngine()
        private let picture: AVAudioPCMBuffer
        private let time = FrameTime()
        /// How many frames there have been.
        var frame: Int { time.frame }
        var now: Double { time.now }
        /// The last sample that was drawn.
        private(set) var sample: Float = 0

        init(_ analyst: any SongAnalyst, readings: [StoredReading] = []) throws {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
            picture = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
            listener = SongListener(
                reader: Memory { readings.reading(of: $0, from: FrameTime.start) ?? Reading() })
            clock = SongClock(source: .audioFile, listener: listener, dimsFlashing: { false })
            var intake = clock.intake(for: .audioFile, analyzer: AudioAnalyzer())
            intake.hostTime = { FrameTime.start + Double($0.sampleTime) / $0.sampleRate }
            intake.now = { [time] in time.now }
            source = FileSource(intake: intake, engine: engine, mapper: SongMapper(analyst: analyst))
        }

        /// Goes on by one frame. The tap hands over a tenth of a second at a time on a queue of its own, and when one is
        /// due the next frame waits for it, however busy the Mac is with all the other tests, and for the Reading that
        /// may come of it. As long as the source is still finding out where it is, which takes it a few frames, they come
        /// more slowly.
        func draw() async throws -> SongMoment {
            #expect(try engine.renderOffline(800, to: picture) == .success)
            sample = try #require(picture.floatChannelData)[0][799]
            time.goOn()
            if source.isPlaying {
                if !source.isPlaced { try await Task.sleep(for: .milliseconds(5)) }
                if frame % 6 == 0 {
                    let begun = CACurrentMediaTime()
                    func wait(while isWaiting: () -> Bool) async throws {
                        while isWaiting(), CACurrentMediaTime() - begun < 30 {
                            try await Task.sleep(for: .microseconds(50))
                        }
                        try #require(!isWaiting())
                    }
                    try await wait { listener.levels.end < now - 0.01 }
                    // The listener knows how loud it was a moment before it knows the rest. This waits for its lock.
                    _ = listener.held
                    try await wait { listener.state.isAsking }
                }
            }
            return clock.advance(to: now, hearing: AudioSnapshot())
        }

        func draw(seconds: Double) async throws {
            for _ in 0..<Int(seconds * 60) { _ = try await draw() }
        }

        /// Draws until something is so.
        func draw(until isDone: () -> Bool) async throws {
            for _ in 0..<3_000 where !isDone() {
                _ = try await draw()
                await Task.yield()
            }
            #expect(isDone())
        }
    }

    private nonisolated struct Memory: SoundReader {
        let reading: @Sendable (SoundWindow) -> Reading
        func read(_ window: SoundWindow) async throws -> Reading { reading(window) }
    }

    /// Says what it was told to say about every file.
    private nonisolated struct Knowledge: SongAnalyst {
        var analysis: SongAnalysis?
        func analyze(_ file: URL) async throws -> SongAnalysis {
            guard let analysis else { throw CancellationError() }
            return analysis
        }
    }

    private func settle(until isDone: () -> Bool) async throws {
        for _ in 0..<12_000 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(isDone())
    }

    // MARK: - Where it is

    /// A file whose samples say where they are: they rise from 0 to a half. It is so many seconds long.
    private func ramp(
        _ length: Double, rate: Double, layout: AudioChannelLayoutTag = kAudioChannelLayoutTag_Mono
    ) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).caf")
        let channels = try #require(AVAudioChannelLayout(layoutTag: layout))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: channels)
        let count = Int(length * rate)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(count, 1))))
        buffer.frameLength = AVAudioFrameCount(count)
        // Only the first two of them, because the others are mixed into those.
        for channel in 0..<min(2, Int(format.channelCount)) {
            let samples = try #require(buffer.floatChannelData)[channel]
            for index in 0..<count { samples[index] = 0.5 * Float(index) / Float(count) }
        }
        let target = try AVAudioFile(forWriting: file, settings: format.settings)
        if count > 0 { try target.write(from: buffer) }
        return file
    }

    /// Looks at so many frames of a ramp of ten seconds, and holds what the source says against what can be heard.
    private func watch(_ deck: Deck, for seconds: Double) async throws {
        try await deck.draw(until: { deck.listener.state(at: deck.now).known != nil })
        for _ in 0..<Int(seconds * 60) {
            _ = try await deck.draw()
            let heard = Double(deck.sample) / 0.5 * 10
            let known = try #require(deck.listener.state(at: deck.now).known)
            let said = known.position(at: deck.now)
            // The two sides of the end are mixed up in the converter for a moment.
            guard heard > 0.05, heard < 9.95 else { continue }
            #expect(abs(said - heard) < 0.002, "\(said) and not \(heard)")
        }
    }

    /// What it says is held against what can be heard, frame by frame, to two milliseconds.
    @Test(arguments: [44_100, 48_000, 96_000.0])
    func itSaysWhereItIs(rate: Double) async throws {
        let file = try ramp(10, rate: rate)
        defer { try? FileManager.default.removeItem(at: file) }
        let beats = Array(stride(from: 0.0, to: 10, by: 0.5))
        let deck = try Deck(Knowledge(analysis: .init(beats: beats)))
        try deck.source.load(url: file)
        try await settle { deck.source.map != nil }
        try deck.source.play()
        // Two rounds and a bit.
        try await watch(deck, for: 23)
        try deck.source.jump(to: 7)
        try await watch(deck, for: 5)
        deck.source.pause()
        try await deck.draw(seconds: 1)
        #expect(deck.listener.state(at: deck.now).known == nil)
        try deck.source.play()
        try await watch(deck, for: 2)
        try deck.source.restart()
        try await watch(deck, for: 2)
        #expect(try #require(deck.listener.state(at: deck.now).known).position(at: deck.now) < 4)
        await deck.source.stop()
    }

    /// One file after another, at other rates and with more channels. A player that is connected again at another rate
    /// loses count of its own time, and the longer it has played, the more.
    @Test func itSaysWhereItIsInTheNextFileToo() async throws {
        let beats = Array(stride(from: 0.0, to: 10, by: 0.5))
        let deck = try Deck(Knowledge(analysis: .init(beats: beats)))
        // Mono comes first, because after another file the mixer makes it 3 dB quieter.
        for (rate, layout) in [
            (48_000.0, kAudioChannelLayoutTag_Mono), (44_100, kAudioChannelLayoutTag_Stereo),
            (96_000, kAudioChannelLayoutTag_Stereo), (44_100, kAudioChannelLayoutTag_MPEG_5_1_A),
            (48_000, kAudioChannelLayoutTag_Stereo),
        ] {
            let file = try ramp(10, rate: rate, layout: layout)
            defer { try? FileManager.default.removeItem(at: file) }
            try deck.source.load(url: file)
            try await settle { deck.source.map != nil }
            try deck.source.play()
            try await watch(deck, for: 6)
        }
        await deck.source.stop()
    }

    /// A recording that was broken off can be a header and nothing else. Nobody can play that, and what was playing goes
    /// on.
    @Test func anEmptyFileIsRefused() async throws {
        let (empty, file) = try (ramp(0, rate: 48_000), ramp(10, rate: 48_000))
        defer { for file in [empty, file] { try? FileManager.default.removeItem(at: file) } }
        let deck = try Deck(Knowledge())
        #expect(throws: AudioSourceError.self) { try deck.source.play(url: empty) }
        #expect(deck.source.currentURL == nil && !deck.source.isPlaying)
        try deck.source.play(url: file)
        try await deck.draw(seconds: 1)
        #expect(throws: AudioSourceError.self) { try deck.source.load(url: empty) }
        #expect(throws: (any Error).self) { try deck.source.load(url: file.appending(path: "gone")) }
        #expect(deck.source.currentURL == file && deck.source.isPlaying)
        try await deck.draw(seconds: 1)
        #expect(abs(Double(deck.sample) * 20 - 2) < 0.05)
        await deck.source.stop()
    }

    /// A file with ten seconds more than 2^32 frames, which is a little over a day. Its first two seconds are at a
    /// quarter, its last two at a half, and what is in between takes no room on the disk.
    private func day() throws -> URL {
        func bytes(_ value: some FixedWidthInteger) -> Data {
            withUnsafeBytes(of: value.bigEndian) { Data($0) }
        }
        let frames = Int64(1) << 32 + 480_000
        // One channel of 8 bits, 48,000 times a second. AVAudioFile would have to write all of it.
        var head = Data("caff".utf8) + bytes(UInt16(1)) + bytes(UInt16(0))
        head += Data("desc".utf8) + bytes(Int64(32)) + bytes(48_000.0.bitPattern) + Data("lpcm".utf8)
        for value: UInt32 in [0, 1, 1, 1, 8] { head += bytes(value) }
        head += Data("data".utf8) + bytes(frames + 4) + bytes(UInt32(0))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).caf")
        try (head + Data(repeating: 32, count: 96_000)).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(head.count) + UInt64(frames - 96_000))
        try handle.write(contentsOf: Data(repeating: 64, count: 96_000))
        return file
    }

    /// No segment can have as many frames. It plays from the start, from a place with more than that to go, and over its
    /// end.
    @Test func aDayOfSoundPlays() async throws {
        let file = try day()
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try deck.source.play(url: file)
        try await deck.draw(seconds: 1)
        #expect(abs(deck.sample - 0.25) < 0.001)
        try deck.source.jump(to: 1.5)
        try await deck.draw(seconds: 0.3)
        #expect(abs(deck.sample - 0.25) < 0.001)
        try await deck.draw(seconds: 0.5)
        #expect(deck.sample == 0 && deck.source.isPlaying)
        try deck.source.jump(to: (Double(1 << 32) + 480_000) / 48_000 - 1)
        try await deck.draw(seconds: 0.5)
        #expect(abs(deck.sample - 0.5) < 0.001)
        try await deck.draw(seconds: 1)
        #expect(abs(deck.sample - 0.25) < 0.001)
        await deck.source.stop()
    }

    /// Somebody seeks while it is paused, and beyond the end.
    @Test func aPausedFileWaitsAtTheNewPlace() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        #expect(throws: AudioSourceError.self) { try deck.source.jump(to: 1) }
        try deck.source.load(url: file)
        try deck.source.jump(to: 6)
        #expect(!deck.source.isPlaying)
        try deck.source.play()
        try await deck.draw(seconds: 0.5)
        #expect(abs(Double(deck.sample) * 20 - 6.5) < 0.05)
        try deck.source.jump(to: 100)
        #expect(deck.source.isPlaying)
        try await deck.draw(seconds: 0.5)
        #expect(abs(Double(deck.sample) * 20 - 0.4) < 0.05)
        await deck.source.stop()
    }

    // MARK: - A song that is opened

    /// `toDrop` gets to 0 within 35 ms of every Drop: in the first round, in the second and after a jump. The Drops are
    /// those that songs.py wrote down.
    @Test(arguments: TestSong.all)
    func everyDropIsSeenComing(song: TestSong) async throws {
        let truth = try song.truth()
        let deck = try Deck(Knowledge(analysis: song.analysis()))
        try deck.source.play(url: song.file())
        try await settle { deck.source.map != nil }
        let map = try #require(deck.source.map)

        /// When `toDrop` gets to 0 in the next seconds, in host time, and how often the Section changes.
        var last = SongMoment()
        func watch(_ seconds: Double) async throws -> (drops: [Double], sections: Int) {
            let (section, before) = (last.section, deck.frame)
            var drops: [Double] = []
            for _ in before..<before + Int(seconds * 60) {
                let moment = try await deck.draw()
                if moment.toDrop > last.toDrop, last.toDrop < 1 {
                    drops.append(deck.now)
                    #expect(last.toDrop < 0.05 && last.build > 0.97 && moment.sinceDrop < 0.05)
                }
                last = moment
            }
            return (drops, last.section - section)
        }
        func compare(_ actual: [Double], _ expected: [Double]) {
            #expect(actual.count == expected.count)
            for (actual, expected) in zip(actual, expected) {
                #expect(
                    abs(actual - expected) < 0.035, "\(actual - deck.base) and not \(expected - deck.base)")
            }
        }

        let rounds = try await watch(1.9 * map.length)
        compare(
            rounds.drops,
            (truth.drops + truth.drops.map { $0 + map.length }).map { deck.base + $0 }
                .filter { $0 < deck.now })
        #expect(rounds.drops.count >= truth.drops.count + 1)
        // From the last one of a round into the first one of the next is a Section too.
        let later = map.sections.count { map.length + $0 < 1.9 * map.length }
        #expect(rounds.sections == map.sections.count - 1 + later)

        for drop in truth.drops {
            let (jump, place) = (deck.now, drop - 7.3)
            try deck.source.jump(to: place)
            compare(try await watch(9).drops, [jump + 7.3])
        }
        await deck.source.stop()
    }

    /// Then there is no map, and the Beat Clock knows the beat after a few seconds.
    @Test func aFileThatIsRefusedRunsOnTheClock() async throws {
        let song = TestSong(name: "house")
        let deck = try Deck(Knowledge(), readings: song.readings())
        try deck.source.play(url: song.file())
        try await deck.draw(seconds: 14)
        #expect(deck.source.map == nil && deck.listener.state.known == nil)
        let moment = deck.clock.moment
        #expect(moment.hasGrid && moment.confidence == 1 && abs(moment.bpm - 128) < 0.1)
        #expect(moment.toDrop == SongMoment.farAway && moment.energy > 0.5)
        await deck.source.stop()
    }

    /// The map can come while the song plays, and the clock has been listening until then.
    @Test func theMapComesWhileItPlays() async throws {
        let song = TestSong(name: "house")
        let analyst = Slow(analysis: try song.analysis())
        let deck = try Deck(analyst, readings: song.readings())
        try deck.source.play(url: song.file())
        try await deck.draw(seconds: 12)
        let before = deck.clock.moment
        #expect(before.hasGrid && before.toDrop == SongMoment.farAway && before.section == 0)
        analyst.answer("house.m4a")
        try await settle { deck.source.map != nil }
        // It needs the next piece of sound to know where it is.
        try await deck.draw(seconds: 0.2)
        let after = deck.clock.moment
        // The count goes on as if nothing had happened, and the picture stays in its Section.
        #expect(after.toDrop < 60 && after.section == 0)
        #expect(abs(after.beats - before.beats - 0.2 * 128 / 60) < 0.02)
        await deck.source.stop()
    }

    // MARK: - The Demo Track

    /// Somebody has clicked "Continue" on the very first launch. The Demo Track brings its map along, so with the first
    /// sound that is heard its first Drop is seen coming, half a minute ahead, and nobody has analyzed anything.
    @Test func theFirstDropOfTheDemoTrackIsKnownAtOnce() async throws {
        let truth = try DemoSong.shared.get().truth
        let deck = try Deck(NobodyAsks())
        try deck.source.play(url: #require(DemoTrack.url))
        // Already, and not from the background a moment later, which nothing below would notice.
        #expect(deck.source.map != nil)
        // The first sound comes with the sixth frame, after a tenth of a second. By then the source knows where it is.
        for _ in 1..<6 {
            #expect(try await deck.draw().toDrop == SongMoment.farAway)
            for _ in 0..<40 where !deck.source.isPlaced { try await Task.sleep(for: .milliseconds(5)) }
        }
        let first = try await deck.draw()
        #expect(deck.frame == 6)
        let beats = (truth.drops[0] - 0.1) / truth.beats[1]
        #expect(abs(first.toDrop - beats) < 0.01, "\(first.toDrop) and not \(beats)")
        #expect(first.hasGrid && first.confidence == 1 && abs(first.bpm - 126) < 0.01)
        await deck.source.stop()
    }

    /// All of one round and the next one up to its Drop. No beat is missing at the loop point and none comes twice, the
    /// bars go on as if there were nothing, and `toDrop` counts down across it. The Readings are right about everything.
    @Test func theDemoTrackGoesRoundWithoutAStumble() async throws {
        let truth = try DemoSong.shared.get().truth
        func twice(_ times: [Double]) -> [Double] { times + times.map { $0 + truth.length } }
        let (beats, bars, drops) = (twice(truth.beats), twice(truth.bars), twice(truth.drops))
        let readings = (4..<160).map { second in
            let (start, end) = (Double(max(second - 16, 0)), Double(second))
            func heard(_ times: [Double]) -> [Double] { times.filter { $0 >= start && $0 < end } }
            return StoredReading(
                start: start, end: end, beats: heard(beats), bars: heard(bars), vocal: 0, drum: 1, bass: 1,
                other: 1)
        }
        let deck = try Deck(NobodyAsks(), readings: readings)
        try deck.source.play(url: #require(DemoTrack.url))
        // The count has to find its way to the first beats.
        try await deck.draw(seconds: 2)
        let (first, end) = (deck.clock.moment, truth.length + truth.drops[0] + 2)
        var (last, seen, seenBars, off) = (first, [Double](), [Double](), 0.0)
        while deck.now - deck.base < end {
            let moment = try await deck.draw()
            let time = deck.now - deck.base
            if moment.beats.rounded(.down) > last.beats.rounded(.down) {
                #expect(moment.beats - last.beats < 0.1)
                seen.append(time)
                if moment.beatInBar == 0 { seenBars.append(time) }
            }
            let next = try #require(drops.first { $0 > time })
            off = max(off, abs(moment.toDrop - (next - time) / truth.beats[1]))
            last = moment
        }
        #expect(off < 0.01, "toDrop was off by \(off) beats")
        for (seen, written) in [(seen, beats), (seenBars, bars)] {
            let written = written.filter { $0 > 2 && $0 <= end }
            #expect(seen.count == written.count)
            // In the first frame after it.
            for (seen, written) in zip(seen, written) {
                #expect(seen - written > -0.001 && seen - written < 1 / 60.0 + 0.001, "\(written)")
            }
        }
        #expect(last.pulses - first.pulses == seen.count)
        #expect(
            last.section - first.section == twice(truth.sections.map(\.start)).count { $0 > 2 && $0 <= end })
        #expect(last.confidence == 1)
        await deck.source.stop()
    }

    // MARK: - One file after another

    /// Thinks about every file until it is told to answer.
    private nonisolated final class Slow: SongAnalyst {
        private struct State {
            var asked: [String] = []
            var cancelled: [String] = []
            var answered: Set<String> = []
        }
        private let state = Mutex(State())
        let analysis: SongAnalysis

        init(analysis: SongAnalysis) { self.analysis = analysis }

        var asked: [String] { state.withLock { $0.asked } }
        var cancelled: [String] { state.withLock { $0.cancelled } }
        func answer(_ name: String) { _ = state.withLock { $0.answered.insert(name) } }

        func analyze(_ file: URL) async throws -> SongAnalysis {
            let name = file.lastPathComponent
            state.withLock { $0.asked.append(name) }
            while !state.withLock({ $0.answered.contains(name) }) {
                do {
                    try await Task.sleep(for: .milliseconds(2))
                } catch {
                    state.withLock { $0.cancelled.append(name) }
                    throw error
                }
            }
            return analysis
        }
    }

    /// Whoever opens another file doesn't need the first one's map any more, and never gets to see it.
    @Test func anotherFileCancelsTheFirst() async throws {
        let (house, waltz) = (TestSong(name: "house"), TestSong(name: "waltz"))
        let analyst = Slow(analysis: try waltz.analysis())
        let deck = try Deck(analyst)
        try deck.source.play(url: house.file())
        try await settle { analyst.asked == ["house.m4a"] }
        try deck.source.load(url: waltz.file())
        try await settle { analyst.cancelled == ["house.m4a"] && analyst.asked.count == 2 }
        #expect(deck.source.map == nil)
        analyst.answer("house.m4a")
        analyst.answer("waltz.m4a")
        try await settle { deck.source.map != nil }
        // How loud it is can differ by the last bit, because the decoder does.
        #expect(try deck.source.map?.beats == waltz.map().beats)
        // Another one is loaded, and its map isn't this one's.
        try deck.source.load(url: house.file())
        #expect(deck.source.map == nil)
        await deck.source.stop()
    }

    /// The listener is everybody's. A file that isn't playing has no say in what others play.
    @Test func aFileThatDoesNotPlayKeepsItsMapToItself() async throws {
        let song = TestSong(name: "house")
        let deck = try Deck(Knowledge(analysis: song.analysis()))
        try deck.source.load(url: song.file())
        try await settle { deck.source.map != nil }
        let block = [Float](repeating: 0.1, count: 4_800)
        deck.listener.hear(block, count: 4_800, sampleRate: 48_000, at: deck.now, position: 1)
        #expect(deck.listener.state.known == nil)
    }
}

/// Stands in for Music Understanding where nobody may ask it.
nonisolated struct NobodyAsks: SongAnalyst {
    func analyze(_ file: URL) async throws -> SongAnalysis {
        Issue.record("Music Understanding was asked about \(file.lastPathComponent)")
        throw CancellationError()
    }
}
