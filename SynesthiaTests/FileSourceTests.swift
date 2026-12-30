import AVFAudio
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import Synesthia

/// A file that is opened gets its Song Map and says where in it the music is, over loops, jumps and pauses.
///
/// The speakers are made up, and so is the time. It goes on with every frame that is drawn, as fast as they can be.
struct FileSourceTests {
    /// Tests of the timeline have one as well.
    final class Deck {
        let source: FileSource
        let listener: SongListener
        let clock: SongClock
        let speakers: MadeUpSpeakers
        let analyzer = AudioAnalyzer()
        /// The host time at which the first frame begins.
        let base = MadeUpSpeakers.start
        /// How many frames there have been.
        var frame: Int { speakers.played }
        var now: Double { speakers.now }
        /// The last sample that was played, and 0 if there was none.
        private(set) var sample: Float = 0
        /// How often the source has said that it stopped by itself.
        private(set) var deaths = 0

        init(
            _ analyst: any SongAnalyst, readings: [StoredReading] = [],
            speakers: MadeUpSpeakers = MadeUpSpeakers()
        ) throws {
            self.speakers = speakers
            listener = SongListener(
                reader: Memory { readings.reading(of: $0, from: MadeUpSpeakers.start) ?? Reading() })
            clock = SongClock(source: .audioFile, listener: listener, dimsFlashing: { false })
            source = FileSource(
                intake: speakers.intake(clock.intake(for: .audioFile, analyzer: analyzer)),
                mapper: SongMapper(analyst: analyst), limit: .seconds(3_600),
                makeEngine: speakers.makeEngine)
            source.onStopped = { [weak self] in self?.deaths += 1 }
        }

