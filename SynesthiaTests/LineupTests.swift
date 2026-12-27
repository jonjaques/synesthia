import Metal
import Testing

@testable import Synesthia

/// Tests for how a visualizer gets onto the canvas.
///
/// Whether the next one has been drawing unseen for five seconds can't be told by
/// looking, and neither can what it cost when it turned out not to be needed. When
/// the Director brings one on, and why, is up to `DirectorTests`.
@MainActor
@Suite(.takesTurns)
struct LineupTests {

    // MARK: - One that the Director brings on

    /// In a song at any speed it has drawn for five seconds, and nobody has paid for two of them for longer than that.
    @Test(arguments: [0.35, 0.5, 0.73, 1])
    func theNextOneHasDrawnForFiveSeconds(pace: Double) async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(period: pace), buildTime: 0.5)
        try await stage.run { stage.lineup.current?.id == "b" }

        let next = try #require(stage.built.last)
        #expect(next.id == "b" && stage.selected == "b")
        // The frame it comes in on is its first in the crossfade.
        let unseen = Double(next.frames - 1) / stage.fps
        #expect(unseen >= 5 && unseen < 5.6)
        #expect(stage.lineup.fade?.lands == true)
        #expect(stage.lineup.current?.enteredAt == -.infinity, "the fade is its entrance")

        // After 16 bars.
        let end = try await stage.settle(on: "b")
        #expect(abs(end - 64 * pace) < 1.5 / stage.fps)
        #expect(stage.switches.last?.isOnBarLine == true)
    }

    /// Nobody pays for two visualizers for longer than it takes.
    @Test func twoDrawNoLongerThanTheyHaveTo() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run(seconds: 130)
        #expect(stage.switches.map(\.id) == ["b", "c", "d", "a"])
        #expect(stage.framesOfTwo / stage.fps < 4 * (5.6 + Crossfade.duration))
        #expect(stage.built.count == 5)
    }

    /// The very frame of the Drop is the first that has it on the canvas, and the only one that draws in it. It has no
    /// entrance either.
    @Test func aCutPutsItThereAtOnce() async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(sections: [0, 16], drops: [16]), buildTime: 0.5)
        try await stage.settle(on: "a")
        let turn = stage.lineup.turn
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(abs(stage.now - 32) < 1e-9)
        #expect(stage.lineup.fade == nil && stage.lineup.leaving == nil && !stage.lineup.isShared)
        #expect(stage.lineup.current?.enteredAt == -.infinity)
        #expect(stage.lineup.turn == turn + 1)
        #expect(stage.lineup.crossfader?.isEmpty == true, "it holds a canvas of memory for nobody")
        let drawn = stage.framesOfTwo / stage.fps
        #expect(drawn >= 5 && drawn < 5.6)
        #expect(stage.built.last?.frames == Int(stage.framesOfTwo) + 1)
    }

    /// Music without a beat has a Hit now and then, or a few in a row and then none for a while. Nobody can guess the
    /// moment there. It switches all the same, on a Hit, with one that has had its five seconds, and two don't draw all
    /// the time.
    @Test(arguments: [[12], [15], [13, 11.5, 17], [0.5, 0.5, 10], [0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4, 9]])
    func withFewHitsItSwitchesToo(gaps: [Double]) async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(gaps: gaps), buildTime: 0.5)
        try await stage.run(seconds: 300)
        #expect(stage.switches.count >= 6)
        for change in stage.switches {
            #expect(change.start.now.pulses > change.start.before.pulses, "not on a Hit")
            #expect(change.unseen >= 5 && change.after >= 30)
            #expect(!change.isCut && change.ended - change.began <= Crossfade.duration + 1.5 / stage.fps)
        }
        // The first one, and perhaps the next.
        #expect(stage.built.count <= stage.switches.count + 2, "one was thrown away")
        #expect(stage.framesOfTwo / stage.fps < Double(14 * (stage.switches.count + 1)))
    }

    /// The Hits stop shortly before the switch, for half a minute. The next one gets the rest of its five seconds,
    /// waits, and is there when the music goes on.
    @Test func inABreakTheNextOneRests() async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(gaps: [0.5], stopsAt: 25))
        try await stage.run(until: 35)
        let next = try #require(stage.next)
        let frames = next.frames
        #expect(Double(frames) / stage.fps >= 5)
        #expect(!stage.lineup.isShared)
        #expect(stage.lineup.crossfader?.isEmpty == true, "it holds a canvas of memory for nobody")

        try await stage.run(until: 55)
        #expect(stage.lineup.current?.id == "a")
        #expect(next.frames == frames, "drew for nobody through all of the break")

        stage.music = MadeUpMusic(gaps: [0.5]).moment
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.lineup.current?.visualizer === next)
        #expect(stage.now - 55 < 0.6)
    }

    /// Somebody has the options open. The canvas stays as it is under their hand, and
    /// doesn't change the moment they are done.
    @Test func nothingSwitchesWhileSomebodyIsTuning() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > Int(3 * stage.fps) }
        stage.isTuning = true
        try await stage.run(seconds: 20)
        #expect(stage.lineup.current?.id == "a")
        #expect(!stage.lineup.isShared)

        stage.isTuning = false
        let done = stage.now
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.now - done >= 5 && stage.now - done < 9)
        try await stage.settle(on: "b")
        #expect(stage.switches.last?.isOnBarLine == true)
    }

    @Test func whereItIsOffNothingIsBuiltAhead() async throws {
        let stage = try CanvasRehearsal()
        stage.isOn = false
        try await stage.run(seconds: 40)
        #expect(stage.built.map(\.id) == ["a"])
        #expect(stage.framesOfTwo == 0)
    }

    @Test func turnedOffHalfwayTheNextOneIsLetGo() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        #expect(stage.lineup.crossfader?.isEmpty == false)
        stage.isOn = false
        try await stage.run(seconds: 1 / stage.fps)
        #expect(stage.lineup.next == nil)
        #expect(!stage.lineup.isShared)
        #expect(stage.lineup.crossfader?.isEmpty == true, "nobody lets go of its texture")
    }

    // MARK: - A pick by hand

    /// It is on the canvas in the first frame after it is built, and that is the first
    /// frame it draws.
    @Test func onePickedByHandComesInAsSoonAsItIsReady() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        try await stage.settle(on: "a")
        stage.selected = "c"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "c" }
        #expect(abs(stage.now - picked - 0.5) < 2.5 / stage.fps)
        #expect(stage.built.last?.frames == 1)
        #expect(stage.lineup.leaving?.id == "a", "it is still there to fade from")
    }

    /// The one that is drawing along at the time is there already.
    @Test func pickingTheOneThatDrawsAlongBringsItInAtOnce() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        stage.selected = "b"
        try await stage.run(seconds: 1 / stage.fps)
        #expect(stage.lineup.current?.id == "b")
        #expect(stage.built.map(\.id) == ["a", "b"])
    }

    /// Any other takes its place, and isn't held up by it.
    @Test func pickingAnotherEndsTheDrawingAlong() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let unwanted = try #require(stage.next)
        let frames = unwanted.frames
        stage.selected = "d"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "d" }
        #expect(stage.now - picked < 0.6)
        #expect(unwanted.frames == frames)
    }

    /// Never three at a time, so the fade under way has to end first. It hurries.
    @Test func aThirdPickWaitsForTheFade() async throws {
        let stage = try CanvasRehearsal()
        try await stage.settle(on: "a")
        stage.selected = "b"
        try await stage.run { stage.lineup.fade != nil }
        stage.selected = "c"
        let picked = stage.now
        try await stage.run { stage.lineup.current?.id == "c" }
        #expect(stage.now - picked < 0.4)
        #expect(stage.lineup.leaving?.id == "b")
    }

    @Test func aPickThatIsTakenBackChangesNothing() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        try await stage.settle(on: "a")
        stage.selected = "c"
        try await stage.run(seconds: 0.2)
        stage.selected = "a"
        try await stage.run(seconds: 2)
        #expect(stage.lineup.current?.id == "a")
        #expect(stage.lineup.next == nil)
        #expect(stage.framesOfTwo == 0)
    }

    /// Flipping through them, the first of two picks can be the last to be ready. Nobody
    /// wants it anymore by then, and it doesn't take the place of the second.
    @Test func whatIsBuiltTooLateIsDropped() async throws {
        var benches: [String: CheckedContinuation<Void, Never>] = [:]
        let lineup = Lineup(find: CanvasRehearsal.descriptor) { descriptor, width, height in
            await withCheckedContinuation { benches[descriptor.id] = $0 }
            return CanvasRehearsal.Counter(descriptor.id, madeFor: SIMD2(width, height))
        }
        var builds: [Task<Void, Never>?] = []
        for id in ["a", "b"] {
            lineup.advance(id)
            builds.append(lineup.building)
            for _ in 0..<1000 where benches[id] == nil { await Task.yield() }
        }
        try #require(benches["b"]).resume()
        await builds[1]?.value
        try #require(benches["a"]).resume()
        await builds[0]?.value
        #expect(lineup.next?.id == "b")
        lineup.advance("b")
        #expect(lineup.current?.id == "b")
    }

    // MARK: - Its entrance

    /// With Reduce Motion the pictures dissolve in place, and no wave runs over them.
    @Test(arguments: [true, false])
    func theFadeKnowsAboutReduceMotion(isCalm: Bool) async throws {
        let stage = try CanvasRehearsal()
        stage.isCalm = isCalm
        try await stage.settle(on: "a")
        stage.selected = "b"
        try await stage.run { stage.lineup.fade != nil }
        #expect(stage.lineup.fade?.isCalm == isCalm)
    }

    /// At launch there is nothing to fade from, and after a lost frame there isn't either.
    /// So `intro` begins with its first frame.
    @Test func withNothingToFadeFromItsIntroBegins() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        let launched = try await stage.settle(on: "a")
        #expect(stage.lineup.current?.enteredAt == launched)
        stage.losesFrame = true
        let repaired = try await stage.settle(on: "a")
        #expect(repaired > launched)
        #expect(stage.lineup.current?.enteredAt == repaired)
        #expect(stage.built.count == 2)
    }

    /// For a moment after launch there is no crossfader. One replaces another at once
    /// then, and the Director doesn't wait for seconds that nobody can draw.
    @Test func withoutACrossfaderOneReplacesAnotherAtOnce() async throws {
        let stage = try CanvasRehearsal()
        stage.lineup.crossfader = nil
        try await stage.settle(on: "a")
        let turn = stage.lineup.turn
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.switches.count == 1)
        #expect(stage.lineup.fade == nil)
        #expect(stage.lineup.current?.enteredAt == stage.now)
        #expect(stage.lineup.turn == turn + 1)
        #expect(stage.framesOfTwo == 0)
    }

    // MARK: - What can happen meanwhile

    /// The window is dragged larger while the next one draws along. Both are told.
    @Test func aNewCanvasSizeReachesBoth() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        try stage.resize(width: 96, height: 48)
        try await stage.run(seconds: 1 / stage.fps)
        #expect(stage.next?.size == SIMD2(96, 48))
        #expect(stage.built.first?.size == SIMD2(96, 48))
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.built.count == 2, "and it goes on as if nothing had happened")

        // Whatever is built from here on is made for the canvas as it is now.
        try await stage.run { stage.built.count == 3 }
        #expect(stage.built.map(\.madeFor) == [SIMD2(64, 40), SIMD2(64, 40), SIMD2(96, 48)])
    }

    /// The GPU hung while both were drawing. What the next one has drawn may be gone,
    /// so it is built again and has its five seconds again.
    @Test func aLostFrameSpoilsBoth() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > Int(4 * stage.fps) }
        stage.losesFrame = true
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.built.map(\.id) == ["a", "b", "a", "b"])
        #expect(Double(try #require(stage.built.last).frames - 1) / stage.fps >= 5)
    }

    /// The same, and in that very frame somebody picks the one that was drawing along.
    @Test func oneThatHasLostAFrameNeverComesOn() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let spoilt = try #require(stage.next)
        stage.losesFrame = true
        stage.selected = "b"
        try await stage.run { stage.lineup.current?.id == "b" }
        #expect(stage.lineup.current?.visualizer !== spoilt)
    }

    /// Too many hangs, and macOS turns down every frame. Building something in each of
    /// them would only make that worse.
    @Test func whenEveryFrameIsLostItBuildsOnceASecond() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        let before = stage.built.count
        for _ in 0..<Int(10 * stage.fps) {
            stage.losesFrame = true
            try await stage.run(seconds: 1 / stage.fps)
        }
        #expect(stage.built.count - before <= 11)
        #expect(stage.lineup.current?.id == "a")
    }

    /// One that can't be built, a plugin with a typo, say. It fails quickly, and trying it
    /// again in every frame would keep the workshop busy for nothing.
    @Test func whatCannotBeBuiltIsNotTriedInEveryFrame() async {
        var tries = 0
        let lineup = Lineup(find: CanvasRehearsal.descriptor) { _, _, _ in
            tries += 1
            return nil
        }
        let began = ContinuousClock.now
        for _ in 0..<60 {
            lineup.advance("a")
            await Task.yield()
        }
        // One, and one for each second that a busy Mac takes over this.
        let seconds = (ContinuousClock.now - began) / .seconds(1)
        #expect(tries >= 1 && tries <= 2 + Int(seconds))
        #expect(lineup.current == nil)
    }

    /// Whoever measures the canvas starts over when another visualizer has it alone.
    @Test func eachTimeOneHasTheCanvasToItselfIsANewTurn() async throws {
        let stage = try CanvasRehearsal()
        try await stage.settle(on: "a")
        let turn = stage.lineup.turn
        try await stage.run { stage.lineup.fade != nil }
        #expect(stage.lineup.turn == turn, "drawing along isn't one")
        #expect(stage.lineup.isShared)
        try await stage.run { stage.lineup.fade == nil }
        #expect(stage.lineup.turn == turn + 1)
        #expect(!stage.lineup.isShared)
    }
}

extension Lineup {
    /// A frame with nothing else going on, for what doesn't take a clock.
    fileprivate func advance(_ selected: String) {
        _ = advance(
            selected, at: 0, by: 0, width: 64, height: 40, isCalm: false, hasLostFrame: false, step: .stay)
    }
}
