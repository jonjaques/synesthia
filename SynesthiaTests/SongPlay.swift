import Foundation
import Synchronization

#if canImport(Synesthia)
@testable import Synesthia
#endif

/// Hands a listener its sound and its Readings as if a song were playing, only as fast as they are taken. Nothing
/// in the listener knows what time it is, so nothing tells it apart from the real thing. The sound comes in blocks as
/// large as the tap's.
///
/// `scripts/songs/score-clock.sh` compiles this file too, so it does without the Testing framework.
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
    private static let delay = 0.25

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
