import AVFoundation
import CoreMedia
import Foundation
import MusicUnderstanding

// analyze <song>                      everything Music Understanding says about a song, as JSON
// analyze <song> <window> <every>     a Reading of the last <window> seconds, again and again every
//                                     <every> seconds, the way the app would listen
//
// The sketches take the first kind, or what first_play.py makes of the second. The first run after an
// install or a macOS update takes about 20 seconds longer, because macOS prepares the models then.

@main struct Analyze {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        let song = URL(fileURLWithPath: arguments.first!)
        let output: Data
        if arguments.count > 2 {
            output = try await readings(of: song, window: Double(arguments[2])!, every: Double(arguments[3])!)
        } else {
            let result = try await MusicUnderstandingSession(asset: AVURLAsset(url: song)).analyze()
            let encoder = JSONEncoder()
            // Silence has a loudness of minus infinity, which JSON can't write as a number.
            encoder.nonConformingFloatEncodingStrategy = .convertToString(
                positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
            output = try encoder.encode(result)
        }
        FileHandle.standardOutput.write(output)
    }

    struct Reading: Encodable {
        var start: Double
        var end: Double
        var beats: [Double] = []
        var bars: [Double] = []
        /// How much voice, drums, bass and the rest played in the last two seconds, from 0 to 1.
        var vocal: Float = 0
        var drum: Float = 0
        var bass: Float = 0
        var other: Float = 0
    }

    static func readings(of song: URL, window: Double, every: Double) async throws -> Data {
        let sound = try listen(to: song)
        let rate = sound.format.sampleRate
        var readings: [Reading] = []
        // Four seconds are the least that says anything.
        for end in stride(from: 4, through: Double(sound.frameLength) / rate, by: every) {
            let start = max(0, end - window)
            let frames = AVAudioFrameCount((end - start) * rate)
            let part = AVAudioPCMBuffer(pcmFormat: sound.format, frameCapacity: frames)!
            part.frameLength = frames
            part.floatChannelData![0].update(
                from: sound.floatChannelData![0] + Int(start * rate), count: Int(frames))
            let buffer = AVReadOnlyAudioPCMBuffer(copying: part)
            let provider = AsyncStream<AVReadOnlyAudioPCMBuffer> {
                $0.yield(buffer)
                $0.finish()
            }
            var reading = Reading(start: start, end: end)
            if let result = try? await MusicUnderstandingSession(audioProvider: provider)
                .analyze(for: [.rhythm, .instrumentActivity])
            {
                reading.beats = result.rhythm?.beats.map { $0.seconds + start } ?? []
                reading.bars = result.rhythm?.bars.map { $0.seconds + start } ?? []
                func lately(_ instrument: InstrumentActivityResult.Instrument) -> Float {
                    let values =
                        result.instrumentActivity?.activity[instrument]?.suffix(40).map(\.value) ?? []
                    return values.reduce(0, +) / Float(max(values.count, 1))
                }
                reading.vocal = lately(.vocal)
                reading.drum = lately(.drum)
                reading.bass = lately(.bass)
                reading.other = lately(.other)
            }
            readings.append(reading)
        }
        return try JSONEncoder().encode(readings)
    }

    /// The song as the app would keep it: one channel, 16,000 samples a second.
    static func listen(to song: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: song)
        let whole = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: whole)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let converter = AVAudioConverter(from: file.processingFormat, to: format)!
        converter.downmix = true
        let room = Double(whole.frameLength) * 16_000 / file.processingFormat.sampleRate
        let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(room) + 1024)!
        nonisolated(unsafe) var left: AVAudioPCMBuffer? = whole
        var error: NSError?
        converter.convert(to: sound, error: &error) { _, status in
            defer { left = nil }
            status.pointee = left == nil ? .endOfStream : .haveData
            return left
        }
        if let error { throw error }
        return sound
    }
}
