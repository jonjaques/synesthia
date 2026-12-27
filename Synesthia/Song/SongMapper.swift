import AVFAudio
import Accelerate
import CoreMedia
import Foundation
import MusicUnderstanding

/// Makes the Song Map of a file. A song of three minutes takes about two seconds.
nonisolated struct SongMapper: Sendable {
    /// In seconds. A longer one is a DJ set or a book, and would take half a gigabyte of memory.
    static let longest = 15 * 60.0
    /// What a bundled map has at the end of its name, which otherwise is that of its song.
    static let suffix = "songmap"

    var analyst: any SongAnalyst = MusicUnderstandingAnalyst()
    /// Where the app is, with the songs that it brings along.
    var app = Bundle.main.bundlePath

    /// Makes a new one, even if the app brings one along for this song: ask `bundledMap(of:)` first. Nil if the file is
    /// too long or can't be read, and if Music Understanding refuses it or finds no beat. Then the Beat Clock has to do.
    @concurrent
    func map(of file: URL) async -> SongMap? {
        guard let sound = try? MonoFile(file), sound.length <= Self.longest,
            let analysis = try? await analyst.analyze(file), !Task.isCancelled,
            let levels = try? Self.levels(of: sound),
            // It also hears beats in silence.
            levels.loudness(from: 0, to: sound.length) > Energy.silence
        else { return nil }
        return Self.map(of: analysis, levels: levels, length: sound.length)
    }

    /// A song that comes with the app can have its map next to it. Reading it takes less than a millisecond, so nobody
    /// has to go to the background for it.
    func bundledMap(of file: URL) -> SongMap? {
        // Nobody else's. What lies next to a song of yours could be anything.
        guard file.path.hasPrefix(app + "/") else { return nil }
        let place = file.deletingPathExtension().appendingPathExtension(Self.suffix)
        return (try? Data(contentsOf: place)).flatMap { try? SongMap(propertyList: $0) }
    }

    static func levels(of sound: any WholeSound) throws -> Levels {
        var (levels, meter, position) = (Levels(), LevelMeter(rate: sound.rate), 0.0)
        while let block = try sound.next() {
            let steps = meter.measure(block, count: block.count)
            position += Double(block.count) / sound.rate
            levels.append(steps, rate: meter.stepRate, until: position - meter.waiting)
        }
        return levels
    }

    // MARK: - The rules

    /// `levels` are those of the whole song, and its time begins at 0.
    static func map(of analysis: SongAnalysis, levels: Levels, length: Double) -> SongMap? {
        let beats = beats(of: analysis, length: length)
        // A few beats can be found in anything.
        guard beats.count >= 8 else { return nil }
        let lines = bars(analysis.bars, on: beats)
        let isLine = Set(lines)
        let ends = beats.dropFirst() + [min(2 * beats[beats.count - 1] - beats[beats.count - 2], length)]
        let drops = drops(from: beats, to: Array(ends), levels: levels) { beat in
            let next = lines.firstIndex(notBefore: beat + 1) ?? lines.count
            let bar = max(min(next, lines.count - 1), 1)
            return (lines.count > 1 ? lines[bar] - lines[bar - 1] : 4, isLine.contains(beat))
        }
        let bars = lines.map { beats[$0] }
        let sections = sections(
            analysis.sections, drops: drops.map { beats[$0.beat] }, on: bars, length: length)
        return SongMap(
            length: length, beats: beats, bars: bars, sections: sections, drops: drops.map { beats[$0.beat] },
            builds: drops.map { beats[$0.build] }, playing: analysis.playing,
            loudness: zip(beats, ends).map { Float(levels.loudness(from: $0, to: $1)) })
    }

    /// Those within the sound, and no more than three in a second. More pulses than that would be flashing, and the count
    /// couldn't keep up. A part that is faster loses every second one of its beats.
    private static func beats(of analysis: SongAnalysis, length: Double) -> [Double] {
        // It goes on counting while the last note fades. And a loop is cut on a beat, which it can hear at the end of the
        // file. That one is the first of the next round, and would come twice.
        let heard = analysis.beats.filter { $0 >= 0 }
        let end = length + min((heard.first ?? 0) - 0.1, 0)
        var beats: [Double] = []
        for beat in heard where beat < end && beat > (beats.last ?? -1) + 0.1 { beats.append(beat) }
        guard beats.count > 4 else { return beats }
        /// Seconds per beat, over the four before it or the four after it, whichever are faster. Over all eight, the
        /// first and the last beats of a fast part would seem slow.
        func period(at beat: Int) -> Double {
            let parts = [(max(beat - 4, 0), beat), (beat, min(beat + 4, beats.count - 1))]
            // One step alone can be off by a lot.
            return parts.filter { $1 - $0 > 1 }.map { (beats[$1] - beats[$0]) / Double($1 - $0) }
                .reduce(.infinity, min)
        }
        var (slow, fast) = ([Double](), [Double]())
        /// Ends a fast part. It keeps the half with the bar lines on it.
        func endPart() {
            defer { fast = [] }
            let steps = zip(fast.dropFirst(), fast).map { $0 - $1 }.sorted()
            guard steps.count > 1, steps[steps.count / 2] < BeatClock.shortest else {
                slow += fast
                return
            }
            let halves = (0...1).map { half in stride(from: half, to: fast.count, by: 2).map { fast[$0] } }
            let lines = halves.map { half in
                analysis.bars.count { line in half.contains { abs($0 - line) < 0.06 } }
            }
            slow += halves[lines[1] > lines[0] ? 1 : 0]
        }
        for (number, beat) in beats.enumerated() {
            // A little slower than what is too fast, so that a song right at the limit is one part and not many.
            if period(at: number) < BeatClock.shortest * 1.05 {
                fast.append(beat)
            } else {
                endPart()
                slow.append(beat)
            }
        }
        endPart()
        return slow
    }

    /// The numbers of the beats that begin a bar. Where Music Understanding has lost count, which it does when nobody
    /// drums, they go on with bars of the usual length.
    private static func bars(_ times: [Double], on beats: [Double]) -> [Int] {
        var heard: [Int] = []
        for time in times {
            let next = beats.firstIndex(notBefore: time) ?? beats.count
            guard
                let beat = [next - 1, next].filter({
                    beats.indices.contains($0) && abs(beats[$0] - time) < 0.06
                })
                .min(by: { abs(beats[$0] - time) < abs(beats[$1] - time) }),
                beat > (heard.last ?? -1)
            else { continue }
            heard.append(beat)
        }
        let lengths = zip(heard.dropFirst(), heard).map { $0 - $1 }
        let counts = (2...7).map { length in lengths.count { $0 == length } }
        let most = counts.max() ?? 0
        let usual = counts[2] == most ? 4 : 2 + (counts.firstIndex(of: most) ?? 2)

        let first = heard.first ?? 0
        var lines = Array(stride(from: first, through: 0, by: -usual).reversed())
        for line in heard.dropFirst() {
            while line - lines[lines.count - 1] > 7 { lines.append(lines[lines.count - 1] + usual) }
            // A bar of a single beat isn't one.
            if line - lines[lines.count - 1] > 1 { lines.append(line) }
        }
        while lines[lines.count - 1] + usual < beats.count { lines.append(lines[lines.count - 1] + usual) }
        return lines
    }

    /// The Drops as the ear would hear them that knows how loud the bass gets, and the beat on which the way up to each
    /// of them begins. `bar` says how many beats a bar has there, and whether the beat begins one.
    private static func drops(
        from beats: [Double], to ends: [Double], levels: Levels, bar: (Int) -> (length: Int, begins: Bool)
    ) -> [(beat: Int, build: Int)] {
        let bass = zip(beats, ends).map { BeatBass(of: levels, from: $0, to: $1) }
        var ear = DropEar(whole: bass)
        var drops: [(beat: Int, build: Int)] = []
        for (number, beat) in bass.enumerated() {
            let (bar, away) = (bar(number), ear.withoutBass)
            if ear.hearsDrop(in: beat, bar: bar.length, onBarLine: bar.begins) {
                // The bass was a good deal quieter for four bars, or it wouldn't be one.
                drops.append((number, number - min(max(away, 4 * bar.length), 16 * bar.length)))
            }
            ear.endBeat(beat)
        }
        return drops
    }

    /// When each Section begins: on the bar line next to where Music Understanding has it. If it has none, on the Drops.
    private static func sections(
        _ times: [Double], drops: [Double], on bars: [Double], length: Double
    ) -> [Double] {
        let starts = (times.isEmpty ? drops : times).compactMap { time -> Double? in
            guard let bar = bars.min(by: { abs($0 - time) < abs($1 - time) }),
                let next = bars.dropFirst().first
            else { return nil }
            // What is left of the last note isn't a Section.
            return bar + (next - bars[0]) <= length ? bar : nil
        }
        return Set(starts + bars.prefix(1)).sorted()
    }
}

