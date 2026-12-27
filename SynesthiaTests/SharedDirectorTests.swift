import Testing

@testable import Synesthia

/// Two windows with the same visualizer in them. Whatever the Director does with the music has to be seen in both.
@MainActor
@Suite(.takesTurns)
struct SharedDirectorTests {
    private func windows(_ rates: [Double], to music: MadeUpMusic) throws -> [CanvasRehearsal] {
        var dice = Dice(1)
        let director = SharedDirector(Director(dice: { dice.roll() }))
        return try rates.map {
            try CanvasRehearsal(to: music.moment, buildTime: 0.5, fps: $0, director: director)
        }
    }

    /// Whoever is to draw next draws, and what it selects is selected in all of them.
    private func run(_ windows: [CanvasRehearsal], until end: Double) async throws {
        while true {
            let next = try #require(windows.min { $0.now + 1 / $0.fps < $1.now + 1 / $1.fps })
            guard next.now + 1 / next.fps <= end + 1e-6 else { return }
            try await next.run(seconds: 1 / next.fps)
            for window in windows { window.selected = next.selected }
        }
    }

    /// Each of them can have another display. No bar line falls on a frame here, and in one of the two there can be
    /// several between two frames of the other.
    @Test(arguments: [[60.0, 60], [60, 30], [120, 30], [30, 120], [15, 60]])
    func bothChangeOnTheSameBeat(rates: [Double]) async throws {
        let music = MadeUpMusic(period: 0.51, sections: [0, 16, 32, 48, 64], drops: [16, 48])
        let windows = try windows(rates, to: music)
        // The Director goes by the one that is there first.
        try await run([windows[0]], until: 1)
        windows[1].skip(to: 1)
        try await run(windows, until: 133)
        for window in windows {
            #expect(window.switches.map(\.isCut) == [true, false, true, false])
            #expect(window.switches.map(\.id) == windows[0].switches.map(\.id))
            for (change, bar) in zip(window.switches, [16, 32, 48, 64]) {
                let late = change.ended - Double(bar) * music.secondsPerBar
                // The second can draw a moment before the first does, and hears of it a frame later.
                let most = 1 / rates[0] + (window === windows[0] ? 0 : 2 / rates[1])
                #expect(late > -1e-6 && late < most + 1e-6, "\(change), \(late) s late")
                #expect(change.unseen >= Lineup.secondsUnseen)
            }
        }
    }

    /// The window that the Director went by is closed, long before a switch or in the middle of one.
    @Test(arguments: [10.0, 25, 31.3])
    func theOtherOneTakesOver(end: Double) async throws {
        let windows = try windows([60, 60], to: MadeUpMusic(sections: [0, 16, 32], drops: [32]))
        try await run(windows, until: end)
        try await run([windows[1]], until: 66)
        #expect(windows[1].switches.map(\.ended) == [32, 64])
        #expect(windows[1].switches.map(\.isCut) == [false, true])
    }

    /// A second one is opened just before a switch. It has nobody ready yet, and gets there as if somebody had picked
    /// that one.
    @Test func aNewWindowComesAlong() async throws {
        let windows = try windows([60, 60], to: MadeUpMusic(sections: [0, 16, 32], drops: [16, 32]))
        try await run([windows[0]], until: 31)
        windows[1].skip(to: 31)
        windows[1].selected = windows[0].selected
        try await run(windows, until: 34)
        #expect(windows[1].lineup.isSettled(on: windows[0].selected) && windows[0].switches.count == 1)
        try await run(windows, until: 66)
        #expect(windows.map { $0.switches.last?.ended } == [64, 64])
        #expect(windows.map { $0.switches.last?.isCut } == [true, true])
    }
}