        /// Goes on by one frame. Its sound is on its way to the listener on a queue of its own, and the next frame waits
        /// for it, however busy the Mac is with all the other tests, and for the Reading that may come of it. As long as
        /// the source is still finding out where it is, which takes it a few frames, they come more slowly.
        func draw() async throws -> SongMoment {
            let played = speakers.play()
            sample = played ?? 0
            if source.isPlaying, !source.isPlaced { try await Task.sleep(for: .milliseconds(5)) }
            if played != nil {
                let begun = CACurrentMediaTime()
                func wait(while isWaiting: () -> Bool) async throws {
                    while isWaiting(), CACurrentMediaTime() - begun < 30 { await Task.yield() }
                    try #require(!isWaiting())
                }
                try await wait { listener.levels.end < now - 0.015 }
                // The listener knows how loud it was a moment before it knows the rest. This waits for its lock.
                _ = listener.held
                try await wait { listener.state.isAsking }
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
    nonisolated struct Knowledge: SongAnalyst {
        var analysis: SongAnalysis?
        func analyze(_ file: URL) async throws -> SongAnalysis {
            guard let analysis else { throw CancellationError() }
            return analysis
        }
    }

    // MARK: - Where it is

    /// The mixer makes one channel 3 dB quieter, because it gives it to both sides.
    private static let mono = Float(0.5).squareRoot()

    /// A file whose samples say where they are: they rise from 0 to a half. It is so many seconds long. On the right
    /// they are so many times as large.
    private func ramp(
        _ length: Double, rate: Double, layout: AudioChannelLayoutTag = kAudioChannelLayoutTag_Stereo,
        right: Float = 1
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
            let loudness = channel == 1 ? right : 1
            for index in 0..<count { samples[index] = loudness * 0.5 * Float(index) / Float(count) }
        }
        let target = try AVAudioFile(forWriting: file, settings: format.settings)
        if count > 0 { try target.write(from: buffer) }
        return file
    }

    /// Looks at so many frames of a ramp of ten seconds, and holds what the source says against what can be heard.
    private func watch(_ deck: Deck, for seconds: Double, loudness: Float = 1) async throws {
        try await deck.draw(until: { deck.listener.state(at: deck.now).known != nil })
        for _ in 0..<Int(seconds * 60) {
            _ = try await deck.draw()
            let heard = Double(deck.sample / loudness) / 0.5 * 10
            let known = try #require(deck.listener.state(at: deck.now).known)
            let said = known.position(at: deck.now)
            let shown = deck.source.position(at: deck.now)
            // The two sides of the end are mixed up in the converter for a moment.
            guard heard > 0.05, heard < 9.95 else { continue }
            #expect(abs(said - heard) < 0.002, "\(said) and not \(heard)")
            // The timeline needn't be as exact.
            #expect(abs(shown - heard) < 0.03, "\(shown) and not \(heard)")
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
        await eventually { deck.source.map != nil }
        try await deck.source.play()
        // Two rounds and a bit.
        try await watch(deck, for: 23)
        try await deck.source.jump(to: 7)
        try await watch(deck, for: 5)
        await deck.source.pause()
        try await deck.draw(seconds: 1)
        #expect(deck.listener.state(at: deck.now).known == nil)
        try await deck.source.play()
        try await watch(deck, for: 2)
        try await deck.source.restart()
        try await watch(deck, for: 2)
        #expect(try #require(deck.listener.state(at: deck.now).known).position(at: deck.now) < 4)
        await deck.source.stop()
    }

    /// One file after another, at other rates and with more channels. A player that is connected again at another rate
    /// loses count of its own time, and the longer it has played, the more.
    @Test func itSaysWhereItIsInTheNextFileToo() async throws {
        let beats = Array(stride(from: 0.0, to: 10, by: 0.5))
        let deck = try Deck(Knowledge(analysis: .init(beats: beats)))
        for (rate, layout) in [
            (48_000.0, kAudioChannelLayoutTag_Mono), (44_100, kAudioChannelLayoutTag_Stereo),
            (96_000, kAudioChannelLayoutTag_Stereo), (44_100, kAudioChannelLayoutTag_MPEG_5_1_A),
            (48_000, kAudioChannelLayoutTag_Stereo),
        ] {
            let file = try ramp(10, rate: rate, layout: layout)
            defer { try? FileManager.default.removeItem(at: file) }
            try deck.source.load(url: file)
            await eventually { deck.source.map != nil }
            try await deck.source.play()
            try await watch(
                deck, for: 6, loudness: layout == kAudioChannelLayoutTag_Mono ? Self.mono : 1)
        }
        await deck.source.stop()
    }

    /// The Mac can have one speaker, or one in every corner of the room.
    @Test(arguments: [
        kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Quadraphonic, kAudioChannelLayoutTag_MPEG_5_1_A,
        kAudioChannelLayoutTag_MPEG_7_1_A,
    ])
    func itPlaysThroughAnyNumberOfSpeakers(layout: AudioChannelLayoutTag) async throws {
        let file = try ramp(10, rate: 44_100)
        defer { try? FileManager.default.removeItem(at: file) }
        let beats = Array(stride(from: 0.0, to: 10, by: 0.5))
        let deck = try Deck(
            Knowledge(analysis: .init(beats: beats)), speakers: MadeUpSpeakers(layout: layout))
        try await deck.source.play(url: file)
        await eventually { deck.source.map != nil }
        try await watch(deck, for: 2)
        await deck.source.stop()
    }

    /// Left and right are heard as they are in the file, and a file with one channel is heard on both sides. Also where
    /// there are more speakers than two.
    @Test(
        arguments: [
            (kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_Stereo, -0.5),
            (kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_MPEG_5_1_A, -0.5),
            (kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, 1),
        ] as [(AudioChannelLayoutTag, AudioChannelLayoutTag, Float)])
    func leftAndRightAreHeardAsTheyAre(
        layout: AudioChannelLayoutTag, speakers: AudioChannelLayoutTag, right: Float
    ) async throws {
        let file = try ramp(10, rate: 48_000, layout: layout, right: right)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge(), speakers: MadeUpSpeakers(layout: speakers))
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 3)
        let snapshot = deck.analyzer.latest(at: deck.now)
        let newest = try #require(snapshot.stereo.last)
        #expect(newest.x > 0.09 && abs(newest.x - deck.sample) < 0.002, "\(newest) and not \(deck.sample)")
        for sample in snapshot.stereo.suffix(3_000) { #expect(abs(sample.y - right * sample.x) < 1e-4) }
        await deck.source.stop()
    }

    /// A recording that was broken off can be a header and nothing else. Nobody can play that, and what was playing goes
    /// on.
    @Test func anEmptyFileIsRefused() async throws {
        let (empty, file) = try (ramp(0, rate: 48_000), ramp(10, rate: 48_000))
        defer { for file in [empty, file] { try? FileManager.default.removeItem(at: file) } }
        let deck = try Deck(Knowledge())
        await #expect(throws: AudioSourceError.self) { try await deck.source.play(url: empty) }
        #expect(deck.source.currentURL == nil && !deck.source.isPlaying)
        try await deck.source.play(url: file)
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
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 1)
        #expect(abs(deck.sample - 0.25 * Self.mono) < 0.001)
        try await deck.source.jump(to: 1.5)
        try await deck.draw(seconds: 0.3)
        #expect(abs(deck.sample - 0.25 * Self.mono) < 0.001)
        try await deck.draw(seconds: 0.5)
        #expect(deck.sample == 0 && deck.source.isPlaying)
        try await deck.source.jump(to: (Double(1 << 32) + 480_000) / 48_000 - 1)
        try await deck.draw(seconds: 0.5)
        #expect(abs(deck.sample - 0.5 * Self.mono) < 0.001)
        try await deck.draw(seconds: 1)
        #expect(abs(deck.sample - 0.25 * Self.mono) < 0.001)
        await deck.source.stop()
    }

