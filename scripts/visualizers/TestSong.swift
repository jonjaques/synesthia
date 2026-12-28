import AVFAudio
import CryptoKit
import Foundation

/// A third of the spectrum, for `Filters.cut`.
nonisolated enum Third: Int, CaseIterable {
    case bass, middle, treble
}

/// One of the songs in `SynesthiaTests/Songs`: its sound, and what a script knows about it because it wrote it.
///
/// Everything here is worked out from the file, so two runs hear the same.
final class TestSong {
    let name: String
    /// The true beats and Drops, in seconds.
    let beats: [Double]
    let drops: [Double]
    /// Seconds from one beat to the next.
    let period: Double
    /// The same in two runs that heard the same.
    let fingerprint: String

    private let sound: [Float]
    private let rate: Double
    /// What Music Understanding has said about it, second by second and as a whole.
    private let readings: [StoredReading]
    private let analysis: SongAnalysis
    private var heard: [String: Hearing] = [:]
    private var timelines: [Timeline.Kind: Timeline] = [:]

    init(_ name: String) throws {
        self.name = name
        let folder = Repository.root.appending(path: "SynesthiaTests/Songs")
        (sound, rate) = try Self.decode(folder.appending(path: "\(name).m4a"))
        fingerprint = sound.withUnsafeBytes { SHA256.hash(data: $0) }.prefix(4)
            .map { String(format: "%02x", $0) }.joined()

        struct Truth: Decodable {
            let beats: [Double]
            let drops: [Double]
        }
        func known<Value: Decodable>(_ what: String) throws -> Value {
            let json = try Data(contentsOf: folder.appending(path: "\(name)-\(what).json"))
            return try JSONDecoder().decode(Value.self, from: json)
        }
        let truth: Truth = try known("truth")
        (beats, drops) = (truth.beats, truth.drops)
        period = (truth.beats[20] - truth.beats[4]) / 16
        readings = try known("readings")
        analysis = try known("analysis")
    }

    /// The sound of a file, as one channel.
    ///
    /// On a thread of its own, because what Apple's AAC decoder returns depends on where the stack is. In every
    /// fourth process or so the main thread's begins at another multiple of 16 bytes. Then the last bit of half
    /// the samples is different, and Nebula's particles go somewhere else. A new thread's stack always begins at
    /// the same one.
    private static func decode(_ url: URL) throws -> ([Float], Double) {
        nonisolated(unsafe) var result: Result<([Float], Double), any Error>?
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            result = Result { try read(url) }
            done.signal()
        }
        done.wait()
        return try result!.mapError { Complaint("Can't read \(url.path). \($0)") }.get()
    }

    nonisolated private static func read(_ url: URL) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let channels = Int(file.processingFormat.channelCount)
        let sound = (0..<Int(buffer.frameLength)).map { frame in
            (0..<channels).reduce(0) { $0 + buffer.floatChannelData![$1][frame] } / Float(channels)
        }
        return (sound, file.processingFormat.sampleRate)
    }

    /// What the Analyzer says about it. To compare a song with one that lacks a third of its spectrum, neither
    /// may be normalized, or the one without bass gets more of everything else.
    func hearing(without third: Third? = nil, normalized: Bool = true) -> Hearing {
        let key = "\(third?.rawValue ?? -1) \(normalized)"
        if let known = heard[key] { return known }
        let sound = third.map { Filters.cut($0.rawValue, from: sound, rate: rate) } ?? sound
        let hearing = Hearing(sound, rate: rate, normalized: normalized)
        heard[key] = hearing
        return hearing
    }

    /// Where the app says the music is. It hears the whole song, also where a visualizer is drawn from one without
    /// a third of its spectrum: a difference should come from the bands and not from the beat.
    func timeline(_ kind: Timeline.Kind) throws -> Timeline {
        if let known = timelines[kind] { return known }
        func play(with map: SongMap? = nil) -> Timeline {
            Timeline(sound, rate: rate, readings: readings, map: map, hearing: hearing())
        }
        let timeline =
            switch kind {
            case .clock: play()
            case .strongest: try self.timeline(.clock).strongest
            case .map: try play(with: map())
            case .strongestWithMap: try self.timeline(.map).strongest
            case .hits: Timeline(hits: hearing(), seconds: Double(sound.count) / rate)
            }
        timelines[kind] = timeline
        return timeline
    }

    /// The Song Map that the app makes of what Music Understanding has said about the whole song.
    private func map() throws -> SongMap {
        let sound = DecodedSound(sound, rate: rate)
        let levels = try SongMapper.levels(of: sound)
        guard let map = SongMapper.map(of: analysis, levels: levels, length: sound.length) else {
            throw Complaint("The app makes no Song Map of \(name).")
        }
        return map
    }

    /// How many beats there have been at a moment, by the song and not by the picture.
    func beat(at time: Double) -> Double {
        let next = beats.firstIndex { $0 > time } ?? beats.count - 1
        let last = max(next - 1, 0)
        return Double(last) + (time - beats[last]) / period
    }

    /// Seconds since the last Drop. A thousand before the first one.
    func sinceDrop(at time: Double) -> Double {
        drops.last { $0 <= time }.map { time - $0 } ?? 1000
    }
}

/// The samples that a `TestSong` has already, for `SongMapper`. The app's own `MonoFile` would decode the file again, and
/// not always to the same bits.
nonisolated private final class DecodedSound: WholeSound, @unchecked Sendable {
    let rate: Double
    let length: Double
    private var rest: ArraySlice<Float>

    init(_ sound: [Float], rate: Double) {
        (rest, self.rate, length) = (sound[...], rate, Double(sound.count) / rate)
    }

    func next() -> [Float]? {
        let second = rest.prefix(Int(rate))
        rest = rest.dropFirst(second.count)
        return second.isEmpty ? nil : Array(second)
    }
}

/// Everything an `AudioAnalyzer` says about a piece of sound, from beginning to end.
nonisolated struct Hearing: Sendable {
    /// One for each of its passes, and how long the sound between two of them is.
    private let snapshots: [AudioSnapshot]
    private let hop: Double

    init(_ sound: [Float], rate: Double, normalized: Bool) {
        let hop = Double(Self.block) / rate
        let analyzer = AudioAnalyzer()
        analyzer.setAutoGainEnabled(normalized)
        snapshots = sound.withUnsafeBufferPointer { sound in
            (0..<sound.count / Self.block).map { pass in
                analyzer.append(
                    sound.baseAddress! + pass * Self.block, count: Self.block, sampleRate: rate,
                    at: Double(pass) * hop)
                return analyzer.latest(at: Double(pass + 1) * hop)
            }
        }
        self.hop = hop
    }

    /// As much sound as sets off one pass, and what the tap asks macOS for.
    private static let block = 1024

    /// The newest snapshot there is at a moment.
    func snapshot(at time: Double) -> AudioSnapshot {
        let passes = Int(time / hop)
        return passes > 0 ? snapshots[min(passes, snapshots.count) - 1] : AudioSnapshot()
    }

    /// Nothing to hear, for as long as anybody listens.
    static let silence = Hearing([Float](repeating: 0, count: 20 * 48_000), rate: 48_000, normalized: true)
}

/// Where things are.
nonisolated enum Repository {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let output = root.appending(path: "build/visualizers")
    /// This program, with its shaders next to it. `build.sh` puts them into `output`, and a run copies them.
    static let tool = Bundle.main.executableURL!.deletingLastPathComponent()
}
