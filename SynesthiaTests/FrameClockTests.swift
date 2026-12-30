import Foundation
import Testing
import simd

@testable import Synesthia

/// Whole songs, and the very floats that a visualizer gets in every frame of them.
///
/// The parts have tests of their own: the clock, the Pulse, the composer. What a picture shows is what comes out at the
/// end, and nobody can tell by looking whether a beat lights up 340 or 300 ms after the last one.
@MainActor
@Suite(.takesTurns)
struct FrameClockTests {
    /// How long before its frame a Pulse began, worked out from its float: it has faded by `exp(-7t)` since.
    private func age(_ u: VizUniforms, strength: Float) -> Double { -log(Double(u.beat / strength)) / 7 }

    /// Every song is played twice for the tests that take any: once as below, and once without the clock.
    private static var played: [String: Task<SongFrames, any Error>] = [:]

    private func played(_ song: TestSong, hasClock: Bool) async throws -> SongFrames {
        let key = "\(song.name), \(hasClock)"
        let task =
            Self.played[key]
            ?? Task {
                hasClock
                    ? try await SongFrames(song, seconds: 56, startsOver: [21.3, 37.77])
                    : try await SongFrames(song, seconds: 40, hasClock: false)
            }
        Self.played[key] = task
        return try await task.value
    }

