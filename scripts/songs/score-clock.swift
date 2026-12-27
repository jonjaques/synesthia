import AVFAudio
import Foundation
import QuartzCore
import Synchronization

// score-clock [<song>...]     how well the app's own Beat Clock does on the test songs, with fresh Readings
//
// The songs go to the app's SongListener in blocks as large as the tap's, only faster, and Music Understanding
// answers. A Reading counts as there a quarter of a second after its sound, however long it took. The two numbers are
// those that score.py ends with, and below 95% the exit code is 1.

@main struct ScoreClock {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "SynesthiaTests/Songs")

    static func main() async throws {
        let names = CommandLine.arguments.dropFirst()
        var isGood = true
        for name in names.isEmpty ? ["house", "drum-and-bass", "waltz"] : Array(names) {
            isGood = try await score(name) && isGood
        }
        if !isGood {
            print("The plan wants 95% in both numbers.")
            exit(1)
        }
    }

    static func score(_ name: String) async throws -> Bool {
        struct Truth: Decodable { let beats: [Double] }
        let json = try Data(contentsOf: folder.appending(path: "\(name)-truth.json"))
        let truth = try JSONDecoder().decode(Truth.self, from: json).beats
        let (sound, rate) = try decode(folder.appending(path: "\(name).m4a"))

        let took = Mutex<[Double]>([])
        let play = SongPlay(from: 0) { window in
            let asked = CACurrentMediaTime()
            defer { took.withLock { $0.append(CACurrentMediaTime() - asked) } }
            return try await MusicUnderstandingReader().read(window)
        }
        var (announced, began) = (Announced(), nil as Double?)
        play.onStep = { before, now in
            let clock = play.listener.state.clock
            if clock.isRunning, began == nil { began = before }
            announced.note(clock, from: before, to: now)
        }
        await play.play(sound[...], rate: rate) { block, time in
            block.withUnsafeBufferPointer {
                play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: rate, at: time)
            }
        }
        guard let began, let period = play.listener.state.clock.period,
            let judge = SongJudge(announced: announced.beats, true: truth)
        else {
            print("\(name): the clock doesn't run")
            return false
        }
        let times = took.withLock { $0.sorted() }
        print(
            String(
                format: "%@: announced and right %.1f%%, found after 10 s %.1f%%%@", name,
                100 * judge.announcedAndRight, 100 * judge.found, judge.isAtHalfTempo ? ", at half tempo" : ""
            ))
        print(
            String(
                format: "  runs after %.1f s, ends at %.1f BPM, %d Readings in %.2f s each, %.2f s at most",
                began, 60 / period, times.count, times[times.count / 2], times.last ?? 0))
        return min(judge.announcedAndRight, judge.found) >= 0.95
    }

    /// The sound of a file, as one channel.
    static func decode(_ url: URL) throws -> ([Float], Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let channels = Int(format.channelCount)
        let sound = (0..<Int(buffer.frameLength)).map { frame in
            (0..<channels).reduce(0) { $0 + buffer.floatChannelData![$1][frame] } / Float(channels)
        }
        return (sound, format.sampleRate)
    }
}
