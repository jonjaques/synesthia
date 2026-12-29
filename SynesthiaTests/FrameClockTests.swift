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
    /// beat of the Count and nowhere else while there is a beat to go by, and on a Hit while there is none. On a new grid
    /// that begins with the first beat of the Count, and not before.
    @Test(arguments: TestSong.all)
    func aPulseStartsOnABeatOrElseOnAHit(song: TestSong) async throws {
        let played = try await played(song, hasClock: true)
        var (onBeats, onHits, passedOver) = ([] as [Double], [] as [Double], 0)
        var hasBeatOnGrid = false
        for (last, now) in played.steps {
            let (before, u) = (last.uniforms, now.uniforms)
            let isBeat = u.beats.rounded(.down) > before.beats.rounded(.down)
            hasBeatOnGrid = u.clockConfidence > 0 && (hasBeatOnGrid || isBeat)
            if hasBeatOnGrid { #expect(u.beatStrength > 0, "nothing goes by the beat at \(now.time)") }
            guard u.beatHit == 1 else {
                #expect(u.beat <= before.beat, "it grew at \(now.time)")
                #expect(u.beatCount == before.beatCount)
                if u.beatStrength > 0, isBeat {
                    // Left out, because it came too soon after the last.
                    let previous = try #require((onBeats + onHits).max())
                    #expect(now.time - previous < 0.34 + 0.02, "no Pulse at \(now.time)")
                }
                if u.beatStrength > 0, u.kickHit == 1 { passedOver += 1 }
                continue
            }
            #expect(u.beatCount == before.beatCount + 1)
            if u.beatStrength > 0 {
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
        #expect(passedOver > 10, "\(passedOver) Hits without a Pulse")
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

    /// The clock begins without any confidence, and here it begins three times. From its first beat on, a row of the road
    /// lights up on every Pulse, and the pink ones are those on the first beat of a bar.
    @Test(arguments: TestSong.all)
    func nightDriveKnowsTheBarsAsSoonAsTheClockDoes(song: TestSong) async throws {
        let played = try await played(song, hasClock: true)
        var (ride, lit) = (NightRide(), 0)
        for (_, now) in played.steps {
            let u = now.uniforms
            let frame = ride.advance(u)
            guard u.beatHit == 1, u.beatStrength > 0 else { continue }
            #expect(u.clockConfidence > 0)
            #expect(frame.litFirst[0] == (u.beatInBar == 0 ? 1 : 0), "\(now.time)")
            lit += 1
        }
        #expect(lit > 30)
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
