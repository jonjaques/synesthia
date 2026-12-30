import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// The `AudioSource` contract, pinned through the suite's own adapter.
///
/// These are rules the three real engines have to honor and nothing else
/// checks: `onStopped` means *died*, never *was stopped*, and only the sources
/// the app plays itself answer to a restart. Both were live bugs before the
/// interface existed — `AppState` had no way to ask an engine whether it was
/// running, and `InputDeviceCapture` had no way to say it had stopped.
@MainActor
struct AudioSourceTests {

    @Test func aNormalStopIsNotReportedAsAnExternalStop() async {
        let source = FakeAudioSource()
        var reported = 0
        source.onStopped = { reported += 1 }

        try? await source.start()
        await source.stop()

        #expect(!source.isRunning)
        #expect(reported == 0, "stop() is the owner asking; there is nothing to report back")
    }

    @Test func aSourceThatDiesReportsItself() async {
        let source = FakeAudioSource()
        var reported = 0
        source.onStopped = { reported += 1 }

        try? await source.start()
        #expect(source.isRunning)
        source.die()

        #expect(!source.isRunning)
        #expect(reported == 1)
    }

    /// The state `AppState` reads back after a failed start. Before the
    /// interface it maintained its own boolean and had to remember to clear it.
    @Test func aFailedStartLeavesTheSourceNotRunning() async {
        let source = FakeAudioSource()
        source.startError = AudioSourceError.microphoneDenied

        await #expect(throws: AudioSourceError.self) { try await source.start() }
        #expect(!source.isRunning)
        #expect(source.startCount == 1)
    }

    /// Core Audio can stop answering for good. Whoever has asked it something gets an error after a while, and what comes of
    /// it later is cleared away.
    @Test func nobodyWaitsForeverForCoreAudio() async throws {
        let queue = DispatchQueue(label: "synesthia.tests.frozen")
        #expect(try await queue.run(within: .seconds(30)) { 1 } == 1)
        await #expect(throws: CancellationError.self) {
            try await queue.run(within: .seconds(30)) { throw CancellationError() }
        }

        let gate = DispatchSemaphore(value: 0)
        let late = Mutex<Int?>(nil)
        await #expect(throws: AudioSourceError.self) {
            try await queue.run(within: .milliseconds(20)) {
                gate.wait()
                return 2
            } late: { value in
                late.withLock { $0 = value }
            }
        }
        #expect(late.withLock { $0 } == nil)
        gate.signal()
        await queue.run {}
        #expect(late.withLock { $0 } == 2)
    }

    /// A headset that is asked for its microphone becomes another device, sometimes before the source has got its engine.
    /// It has stopped all the same.
    @Test func aDeviceThatChangesAtOnceIsNoticed() async throws {
        let microphones = MadeUpMicrophones(changesAtOnce: true)
        let capture = InputDeviceCapture(
            intake: SoundIntake(analyzer: AudioAnalyzer()), limit: .seconds(3_600), isAllowed: { true },
            openEar: microphones.open)
        var reported = 0
        capture.onStopped = { reported += 1 }
        try await capture.start()
        await eventually { reported > 0 }
        #expect(reported == 1 && !capture.isRunning && microphones.ears.count == 1)
    }

    /// Somebody stops it while the microphone is still opening, and may want it again before that is done.
    @Test(arguments: [false, true])
    func aStopCallsOffAStart(wantsItAgain: Bool) async throws {
        let openings = DispatchSemaphore(value: 0)
        let microphones = MadeUpMicrophones(openings: openings)
        // The main actor can be busy with other tests for longer than anybody would wait for a microphone.
        let capture = InputDeviceCapture(
            intake: SoundIntake(analyzer: AudioAnalyzer()), limit: .seconds(3_600), isAllowed: { true },
            openEar: microphones.open)
        let start = Task { try await capture.start() }
        await eventually { microphones.begun == 1 }
        capture.stop()
        let again = wantsItAgain ? Task.immediate { try await capture.start() } : nil
        openings.signal()
        try await start.value
        try await again?.value
        #expect(capture.isRunning == wantsItAgain && microphones.ears.count == 1)
        let ear = try #require(microphones.ears.first)
        if !wantsItAgain { await eventually { ear.isClosed } }
        capture.stop()
        await eventually { ear.isClosed }
    }

    /// Nor does anybody want to read that a microphone isn't allowed when they have already stopped it.
    @Test func aRefusalAfterAStopIsNoFailure() async throws {
        var answer: CheckedContinuation<Bool, Never>?
        let capture = InputDeviceCapture(
            intake: SoundIntake(analyzer: AudioAnalyzer()), limit: .seconds(3_600),
            isAllowed: { await withCheckedContinuation { answer = $0 } }, openEar: MadeUpMicrophones().open)
        for stops in [true, false] {
            answer = nil
            let start = Task { try await capture.start() }
            await eventually { answer != nil }
            if stops { capture.stop() }
            answer?.resume(returning: false)
            if stops {
                try await start.value
            } else {
                await #expect(throws: AudioSourceError.self) { try await start.value }
            }
            #expect(!capture.isRunning)
        }
    }

    @Test func aSignalIsHeardHoweverEarlyItComes() {
        let (early, late) = (Signal(), Signal())
        let count = Mutex(0)
        early.send()
        early.onceHere { count.withLock { $0 += 1 } }
        #expect(count.withLock { $0 } == 1)
        late.onceHere { count.withLock { $0 += 1 } }
        #expect(count.withLock { $0 } == 1)
        late.send()
        #expect(count.withLock { $0 } == 2)
    }

    /// `restartCurrentSource` is one conditional cast on an existential. If
    /// `RestartableSource` ever grows a `Self` or associated-type requirement
    /// the cast stops compiling; if the conformance moves, it silently starts
    /// returning nil and prev/next quietly do nothing.
    @Test func onlyTheSourcesTheAppPlaysAnswerToARestart() async {
        let restartable: any AudioSource = FakeAudioSource()
        let live: any AudioSource = FakeLiveSource()

        try? await (restartable as? any RestartableSource)?.restart()
        try? await (live as? any RestartableSource)?.restart()

        #expect((restartable as? FakeAudioSource)?.restartCount == 1)
        #expect(live as? any RestartableSource == nil)
    }
}
