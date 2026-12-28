import Foundation
import Metal
import Testing

@testable import Synesthia

/// Tests for the music of the last 32 beats, as the GPU gets to see it. What they play is a tone that goes up
/// steadily, so every moment has a value of its own and it is known what has to stand where.
@MainActor
@Suite(.takesTurns)
struct MusicTexturesTests {

    /// The value of every band at a moment: 0 at the start and 1 after 64 beats, and a bit more in the higher bands.
    private static func tone(_ beats: Double, _ band: Int = 0) -> Float {
        Float(beats / 64) + Float(band) / 256
    }

    private static func hearing(_ beats: Double) -> AudioSnapshot {
        var snapshot = AudioSnapshot()
        snapshot.bands = snapshot.bands.indices.map { tone(beats, $0) }
        return snapshot
    }

    /// Takes in a frame of a song whose beat is known, so it goes by the Count alone.
    private static func take(_ snapshot: AudioSnapshot, at beats: Double, into music: MusicTextures) {
        var moment = SongMoment()
        (moment.beats, moment.hasGrid) = (beats, true)
        music.advance(to: moment, hearing: snapshot, passed: 0)
    }

    private static func music() throws -> MusicTextures {
        try MusicTextures(device: #require(MetalRenderContext.shared).device)
    }

    /// The row for a sixteenth, counted from the first frame.
    private static func row(_ sixteenth: Int, of music: MusicTextures) -> [Float] {
        let row = ((sixteenth % MusicTextures.rows) + MusicTextures.rows) % MusicTextures.rows
        var texels = [Float16](repeating: 0, count: AudioSnapshot.bandCount)
        music.past.getBytes(
            &texels, bytesPerRow: texels.count * 2, from: MTLRegionMake2D(0, row, texels.count, 1),
            mipmapLevel: 0)
        return texels.map(Float.init)
    }

    /// A song at 176 beats a minute, drawn 30 times a second: every other frame has a sixteenth to itself, and
    /// the next one two. All of them have what was to be heard then.
    @Test(arguments: [30.0, 60, 120])
    func noRowIsLeftOut(rate: Double) throws {
        let music = try Self.music()
        let perFrame = 176 / 60 / rate
        var beats = 0.0
        while beats < 40 {
            Self.take(Self.hearing(beats), at: beats, into: music)
            beats += perFrame
        }
        let last = Int(beats * 16) - 2
        for sixteenth in (last - 511)...last {
            let row = Self.row(sixteenth, of: music)
            // A row is written in the first frame that is past its beginning.
            let off = row[0] - Self.tone(Double(sixteenth) / 16)
            #expect((-0.001...Float(perFrame / 64) + 0.001).contains(off), "\(sixteenth) is off by \(off)")
            #expect(abs(row[63] - row[0] - 63.0 / 256) < 0.002)
        }
    }

    /// A row stays as it was written, for as long as anybody can see it.
    @Test func aRowIsWrittenOnce() throws {
        let music = try Self.music()
        Self.take(Self.hearing(10), at: 10, into: music)
        let first = Self.row(0, of: music)
        #expect(first[0] > 0.1)
        for beats in stride(from: 10.01, to: 41.9, by: 0.03) {
            Self.take(Self.hearing(beats), at: beats, into: music)
            #expect(Self.row(0, of: music) == first)
        }
    }

    /// The frames that the GPU is still busy with are a few behind. Nothing that they can ask for is written to.
    @Test func whatIsWrittenIsNeverInReach() throws {
        let music = try Self.music()
        for beats in stride(from: 0.0, to: 40, by: 1 / 16) {
            Self.take(Self.hearing(beats), at: beats, into: music)
        }
        let before = (0..<512).map { Self.row(639 - $0, of: music) }
        for beats in stride(from: 40.0, to: 41, by: 1 / 16) {
            Self.take(AudioSnapshot(), at: beats, into: music)
        }
        #expect((0..<512).map { Self.row(639 - $0, of: music) } == before)
    }

    /// In silence the past fills up with it.
    @Test func silenceIsRowsOfNothing() throws {
        let music = try Self.music()
        Self.take(Self.hearing(64), at: 5, into: music)
        for beats in stride(from: 5.0, to: 38, by: 1 / 30) {
            Self.take(AudioSnapshot(), at: beats, into: music)
        }
        for sixteenth in (33 * 16 - 512)..<(33 * 16 - 2) {
            #expect(Self.row(sixteenth, of: music).allSatisfy { $0 == 0 })
        }
    }

    /// The window was hidden for a while, and the Count went on. There is neither a hole nor a smear: what was heard
    /// last stands right behind what is heard now.
    @Test(arguments: [500.0, 41.5])
    func afterAGapThePastGoesOn(to beats: Double) throws {
        let music = try Self.music()
        for beats in stride(from: 0.0, through: 40, by: 1 / 16) {
            Self.take(Self.hearing(beats), at: beats, into: music)
        }
        let before = (0..<511).map { Self.row(640 - $0, of: music) }
        Self.take(Self.hearing(64), at: beats, into: music)
        #expect(abs(Self.row(641, of: music)[0] - 1) < 0.001)
        #expect((0..<511).map { Self.row(640 - $0, of: music) } == before)
        #expect(music.beats == 40 + 1.0 / 16)
    }

    /// Where only the Hits lead, the Count stops short of a beat until the next one comes, and that can take two
    /// seconds. What is heard meanwhile isn't lost, and what was heard before moves on.
    @Test func thePastGoesOnWhileTheCountWaits() throws {
        let music = try Self.music()
        var moment = SongMoment()
        // At 90 BPM, so a second is a beat and a half.
        moment.period = 2.0 / 3
        for frame in 0...600 {
            // The Count makes a step every second and rests in between.
            moment.beats = Double(frame / 60) + 0.95
            music.advance(to: moment, hearing: Self.hearing(Double(frame) / 40), passed: 1.0 / 60)
        }
        #expect(abs(music.beats - 15) < 0.05)
        let ago: [Float] = [0, 0.5, 1, 2.2, 7, 12.9]
        let answers = try SharedShader.answers(
            "bandAgo(past, now, 0.0, x)", ago.map { (VizUniforms(), $0) }, music: music)
        for (ago, answer) in zip(ago, answers) {
            #expect(abs(answer.x - Self.tone(15 - 1.0 / 16 - Double(ago))) < 0.002, "\(ago) beats ago")
        }
    }

    /// Half a sixteenth between the last row and the first one of the circle is halfway between them too.
    @Test func theCircleHasNoSeam() throws {
        let music = try Self.music()
        let last = 69.5
        for beats in stride(from: 0.0, through: last, by: 1 / 16) {
            Self.take(Self.hearing(beats), at: beats, into: music)
        }
        #expect(music.now == Float(music.beats - 64))
        let places = stride(from: 0.0, to: 12, by: 1 / 32).map { Float($0) }
        let answers = try SharedShader.answers(
            "bandAgo(past, now, 0.0, x)", places.map { (VizUniforms(), $0) }, music: music)
        for (ago, answer) in zip(places, answers) {
            let heard = Self.tone(last - 1.0 / 16 - Double(ago))
            #expect(abs(answer.x - heard) < 0.002, "\(ago) beats ago")
        }
    }

    /// What the helper in Shared.h says stands where is what was heard then: at every phase of a beat, in every
    /// band, up to 32 beats back, and also when the circle has gone around a few times.
    @Test(arguments: [0.0, 192])
    func theShaderFindsWhatWasHeard(after start: Double) throws {
        let music = try Self.music()
        for beats in stride(from: 0.0, to: start, by: 1) {
            Self.take(AudioSnapshot(), at: beats, into: music)
        }
        // The last frame falls between two rows.
        let now = 40 + 5.7 / 16
        for beats in Array(stride(from: 0.0, to: now, by: 1 / 16)) + [now] {
            Self.take(Self.hearing(beats), at: start + beats, into: music)
        }
        #expect(abs(music.beats - start - now) < 1e-9)
        let questions = [(0.0, 0), (0, 63), (0.37, 10), (4, 31), (31.5, 63), (31.9, 0)]
        for (ago, band) in questions {
            let expression = "bandAgo(past, now, \(Double(band) / 63), x)"
            let answer = try #require(
                SharedShader.answers(expression, [(VizUniforms(), Float(ago))], music: music).first)
            #expect(
                abs(answer.x - Self.tone(now - 1.0 / 16 - ago, band)) < 0.002,
                "band \(band), \(ago) beats ago")
        }
        // Farther back than there is anything, it stays at the oldest.
        let far = try SharedShader.answers(
            "bandAgo(past, now, 0.0, x)", [(VizUniforms(), 32), (VizUniforms(), 500)], music: music)
        #expect(far[0] == far[1])
        #expect(abs(far[0].x - Self.tone(now - 32)) < 0.003)
    }

    @Test func theWaveformIsAllOfTheNewestSamples() throws {
        let music = try Self.music()
        var snapshot = AudioSnapshot()
        for turn in 1...20 {
            snapshot.samples = snapshot.samples.indices.map { sin(Float($0 * turn) / 40) }
            Self.take(snapshot, at: 1, into: music)
        }
        let places = [0, 1, 500, 1023]
        let answers = try SharedShader.answers(
            "sampleAt(wave, x)", places.map { (VizUniforms(), Float($0) / 1023) }, music: music)
        for (place, answer) in zip(places, answers) {
            #expect(abs(answer.x - snapshot.samples[place]) < 0.002)
        }
    }

    /// The shaders get left in x and right in y, by how long ago it was.
    @Test func bothChannelsAreInTheOrderInWhichTheyWereHeard() throws {
        let music = try Self.music()
        var snapshot = AudioSnapshot()
        // More of them than there are turns.
        for turn in 1...20 {
            snapshot.stereo = snapshot.stereo.indices.map {
                SIMD2(sin(Float($0 * turn) / 300), Float($0) / 4_096)
            }
            Self.take(snapshot, at: 1, into: music)
        }
        let ago = [0, 1, 700, 4_000, 4_095]
        let answers = try SharedShader.answers(
            "float4(stereoAgo(stereo, x), 0.0, 0.0)", ago.map { (VizUniforms(), Float($0)) }, music: music)
        for (ago, answer) in zip(ago, answers) {
            let sample = snapshot.stereo[4_095 - ago]
            #expect(abs(answer.x - sample.x) < 0.002 && abs(answer.y - sample.y) < 0.002, "\(ago)")
        }
    }

    /// The GPU is up to three frames behind, and each of them keeps the waveform it was made with.
    @Test func theLastWaveformsStayAsTheyAre() throws {
        let music = try Self.music()
        let waves = (0..<4).map { turn in
            var snapshot = AudioSnapshot()
            snapshot.samples = snapshot.samples.map { _ in Float(turn) }
            snapshot.stereo = snapshot.stereo.map { _ in SIMD2(Float(turn), -Float(turn)) }
            Self.take(snapshot, at: 1, into: music)
            return (music.wave, music.stereo)
        }
        for (turn, (wave, stereo)) in waves.enumerated() {
            var texel: Float16 = -1
            wave.getBytes(&texel, bytesPerRow: 2048, from: MTLRegionMake2D(700, 0, 1, 1), mipmapLevel: 0)
            #expect(texel == Float16(turn))
            var pair: [Float16] = [-1, 1]
            stereo.getBytes(
                &pair, bytesPerRow: 16_384, from: MTLRegionMake2D(3_000, 0, 1, 1), mipmapLevel: 0)
            #expect(pair == [Float16(turn), -Float16(turn)])
        }
    }

    /// One bad sample would stand in the picture for 32 beats.
    @Test func whatIsNotANumberIsSilence() throws {
        let music = try Self.music()
        var snapshot = Self.hearing(64)
        snapshot.bands[3] = .nan
        snapshot.samples[7] = .infinity
        snapshot.stereo[4_000] = SIMD2(.nan, 0.5)
        Self.take(snapshot, at: 2, into: music)
        #expect(Self.row(0, of: music)[3] == 0)
        #expect(Self.row(0, of: music)[4] > 0.9)
        #expect(
            try SharedShader.answers("sampleAt(wave, x)", [(VizUniforms(), 7.0 / 1023)], music: music) == [
                .zero
            ])
        let pair = "float4(stereoAgo(stereo, x), 0.0, 0.0)"
        #expect(
            try SharedShader.answers(pair, [(VizUniforms(), 95)], music: music) == [SIMD4(0, 0.5, 0, 0)])
    }
}
