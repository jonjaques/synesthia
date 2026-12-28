import Foundation
import Synchronization
import Testing
import simd

@testable import Synesthia

/// Whoever looks and listens has both at once: the picture of a sound is on the glass when the sound is at the ear.
///
/// What a frame gets comes from the same `CanvasTime` as in the app. Everything around it is made up: the time, the
/// display, and a device that the Mac plays to, which can be two seconds behind.
@Suite(.takesTurns)
struct InTimeWithTheEarTests {
    /// Somebody who sits in front of a Mac.
    private final class Room {
        static let start = 1_000.0
        static let rate = 48_000.0
        /// How long the display takes to show a frame.
        static let glass = 0.021

        struct Frame {
            /// When it was drawn, and when somebody sees it.
            var now: Double
            var seen: Double { now + Room.glass }
            var snapshot: AudioSnapshot
            var song: SongMoment
        }

        let clock: SongClock
        let ear: WayToTheEar
        private let analyzer = AudioAnalyzer()
        private let intake: SoundIntake
        private var canvas = CanvasTime()
        private let sound: (Int) -> Float
        /// What the Mac plays, up to now, in samples.
        private var played = 0
        /// Where it stops for good.
        var end = Int.max
        private var frames = 0
        var now: Double { Self.start + Double(frames) / 60 }

        /// `sound` says what every sample is. Without `listens` it is an app as it ships, which goes by the Hits in
        /// system audio.
        init(
            _ reader: any SoundReader = Metronome(), source: AudioSourceKind = .systemAudio, way: Double,
            listens: Bool = true, store: UserDefaults, sound: @escaping (Int) -> Float
        ) {
            clock = SongClock(
                source: source, listener: SongListener(reader: reader), playerIntegration: listens,
                dimsFlashing: { false })
            intake = clock.intake(for: source, analyzer: analyzer)
            ear = WayToTheEar(defaults: store)
            ear.follow(.madeUp("Speakers", way: way))
            self.sound = sound
        }

        /// The next frame. What the Mac has begun to play by then has been handed over, and nothing of what comes next.
        func draw() async throws -> Frame {
            frames += 1
            while Self.start + Double(played + 512) / Self.rate <= now, played + 512 <= end {
                let block = (played..<played + 512).map(sound)
                intake.take(
                    block, count: 512, sampleRate: Self.rate, at: Self.start + Double(played) / Self.rate)
                played += 512
            }
            try #require(Self.start + Double(played) / Self.rate <= now)
            while clock.listener.state.isAsking { await Task.yield() }
            // Other tests wait for this actor, and some of them have a real second to be done in.
            if frames.isMultiple(of: 30) { await Task.yield() }
            let (snapshot, song) = canvas.look(at: now, ear: ear, clock: clock, analyzer: analyzer)
            canvas.glass.note(drawnAt: now, shownAt: now + Self.glass, round: canvas.glass.round)
            return Frame(now: now, snapshot: snapshot, song: song)
        }

        func draw(seconds: Double) async throws -> [Frame] {
            var drawn: [Frame] = []
            for _ in 0..<Int(seconds * 60) { drawn.append(try await draw()) }
            return drawn
        }
    }

    /// 109 BPM for as long as the Mac runs, with a bar line at host time 0. Neither a beat nor a bar goes into two
    /// seconds, or a count that is that much late would look right.
    fileprivate nonisolated struct Metronome: SoundReader {
        static let period = 0.55

        func read(_ window: SoundWindow) async throws -> Reading {
            let numbers = Int((window.start / Self.period).rounded(.up))..<Int(window.end / Self.period)
            func times(_ numbers: [Int]) -> [Double] { numbers.map { Double($0) * Self.period } }
            return Reading(
                beats: times(Array(numbers)), bars: times(numbers.filter { $0.isMultiple(of: 4) }),
                playing: .init(drum: 1))
        }
    }

    /// A sound that says when it is: it rises for 0.7 seconds and begins again. Two seconds later it is somewhere else.
    private static let rulerLength = 33_600
    private static func ruler(_ sample: Int) -> Float {
        0.5 * Float(sample % rulerLength) / Float(rulerLength)
    }

