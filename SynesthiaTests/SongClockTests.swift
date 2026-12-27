import AVFAudio
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import Synesthia

/// Who is heard, what begins a song, and what the frame loop gets to know.
struct SongClockTests {
    /// Answers every question at once, with a steady beat at 120 BPM, its first bar line at host time 0, and drums. So
    /// as soon as it is sure, everything is as strong as it can be.
    private nonisolated struct Metronome: SoundReader {
        var beatsPerBar = 4

        func read(_ window: SoundWindow) async throws -> Reading {
            let beats = stride(from: (2 * window.start).rounded(.up) / 2, to: window.end, by: 0.5)
            let bar = Double(beatsPerBar) / 2
            return Reading(
                beats: Array(beats), bars: beats.filter { $0.remainder(dividingBy: bar) == 0 },
                playing: .init(drum: 1))
        }
    }

    private static func makeClock(
        _ source: AudioSourceKind = .demo, playerIntegration: Bool = true, dims: Bool = false,
        beatsPerBar: Int = 4
    ) -> SongClock {
        SongClock(
            source: source, listener: SongListener(reader: Metronome(beatsPerBar: beatsPerBar)),
            playerIntegration: playerIntegration, dimsFlashing: { dims })
    }

    /// Has it hear so many seconds of something that isn't silence, from a host time on.
    private static func play(_ clock: SongClock, from start: Double, for seconds: Double) async {
        let block = [Float](repeating: 0.1, count: 480)
        for index in 0..<Int(seconds * 100) {
            clock.listener.hear(block, count: 480, sampleRate: 48_000, at: start + Double(index) / 100)
            while clock.listener.state.isAsking { await Task.yield() }
        }
    }

    /// A snapshot in the middle of a Hit, and one long after it.
    private static let (hit, quiet) = (
        {
            var snapshot = AudioSnapshot(); snapshot.beat = 1; return snapshot
        }(), AudioSnapshot()
    )

    // MARK: - Who is heard

    @Test func onlySystemAudioNeedsTheFlag() {
        for source in AudioSourceKind.allCases {
            #expect(SongClock.listens(to: source, playerIntegration: true))
            #expect(SongClock.listens(to: source, playerIntegration: false) == (source != .systemAudio))
        }
    }

    /// Without the listener in it, the sound has no way to get there.
    @Test func theIntakeHasNoListenerWhereNobodyListens() {
        let clock = Self.makeClock(playerIntegration: false)
        for source in AudioSourceKind.allCases {
            let intake = clock.intake(for: source, analyzer: AudioAnalyzer())
            #expect((intake.listener === clock.listener) == (source != .systemAudio))
        }
    }

    /// There can be anything in a file, and in what another app plays. One sample that isn't a number, or that only
    /// something broken sends, is silence for everybody, whether the app listens for the beat or not. Afterward it is as
    /// if nothing had happened.
    @Test(arguments: [Float.nan, .infinity, 1e30], [AudioSourceKind.audioFile, .systemAudio])
    func aBrokenSampleIsSilence(bad: Float, source: AudioSourceKind) async {
        func play(_ sample: Float) async -> (moments: [SongMoment], levels: [[Float]]) {
            let (clock, analyzer) = (Self.makeClock(source, playerIntegration: false), AudioAnalyzer())
            let intake = clock.intake(for: source, analyzer: analyzer)
            let tone = (0..<480).map { Float(0.3 * sin(2 * .pi * Double($0) / 480)) }
            var played: ([SongMoment], [[Float]]) = ([], [])
            for index in 0..<2_000 {
                var block = tone
                if index == 500 { block[7] = sample }
                let time = 1_000 + Double(index) / 100
                intake.take(block, count: 480, sampleRate: 48_000, at: time)
                while clock.listener.state.isAsking { await Task.yield() }
                let snapshot = analyzer.latest(at: time + 0.01)
                played.0.append(clock.advance(to: time + 0.01, hearing: snapshot))
                played.1.append([snapshot.level, snapshot.loudness, snapshot.centroid] + snapshot.bands)
            }
            return played
        }
        let (whole, broken) = await (play(0), play(bad))
        #expect(broken.moments == whole.moments && broken.levels == whole.levels)
        #expect(whole.moments.last?.energy ?? 0 > 0.99)
    }

    // MARK: - What the frame loop gets

