import AVFAudio
import Accelerate
import Foundation
import Testing

@testable import Synesthia

/// One of the songs in `SynesthiaTests/Songs`, which a script wrote, so everything about it is known. See
/// scripts/songs/README.md.
nonisolated struct TestSong: CustomTestStringConvertible {
    let name: String
    static let all = ["house", "drum-and-bass", "waltz"].map(TestSong.init)
    /// In those the right channel is the left one, 5 ms later. In this one every instrument has a place between left and
    /// right. It isn't one of `all`, because to anybody who counts beats it has nothing new to say.
    static let stereo = TestSong(name: "stereo")
    var testDescription: String { name }

    /// Where things are in it, in seconds.
    struct Truth: Decodable {
        let beats: [Double]
        let bars: [Double]
        let drops: [Double]
    }

    func truth() throws -> Truth { try decode("truth") }
    /// One for every second, about the last 16 seconds each. They were taken from this very sound.
    func readings() throws -> [StoredReading] { try decode("readings") }
    /// What Music Understanding said about all of it.
    func analysis() throws -> SongAnalysis { try decode("analysis") }
    /// The Song Map that the app makes of that.
    func map() throws -> SongMap {
        let sound = try MonoFile(file())
        return try #require(
            SongMapper.map(of: analysis(), levels: SongMapper.levels(of: sound), length: sound.length))
    }
    /// What scripts/songs/first_play.py makes of those: a column for each value, 60 times a second.
    func firstPlay() throws -> [String: [Double]] {
        let columns: [String: [String: [Double]]] = try decode("first")
        return try #require(columns["firstPlay"])
    }

    /// Its sound, as one channel. The last bit isn't the same in every run, so compare what comes of it with some
    /// tolerance.
    func sound() throws -> (samples: [Float], rate: Double) {
        let sound = try StereoSound(contentsOf: file())
        return (sound.middle, sound.rate)
    }

    func decode<Value: Decodable>(_ what: String) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(contentsOf: url("-\(what)", "json")))
    }

    func file() throws -> URL { try url("", "m4a") }

    private func url(_ suffix: String, _ type: String) throws -> URL {
        try #require(Bundle(for: Here.self).url(forResource: name + suffix, withExtension: type))
    }

    private final class Here {}
}

/// A whole file with two channels, read the way the app reads it.
nonisolated struct StereoSound {
    let left: [Float]
    let right: [Float]
    /// What a mono speaker would play.
    let middle: [Float]
    let rate: Double

    init(contentsOf url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        try #require(file.processingFormat.channelCount == 2)
        let channels = try #require(buffer.floatChannelData)
        left = Array(UnsafeBufferPointer(start: channels[0], count: Int(buffer.frameLength)))
        right = Array(UnsafeBufferPointer(start: channels[1], count: Int(buffer.frameLength)))
        middle = vDSP.multiply(0.5, vDSP.add(left, right))
        rate = file.processingFormat.sampleRate
    }
}

/// Whether what lies next to each song is still about that song. scripts/songs/make.sh writes all of it at once,
/// and a new song next to old Readings would make every test of the Beat Clock lie.
struct SongTests {
    /// An AAC file begins with samples that aren't part of the sound. If a decoder ever leaves them in, every beat
    /// comes 48 ms late, which is just enough to call a good clock wrong.
    @Test(arguments: TestSong.all + [.stereo])
    func theSoundBeginsOnTheFirstBeat(song: TestSong) throws {
        let (samples, rate) = try song.sound()
        let first = try #require(samples.firstIndex { abs($0) > 0.1 })
        #expect(try abs(Double(first) / rate - #require(song.truth().beats.first)) < 0.01)
    }

    @Test(arguments: TestSong.all + [.stereo])
    func theFirstPlayGoesToTheEndOfTheSound(song: TestSong) throws {
        let (samples, rate) = try song.sound()
        let frames = Int(Double(samples.count) / rate * 60)
        let columns = try song.firstPlay()
        #expect(columns.count == 17)
        for (name, values) in columns { #expect(abs(values.count - frames) <= 1, "\(name)") }
    }

    /// In its break the lowest note of the chord is on the left and the highest on the right. They are still there when
    /// the sound has gone the way of everything that the Mac plays.
    @Test func inTheStereoSongLeftAndRightAreNotTheSame() async throws {
        let file = try StereoSound(contentsOf: TestSong.stereo.file())
        let analyzer = AudioAnalyzer()
        let feed = TapFeed(intake: SoundIntake(analyzer: analyzer))
        feed.setRate(file.rate)
        // A minor, in the break.
        let first = Int(49 * file.rate)
        let sound = (first..<first + 512 * 60).flatMap { [file.left[$0], file.right[$0]] }
        for block in 0..<60 {
            let samples = Array(sound[(1_024 * block)..<(1_024 * (block + 1))])
            feed.write(samples, channels: 2, at: 1_000 + Double(512 * block) / file.rate)
            await feed.settle()
        }
        let stereo = analyzer.latest(at: 1_000 + 512 * 60 / file.rate).stereo
        #expect(stereo.flatMap { [$0.x, $0.y] } == Array(sound.suffix(8_192)))
        func loudness(of frequency: Double, _ side: KeyPath<SIMD2<Float>, Float>) -> Double {
            var sum = SIMD2<Double>.zero
            for (index, sample) in stereo.enumerated() {
                let angle = 2 * .pi * frequency * Double(index) / file.rate
                // Softly at both ends, or the other notes would get into it.
                let window = 1 - cos(2 * .pi * Double(index) / Double(stereo.count))
                sum += window * Double(sample[keyPath: side]) * SIMD2(cos(angle), sin(angle))
            }
            return (sum * sum).sum().squareRoot()
        }
        #expect(loudness(of: 220, \.x) > 5 * loudness(of: 220, \.y))
        #expect(loudness(of: 329.63, \.y) > 5 * loudness(of: 329.63, \.x))
    }

    /// Every beat of a Reading is one of the song's. Drum and bass gets only every second one, which is as good.
    @Test(arguments: TestSong.all + [.stereo])
    func theReadingsHearItsBeats(song: TestSong) throws {
        let truth = try song.truth()
        let reading = try #require(song.readings().first { $0.end == 30 })
        #expect(reading.start == 14)
        #expect(reading.beats.count > 15)
        for beat in reading.beats {
            #expect(truth.beats.contains { abs($0 - beat) < 0.035 }, "\(beat)")
        }
    }

    @Test(arguments: TestSong.all + [.stereo])
    func theDropsAreHeardAndNothingElseIs(song: TestSong) throws {
        let since = try #require(song.firstPlay()["since_drop"])
        let heard = since.indices.dropFirst().filter { since[$0] < since[$0 - 1] }.map { Double($0) / 60 }
        let drops = try song.truth().drops
        #expect(heard.count == drops.count)
        for (heard, drop) in zip(heard, drops) { #expect(heard - drop > 0 && heard - drop < 0.12) }
    }
}
