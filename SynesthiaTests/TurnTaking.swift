import Synchronization
import Testing

/// For suites that keep the main actor busy: those that play whole songs on it, and those that follow a visualizer
/// through many seconds of frames. Of all their tests one runs at a time.
///
/// Swift Testing starts every test at once. Whoever waits for the main actor gets a turn after everybody else
/// who does, and with hundreds of long tests in that line, a test that only looked whether a Player had answered ran
/// into its time limit on CI. Those tests take no longer this way, because they share one main actor. A test that
/// sleeps in between doesn't belong here, or everybody waits for it.
nonisolated struct TurnTaking: SuiteTrait, TestTrait, TestScoping {
    /// For each test in the suite, and not for the suite as a whole. Swift Testing hands it on to them then,
    /// and crashes if it isn't a `TestTrait` as well.
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        await Self.line.enter()
        defer { Self.line.leave() }
        try await function()
    }

    private static let line = Line()

    private final class Line: Sendable {
        private struct State {
            var isTaken = false
            var waiting: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        func enter() async {
            await withCheckedContinuation { turn in
                let isFree = state.withLock { state in
                    if state.isTaken { state.waiting.append(turn) }
                    defer { state.isTaken = true }
                    return !state.isTaken
                }
                if isFree { turn.resume() }
            }
        }

        func leave() {
            let next = state.withLock { state in
                state.isTaken = !state.waiting.isEmpty
                return state.waiting.isEmpty ? nil : state.waiting.removeFirst()
            }
            next?.resume()
        }
    }
}

nonisolated extension Trait where Self == TurnTaking {
    static var takesTurns: Self { TurnTaking() }
}