// MARK: - What Music Understanding says

/// What Music Understanding says about a whole song, in seconds from its start.
nonisolated struct SongAnalysis: Codable, Sendable, Equatable {
    var beats: [Double] = []
    var bars: [Double] = []
    /// When each of its Sections begins.
    var sections: [Double] = []
    /// As in a `SongMap`.
    var playing = Data()
}

/// Whoever listens to whole songs. The tests have one that knows them already.
nonisolated protocol SongAnalyst: Sendable {
    func analyze(_ file: URL) async throws -> SongAnalysis
}

/// Asks Music Understanding, which runs on this Mac and sends nothing anywhere.
///
/// It gets the sound and not the file, so that its times are those of whoever plays the file with AVAudioFile. It
/// would also read files by itself, but that goes through Core Audio's devices and stands still when one of them does.
nonisolated struct MusicUnderstandingAnalyst: SongAnalyst {
    func analyze(_ file: URL) async throws -> SongAnalysis { try await analyze(MonoFile(file)) }

    func analyze(_ sound: any WholeSound) async throws -> SongAnalysis {
        let session = MusicUnderstandingSession(
            audioProvider: AsyncStream(unfolding: {
                // Nil is the end, also when somebody has opened another file.
                guard !Task.isCancelled, let block = try? sound.next() else { return nil }
                return try? .mono(block.count, rate: sound.rate) {
                    $0.update(from: block, count: block.count)
                }
            }))
        // It stops within a moment when the task is cancelled, wherever it is by then.
        let result = try await session.analyze(for: [.rhythm, .structure, .instrumentActivity])
        try Task.checkCancellation()
        let activity = result.instrumentActivity?.activity ?? [:]
        let parts = [.vocal, .drum, .bass, .other].map { (part: InstrumentActivityResult.Instrument) in
            (activity[part] ?? []).map { UInt8((255 * min(max($0.value, 0), 1)).rounded()) }
        }
        let count = parts.map(\.count).max() ?? 0
        return SongAnalysis(
            beats: result.rhythm?.beats.map(\.seconds) ?? [], bars: result.rhythm?.bars.map(\.seconds) ?? [],
            sections: result.structure?.sections.map(\.start.seconds) ?? [],
            playing: Data((0..<count).flatMap { index in parts.map { index < $0.count ? $0[index] : 0 } }))
    }
}