    /// Somebody seeks while it is paused, and beyond the end.
    @Test func aPausedFileWaitsAtTheNewPlace() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        await #expect(throws: AudioSourceError.self) { try await deck.source.jump(to: 1) }
        try deck.source.load(url: file)
        try await deck.source.jump(to: 6)
        #expect(!deck.source.isPlaying)
        // However late it gets.
        #expect(deck.source.position(at: deck.now + 60) == 6)
        try await deck.source.play()
        try await deck.draw(seconds: 0.5)
        #expect(abs(Double(deck.sample) * 20 - 6.5) < 0.05)
        await deck.source.pause()
        try await deck.draw(seconds: 1)
        #expect(abs(deck.source.position(at: deck.now) - 6.5) < 0.05)
        try await deck.source.play()
        try await deck.source.jump(to: 100)
        #expect(deck.source.isPlaying)
        try await deck.draw(seconds: 0.5)
        #expect(abs(Double(deck.sample) * 20 - 0.4) < 0.05)
        await deck.source.stop()
    }

    // MARK: - Another output

    /// Where in a ramp of ten seconds the sound is that somebody hears.
    private func place(_ deck: Deck) -> Double { Double(deck.sample) / 0.5 * 10 }

    /// Draws until a new engine plays, and says for how many seconds there was nothing to hear.
    private func waitForSound(_ deck: Deck) async throws -> Double {
        let before = deck.now
        for _ in 0..<20_000 {
            _ = try await deck.draw()
            if deck.sample != 0 { break }
            // The deck looks once in a second of real time.
            try await Task.sleep(for: .milliseconds(1))
        }
        return deck.now - before
    }