    /// Once the beat is known, only beats set off Pulses. There is a Hit 0.4 s after each of them too, far enough
    /// from the last Pulse to set off one of its own.
    @Test(arguments: [3, 4])
    func theCountFollowsTheClock(beatsPerBar: Int) async {
        let clock = Self.makeClock(beatsPerBar: beatsPerBar)
        await Self.play(clock, from: 1_000, for: 16)
        var moment = clock.advance(to: 1_016, hearing: Self.quiet)
        #expect(moment.hasGrid && moment.confidence == 1)
        #expect(moment.strength == 0)
        for frame in 1...480 {
            let before = moment
            let isHit = frame > 30 && frame % 30 == 24
            moment = clock.advance(
                to: 1_016 + Double(frame) / 60, hearing: isHit ? Self.hit : Self.quiet)
            #expect(
                moment.pulses - before.pulses
                    == (moment.beats.rounded(.down) > before.beats.rounded(.down) ? 1 : 0))
        }
        // 16 beats later.
        #expect(abs(moment.beats - moment.beats.rounded()) < 1e-6)
        #expect(moment.bpm == 120 && moment.beatsPerBar == beatsPerBar)
        #expect(abs(moment.strength - 1) < 0.001 && moment.pulseStrength == moment.strength)
        #expect(moment.pulses == 16)
        // Beat 2,051 since host time 0 is the last of its bar in both.
        let next = clock.advance(to: 1_025.75, hearing: Self.quiet)
        #expect(next.beatInBar == beatsPerBar - 1 && abs(next.beatPhase - 0.5) < 1e-6)
        #expect(abs(next.barPhase - (Double(beatsPerBar) - 0.5) / Double(beatsPerBar)) < 1e-6)
        #expect(abs(next.sincePulse - 0.25) < 1e-6)
    }

    /// The strength changes with a beat, and halfway to being sure it is half.
    @Test func itIsHalfAsStrongUntilItIsSure() async {
        let clock = Self.makeClock()
        // Two Readings start it, and one more isn't three.
        await Self.play(clock, from: 1_000, for: 7.5)
        clock.advance(to: 1_007.6, hearing: Self.quiet)
        // Long enough for the energy to be what it is.
        for frame in 1...300 { clock.advance(to: 1_007.6 + Double(frame) / 60, hearing: Self.quiet) }
        let moment = clock.moment
        #expect(moment.hasGrid && moment.confidence > 0 && moment.confidence < 1)
        #expect(abs(moment.strength - 0.5) < 0.001 && moment.pulseStrength == moment.strength)
    }

    /// Hits set off the pulses as in 1.4, and the count runs on at 120 BPM.
    @Test func withoutAGridItGoesByTheHits() {
        let clock = Self.makeClock()
        clock.advance(to: 1_000, hearing: Self.quiet)
        var hits = 0
        for frame in 1...600 {
            let isHit = frame % 40 == 0
            let moment = clock.advance(
                to: 1_000 + Double(frame) / 60, hearing: isHit ? Self.hit : Self.quiet)
            if isHit { hits += 1 }
            #expect(moment.pulses == hits && moment.strength == 0)
            #expect(abs(moment.beats - Double(frame) / 30) < 1e-6)
            if isHit { #expect(moment.pulseStrength == 1 && moment.sincePulse == 0) }
        }
    }

    /// Six Hits in a second would be six flashes.
    @Test(arguments: [true, false])
    func hitsKeepTheirDistanceToo(listens: Bool) {
        let clock = Self.makeClock(.systemAudio, playerIntegration: listens)
        clock.advance(to: 1_000, hearing: Self.quiet)
        var starts: [Double] = []
        for frame in 1...1_200 {
            let time = 1_000 + Double(frame) / 120
            let pulses = clock.moment.pulses
            clock.advance(to: time, hearing: frame % 20 < 3 ? Self.hit : Self.quiet)
            if clock.moment.pulses > pulses { starts.append(time) }
        }
        #expect(starts.count > 15)
        for (start, next) in zip(starts, starts.dropFirst()) { #expect(next - start >= 0.34) }
    }

    /// From the last beat that Hits set off to the first that the clock does, and back.
    @Test func pulsesKeepTheirDistanceWhenTheClockTakesOver() async {
        let clock = Self.makeClock()
        var (starts, time) = ([] as [Double], 1_000.0)
        for second in 0..<40 {
            if second == 20 { clock.change(to: .inputDevice, at: time) }
            await Self.play(clock, from: time, for: 1)
            for frame in 1...60 {
                let pulses = clock.moment.pulses
                let moment = clock.advance(
                    to: time + Double(frame) / 60, hearing: frame % 23 == 0 ? Self.hit : Self.quiet)
                if moment.pulses > pulses { starts.append(time + Double(frame) / 60 - moment.sincePulse) }
            }
            time += 1
        }
        #expect(starts.count > 70)
        for (start, next) in zip(starts, starts.dropFirst()) { #expect(next - start >= 0.34 - 1e-6) }
    }

    /// System Settings can ask for dimmer flashes. That goes for what a visualizer times by the beat as well.
    @Test func dimmedFlashingLeavesAQuarter() async {
        let clock = Self.makeClock(dims: true)
        clock.advance(to: 999, hearing: Self.quiet)
        #expect(clock.advance(to: 1_000, hearing: Self.hit).pulseStrength == 0.25)
        await Self.play(clock, from: 1_000, for: 16)
        clock.advance(to: 1_016, hearing: Self.quiet)
        for frame in 1...300 { clock.advance(to: 1_016 + Double(frame) / 60, hearing: Self.quiet) }
        let moment = clock.moment
        #expect(abs(moment.strength - 0.25) < 0.001 && moment.pulseStrength == moment.strength)

        let byHits = Self.makeClock(.systemAudio, playerIntegration: false, dims: true)
        byHits.advance(to: 1_000, hearing: Self.quiet)
        let hit = byHits.advance(to: 1_001, hearing: Self.hit)
        #expect(hit.strength == 0.25 && hit.pulseStrength == 0.25)
    }

    /// Somebody pauses the Demo Track, and no more sound comes, not even silence. The count runs on, but after ten
    /// seconds nobody knows the beat any more, and nothing pulses.
    @Test func aPausedSongStopsPulsing() async {
        let clock = Self.makeClock()
        await Self.play(clock, from: 1_000, for: 20)
        for frame in 0..<30 * 60 { clock.advance(to: 1_000 + Double(frame) / 60, hearing: Self.quiet) }
        let sure = clock.moment
        #expect(sure.hasGrid && abs(sure.strength - 1) < 0.001 && sure.section == 0)
        // Two beats at most until the count is on one, and that one takes the strength away.
        for frame in 0..<60 { clock.advance(to: 1_030 + Double(frame) / 60, hearing: Self.quiet) }
        let paused = clock.moment
        for frame in 0..<60 * 60 { clock.advance(to: 1_031 + Double(frame) / 60, hearing: Self.quiet) }
        let moment = clock.moment
        #expect(!moment.hasGrid && moment.confidence == 0 && moment.strength == 0)
        #expect(moment.pulses == paused.pulses && paused.pulses <= sure.pulses + 2)
        // Another song, and 16 bars later another Section, although nobody plays.
        #expect(moment.section == 2 && abs(moment.beats - paused.beats - 120) < 0.1)
    }

    /// Two windows ask in turn, and neither may take a pulse or a moment from the other.
    @Test func twoWindowsSeeTheSame() {
        let (one, two) = (Self.makeClock(), Self.makeClock())
        for clock in [one, two] { clock.advance(to: 1_000, hearing: Self.quiet) }
        for frame in 1...300 {
            let snapshot = frame % 50 < 4 ? Self.hit : Self.quiet
            let time = 1_000 + Double(frame) / 60
            one.advance(to: time, hearing: snapshot)
            two.advance(to: time, hearing: snapshot)
            // The other window draws the same refresh, a moment later or even a moment before.
            two.advance(to: time + 0.001, hearing: snapshot)
            two.advance(to: time - 0.001, hearing: snapshot)
        }
        #expect(one.moment.pulses == two.moment.pulses)
        #expect(abs(one.moment.beats - two.moment.beats) < 0.003)
    }

    // MARK: - Another song

    @Test func anotherSongBeginsASectionAndTheCountRunsOn() async {
        let clock = Self.makeClock()
        await Self.play(clock, from: 1_000, for: 12)
        clock.advance(to: 1_000, hearing: Self.quiet)
        let before = clock.advance(to: 1_012.3, hearing: Self.quiet)
        clock.change(to: .audioFile, at: 1_012.3)
        let after = clock.advance(to: 1_012.31, hearing: Self.quiet)
        #expect(clock.source == .audioFile && !after.hasGrid)
        #expect(after.section == before.section + 1 && after.bar % 4 == 0 && after.bar >= before.bar)
        #expect(after.beats > before.beats && after.beats < before.beats + 0.1)
        #expect(after.period == before.period)
    }

    /// In a shipped build the count goes by the Hits of system audio. After a while with the Demo Track it doesn't wait
    /// for the beat that the last of them had called for.
    @Test func theCountDoesNotWaitForAHitFromBefore() {
        let clock = Self.makeClock(.systemAudio, playerIntegration: false)
        clock.advance(to: 1_000, hearing: Self.quiet)
        for frame in 1...600 {
            clock.advance(to: 1_000 + Double(frame) / 60, hearing: frame % 30 == 0 ? Self.hit : Self.quiet)
        }
        #expect(clock.moment.strength == 1)
        clock.change(to: .demo, at: 1_010)
        for frame in 1...3_600 { clock.advance(to: 1_010 + Double(frame) / 60, hearing: Self.quiet) }
        clock.change(to: .systemAudio, at: 1_070)
        for frame in 1...180 {
            let before = clock.moment.beats
            let moment = clock.advance(to: 1_070 + Double(frame) / 60, hearing: Self.quiet)
            #expect(moment.beats > before && moment.strength == 0)
        }
    }

    private static func track(_ title: String, id: String = "", isPlaying: Bool = true) -> NowPlayingTrack {
        NowPlayingTrack(title: title, artist: "Somebody", album: "", identity: id, isPlaying: isPlaying)
    }

    /// A Track is another song when it plays and is another one than before. Going on with the same one isn't, and
    /// what a Player does while the app listens to a microphone doesn't matter.
    @Test func aPlayerSaysWhenAnotherSongBegins() async {
        let clock = Self.makeClock(.systemAudio)
        var time = 1_000.0
        func song(after report: (SongClock) -> Void) async -> Int {
            await Self.play(clock, from: time, for: 5)
            time += 5
            report(clock)
            return clock.listener.state.song
        }
        // The first one was paused when the app came up, and somebody has it go on.
        #expect(await song { $0.playerReports(Self.track("A", isPlaying: false), at: time) } == 0)
        #expect(await song { $0.playerReports(Self.track("A"), at: time) } == 0)
        #expect(await song { $0.playerReports(Self.track("B"), at: time) } == 1)
        #expect(await song { $0.playerReports(Self.track("B", isPlaying: false), at: time) } == 1)
        #expect(await song { $0.playerReports(Self.track("B"), at: time) } == 1)
        // Somebody skips ahead while it is paused.
        #expect(await song { $0.playerReports(Self.track("C", isPlaying: false), at: time) } == 1)
        #expect(await song { $0.playerReports(Self.track("C"), at: time) } == 2)
        #expect(await song { $0.change(to: .inputDevice, at: time) } == 3)
        #expect(await song { $0.playerReports(Self.track("D"), at: time) } == 3)
    }

    /// Player Control asks Music at launch and gets one id, and Music's broadcast has another. A pause mustn't turn
    /// that into another song.
    @Test func aTrackIsTheSameHoweverItIsReported() async {
        let clock = Self.makeClock(.systemAudio)
        let observer = NowPlayingObserver()
        var time = 1_000.0
        observer.onTrackChange = { clock.playerReports($1, at: time) }
        observer.ingest(.track(Self.track("A ", id: "20480")), from: .music)
        await Self.play(clock, from: time, for: 6)
        time += 6
        func broadcast(_ title: String, _ state: String) {
            let info: [String: Any] = [
                "Name": title, "Artist": "Somebody", "Player State": state,
                "PersistentID": NSNumber(value: 4_434_885_207_211_638_351),
            ]
            observer.ingest(NowPlayingObserver.update(from: info), from: .music)
        }
        broadcast("A", "Paused")
        broadcast("A", "Playing")
        #expect(clock.listener.state.song == 0 && clock.listener.state.clock.isRunning)
        broadcast("B", "Playing")
        #expect(clock.listener.state.song == 1 && !clock.listener.state.clock.isRunning)
    }

    // MARK: - Preparing the models

    /// Says what it was asked about, and that there is a beat in everything.
    private nonisolated final class Notes: SoundReader {
        let windows = Mutex<[SoundWindow]>([])

        func read(_ window: SoundWindow) async throws -> Reading {
            windows.withLock { $0.append(window) }
            return try await Metronome().read(window)
        }
    }

    private func settle(until condition: () -> Bool) async {
        for _ in 0..<2_000 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// A few seconds of the Demo Track are read once, and nothing comes of it.
    @Test func theModelsArePreparedOnce() async throws {
        let (notes, demo) = (Notes(), try #require(DemoTrack.url))
        let listener = SongListener(reader: notes)
        for _ in 0..<2 {
            listener.prepare(with: demo)
            await settle { !listener.state.isAsking }
        }
        let windows = notes.windows.withLock { $0 }
        #expect(windows.count == 1)
        #expect(try abs(Double(#require(windows.first).samples.count) / SongSound.rate - 6) < 0.01)
        #expect(try #require(windows.first).samples.contains { abs($0) > 1_000 })
        let state = listener.state
        #expect(state.clock == BeatClock() && state.song == 0 && state.playing == Reading.Playing())
        #expect(listener.held == 0)
    }

    // MARK: - Lost refreshes

    /// The third of four pictures is 20 refreshes late, and a Reading is asked for and answered at these times. It can
    /// have been under way before, after or all the time, or have come and gone while the display stood still.
    @Test(arguments: [
        (0.05...0.15, 20), (0.005...0.1, 20), (0.15...5, 20), (0.005...5, 20), (0...0.005, 0),
        (0.225...0.3, 0),
        (nil, 0),
    ])
    func aLostRefreshIsBlamedOnAReading(reading: ClosedRange<Double>?, lost: Int) {
        var (log, state) = (RefreshLog(), SongListener.State())
        for time in [0, 0.01, 0.22, 0.23] {
            if let reading, reading.lowerBound <= time, state.asked == 0 { state.isAsking = true }
            if let reading, reading.upperBound <= time { state.isAsking = false }
            log.note(drawnAt: time, every: 0.01, state: state)
        }
        #expect(log.lost == 20 && log.lostToReadings == lost)
    }

    // MARK: - In the app

    private func makeStore(_ name: String = #function) -> UserDefaults {
        let suite = "SynesthiaTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    /// A tap that nothing comes out of. The real one would ask for a permission, on a Mac that nobody sits at.
    private static func deafTap(_ scope: SystemAudioScope, _ intake: SoundIntake) -> SystemAudioTap {
        SystemAudioTap(intake: intake, scope: scope, openTap: { _, _ in throw CancellationError() })
    }

    /// Where a Source puts its sound is what decides whether the app listens. In a shipped build the tap has no
    /// listener, and all the others do.
    @Test(arguments: [true, false])
    func onlyTheTapGoesUnheardWithoutTheFlag(playerIntegration: Bool) {
        let app = AppState(
            defaults: makeStore(),
            songClock: { SongClock(source: $0, playerIntegration: playerIntegration) },
            systemCapture: Self.deafTap)
        for kind in AudioSourceKind.allCases {
            let intake = app.source(for: kind).intake
            #expect(intake.analyzer === app.analyzer)
            let isHeard = kind != .systemAudio || playerIntegration
            #expect(intake.listener === (isHeard ? app.songClock.listener : nil), "\(kind)")
        }
        #expect(app.songClock.source == app.sourceKind)
    }

    /// The app around these tests must not play or record anything, whatever the Debug build did last. So coming up does
    /// nothing in it. If this fails, macOS or Xcode may have another way to say that there are tests.
    @Test func theAppThatHostsTheTestsStartsNothing() {
        #expect(AppState.hostsTests)
        #expect(!AppState.shared.isLive)
        let app = makeApp(.systemAudio)
        app.onAppear()
        #expect(app.nowPlayingObserver.onTrackChange == nil && app.inputDevices.isEmpty)
        #expect(!app.songClock.listener.state.isAsking)
    }

    /// An app with the Metronome for an ear.
    private func makeApp(
        _ source: AudioSourceKind, reader: any SoundReader = Metronome(), _ name: String = #function
    )
        -> AppState
    {
        let store = makeStore(name)
        store.set(source.rawValue, forKey: "sourceKind")
        return AppState(
            defaults: store,
            songClock: {
                SongClock(source: $0, listener: SongListener(reader: reader), playerIntegration: true)
            },
            systemCapture: Self.deafTap)
    }

    @Test func theClockFollowsTheSource() async {
        let app = makeApp(.systemAudio)
        #expect(app.songClock.source == .systemAudio)
        await Self.play(app.songClock, from: 1_000, for: 6)
        #expect(app.songClock.listener.state.clock.isRunning)
        app.sourceKind = .audioFile
        await settle { app.songClock.source == .audioFile }
        #expect(app.songClock.source == .audioFile)
        #expect(!app.songClock.listener.state.clock.isRunning)
    }

    /// Whoever talks into the other microphone is somebody else, also when nobody was listening just now.
    @Test func anotherInputDeviceIsAnotherSong() async {
        let app = makeApp(.inputDevice)
        await Self.play(app.songClock, from: 1_000, for: 6)
        app.selectedInputDeviceID = 1
        #expect(app.songClock.listener.state.song == 1 && !app.songClock.listener.state.clock.isRunning)
        #expect(!app.isLive)
    }

    @Test func theAppPreparesTheModels() async {
        let notes = Notes()
        let app = makeApp(.systemAudio, reader: notes)
        app.prepareModels()
        await settle { !app.songClock.listener.state.isAsking }
        #expect(notes.windows.withLock { $0.count } == 1)
    }

    /// The first Track is a new song too, because the app may have been hearing something else before.
    @Test func thePlayersAreHeardOfInTheClock() async {
        let app = makeApp(.systemAudio)
        let listener = app.songClock.listener
        app.followPlayers()
        for title in ["A", "B"] {
            // The app says when it is, and sound that had been heard long before that would be from a song before.
            await Self.play(app.songClock, from: CACurrentMediaTime(), for: 6)
            #expect(listener.state.clock.isRunning)
            let song = listener.state.song
            app.nowPlayingObserver.ingest(.track(Self.track(title)), from: .spotify)
            #expect(listener.state.song == song + 1 && !listener.state.clock.isRunning)
        }
    }

    /// Three seconds after the last canvas has gone out of view nobody needs to know the beat. The sound is kept, so the
    /// first Reading comes as soon as one is back.
    @Test func theListenerRestsWithTheCanvas() async {
        let (notes, canvas) = (Notes(), NSObject())
        let app = makeApp(.demo, reader: notes)
        let clock = app.songClock
        app.setCanvas(ObjectIdentifier(canvas), isVisible: true)
        app.setCanvas(ObjectIdentifier(canvas), isVisible: false)
        await settle { clock.listener.isResting }
        await Self.play(clock, from: 1_000, for: 6)
        #expect(notes.windows.withLock { $0.isEmpty } && clock.listener.held > 5.9)
        app.setCanvas(ObjectIdentifier(canvas), isVisible: true)
        await Self.play(clock, from: 1_006, for: 0.1)
        #expect(notes.windows.withLock { $0.count } == 1)
    }

    /// Another go at a file, or the same place after a while, isn't where its beats were. The engine draws into memory
    /// here, so this needs no speakers and makes no sound. What it draws goes through the file's own tap.
    @Test func aFileThatIsPlayedAgainStartsOver() async throws {
        struct Nobody: SongAnalyst {
            func analyze(_ file: URL) async throws -> SongAnalysis { throw CancellationError() }
        }
        let (engine, analyzer) = (AVAudioEngine(), AudioAnalyzer())
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        let listener = SongListener(reader: Metronome())
        let file = FileSource(
            intake: SoundIntake(analyzer: analyzer, listener: listener), engine: engine,
            mapper: SongMapper(analyst: Nobody()))
        let picture = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096))
        func render() async throws {
            for _ in 0..<24 { #expect(try engine.renderOffline(4_096, to: picture) == .success) }
            await settle { listener.held > 0 }
            #expect(listener.held > 0)
        }
        try file.play(url: #require(DemoTrack.url))
        #expect(listener.state.song == 0)
        try await render()
        file.pause()
        try file.play()
        #expect(listener.state.song == 1 && listener.held == 0)
        try await render()
        try file.restart()
        #expect(listener.state.song == 2 && listener.held == 0)
        await file.stop()
    }
}