    /// The beat is found, lost twice at no particular moment, and found again. Through all of that, a Pulse starts on a
    /// beat of the Count and nowhere else while there is a beat to go by, and on a Hit while there is none. Every visualizer
    /// tells the two apart by `clockConfidence`. On a new grid that comes with the first beat of the Count, and not before.
    @Test(arguments: TestSong.all)
    func aPulseStartsOnABeatOrElseOnAHit(song: TestSong) async throws {
        let played = try await played(song, hasClock: true)
        var (onBeats, onHits, passedOver) = ([] as [Double], [] as [Double], 0)
        var found = 0
        for (last, now) in played.steps {
            let (before, u) = (last.uniforms, now.uniforms)
            let isBeat = u.beats.rounded(.down) > before.beats.rounded(.down)
            #expect((u.beatStrength > 0) == (u.clockConfidence > 0), "\(now.time)")
            if u.clockConfidence > 0, before.clockConfidence == 0 {
                found += 1
                #expect(isBeat, "the Count isn't on the beat yet at \(now.time)")
            }
            guard u.beatHit == 1 else {
                #expect(u.beat <= before.beat, "it grew at \(now.time)")
                #expect(u.beatCount == before.beatCount)
                if u.clockConfidence > 0, isBeat {
                    // Left out, because it came too soon after the last.
                    let previous = try #require((onBeats + onHits).max())
                    #expect(now.time - previous < 0.34 + 0.02, "no Pulse at \(now.time)")
                }
                if u.clockConfidence > 0, u.kickHit == 1 { passedOver += 1 }
                continue
            }
            #expect(u.beatCount == before.beatCount + 1)
            if u.clockConfidence > 0 {
                #expect(isBeat, "no beat of the Count at \(now.time)")
                let since = age(u, strength: u.beatStrength)
                // As far into the beat as the Count is.
                #expect(abs(since - Double(u.beatPhase * 60 / u.bpm)) < 0.005)
                #expect(since < 1 / 60 + 0.001)
                onBeats.append(now.time - since)
            } else {
                #expect(u.kickHit == 1 && u.beat == 1, "neither a Hit nor a beat at \(now.time)")
                onHits.append(now.time)
            }
        }
        let starts = (onBeats + onHits).sorted()
        for (one, next) in zip(starts, starts.dropFirst()) { #expect(next - one >= 0.34 - 0.0005, "\(next)") }
        // All of it did happen.
        #expect(onBeats.count > 30 && onHits.count > 6, "\(onBeats.count) on beats, \(onHits.count) on Hits")
        #expect(found == 3 && passedOver > 10, "found \(found) times, \(passedOver) Hits without a Pulse")
        #expect(played.frames.contains { $0.uniforms.clockConfidence == 1 })
    }

    /// What ships does this with system audio.
    @Test(arguments: TestSong.all)
    func withoutAClockAPulseStartsOnAHitAtFullStrength(song: TestSong) async throws {
        let played = try await played(song, hasClock: false)
        var starts: [Double] = []
        for (last, now) in played.steps {
            let u = now.uniforms
            #expect(u.clockConfidence == 0)
            guard u.beatHit == 1 else {
                #expect(u.beat <= last.uniforms.beat)
                continue
            }
            #expect(u.kickHit == 1 && u.beat == 1)
            starts.append(now.time)
        }
        #expect(starts.count > 25)
        for (one, next) in zip(starts, starts.dropFirst()) { #expect(next - one >= 0.34 - 0.0005) }
    }

    /// `MADimFlashingLightsEnabled`.
    @Test(arguments: [true, false])
    func whereMacOSDimsFlashingLightsAPulseStartsAtAQuarter(hasClock: Bool) async throws {
        let song = TestSong(name: "house")
        let plain = try await SongFrames(song, seconds: 24, hasClock: hasClock)
        let dimmed = try await SongFrames(song, seconds: 24, hasClock: hasClock, dims: true)
        #expect(plain.frames.count == dimmed.frames.count)
        var strongest: Float = 0
        // How strong a Pulse is follows the energy, so each is held against the same one undimmed.
        for (one, other) in zip(plain.frames, dimmed.frames) {
            let (plain, dimmed) = (one.uniforms, other.uniforms)
            #expect(dimmed.beatHit == plain.beatHit)
            #expect(abs(dimmed.beat - plain.beat / 4) < 0.001, "\(one.time)")
            #expect(abs(dimmed.beatStrength - plain.beatStrength / 4) < 0.001, "\(one.time)")
            strongest = max(strongest, dimmed.beat)
        }
        #expect(strongest > 0.22 && strongest <= 0.25)
    }

    /// With the clock and without it, whatever the Pulse does.
    @Test(arguments: TestSong.all)
    func everyHitIsAKickHit(song: TestSong) async throws {
        var count = 0
        for hasClock in [true, false] {
            let played = try await played(song, hasClock: hasClock)
            for (last, now) in played.steps {
                #expect(now.uniforms.kick == now.snapshot.beat)
                // What the Analyzer calls a Hit: the Envelope is up by more than a quarter.
                let isHit = now.snapshot.beat > last.snapshot.beat + 0.25
                #expect(now.uniforms.kickHit == (isHit ? 1 : 0), "\(now.time)")
                if isHit { count += 1 }
            }
        }
        // The waltz has a bass drum once in a bar.
        #expect(count > (song.name == "waltz" ? 50 : 100))
    }

    // MARK: - Night Drive

    /// The clock begins without any confidence, and here it begins three times. A row of the road lights up on every Pulse,
    /// whether a Hit or a beat has set it off, and from the clock's first beat on the pink ones are those that begin a bar.
    @Test(arguments: TestSong.all)
    func nightDriveKnowsTheBarsAsSoonAsTheClockDoes(song: TestSong) async throws {
        let played = try await played(song, hasClock: true)
        var (ride, onBeats, onHits) = (NightRide(), 0, 0)
        for (_, now) in played.steps {
            let u = now.uniforms
            let frame = ride.advance(u)
            guard u.beatHit == 1 else { continue }
            #expect(frame.litLight[0] >= u.beat && u.beat > 0.1, "a dark row at \(now.time)")
            guard u.clockConfidence > 0 else {
                onHits += 1
                continue
            }
            #expect(frame.litFirst[0] == (u.beatInBar == 0 ? 1 : 0), "\(now.time)")
            onBeats += 1
        }
        #expect(onBeats > 30 && onHits > 6)
    }

    /// The Demo Track begins with a kick, and its map is there from the first moment. The Count can be anywhere by then, and
    /// takes a moment to get to a beat. A row that is as bright as `beatStrength` stayed dark until then, and a wave that is
    /// as old as `beatPhase` says was half gone when it began.
    @Test(arguments: [0, 0.3, 0.6, 0.9])
    func theFirstKickOfAKnownSongIsThereToSee(count: Double) throws {
        let url = try #require(DemoTrack.url), sound = try StereoSound(contentsOf: url)
        var (state, follower, composer) = (SongListener.State(), SongFollower(), FrameComposer())
        var (ride, chart, hits) = (NightRide(), PulsarChart(), 0)
        let (analyzer, start, block) = (AudioAnalyzer(), 1_000.0, Int(sound.rate / 60))
        // Two beats a second as long as there is no grid.
        for time in [start - 2 - count / 2, start] {
            follower.advance(
                to: time, hearing: AudioSnapshot(), of: .init(state: state, levels: HeardLevels()), most: 1)
        }
        state.song = 1
        state.known = KnownSong(
            try #require(SongMapper().bundledMap(of: url)), number: 1,
            at: SongPlace(position: 0, time: start),
            repeats: true)
        for frame in 0..<60 {
            let samples = sound.middle[frame * block..<(frame + 1) * block]
            let (began, now) = (Double(frame * block) / sound.rate, Double((frame + 1) * block) / sound.rate)
            samples.withUnsafeBufferPointer {
                analyzer.append($0.baseAddress!, count: block, sampleRate: sound.rate, at: start + began)
            }
            let snapshot = analyzer.latest(at: start + now)
            follower.advance(
                to: start + now, hearing: snapshot, of: .init(state: state, levels: HeardLevels()), most: 1)
            composer.advance(
                snapshot: snapshot, moment: follower.moment, time: Float(now), dt: Float(now - began),
                reduceMotion: false, music: nil)
            let u = composer.uniforms(
                tuning: VisualizerTuning(), descriptor: PulsarVisualizer.descriptor,
                resolution: SIMD2(1920, 1200), sinceBuild: 1)
            let (road, paper) = (ride.advance(u), chart.advance(u, beats: Double(u.beats), now: 0).frame)
            guard u.beatHit == 1 else { continue }
            if hits == 0 { #expect(now < 0.05 && u.beat == 1 && u.clockConfidence == 0) }
            hits += 1
            #expect(road.litLight[0] >= u.beat && paper.waveLight[0] > 0.9 * u.beat, "\(now)")
        }
        #expect(hits > 1 && follower.moment.isOnTheBeat)
    }

    // MARK: - While somebody listens

    /// `energy` counts the drums as well where somebody listens, so it is lower there, whether or not the beat is known yet.
    /// Four visualizers have less light where little goes on. When they went by the beat to tell which of the two it is, a
    /// loud song began in the dark, and music without a beat stayed there. Here each of them is as bright as if the beat had
    /// been known from the start.
    @Test(arguments: TestSong.all)
    func aSongIsNoDarkerBeforeItsBeatIsFound(song: TestSong) async throws {
        /// How bright each one is by what goes on, in every frame.
        func light(_ frames: [SongFrames.Frame], isKnown: Bool) -> [String: [Float]] {
            var (tunnel, church, hole, sea) = (RingFlight(), CathedralWalk(), HorizonFlight(), MedusaSmack())
            func tuned(_ frame: SongFrames.Frame, _ descriptor: VisualizerDescriptor) -> VizUniforms {
                var u = frame.uniforms
                for option in descriptor.options {
                    u.setParameter(option.slot, to: Float(option.defaultValue))
                }
                if isKnown { u.clockConfidence = max(u.clockConfidence, VizUniforms.leastConfidence) }
                return u
            }
            var light: [String: [Float]] = [:]
            for frame in frames {
                let u = tuned(frame, TunnelVisualizer.descriptor)
                light["tunnel", default: []].append(
                    tunnel.advance(u, wave: u.paletteWave).rings.map(\.thickness).min() ?? 0)
                light["cathedral", default: []].append(
                    church.advance(tuned(frame, CathedralVisualizer.descriptor)).glow)
                light["event horizon", default: []].append(
                    hole.advance(tuned(frame, EventHorizonVisualizer.descriptor)).glow)
                let v = tuned(frame, MedusaVisualizer.descriptor)
                let dyes = MedusaDyes(isOwn: true, own: MedusaVisualizer.colors, palette: v.paletteWave)
                light["medusa", default: []].append(sea.advance(v, frame.snapshot.bands, dyes).frame.light)
            }
            return light
        }
        let played = try await played(song, hasClock: true)
        #expect(played.frames.allSatisfy { $0.uniforms.listens == 1 })
        let found = try #require(played.frames.firstIndex { $0.uniforms.clockConfidence > 0 })
        #expect(found > 4 * 60)
        let frames = Array(played.frames[..<(found + 3 * 60)])
        let (light, known) = (light(frames, isKnown: false), light(frames, isKnown: true))
        for (name, light) in light {
            let known = try #require(known[name])
            for index in light.indices where index > 2 * 60 {
                #expect(
                    abs(light[index] - known[index]) < 0.15 * max(known[index], 0.2),
                    "\(name) at \(frames[index].time): \(light[index]), \(known[index]) with a beat")
            }
        }
    }

    /// Where nobody listens there is nothing but the loudness, and they are told.
    @Test func whereNobodyListensTheyAreTold() async throws {
        let played = try await played(TestSong(name: "house"), hasClock: false)
        #expect(played.frames.allSatisfy { $0.uniforms.listens == 0 })
    }

    // MARK: - Bars

    /// Three beats to a bar. Everybody would see that a visualizer counts to four. `beatInBar` says it for the beat that
    /// is playing, and the shaders' `inBar` for any near it.
    @Test func inAWaltzTheBarsAreWhereTheyAre() async throws {
        let song = TestSong(name: "waltz")
        let truth = try song.truth()
        // The number of each beat in its bar, from where the bar lines are.
        let inBar = truth.beats.map { beat in
            let bar = truth.bars.last { $0 <= beat + 0.001 } ?? 0
            return truth.beats.count { $0 > bar - 0.001 && $0 < beat - 0.001 }
        }
        #expect(Set(inBar) == [0, 1, 2])
        let played = try await SongFrames(song, seconds: 72)
        var (questions, expected) = ([] as [(u: VizUniforms, x: Float)], [] as [(time: Double, place: Int)])
        var beats = 0
        // The clock needs some Readings to find out how long a bar is. It takes this one for four and for six beats at first,
        // and the last beat with a wrong place is at 12.4 s.
        for (last, now) in played.steps where now.time > 14 {
            let u = now.uniforms
            guard u.beats.rounded(.down) > last.uniforms.beats.rounded(.down) else { continue }
            let start = now.time - Double(u.beatPhase * 60 / u.bpm)
            let number = try #require(
                truth.beats.indices.min { abs(truth.beats[$0] - start) < abs(truth.beats[$1] - start) })
            #expect(abs(truth.beats[number] - start) < 0.035)
            #expect(u.beatsPerBar == 3)
            #expect(Int(u.beatInBar) == inBar[number], "\(now.time)")
            #expect(abs(u.barPhase - (u.beatInBar + u.beatPhase) / 3) < 1e-5)
            beats += 1
            for step in -9...9 where inBar.indices.contains(number + step) {
                questions.append((u, u.beats.rounded(.down) + Float(step)))
                expected.append((now.time, inBar[number + step]))
            }
        }
        #expect(beats > 110)
        let answers = try SharedShader.answers("float4(inBar(u, x), 0, 0, 0)", questions)
        for (answer, expected) in zip(answers, expected) {
            #expect(abs(answer.x - Float(expected.place)) < 0.001, "\(expected.time)")
        }
    }
}
