import Foundation
import Testing

@testable import Synesthia

/// A test song as the frame loop gets it, as fast as it can be worked out. Its sound goes through the Analyzer and the
/// listener, the stored Readings answer, and `FrameComposer` makes the uniforms of every frame out of what both say.
@MainActor
struct SongFrames {
    struct Frame {
        /// Seconds since the song began.
        let time: Double
        let snapshot: AudioSnapshot
        let uniforms: VizUniforms
    }

    let frames: [Frame]
    /// Every frame with the one before it.
    var steps: Zip2Sequence<[Frame], ArraySlice<Frame>> { zip(frames, frames.dropFirst()) }

    /// Without `hasClock` it is as in an app that ships, which doesn't listen for the beat in system audio. At each of
    /// `startsOver` the listener takes what follows for another song, so the beat it knew is gone and has to be found again.
    init(
        _ song: TestSong, seconds: Double, hasClock: Bool = true, dims: Bool = false,
        startsOver: [Double] = []
    ) async throws {
        let (sound, rate) = try song.sound()
        let start = 1_000.0
        let reader = StoredReadings(start: start, readings: try song.readings())
        let clock = SongClock(
            source: .systemAudio, listener: SongListener(reader: reader), playerIntegration: hasClock,
            dimsFlashing: { dims })
        let analyzer = AudioAnalyzer()
        let intake = clock.intake(for: .systemAudio, analyzer: analyzer)
        var (composer, frames) = (FrameComposer(), [] as [Frame])
        var due = startsOver[...]
        for index in 0..<Int(seconds * 60) {
            let (time, passed) = (Double(index) / 60, 1.0 / 60)
            if let next = due.first, time >= next {
                due.removeFirst()
                clock.listener.startOver(at: start + time)
            }
            let block = sound[
                min(Int(time * rate), sound.count)..<min(Int((time + passed) * rate), sound.count)]
            block.withUnsafeBufferPointer { samples in
                guard let first = samples.baseAddress else { return }
                analyzer.append(first, count: samples.count, sampleRate: rate, at: start + time)
                intake.listener?.hear(first, count: samples.count, sampleRate: rate, at: start + time)
            }
            while clock.listener.state.isAsking { await Task.yield() }
            // Other tests wait for this actor, and some of them have a real second to be done in.
            if index.isMultiple(of: 30) { await Task.yield() }
            // The frame shows what has been heard by the end of its block.
            let now = time + passed
            let snapshot = analyzer.latest(at: start + now)
            composer.advance(
                snapshot: snapshot, moment: clock.advance(to: start + now, hearing: snapshot),
                time: Float(now),
                dt: Float(passed), reduceMotion: false, music: nil)
            frames.append(
                Frame(
                    time: now, snapshot: snapshot,
                    uniforms: composer.uniforms(
                        tuning: VisualizerTuning(), descriptor: BarsVisualizer.descriptor,
                        resolution: SIMD2(1920, 1200), sinceBuild: 1)))
        }
        self.frames = frames
    }
}

/// Answers with what Music Understanding said about a song, as far as it is about the sound in the question.
private nonisolated struct StoredReadings: SoundReader {
    let start: Double
    let readings: [StoredReading]

    func read(_ window: SoundWindow) async throws -> Reading {
        try #require(readings.reading(of: window, from: start))
    }
}
