import Foundation
import Synchronization

#if canImport(Synesthia)
@testable import Synesthia
#endif

// `scripts/visualizers/build.sh` and `scripts/songs/score-clock.sh` compile this file too, so it does without the
// Testing framework. Every picture with the Beat Clock that `make visualizers` draws goes by `SongRehearsal`. By the
// Hits it asks `SongClock` instead.

/// What Music Understanding said about a piece of a song, written down by `scripts/songs/analyze.swift`. Its times are
/// seconds from the start of the song.
nonisolated struct StoredReading: Decodable {
    let start: Double
    let end: Double
    let beats: [Double]
    let bars: [Double]
    let vocal: Double
    let drum: Double
    let bass: Double
    let other: Double

    var playing: Reading.Playing { .init(vocal: vocal, drum: drum, bass: bass, other: other) }

    /// One that has heard every beat so many seconds later.
    func moved(by seconds: Double) -> StoredReading {
        StoredReading(
            start: start, end: end, beats: beats.map { $0 + seconds }, bars: bars.map { $0 + seconds },
            vocal: vocal, drum: drum, bass: bass, other: other)
    }
}

nonisolated extension [StoredReading] {
    /// What Music Understanding would say about `window`, if the song began at the host time `start`: the last one that
    /// is over by then, without what lies before the sound it is asked about. Nil if there is none.
    func reading(of window: SoundWindow, from start: Double) -> Reading? {
        guard let stored = last(where: { start + $0.end <= window.end + 0.01 }) else { return nil }
        func heard(_ times: [Double]) -> [Double] { times.map { start + $0 }.filter { $0 >= window.start } }
        return Reading(beats: heard(stored.beats), bars: heard(stored.bars), playing: stored.playing)
    }
}

/// A whole song, played through the app's own code without an app, a screen or a wait: what a visualizer would have
/// been told at any moment of it.
nonisolated struct SongRehearsal {
    /// One for every frame, the first of them one frame after the start.
    private(set) var moments: [SongMoment] = []
    let fps: Double

    /// What the frame says that is on the screen `time` seconds after the start.
    func moment(at time: Double) -> SongMoment {
        moments[Swift.min(Swift.max(Int((time * fps).rounded()) - 1, 0), moments.count - 1)]
    }

    /// `sound` is one channel, and `readings` what Music Understanding says about it. With a `map` it is a song that
    /// the app knows, without one it is a First Play, and where it doesn't listen, there are only the Hits in what
    /// `snapshot` says about a time.
    init(
        _ sound: [Float], rate: Double, readings: [StoredReading], map: SongMap? = nil, listens: Bool = true,
        fps: Double = 60, snapshot: @escaping (_ time: Double) -> AudioSnapshot = { _ in AudioSnapshot() }
    ) async {
        self.fps = fps
        let start = 1_000.0
        let play = SongPlay(from: start) { readings.reading(of: $0, from: start) ?? Reading() }
        let listener = play.listener
        if let map { listener.know(map) }
        var (follower, moments) = (SongFollower(), [SongMoment]())
        moments.reserveCapacity(Int(Double(sound.count) / rate * fps) + 1)
        play.onStep = { _, now in
            while true {
                let time = Double(moments.count + 1) / fps
                guard start + time <= now else { return }
                let heard = SongFollower.Heard(
                    state: listener.state(at: start + time), levels: listener.levels)
                follower.advance(
                    to: start + time, hearing: snapshot(time), of: listens ? heard : nil, most: 1)
                moments.append(follower.moment)
            }
        }
        follower.advance(to: start, hearing: snapshot(0), of: nil, most: 1)
        await play.play(sound[...], rate: rate) { block, time in
            guard listens else { return }
            block.withUnsafeBufferPointer {
                listener.hear(
                    $0.baseAddress!, count: $0.count, sampleRate: rate, at: time,
                    position: map == nil ? nil : time - start)
            }
        }
        self.moments = moments
    }
}

/// Hands a listener its sound and its Readings as if a song were playing, only as fast as they are taken. Nothing
/// in the listener knows what time it is, so nothing tells it apart from the real thing. The sound comes in blocks as
/// large as the tap's.
nonisolated final class SongPlay {
    let listener: SongListener
    let reader: TimedReader
    /// The host time that it has got to.
    private(set) var now: Double
    /// Called when the song has gone on from one moment to the next.
    var onStep: (_ from: Double, _ to: Double) -> Void = { _, _ in }

    init(from start: Double = 1_000, read: @escaping TimedReader.Read) {
        now = start
        reader = TimedReader(read: read)
        listener = SongListener(reader: reader)
    }

    /// Time goes by, and nobody sends anything.
    func wait(_ seconds: Double) {
        now += seconds
        reader.go(to: now)
    }

    /// Plays one channel of samples. `deliver` gets each block with its host time and comes back when it has been
    /// heard.
    func play(
        _ sound: ArraySlice<Float>, rate: Double,
        deliver: (_ block: ArraySlice<Float>, _ time: Double) async -> Void
    ) async {
        let (start, size) = (now, 512)
        for first in stride(from: sound.startIndex, to: sound.endIndex, by: size) {
            let block = sound[first..<min(first + size, sound.endIndex)]
            let before = now
            await deliver(block, before)
            now = start + Double(block.endIndex - sound.startIndex) / rate
            onStep(before, now)
            reader.go(to: now)
            // A Reading is there on time, however long it takes to make one, and not before.
            while listener.state.isAsking, !reader.isHolding { await Task.yield() }
        }
    }
}

/// Makes Readings, and holds each of them back until the song has got to the moment at which it would be there.
nonisolated final class TimedReader: SoundReader {
    typealias Read = @Sendable (SoundWindow) async throws -> Reading

    private struct State {
        var held: (until: Double, go: CheckedContinuation<Void, Never>)?
        var asked: [Question] = []
    }
    /// The sound that a Reading was asked about, in host time.
    struct Question {
        var start: Double
        var end: Double
    }

    /// How long after the end of its sound a Reading is there, in seconds.
    static let delay = 0.25

    private let state = Mutex(State())
    private let make: Read

    init(read: @escaping Read) { make = read }

    var isHolding: Bool { state.withLock { $0.held != nil } }
    var questions: [Question] { state.withLock { $0.asked } }

    func read(_ window: SoundWindow) async throws -> Reading {
        state.withLock { $0.asked.append(Question(start: window.start, end: window.end)) }
        let reading = try await make(window)
        await withCheckedContinuation { go in
            state.withLock {
                precondition($0.held == nil, "two Readings at once")
                $0.held = (window.end + Self.delay, go)
            }
        }
        return reading
    }

    func go(to time: Double) {
        let ready: CheckedContinuation<Void, Never>? = state.withLock { state in
            guard let held = state.held, held.until <= time else { return nil }
            state.held = nil
            return held.go
        }
        ready?.resume()
    }
}

/// The beats that a Beat Clock says are coming, each of them before it comes.
nonisolated struct Announced {
    private(set) var beats: [Double] = []

    /// Takes down what the clock says about the time between two moments.
    mutating func note(_ clock: BeatClock, from start: Double, to end: Double) {
        guard let first = clock.beat(at: start), let last = clock.beat(at: end) else { return }
        for beat in stride(from: first.rounded(.down) + 1, through: last.rounded(.down), by: 1) {
            if let time = clock.when(beat) { beats.append(time) }
        }
    }
}