    /// How long before the host time `time` the sound of a snapshot ended, if it was the sound of the ruler.
    private static func age(of snapshot: AudioSnapshot, at time: Double) -> Double {
        // The waveform's last point is four samples from the end.
        let end = (Double(snapshot.waveform.last ?? 0) / 0.5 * Double(rulerLength) + 4) / Room.rate
        return (time - Room.start - end).remainder(dividingBy: Double(rulerLength) / Room.rate)
    }

    private let stores = Stores()

    // MARK: - One moment in every frame

    /// What the count, the Pulse and the Snapshot say in a frame is about the sound that is heard when it is seen.
    @Test(arguments: [0.2, 2])
    func everythingInAFrameIsAboutWhatIsHeard(way: Double) async throws {
        let room = Room(way: way, store: stores.make(), sound: Self.ruler)
        _ = try await room.draw(seconds: 12 + way)
        var last = room.clock.moment
        for frame in try await room.draw(seconds: 6) {
            let heard = frame.seen - way
            let beat = (heard / Metronome.period).rounded(.down)
            #expect(abs(frame.song.beatPhase - (heard / Metronome.period - beat)) < 1e-6)
            #expect(frame.song.beatInBar == Int(beat) % 4 && frame.song.confidence == 1)
            #expect(abs(frame.song.sincePulse - (heard - beat * Metronome.period)) < 1e-6)
            // The Pulse begins in the frame in which the count gets to the beat.
            let isNew = frame.song.beats.rounded(.down) > last.beats.rounded(.down)
            #expect(frame.song.pulses - last.pulses == (isNew ? 1 : 0))
            // A Snapshot is about a moment a little before the end of its sound, and the next one is a hop later.
            let (late, hop) = (Double(AudioAnalyzer.lateness) / Room.rate, 1_024 / Room.rate)
            let age = Self.age(of: frame.snapshot, at: heard)
            #expect(age > -late - 1e-4 && age < hop - late + 1e-4, "\(age)")
            // The two channels end as far ahead of the moment in every frame, and don't wait for a pass.
            let end = Int(((heard - Room.start) * Room.rate).rounded()) + AudioAnalyzer.lateness
            let expected = SIMD2<Float>(repeating: Self.ruler(end - 1))
            #expect(simd_distance(try #require(frame.snapshot.stereo.last), expected) < 1e-4)
            last = frame.song
        }
        #expect(last.pulses > 10)
    }

    /// Without a way to the ear the sound that is heard when a frame is seen hasn't been played yet when it is drawn. The
    /// count knows when its beats will be. Of the Snapshots there is only the newest.
    @Test func withoutAnyDelayTheCountIsAheadOfTheSound() async throws {
        let room = Room(way: 0, store: stores.make(), sound: Self.ruler)
        _ = try await room.draw(seconds: 12)
        for frame in try await room.draw(seconds: 6) {
            let beat = (frame.seen / Metronome.period).rounded(.down)
            #expect(abs(frame.song.beatPhase - (frame.seen / Metronome.period - beat)) < 1e-6)
            #expect(abs(frame.song.sincePulse - (frame.seen - beat * Metronome.period)) < 1e-6)
            // A pass takes 1,024 samples, and they come 512 at a time.
            let age = Self.age(of: frame.snapshot, at: frame.now)
            #expect(age > -1e-4 && age < 1_536 / Room.rate, "\(age)")
        }
    }