    /// Somebody puts on headphones, in the first round or in the second. The engine stops and says so, and another one goes
    /// on where it was, also if they run at another rate. The app has played all along.
    @Test(arguments: [(48_000, 3), (44_100, 3), (48_000, 13), (44_100, 23.0)])
    func itGoesOnWithAnotherOutput(rate: Double, after seconds: Double) async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let beats = Array(stride(from: 0.0, to: 10, by: 0.5))
        let deck = try Deck(Knowledge(analysis: .init(beats: beats)))
        try await deck.source.play(url: file)
        await eventually { deck.source.map != nil }
        try await deck.draw(seconds: seconds)
        let before = place(deck)
        #expect(abs(before - 3) < 0.05)
        deck.speakers.change(rate: rate)
        _ = try await waitForSound(deck)
        #expect(deck.speakers.made == 2 && deck.source.isPlaying && deck.deaths == 0)
        #expect(abs(place(deck) - before) < 0.05, "\(place(deck)) and not \(before)")
        // It knows where it is in the song again, and the timeline shows it.
        try await watch(deck, for: 2)
        await deck.source.stop()
    }

    /// Now and then an engine doesn't notice, and goes on without a sound. Then the deck does.
    @Test func itNoticesAnEngineThatHasGoneDeaf() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 2)
        let before = place(deck)
        deck.speakers.goDeaf()
        #expect(try await waitForSound(deck) > 1)
        #expect(deck.speakers.made == 2 && deck.source.isPlaying && deck.deaths == 0)
        #expect(abs(place(deck) - before) < 0.05)
        await deck.source.stop()
    }

    /// A paused file gets a new engine when it goes on, for whatever the Mac plays to by then. The second time it has gone
    /// round before that.
    @Test(arguments: [2, 12.0])
    func aPausedFileGoesOnThroughTheNewOutput(after seconds: Double) async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try await deck.source.play(url: file)
        try await deck.draw(seconds: seconds)
        let before = place(deck)
        await deck.source.pause()
        deck.source.outputChanged()
        try await deck.draw(seconds: 1)
        #expect(deck.speakers.made == 1 && deck.sample == 0)
        #expect(abs(deck.source.position(at: deck.now) - before) < 0.05)
        try await deck.source.play()
        try await deck.draw(seconds: 0.5)
        #expect(deck.speakers.made == 2 && abs(place(deck) - before - 0.5) < 0.05)
        #expect(abs(deck.source.position(at: deck.now) - place(deck)) < 0.05)
        await deck.source.stop()
    }

    /// An engine that lives isn't replaced, whatever somebody says about the output.
    @Test func anEngineThatLivesIsLeftAlone() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 1)
        deck.source.outputChanged()
        // Until it has been looked at, which takes a second.
        let begun = CACurrentMediaTime()
        while CACurrentMediaTime() - begun < 1.5 {
            _ = try await deck.draw()
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(deck.speakers.made == 1 && deck.sample != 0)
        await deck.source.stop()
    }

    /// There is nothing to play to any more, and the source says that it has stopped. When there is something again, it
    /// goes on from there.
    @Test func withoutAnyOutputItSaysThatItStopped() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 2)
        let before = place(deck)
        deck.speakers.vanish()
        await eventually { deck.deaths > 0 }
        #expect(deck.deaths == 1 && !deck.source.isPlaying)
        await #expect(throws: (any Error).self) { try await deck.source.play() }
        #expect(!deck.source.isPlaying)
        deck.speakers.comeBack()
        try await deck.source.play()
        try await deck.draw(seconds: 0.5)
        #expect(deck.source.isPlaying && abs(place(deck) - before - 0.5) < 0.05)
        await deck.source.stop()
        #expect(deck.deaths == 1)
    }

    /// An output that takes everything and plays nothing. It gets five new engines, and then the source says so.
    @Test func itGivesUpOnAnOutputThatNeverMakesASound() async throws {
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        let deck = try Deck(Knowledge())
        try await deck.source.play(url: file)
        try await deck.draw(seconds: 1)
        deck.speakers.goDeaf(forGood: true)
        await eventually {
            // The deck looks 50 times a second, and here every look comes a few seconds later.
            for _ in 0..<60 { _ = deck.speakers.play() }
            return deck.deaths > 0
        }
        #expect(deck.deaths == 1 && deck.speakers.made == 6 && !deck.source.isPlaying)
    }

    /// Counts who opens a file, and lets nobody have it before the gate is open.
    private nonisolated final class SlowDisk: Sendable {
        let gate = DispatchSemaphore(value: 0)
        private let state = Mutex((opened: 0, wasOnMain: false))
        var opened: Int { state.withLock { $0.opened } }
        var wasOnMain: Bool { state.withLock { $0.wasOnMain } }

        func open(_ file: URL) throws -> AVAudioFile {
            state.withLock {
                $0.opened += 1
                if Thread.isMainThread { $0.wasOnMain = true }
            }
            // There nobody would be left to open the gate.
            if !Thread.isMainThread { gate.wait() }
            return try AVAudioFile(forReading: file)
        }
    }

    /// After a launch the first Play opens the file, whose disk may be asleep by then. The app goes on meanwhile, and
    /// whoever presses Pause before it is there hears nothing of it.
    @Test func aSlowDiskHoldsNobodyUp() async throws {
        let (speakers, disk) = (MadeUpSpeakers(), SlowDisk())
        let file = try ramp(10, rate: 48_000)
        defer { try? FileManager.default.removeItem(at: file) }
        func source(_ limit: Duration) -> FileSource {
            FileSource(
                intake: speakers.intake(SoundIntake(analyzer: AudioAnalyzer())),
                mapper: SongMapper(analyst: Knowledge()), limit: limit, makeEngine: speakers.makeEngine,
                open: { try disk.open($0) })
        }
        let patient = source(.seconds(600))
        let playing = Task { try await patient.play(url: file) }
        await eventually { disk.opened == 1 }
        await patient.pause()
        disk.gate.signal()
        try await playing.value
        #expect(!patient.isPlaying && patient.currentURL == nil && speakers.made == 0)
        // Pressed twice, it plays once.
        let presses = (0..<2).map { _ in Task { try await patient.play(url: file) } }
        for _ in presses { disk.gate.signal() }
        for press in presses { try await press.value }
        #expect(patient.isPlaying && patient.currentURL == file && speakers.made == 1)
        #expect(!disk.wasOnMain)
        await patient.stop()

        // A server that is gone. The words for speakers that don't answer would be about something else.
        do {
            try await source(.milliseconds(20)).play(url: file)
            Issue.record("it plays")
        } catch {
            #expect(PlaybackPolicy.words(for: error, about: "Song.caf").hasPrefix("Synesthia can't play"))
        }
        disk.gate.signal()
    }

    /// The app opens a file before it goes over to it, and an earlier change of the Source may just be stopping every Source
    /// there is. The file is there all the same. Another one that somebody opens meanwhile stays.
    @Test func aFetchedFileIsThereWhateverStops() async throws {
        let (speakers, disk) = (MadeUpSpeakers(), SlowDisk())
        let (file, other) = (try ramp(10, rate: 48_000), try ramp(10, rate: 48_000))
        defer { for file in [file, other] { try? FileManager.default.removeItem(at: file) } }
        let source = FileSource(
            intake: speakers.intake(SoundIntake(analyzer: AudioAnalyzer())),
            mapper: SongMapper(analyst: Knowledge()), limit: .seconds(600), makeEngine: speakers.makeEngine,
            open: { try disk.open($0) })
        // Somebody has asked twice.
        let fetches = (0..<2).map { _ in Task { try await source.fetch(file) } }
        await eventually { disk.opened == 2 }
        await source.stop()
        for _ in fetches { disk.gate.signal() }
        for fetch in fetches { #expect(try await fetch.value) }
        #expect(source.currentURL == file && !source.isPlaying && !disk.wasOnMain)
        // It is open already.
        #expect(try await source.fetch(file) && disk.opened == 2)

        let late = Task { try await source.fetch(other) }
        await eventually { disk.opened == 3 }
        try source.load(url: file)
        disk.gate.signal()
        #expect(try await !late.value && source.currentURL == file)
    }

    /// A source whose engines aren't there before the gate is open.
    private func source(
        _ speakers: MadeUpSpeakers, behind gate: DispatchSemaphore, limit: Duration
    ) throws -> FileSource {
        let source = FileSource(
            intake: speakers.intake(SoundIntake(analyzer: AudioAnalyzer())),
            mapper: SongMapper(analyst: Knowledge()), limit: limit
        ) {
            gate.wait()
            return speakers.makeEngine()
        }
        let file = try ramp(10, rate: 48_000)
        try source.load(url: file)
        try FileManager.default.removeItem(at: file)
        return source
    }

    /// Core Audio takes its time. Whoever waits for the speakers waits for them alone, and whoever changes their mind
    /// meanwhile gets what they wanted last.
    @Test func nobodyElseWaitsForTheSpeakers() async throws {
        let (speakers, gate) = (MadeUpSpeakers(), DispatchSemaphore(value: 0))
        let source = try source(speakers, behind: gate, limit: .seconds(600))
        let playing = Task { try await source.play() }
        let stopping = Task { await source.stop() }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!source.isPlaying && speakers.made == 0)
        gate.signal()
        try await playing.value
        await stopping.value
        #expect(speakers.made == 1 && !source.isPlaying && speakers.play() == nil)
    }

    /// Or it never answers. Then the source says so, and when an engine does come in the end, nobody hears it.
    @Test func itGivesUpOnSpeakersThatDoNotAnswer() async throws {
        let (speakers, gate) = (MadeUpSpeakers(), DispatchSemaphore(value: 0))
        let source = try source(speakers, behind: gate, limit: .milliseconds(20))
        await #expect(throws: AudioSourceError.self) { try await source.play() }
        #expect(!source.isPlaying && speakers.made == 0)
        gate.signal()
        await eventually { speakers.made == 1 }
        // Whatever the deck still has to do comes before this.
        await source.stop()
        await eventually { speakers.play() == nil }
        #expect(!source.isPlaying)
    }

    // MARK: - A song that is opened

    /// `toDrop` gets to 0 within 35 ms of every Drop: in the first round, in the second and after a jump. The Drops are
    /// those that songs.py wrote down.
    @Test(arguments: TestSong.all)
    func everyDropIsSeenComing(song: TestSong) async throws {
        let truth = try song.truth()
        let deck = try Deck(Knowledge(analysis: song.analysis()))
        try await deck.source.play(url: song.file())
        await eventually { deck.source.map != nil }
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
            try await deck.source.jump(to: place)
            compare(try await watch(9).drops, [jump + 7.3])
        }
        await deck.source.stop()
    }

    /// Then there is no map, and the Beat Clock knows the beat after a few seconds.
    @Test func aFileThatIsRefusedRunsOnTheClock() async throws {
        let song = TestSong(name: "house")
        let deck = try Deck(Knowledge(), readings: song.readings())
        try await deck.source.play(url: song.file())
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
        try await deck.source.play(url: song.file())
        try await deck.draw(seconds: 12)
        let before = deck.clock.moment
        #expect(before.hasGrid && before.toDrop == SongMoment.farAway && before.section == 0)
        analyst.answer("house.m4a")
        await eventually { deck.source.map != nil }
        // It needs the next piece of sound to know where it is.
        try await deck.draw(seconds: 0.2)
        let after = deck.clock.moment
        // The count goes on as if nothing had happened, and the picture stays in its Section.
        #expect(after.toDrop < 60 && after.section == 0)
        #expect(abs(after.beats - before.beats - 0.2 * 128 / 60) < 0.02)
        await deck.source.stop()
    }

    // MARK: - The Demo Track

    /// Somebody has clicked "Play the Demo Track" on the very first launch. The Demo Track brings its map along, so its first Drop is
    /// seen coming half a minute ahead, as soon as the source knows where in it it is. Nobody has analyzed anything.
    @Test func theFirstDropOfTheDemoTrackIsKnownAtOnce() async throws {
        let truth = try DemoSong.shared.get().truth
        let deck = try Deck(NobodyAsks())
        try await deck.source.play(url: #require(DemoTrack.url))
        // Already, and not from the background a moment later, which nothing below would notice.
        #expect(deck.source.map != nil)
        var first = try await deck.draw()
        // That takes the engine a few pieces of sound. In between the listener doesn't know, and says nothing.
        while !deck.source.isPlaced, deck.frame < 1_000 {
            #expect(first.toDrop == SongMoment.farAway)
            first = try await deck.draw()
        }
        first = try await deck.draw()
        let beats = (truth.drops[0] - (deck.now - deck.base)) / truth.beats[1]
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
        try await deck.source.play(url: #require(DemoTrack.url))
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
        try await deck.source.play(url: house.file())
        await eventually { analyst.asked == ["house.m4a"] }
        try deck.source.load(url: waltz.file())
        await eventually { analyst.cancelled == ["house.m4a"] && analyst.asked.count == 2 }
        #expect(deck.source.map == nil)
        analyst.answer("house.m4a")
        analyst.answer("waltz.m4a")
        await eventually { deck.source.map != nil }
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
        await eventually { deck.source.map != nil }
        let block = [Float](repeating: 0.1, count: 4_800)
        deck.listener.hear(block, count: 4_800, sampleRate: 48_000, at: deck.now, position: 1)
        #expect(deck.listener.state.known == nil)
    }
}

/// Where in a file the sound of a host time is.
struct PlayheadTests {
    /// In the first cycle after a start the engine can give a time from before it. So it takes two that agree.
    @Test func itTakesTwoThatAgree() {
        let playhead = Playhead()
        playhead.sight(3, at: 990)
        #expect(!playhead.isKnown)
        playhead.sight(3.02, at: 1_000)
        #expect(!playhead.isKnown && playhead.position(at: 1_000, for: 0.01) == nil)
        // The same one again says nothing new.
        playhead.sight(3.02, at: 1_000)
        #expect(!playhead.isKnown)
        playhead.sight(3.04, at: 1_000.02)
        #expect(playhead.isKnown)
        // The position is that of the time asked about, wherever the player is by then.
        #expect(abs((playhead.position(at: 1_000.5, for: 0.01) ?? 0) - 3.52) < 1e-9)
        #expect(abs(playhead.reached - 3.53) < 1e-9)
    }

    /// Whoever stops wants to go on at the same place. Whoever goes somewhere else doesn't.
    @Test func itKeepsThePlaceUntilThereIsAnother() {
        let playhead = Playhead()
        for step in 0..<3 { playhead.sight(Double(step), at: 1_000 + Double(step)) }
        _ = playhead.position(at: 1_002, for: 0.5)
        playhead.lose()
        #expect(!playhead.isKnown && playhead.position(at: 1_003, for: 0.5) == nil)
        #expect(playhead.reached == 2.5)
        let turn = playhead.put(at: 7)
        #expect(playhead.reached == 7)
        // The player has said something about the old place in the meantime.
        for time in [1_005, 1_005.02] { playhead.sight(5 + time - 1_005, at: time) }
        _ = playhead.position(at: 1_006, for: 0)
        playhead.stay(at: 7, since: turn)
        #expect(!playhead.isKnown && playhead.position(at: 1_007) == 7)
        // Somebody has gone on to another place before the player was silent.
        _ = playhead.put(at: 9)
        playhead.stay(at: 7, since: turn)
        #expect(playhead.position(at: 1_007) == 9)
    }

    /// It has gone round twice when the engine dies. The next one begins in the first round, and nobody may be told to wait
    /// for the rounds before that.
    @Test func anotherEngineBeginsInTheFirstRound() {
        let playhead = Playhead()
        for time in [1_000, 1_000.02] { playhead.sight(23 + time - 1_000, at: time) }
        _ = playhead.position(at: 1_001, for: 0)
        playhead.lose()
        #expect(playhead.position(at: 1_002) == 24)
        #expect(playhead.wrap(at: 10) == 4 && playhead.position(at: 1_002) == 4)
        for time in [1_003, 1_003.02] { playhead.sight(4 + time - 1_003, at: time) }
        #expect(playhead.position(at: 1_002.9) == 4 && abs(playhead.position(at: 1_004) - 5) < 1e-9)
    }

    /// The sound of a jump takes a while to be heard. Until then the timeline waits at its target, and doesn't show a
    /// place before it that nobody has gone to.
    @Test func nobodyIsBeforeThePlaceWhereItWentOn() {
        let playhead = Playhead()
        _ = playhead.put(at: 30)
        #expect(playhead.position(at: 1_000) == 30)
        for time in [1_000, 1_000.02] { playhead.sight(30 + time - 1_000, at: time) }
        // Two seconds are what a speaker takes over AirPlay.
        for (time, place) in [(1_000, 30), (1_001.5, 30), (1_002, 30), (1_003, 31.0)] {
            #expect(abs(playhead.position(at: time - 2) - place) < 1e-9)
        }
        // It is paused there and goes on.
        _ = playhead.position(at: 1_004, for: 0)
        playhead.lose()
        #expect(playhead.position(at: 1_004) == 34)
        for time in [1_010, 1_010.02] { playhead.sight(34 + time - 1_010, at: time) }
        #expect(playhead.position(at: 1_009) == 34 && abs(playhead.position(at: 1_011) - 35) < 1e-9)
    }
}

/// Stands in for Music Understanding where nobody may ask it.
nonisolated struct NobodyAsks: SongAnalyst {
    func analyze(_ file: URL) async throws -> SongAnalysis {
        Issue.record("Music Understanding was asked about \(file.lastPathComponent)")
        throw CancellationError()
    }
}