/// All of a song as one channel, a second at a time. One thread reads it, and never two at once.
nonisolated protocol WholeSound: AnyObject, Sendable {
    var rate: Double { get }
    /// In seconds.
    var length: Double { get }
    /// The next second, or what is left. Nil at the end.
    func next() throws -> [Float]?
}

/// That of a file.
nonisolated final class MonoFile: WholeSound, @unchecked Sendable {
    let rate: Double
    let length: Double
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer

    init(_ url: URL) throws {
        file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0,
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate))
        else { throw CocoaError(.fileReadCorruptFile) }
        (self.buffer, rate) = (buffer, format.sampleRate)
        length = Double(file.length) / format.sampleRate
    }

    /// There is nothing in it but numbers.
    func next() throws -> [Float]? {
        guard file.framePosition < file.length else { return nil }
        try file.read(into: buffer)
        guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return nil }
        let (count, channelCount) = (Int(buffer.frameLength), Int(buffer.format.channelCount))
        var mono = [Float](repeating: 0, count: count)
        for channel in 0..<channelCount {
            vDSP_vadd(mono, 1, channels[channel], buffer.stride, &mono, 1, vDSP_Length(count))
        }
        let sound = vDSP.divide(mono, Float(channelCount))
        return sound.withUnsafeBufferPointer(\.repaired) ?? sound
    }
}