    /// The same with music, and with a Song Map. A kick is a jump in the Snapshot, a beat in the count and a Pulse, and
    /// `toDrop` is at 0 when the Drop is heard.
    @Test(arguments: [0.2, 2])
    func aKickAndItsBeatAreInTheSameFrame(way: Double) async throws {
        let song = TestSong(name: "house")
        let (sound, rate) = try song.sound()
        let (truth, map) = try (song.truth(), song.map())
        let room = Room(StoredReadings(try song.readings()), way: way, store: stores.make()) {
            let index = Int(Double($0) * rate / Room.rate)
            return index < sound.count ? sound[index] : 0
        }
        room.clock.listener.know(map, at: SongPlace(position: 0, time: Room.start))
        let length = try #require(truth.drops.first) + 8
        let frames = try await room.draw(seconds: length + way)

        /// The first frame that is seen when the sound of `time`, in the song, is heard, or later.
        func frame(of time: Double) -> Int {
            frames.firstIndex { $0.seen - way - Room.start >= time - 1e-6 } ?? frames.count
        }
        func jumps(at index: Int) -> Bool {
            frames[index].snapshot.hasHit(since: frames[index - 1].snapshot.beat)
        }
        /// How many frames after its beat every kick is in the Snapshot.
        var kicks: [Int] = []
        for beat in map.beats where beat > 4 && beat < length - 1 {
            let index = frame(of: beat)
            #expect(
                frames[index].song.beats.rounded(.down) > frames[index - 1].song.beats.rounded(.down))
            #expect(frames[index].song.pulses == frames[index - 1].song.pulses + 1)
            // Where the drums are away, there is a beat and no kick.
            if let kick = [0, -1, 1, -2, 2, -3, 3].first(where: { jumps(at: index + $0) }) {
                kicks.append(kick)
            }
        }
        // A pass is longer than a frame, so not every kick can be in the very same one.
        #expect(kicks.count > 50 && kicks.allSatisfy { abs($0) <= 1 })
        #expect(kicks.count { $0 == 0 } > kicks.count / 2)
        for drop in truth.drops where drop < length {
            let index = frame(of: drop)
            #expect(frames[index - 1].song.toDrop < 0.1 && frames[index].song.sinceDrop < 0.1)
        }
    }

    /// Without a map a Drop, `build` and `energy` come from how loud it is, and that is what the ear has got by then.
    /// They are the same whether that is at once or two seconds later.
    @Test func aFirstPlayGoesByWhatIsHeardToo() async throws {
        let song = TestSong(name: "house")
        let (sound, rate) = try song.sound()
        let (truth, readings) = try (song.truth(), song.readings())
        let first = try #require(truth.drops.first)
        /// What is said about every moment, from the start of the song on.
        func play(_ way: Double) async throws -> [SongMoment] {
            // Who plays is only known since the last Reading, and two seconds later there has been another one.
            let reader = StoredReadings(readings, playing: .init(drum: 1))
            let room = Room(reader, way: way, store: stores.make()) {
                let index = Int(Double($0) * rate / Room.rate)
                return index < sound.count ? sound[index] : 0
            }
            let frames = try await room.draw(seconds: first + 4 + way)
            return frames.filter { $0.seen - way >= Room.start }.map(\.song)
        }
        let (soon, late) = (try await play(0.05), try await play(2.05))
        #expect(soon.count == late.count && Double(soon.count) > 60 * first)
        for (index, (soon, late)) in zip(soon, late).enumerated() where index > 600 {
            #expect(abs(soon.sinceDrop - late.sinceDrop) < 0.01, "\(index)")
            #expect(abs(soon.build - late.build) < 0.01 && abs(soon.energy - late.energy) < 0.01, "\(index)")
        }
        // And something has happened in there.
        let drop = try #require(late.indices.dropFirst(600).first { late[$0].sinceDrop < 1 })
        #expect(abs(Double(drop) / 60 - first) < 0.1)
        #expect(late[..<drop].contains { $0.build > 0.3 })
    }

    /// A file with a map begins, and its first note takes two seconds to the ear. Until then there is no beat either,
    /// although the map would know when the last ones were, had there been any.
    @Test(arguments: [0.2, 2])
    func nothingBeatsBeforeTheFirstNote(way: Double) async throws {
        let room = Room(source: .audioFile, way: way, store: stores.make(), sound: Self.ruler)
        room.clock.change(to: .audioFile, at: Room.start)
        room.clock.listener.know(
            try TestSong(name: "house").map(), at: SongPlace(position: 0, time: Room.start))
        let frames = try await room.draw(seconds: way + 1)
        for frame in frames where frame.seen - way < Room.start - 1e-6 {
            #expect(!frame.song.hasGrid && frame.song.pulses == 0 && frame.snapshot.level == 0)
        }
        #expect(frames.last?.song.hasGrid == true && (frames.last?.song.pulses ?? 0) > 1)
    }

    /// Whoever plays in the room is heard at once, whatever the Mac plays to.
    @Test func aMicrophoneHasNoWayToTheEar() async throws {
        let room = Room(source: .inputDevice, way: 2, store: stores.make(), sound: Self.ruler)
        room.ear.delay = 300
        _ = try await room.draw(seconds: 12)
        for frame in try await room.draw(seconds: 1) {
            let beats = frame.seen / Metronome.period
            #expect(abs(frame.song.beatPhase - beats.truncatingRemainder(dividingBy: 1)) < 1e-6)
        }
    }

    // MARK: - From one device to another

    /// Somebody turns on an AirPlay speaker and off again. The count never goes back, and a moment later the picture is
    /// where the sound is.
    @Test func neitherTheMomentNorTheCountGoesBack() async throws {
        let room = Room(way: 0.01, store: stores.make(), sound: Self.ruler)
        _ = try await room.draw(seconds: 12)
        var last = (moment: try #require(room.clock.frame).time, song: room.clock.moment, now: room.now)
        var standing = 0
        for (way, name) in [
            (2, "AirPlay"), (0.02, "Headphones"), (0.2, "Bluetooth"), (0, "Jack"), (0.03, "USB"),
        ] {
            room.ear.follow(.madeUp(name, way: way))
            for index in 0..<240 {
                let frame = try await room.draw()
                let moment = try #require(room.clock.frame)
                #expect(moment.time >= last.moment && frame.song.beats >= last.song.beats)
                // Whoever is looking sees a Pulse fade while the moment stands still, and never two of them too close,
                // also when it leaps.
                let (age, passed) = (frame.song.sincePulse, frame.now - last.now)
                if frame.song.pulses == last.song.pulses {
                    #expect(abs(age - last.song.sincePulse - passed) < 1e-6)
                } else {
                    #expect(last.song.sincePulse + passed - age >= Pulse.distance - 1e-6)
                }
                if moment.standing > 0 { standing += 1 }
                last = (moment.time, frame.song, frame.now)
                // By then two seconds have gone by even over AirPlay.
                guard index > 130 else { continue }
                #expect(abs(moment.time - (frame.seen - way)) < 1e-6, "\(name)")
                let beats = moment.time / Metronome.period
                #expect(abs((beats - frame.song.beats).remainder(dividingBy: 1)) < 0.01, "\(name)")
            }
        }
        #expect(standing > 100)
    }

    /// Somebody chooses an AirPlay speaker, sooner or later after a kick. While the picture waits, that kick fades, and
    /// when it goes on it is back for a moment. It was only one kick all the same.
    @Test(arguments: [-0.02, 0, 0.02, 0.1, 0.2])
    func aKickCountsOnceHoweverLongThePictureWaits(after: Double) async throws {
        // As the app ships, where the count goes by the kicks too.
        let room = Room(way: 0.02, listens: false, store: stores.make()) {
            let since = (Double($0) / Room.rate).truncatingRemainder(dividingBy: 0.5)
            return Float(0.6 * exp(-since / 0.05) * sin(2 * .pi * 60 * since))
        }
        var composer = FrameComposer()
        /// The moments of the frames in which there was a Hit, for the visualizers and for the count.
        var (hits, pulses) = ([Double](), [Double]())
        func draw(seconds: Double) async throws {
            for _ in 0..<Int((seconds * 60).rounded()) {
                let before = room.clock.moment
                let frame = try await room.draw()
                let time = try #require(room.clock.frame).time - Room.start
                composer.advance(
                    snapshot: frame.snapshot, moment: frame.song, time: 0, dt: 1 / 60, reduceMotion: false,
                    music: nil)
                let uniforms = composer.uniforms(
                    tuning: VisualizerTuning(), descriptor: BarsVisualizer.descriptor,
                    resolution: SIMD2(1920, 1200), sinceBuild: 1)
                if uniforms.kickHit == 1 { hits.append(time) }
                if frame.song.pulses != before.pulses {
                    pulses.append(time)
                } else if before.pulses > 0 {
                    // Whoever is looking sees it fade meanwhile.
                    #expect(abs(frame.song.sincePulse - before.sincePulse - 1 / 60) < 1e-6)
                }
            }
        }
        try await draw(seconds: 6 + after)
        room.ear.follow(.madeUp("AirPlay", way: 2))
        try await draw(seconds: 6)
        #expect(hits == pulses)
        // One for every half second. The first of them is where the sound begins.
        #expect(hits.map { Int((2 * $0).rounded()) } == Array(hits.indices), "\(hits)")
        #expect(hits.allSatisfy { abs($0.remainder(dividingBy: 0.5)) < 0.05 }, "\(hits)")
        #expect(hits.count > 18)
    }

    /// A song has ended, and the next one is on its way to a speaker that is two seconds behind. Until it gets there the
    /// picture is about the old one, with its beat.
    @Test func theOldSongIsHeardToItsEnd() async throws {
        // The next one is much quieter.
        let room = Room(way: 2, store: stores.make()) { Self.ruler($0) * ($0 < 14 * 48_000 ? 1 : 0.02) }
        let before = try #require(try await room.draw(seconds: 14).last).song
        #expect(before.hasGrid && before.confidence == 1)
        let change = room.now
        room.clock.playerReports(
            NowPlayingTrack(title: "B", artist: "", album: "", identity: "", isPlaying: true), at: change)
        for frame in try await room.draw(seconds: 3) {
            let isOld = frame.seen - 2 < change
            #expect(frame.song.section == before.section + (isOld ? 0 : 1))
            if isOld { #expect(frame.song.confidence == 1) } else { #expect(frame.song.confidence < 1) }
            if isOld { #expect(abs(frame.song.energy - before.energy) < 0.02, "\(frame.song.energy)") }
        }
        // Another Source plays through nothing that is still on its way.
        room.clock.change(to: .audioFile, at: room.now)
        #expect(try await room.draw().song.section == before.section + 2)
    }

    /// A Player has gone somewhere else in its song, so song memory takes the map away. What is still on its way to the
    /// ear is from before that, and its frames go by the map to the end.
    @Test func whatWasHandedOverStillGoesByItsMap() async throws {
        let room = Room(way: 2, store: stores.make(), sound: Self.ruler)
        // Before its first Drop.
        let map = try TestSong(name: "house").map()
        let place = try #require(map.drops.first) - 12
        room.clock.listener.know(map, at: SongPlace(position: place, time: Room.start))
        // No Reading yet, which would have other beats than this map.
        #expect(try await room.draw(seconds: 3.5).last?.song.toDrop ?? .infinity < 30)
        let jump = room.now
        room.clock.listener.putMapAside()
        for frame in try await room.draw(seconds: 3) {
            // The last block can have ended up to a block before the jump.
            let left = jump - (frame.seen - 2)
            if left > 0.011 { #expect(frame.song.toDrop < 30) }
            if left <= 0 { #expect(frame.song.toDrop == SongMoment.farAway) }
        }
    }

    /// The source stops. The picture goes on for as long as there is something to hear, and then fades.
    @Test(arguments: [0, 2.0])
    func thePictureStopsWithTheSound(way: Double) async throws {
        let room = Room(way: way, store: stores.make(), sound: Self.ruler)
        _ = try await room.draw(seconds: 6)
        room.end = Int((room.now - Room.start) * Room.rate)
        let stop = room.now
        for frame in try await room.draw(seconds: way + 3) {
            let since = frame.seen - way - stop
            if since < 0.2 { #expect(frame.snapshot.level > 0.3) }
            if since > 0.4 { #expect(frame.snapshot.loudness == AudioSnapshot.silence) }
            if since > 2 { #expect(frame.snapshot.level < 0.01) }
        }
    }

}

/// Stored settings for one test, which go with it. All the checkouts on a Mac run their tests in the same container.
private final class Stores {
    private var names: [String] = []

    func make() -> UserDefaults {
        let name = "SynesthiaTests.\(UUID().uuidString)"
        names.append(name)
        return UserDefaults(suiteName: name)!
    }

    isolated deinit { for name in names { UserDefaults.standard.removePersistentDomain(forName: name) } }
}

/// What the app does when the Mac gets other devices, or none that answer. These wait for things that happen on other
/// threads, so they don't take turns.
struct OtherDevicesTests {
    private let stores = Stores()

    private func makeApp(
        _ hardware: MadeUpHardware, _ store: UserDefaults, speakers: MadeUpSpeakers = MadeUpSpeakers(),
        microphones: MadeUpMicrophones = MadeUpMicrophones(),
        openTap: @escaping @Sendable (TapRequest, SoundIntake) throws -> any OpenTap = { _, _ in
            throw CancellationError()
        }
    ) -> AppState {
        // Other tests can keep the main actor for longer than the app waits for speakers or a microphone, and nothing here
        // is about that.
        AppState(
            defaults: store, hardware: hardware,
            songClock: {
                SongClock(
                    source: $0, listener: SongListener(reader: InTimeWithTheEarTests.Metronome()),
                    playerIntegration: true)
            },
            systemCapture: { SystemAudioTap(intake: $1, scope: $0, openTap: openTap, appsPlaying: { [] }) },
            inputCapture: {
                InputDeviceCapture(
                    intake: $0, limit: .seconds(3_600), isAllowed: { true }, openEar: microphones.open)
            },
            fileSource: {
                FileSource(
                    intake: speakers.intake($0), limit: .seconds(3_600), makeEngine: speakers.makeEngine)
            })
    }

    /// A tap that has just heard something, and that Core Audio doesn't close because it has stopped answering.
    private nonisolated final class StuckTap: OpenTap {
        let request: TapRequest
        let feed: TapFeed
        let gate: DispatchSemaphore

        init(_ request: TapRequest, _ intake: SoundIntake, until gate: DispatchSemaphore) {
            (self.request, self.gate) = (request, gate)
            feed = TapFeed(intake: intake)
            let block = [Float](repeating: 0.5, count: 2_048)
            intake.take(block, count: 2_048, sampleRate: 48_000, at: intake.now())
        }
        func rest(_ rests: Bool) {}
        func close() { gate.wait() }
    }

    /// The frames follow what Core Audio says about a device, and what the user adds for it. Every device gets its own
    /// back, also after the app was closed.
    @Test func theFramesFollowTheDeviceAndTheSlider() async {
        let store = stores.make()
        let (desk, sofa) = (
            OutputDevice.madeUp("Desk", way: 0.05),
            OutputDevice.madeUp("Sofa", way: 1.8, rate: 44_100, isAirPlay: true)
        )
        let hardware = MadeUpHardware(SoundDevices(output: desk))
        let app = makeApp(hardware, store)
        /// How far the first frame of a new canvas is behind the time at which it is seen, for this app.
        func way(_ app: AppState) -> Double {
            var canvas = CanvasTime()
            _ = canvas.look(at: 1_000, ear: app.ear, clock: app.songClock, analyzer: app.analyzer)
            return 1_000 + canvas.glass.seconds - (app.songClock.frame?.time ?? 0)
        }
        #expect(way(app) == 0)
        app.followHardware()
        await eventually { app.ear.device == desk }
        #expect(abs(way(app) - 0.05) < 1e-6 && app.ear.delay == 0)
        app.ear.delay = 120
        #expect(abs(way(app) - 0.17) < 1e-6)

        hardware.change(to: SoundDevices(output: sofa))
        await eventually { app.ear.device == sofa }
        #expect(abs(way(app) - 1.8) < 1e-4 && app.ear.delay == 0)
        app.ear.delay = -1_500
        #expect(abs(way(app) - 0.3) < 1e-4)

        // Its rate has changed, and what it takes in samples hasn't.
        var slower = desk
        slower.rate = 24_000
        for (device, expected) in [(desk, 0.17), (sofa, 0.3), (slower, 0.22)] {
            hardware.change(to: SoundDevices(output: device))
            await eventually { app.ear.device == device }
            #expect(abs(way(app) - expected) < 1e-4)
        }

        let later = makeApp(MadeUpHardware(SoundDevices(output: sofa)), store)
        later.followHardware()
        await eventually { later.ear.device == sofa }
        #expect(later.ear.delay == -1_500 && abs(way(later) - 0.3) < 1e-4)
    }

    /// What a device needs is what it and its stream take.
    @Test func aDeviceSaysHowLongItTakes() {
        var device = OutputDevice(uid: "a", name: "A", rate: 48_000, latency: 480, streamLatency: 240)
        #expect(device.way == 0.015)
        device.rate = 0
        #expect(device.way == 0)
    }

    /// Nobody can set more than the slider goes, and a device that says something impossible is believed for as long as
    /// anybody remembers what there was to hear.
    @Test func theWayHasItsLimits() {
        let ear = WayToTheEar(defaults: stores.make())
        ear.delay = 100
        #expect(ear.delay == 0 && ear.seconds(for: .systemAudio) == 0)
        ear.follow(.madeUp("Desk", way: 0))
        ear.delay = 123.4
        #expect(ear.delay == 120)
        ear.delay = 10_000
        #expect(ear.delay == 500 && ear.seconds(for: .systemAudio) == 0.5)
        ear.delay = -10_000
        #expect(ear.delay == -500 && ear.seconds(for: .audioFile) == -0.5)
        #expect(ear.seconds(for: .inputDevice) == 0)
        ear.follow(.madeUp("Sofa", way: 60, isAirPlay: true))
        ear.delay = 2_500
        #expect(ear.delay == 2_500 && ear.seconds(for: .demo) == FrameMoment.memory)
        ear.delay = -2_500
        #expect(ear.seconds(for: .demo) == FrameMoment.memory - 2.5)
    }

    /// Core Audio doesn't answer. The app comes up all the same, and says after a while why there is no sound. When there
    /// is an answer after all, it takes that back.
    @Test func aFrozenCoreAudioCostsTheSoundAndNotTheApp() async {
        let hardware = MadeUpHardware()
        let app = makeApp(hardware, stores.make())
        app.followHardware(patience: .milliseconds(20))
        await eventually { app.statusMessage != nil }
        #expect(app.statusMessage == AudioSourceError.notAnswering.localizedDescription)
        #expect(app.inputDevices.isEmpty && app.ear.device == nil)
        let microphone = AudioInputDevice(id: 7, name: "Microphone")
        hardware.change(to: SoundDevices(output: .madeUp("Desk", way: 0.01), inputs: [microphone]))
        await eventually { app.statusMessage == nil }
        #expect(app.inputDevices == [microphone] && app.ear.device?.uid == "Desk")
        // One that is unplugged can't be chosen any longer.
        app.selectedInputDeviceID = 7
        hardware.change(to: SoundDevices(output: .madeUp("Desk", way: 0.01)))
        await eventually { app.inputDevices.isEmpty }
        #expect(app.selectedInputDeviceID == nil)
    }

    /// The Mac gets another output while the Demo Track plays, and its engine falls silent without a word. The app hears
    /// of it from the hardware and has another one made.
    @Test func theDemoTrackGoesOnWithAnotherDevice() async {
        let (speakers, store) = (MadeUpSpeakers(), stores.make())
        store.set(true, forKey: "hasSeenWelcome")
        let hardware = MadeUpHardware(SoundDevices(output: .madeUp("Desk", way: 0.01)))
        let app = makeApp(hardware, store, speakers: speakers)
        app.followHardware()
        await eventually { app.ear.device != nil }
        // Real time goes by here, because nothing in the app knows of any other. So they play on a thread of their own, as
        // real ones do, and don't stop when the main actor or all of Swift's threads are busy with other tests.
        let isOver = Mutex(false)
        Thread {
            while !isOver.withLock(\.self) { _ = speakers.play(); Thread.sleep(forTimeInterval: 0.005) }
        }.start()
        defer { isOver.withLock { $0 = true } }
        app.togglePlay()
        await eventually { app.isLive }
        await eventually { speakers.played > 20 }
        #expect(speakers.made == 1)
        speakers.goDeaf()
        hardware.change(to: SoundDevices(output: .madeUp("Headphones", way: 0.2)))
        await eventually { speakers.made > 1 }
        #expect(speakers.made == 2 && app.isLive)
        app.toggleSource()
        await eventually { !app.isLive }
    }

    /// Core Audio stops answering while system audio plays. Whoever chooses the Demo Track then doesn't wait for a tap
    /// that is never closed.
    @Test func aTapThatIsStuckHoldsNobodyUp() async {
        let (speakers, store, gate) = (MadeUpSpeakers(), stores.make(), DispatchSemaphore(value: 0))
        store.set("systemAudio", forKey: "sourceKind")
        store.set(true, forKey: "hasSeenWelcome")
        let app = makeApp(MadeUpHardware(), store, speakers: speakers) { StuckTap($0, $1, until: gate) }
        app.toggleSource()
        await eventually { app.isLive }
        app.sourceKind = .demo
        await eventually { app.isLive && speakers.made == 1 }
        #expect(app.songClock.source == .demo && app.statusMessage == nil)
        gate.signal()
        app.toggleSource()
        await eventually { !app.isLive }
    }

    /// Two changes of the source right after one another, while the Demo Track takes its time to stop. On a busy Mac either
    /// of them can be through with that first. Whichever it is, the last one decides, and the other takes nothing away.
    @Test func onlyTheLastOfTwoChangesOfTheSourceCounts() async {
        let (store, pauses, gate) = (stores.make(), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        store.set(true, forKey: "hasSeenWelcome")
        let app = makeApp(MadeUpHardware(), store, speakers: MadeUpSpeakers(pauses: pauses)) {
            StuckTap($0, $1, until: gate)
        }
        app.togglePlay()
        await eventually { app.isLive }
        var through = 0
        for kind in [AudioSourceKind.inputDevice, .systemAudio] {
            app.sourceKind = kind
            let change = app.sourceChange
            Task {
                await change?.value
                through += 1
            }
        }
        // One of them is through with everything before the other goes on. If the test had to wait for the main actor in
        // between, it may find both of them through at once.
        for count in 1...2 {
            pauses.signal()
            await eventually { through >= count }
        }
        // The tap has let the listener hear something at once, and it is still there.
        let (source, held) = (app.songClock.source, app.songClock.listener.held)
        #expect(source == .systemAudio && held > 0 && app.isLive)
        gate.signal()
        app.toggleSource()
        await eventually { !app.isLive }
    }

    /// The interface that the user has chosen is unplugged. The app says that it has stopped, and doesn't go on with the
    /// microphone in the Mac.
    @Test func anUnpluggedInterfaceIsNotReplacedByTheMicrophone() async throws {
        let (store, microphones) = (stores.make(), MadeUpMicrophones())
        store.set("inputDevice", forKey: "sourceKind")
        let both = [
            AudioInputDevice(id: 7, name: "Interface"), AudioInputDevice(id: 1, name: "Microphone"),
        ]
        let hardware = MadeUpHardware(SoundDevices(inputs: both))
        let app = makeApp(hardware, store, microphones: microphones)
        app.followHardware()
        await eventually { app.inputDevices == both }
        app.selectedInputDeviceID = 7
        app.toggleSource()
        await eventually { app.isLive }
        hardware.change(to: SoundDevices(inputs: [both[1]]))
        await eventually { app.selectedInputDeviceID == nil }
        #expect(!app.isLive && app.statusMessage?.hasPrefix("Stopped listening") == true)
        // Its engine says so as well, a moment later.
        try #require(microphones.ears.first).change.send()
        for _ in 0..<5 { try? await Task.sleep(for: .milliseconds(2)) }
        #expect(microphones.ears.map(\.device) == [7] && !app.isLive)
        app.toggleSource()
        await eventually { app.isLive }
        #expect(microphones.ears.map(\.device) == [7, nil])
        app.toggleSource()
        await eventually { !app.isLive }
    }

    /// Somebody chooses a headset, whose microphone takes seconds to open, and presses Stop Listening before it has. The
    /// button says so all that time, and nothing may listen afterwards.
    @Test func aMicrophoneThatIsStillOpeningCanBeStopped() async throws {
        let (store, openings) = (stores.make(), DispatchSemaphore(value: 0))
        let microphones = MadeUpMicrophones(openings: openings)
        store.set("inputDevice", forKey: "sourceKind")
        let app = makeApp(MadeUpHardware(), store, microphones: microphones)
        openings.signal()
        app.toggleSource()
        await eventually { app.isLive }
        app.selectedInputDeviceID = 7
        await eventually { microphones.begun == 2 }
        #expect(app.isLive)
        app.toggleSource()
        await eventually { !app.isLive }
        openings.signal()
        await eventually { microphones.ears.count == 2 && microphones.ears[1].isClosed || app.isLive }
        #expect(microphones.ears.map(\.device) == [nil, 7] && !app.isLive)
        #expect(!app.source(for: .inputDevice).isRunning && app.statusMessage == nil)

        openings.signal()
        app.toggleSource()
        await eventually { app.isLive }
        #expect(microphones.ears.map(\.device) == [nil, 7, 7])
        app.toggleSource()
        await eventually { !app.isLive }
    }
}

/// Answers with what was written down about a song that begins with the test.
private nonisolated struct StoredReadings: SoundReader {
    let readings: [StoredReading]
    /// Who plays in all of them, if it isn't what was written down.
    let playing: Reading.Playing?
    init(_ readings: [StoredReading], playing: Reading.Playing? = nil) {
        (self.readings, self.playing) = (readings, playing)
    }

    func read(_ window: SoundWindow) async throws -> Reading {
        var reading = readings.reading(of: window, from: 1_000) ?? Reading()
        if let playing { reading.playing = playing }
        return reading
    }
}
