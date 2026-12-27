import AVFAudio
import Accelerate
import CoreMedia
import Foundation
import MusicUnderstanding

/// What Music Understanding says about a piece of sound, no longer than 16 seconds. Its times are seconds of host
/// time, like those of the sound.
nonisolated struct Reading: Sendable, Equatable {
    var beats: [Double] = []
    /// Those of the beats that begin a bar.
    var bars: [Double] = []
    var playing = Playing()

    /// How much voice, drums, bass and the rest have played in the last two seconds, from 0 to 1.
    struct Playing: Sendable, Equatable {
        var vocal = 0.0
        var drum = 0.0
        var bass = 0.0
        var other = 0.0
    }
}

/// A piece of sound to be read, in one channel with 16,000 samples a second.
nonisolated struct SoundWindow: Sendable {
    var samples: [Int16]
    /// The host time of the first sample.
    var start: Double

    var end: Double { start + Double(samples.count) / SongSound.rate }
}

/// Whoever makes Readings. The tests have one that knows them already.
nonisolated protocol SoundReader: Sendable {
    func read(_ window: SoundWindow) async throws -> Reading
}

/// Asks Music Understanding, which runs on this Mac and sends nothing anywhere.
///
/// Every question is a session of its own. One session can be fed for as long as music plays, but says nothing
/// about the beat before the sound ends, and keeps growing until then.
///
/// The first question in an app, and the first after an update of macOS, takes about 20 seconds, because macOS
/// prepares the models then. After that it is an eighth of a second for 16 seconds of sound.
nonisolated struct MusicUnderstandingReader: SoundReader {
    func read(_ window: SoundWindow) async throws -> Reading {
        let buffer = try Self.buffer(of: window)
        let sound = AsyncStream<AVReadOnlyAudioPCMBuffer> {
            $0.yield(buffer)
            $0.finish()
        }
        let result = try await MusicUnderstandingSession(audioProvider: sound)
            .analyze(for: [.rhythm, .instrumentActivity])
        // There are 20 values for each second.
        func lately(_ instrument: InstrumentActivityResult.Instrument) -> Double {
            let values = result.instrumentActivity?.activity[instrument]?.suffix(40) ?? []
            return values.reduce(0) { $0 + Double($1.value) } / Double(max(values.count, 1))
        }
        return Reading(
            beats: result.rhythm?.beats.map { window.start + $0.seconds } ?? [],
            bars: result.rhythm?.bars.map { window.start + $0.seconds } ?? [],
            playing: .init(
                vocal: lately(.vocal), drum: lately(.drum), bass: lately(.bass), other: lately(.other)))
    }

    private static func buffer(of window: SoundWindow) throws -> AVReadOnlyAudioPCMBuffer {
        let count = window.samples.count
        return try .mono(count, rate: SongSound.rate) { samples in
            vDSP_vflt16(window.samples, 1, samples, 1, vDSP_Length(count))
            var full: Float = 32_768
            vDSP_vsdiv(samples, 1, &full, samples, 1, vDSP_Length(count))
        }
    }
}

nonisolated extension AVReadOnlyAudioPCMBuffer {
    /// One channel, as Music Understanding wants it. It is filled in place, because copying one into another leaves out
    /// the end of some buffers on macOS 27.0.1.
    static func mono(
        _ count: Int, rate: Double, fill: (UnsafeMutablePointer<Float>) -> Void
    ) throws -> AVReadOnlyAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        return try AVReadOnlyAudioPCMBuffer(format: format, frameCapacity: count) { list in
            fill(
                UnsafeMutableAudioBufferListPointer(list)[0].mData!.assumingMemoryBound(to: Float.self))
            // This is where the buffer gets its length from.
            list.pointee.mBuffers.mDataByteSize = UInt32(count * MemoryLayout<Float>.stride)
        }
    }
}
