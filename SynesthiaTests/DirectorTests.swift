import Foundation
import Testing

@testable import Synesthia

/// When the Director brings on another visualizer, and how. Made-up music, but the `Lineup` is the app's own.
@MainActor
@Suite(.takesTurns)
struct DirectorTests {

    /// When it brought on whom, in bars from the start, and with a Cut or not.
    private func changes(
        in music: MadeUpMusic, bars: Int, buildTime: Double = 0.5,
        _ change: (CanvasRehearsal) -> Void = { _ in }
    ) async throws -> [Change] {
        let stage = try CanvasRehearsal(to: music, buildTime: buildTime)
        change(stage)
        try await stage.run(until: Double(bars) * music.secondsPerBar)
        return stage.switches.map { change in
            #expect(change.isOnBarLine, "\(change)")
            #expect(change.after > Director.least - 0.02, "\(change)")
            #expect(change.unseen >= Lineup.secondsUnseen, "\(change)")
            return Change(Int((change.ended / music.secondsPerBar).rounded()), isCut: change.isCut)
        }
    }

    nonisolated struct Change: Equatable, Sendable, CustomStringConvertible {
        var bar: Int
        var isCut: Bool
        init(_ bar: Int, isCut: Bool = false) { (self.bar, self.isCut) = (bar, isCut) }
        var description: String { (isCut ? "Cut on " : "fade to ") + "\(bar)" }
    }

    // MARK: - Sections

    /// A bar takes two seconds here, and a Crossfade begins 1.3 seconds before its bar line. So the first Section that
    /// can bring another one is the one on bar 11.
    @Test(arguments: [([0, 8, 10, 16], 16), ([0, 8, 11, 16], 11)])
    func itGoesWhereASectionBegins(sections: [Int], bar: Int) async throws {
        let changes = try await changes(in: MadeUpMusic(sections: sections), bars: 20)
        #expect(changes == [Change(bar)])
    }

    /// Nobody knows where the Sections of a new song are. When little goes on, one visualizer has two of them.
    @Test(arguments: [(0.7, [16, 32, 48]), (0.3, [32, 64])])
    func inANewSongItTakesSixteenBarsOrThirtyTwo(energy: Double, bars: [Int]) async throws {
        let changes = try await changes(in: MadeUpMusic(energy: { _ in energy }), bars: 68)
        #expect(changes.map(\.bar).prefix(3) == bars[...])
    }

    /// 16 bars of a fast waltz are over in 17 seconds.
    @Test func aFastWaltzHasItsTwentySecondsToo() async throws {
        let changes = try await changes(in: MadeUpMusic(period: 0.36, beatsPerBar: 3), bars: 70)
        #expect(changes == [Change(32), Change(64)])
    }

    /// A song that goes on in one Section for minutes. It isn't waited for unless it is near.
    @Test(arguments: [([0, 90], [32, 64, 90]), ([0, 45, 90], [45, 90]), ([0], [32, 64, 96])])
    func aLongSectionBringsMoreThanOne(sections: [Int], bars: [Int]) async throws {
        let changes = try await changes(in: MadeUpMusic(sections: sections), bars: 98)
        #expect(changes == bars.map { Change($0) })
    }

    // MARK: - Drops that are known

    /// With less than 20 seconds to a Drop the switch waits for it.
    @Test(arguments: [
        (20, [Change(20, isCut: true)]), (21, [Change(21, isCut: true)]),
        // 20 seconds after the bar line on which a Crossfade would be over.
        (22, [Change(22, isCut: true)]), (23, [Change(12), Change(23, isCut: true)]),
    ])
    func aSectionIsLeftOutForADrop(drop: Int, expected: [Change]) async throws {
        let music = MadeUpMusic(sections: [0, 12, drop], drops: [drop])
        #expect(try await changes(in: music, bars: 26) == expected)
    }

    /// The frame that shows the Drop is the first with the new one.
    @Test(arguments: [30.0, 60, 120])
    func theCutIsOnTheFrameOfTheDrop(fps: Double) async throws {
        let music = MadeUpMusic(period: 60 / 128, sections: [0, 13], drops: [13])
        let stage = try CanvasRehearsal(to: music, fps: fps)
        try await stage.run { !stage.switches.isEmpty }
        let change = stage.switches[0]
        #expect(change.isCut && change.start.now.sinceDrop * music.period < 1 / fps + 1e-6)
        #expect(change.start.before.sinceDrop == SongMoment.farAway)
    }

    /// At 128 beats a minute eight bars take 15 seconds. The second Drop stays with the one that the first has
    /// brought, and four bars later its time is over.
    @Test func ofTwoDropsFifteenSecondsApartTheSecondBringsNobody() async throws {
        let music = MadeUpMusic(period: 60 / 128, sections: [0, 16, 24], drops: [16, 24])
        #expect(try await changes(in: music, bars: 40) == [Change(16, isCut: true), Change(28, isCut: true)])
    }

    /// Exactly 20 are enough, though the frames don't fall on the same places of both.
    @Test(arguments: [30.0, 59.94, 60, 120])
    func twentySecondsAreEnough(fps: Double) async throws {
        let music = MadeUpMusic(period: 60 / 96, sections: [0, 9, 17], drops: [9, 17])
        let stage = try CanvasRehearsal(to: music, fps: fps)
        try await stage.run(seconds: 17.5 * music.secondsPerBar)
        #expect(stage.switches.map(\.isCut) == [true, true])
        #expect(stage.switches.allSatisfy { $0.start.now.sinceDrop < 0.1 })
    }

    /// A map finds out better where in the song the music is. That is no other Drop, or whoever has just come on
    /// would play it and go after its 20 seconds.
    @Test func aCorrectionIsNoDrop() async throws {
        let music = MadeUpMusic(sections: [0, 16], drops: [16], isCorrected: true)
        #expect(try await changes(in: music, bars: 30) == [Change(16, isCut: true)])
    }

    // MARK: - Drops that are a surprise

    /// The first change is on bar 16. From there on the time of the next one runs, and it is over after another ten bars.
    @Test(arguments: [(18, 26), (20, 28), (22, 26), (24, 28), (29, 32 + 1)])
    func aSurpriseStaysWithWhoeverIsOn(drop: Int, cut: Int) async throws {
        let changes = try await changes(in: MadeUpMusic(drops: [drop]), bars: 34)
        #expect(changes == [Change(16), Change(cut, isCut: true)])
    }

    /// The council's: another one has just come on by plan, and on that bar line the bass comes back, which is heard
    /// 0.07 seconds later. It plays the Drop and has its 20 seconds, which are up to 20 bars in a fast song. The Cut
    /// comes after all of them.
    @Test(arguments: [
        (bpm: 120.0, beatsPerBar: 4, drop: 16, cut: 28), (174, 4, 16, 32), (108, 3, 16, 28), (150, 3, 32, 52),
    ])
    func aSurpriseOnAPlannedSwitchIsPlayedByTheNewOne(
        bpm: Double, beatsPerBar: Int, drop: Int, cut: Int
    ) async throws {
        let music = MadeUpMusic(period: 60 / bpm, beatsPerBar: beatsPerBar, drops: [drop])
        #expect(try await changes(in: music, bars: cut + 1) == [Change(drop), Change(cut, isCut: true)])
    }

    /// Whoever was to come next had been picked for the break before the Drop. Somebody else can still get ready who
    /// suits what comes after it, but not in a fast song, and the Cut matters more.
    @Test(arguments: [(120.0, "loud"), (174, "quiet")])
    func afterASurpriseComesSomebodyWhoSuitsIt(bpm: Double, id: String) async throws {
        let music = MadeUpMusic(period: 60 / bpm, drops: [30], energy: { $0 < 30 ? 0.2 : 0.8 })
        let stage = try CanvasRehearsal(to: music, buildTime: 0.5)
        stage.cast = Cast(
            all: [
                CanvasRehearsal.descriptor("a"), CanvasRehearsal.descriptor("quiet", energy: 0...0.5),
                CanvasRehearsal.descriptor("loud", energy: 0.5...1),
            ], month: 6)
        try await stage.run(until: 29.9 * music.secondsPerBar)
        #expect(stage.next?.id == "quiet")
        try await stage.run { !stage.switches.isEmpty }
        #expect(stage.selected == id && stage.switches[0].isCut)
        #expect(abs(stage.now - 34 * music.secondsPerBar) < 1 / stage.fps)
    }

    /// It takes four seconds to build one, and there were eight. So the Cut is a bar late, and still a Cut.
    @Test func theCutWaitsForWhoeverIsNotReady() async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(drops: [18]))
        try await stage.settle(on: "b")
        stage.buildTime = 4
        try await stage.run { stage.switches.count == 2 }
        #expect(stage.switches[1].isCut && stage.now == 27 * 2)
    }

    // MARK: - What stands in the way

    /// It takes twelve seconds to build one, and eight were left. So the bar line goes by, and the next one on which it
    /// can is taken.
    @Test(arguments: [([Int](), 16), ([16], 16)])
    func whoIsNotReadyComesOnTheNextBarLine(drops: [Int], bar: Int) async throws {
        let music = MadeUpMusic(sections: [0, bar], drops: drops)
        let stage = try CanvasRehearsal(to: music)
        try await stage.settle(on: "a")
        stage.buildTime = 12
        try await stage.run { stage.next?.frames ?? 0 >= Int(5 * stage.fps) }
        let ready = stage.now
        #expect(ready > Double(bar) * music.secondsPerBar)
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        let change = stage.switches[0]
        #expect(!change.isCut && change.isOnBarLine)
        #expect(change.ended - ready < music.secondsPerBar + Crossfade.shortest + 2 / stage.fps)
    }

    /// Somebody has a menu open on the Drop.
    @Test func nothingChangesUnderAMenu() async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(sections: [0, 16], drops: [16]))
        try await stage.run(until: 30)
        stage.isTuning = true
        try await stage.run(until: 33)
        stage.isTuning = false
        #expect(stage.switches.isEmpty && stage.next == nil)
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        let change = stage.switches[0]
        #expect(!change.isCut && change.isOnBarLine && change.unseen >= 5 && stage.now - 33 < 9)
    }

    /// The music is paused, and the Count goes on. The one that was to come rests, and comes on where the next Section
    /// begins.
    @Test func nothingChangesInSilence() async throws {
        let stage = try CanvasRehearsal()
        // A Crossfade would begin at 30.7.
        try await stage.run(until: 27.5)
        let next = try #require(stage.next)
        stage.isPaused = true
        try await stage.run(until: 39)
        #expect(stage.switches.isEmpty && !stage.lineup.isShared && stage.next === next)
        stage.isPaused = false
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        #expect(stage.now == 64 && stage.lineup.current?.visualizer === next)
    }

    /// Somebody pauses a file for a while. The Count goes on, but the Section on bar 40 isn't any nearer for that.
    @Test(arguments: [20.0, 60, 100])
    func aPauseIsNotPartOfTheSong(length: Double) async throws {
        let (song, start) = (MadeUpMusic(sections: [0, 40, 60]), 24.0)
        let stage = try CanvasRehearsal(to: { time in
            guard time >= start + length else { return song.moment(at: time) }
            var moment = song.moment(at: time - length)
            moment.beats += length / song.period
            moment.bar += Int(length / song.secondsPerBar)
            return moment
        })
        try await stage.run(until: start)
        stage.isPaused = true
        try await stage.run(until: start + length)
        stage.isPaused = false
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        #expect(abs(stage.now - length - 40 * song.secondsPerBar) < 1e-6)
    }

    /// The same in a new song in which little goes on. One visualizer has two of its Sections, and the pause isn't one.
    @Test func aPauseIsNoSection() async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(energy: { _ in 0.3 }))
        try await stage.run(until: 10)
        stage.isPaused = true
        try await stage.run(until: 70)
        stage.isPaused = false
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        // The next Section begins on bar 48, 18 bars into the song.
        #expect(stage.now == 128)
    }

    /// One of them doesn't work on this Mac. Another one comes on instead, and on time.
    @Test func whoeverCannotBeBuiltIsLeftOut() async throws {
        let stage = try CanvasRehearsal(buildTime: 0.5)
        stage.broken = ["b"]
        try await stage.run(until: 100)
        #expect(stage.switches.map(\.id) == ["c", "d", "a"] && stage.switches.map(\.ended) == [32, 64, 96])
        // Nobody asks for it over and over again.
        #expect(stage.tries <= 8)
    }

    /// The very frame in which it was to come on is lost. Everything is built anew, and it comes on later.
    @Test(arguments: [[Int](), [16]])
    func aLostFrameDoesNotLoseTheSwitch(drops: [Int]) async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(sections: [0, 16], drops: drops))
        try await stage.run(until: drops.isEmpty ? 30.69 : 31.99)
        #expect(stage.switches.isEmpty)
        for _ in 0..<3 {
            stage.losesFrame = true
            try await stage.run(seconds: 1 / stage.fps)
        }
        #expect(stage.switches.isEmpty)
        try await stage.run { stage.switches.last?.ended ?? .infinity <= stage.now }
        #expect(stage.switches[0].isOnBarLine && !stage.switches[0].isCut && stage.now < 41)
    }

    /// Hidden while it was drawing along. Somebody else comes instead.
    @Test func whoeverIsHiddenAtTheLastMomentStaysAway() async throws {
        let stage = try CanvasRehearsal()
        try await stage.run { stage.next?.frames ?? 0 > 60 }
        #expect(stage.next?.id == "b")
        stage.cast.hidden = ["b"]
        try await stage.run { !stage.switches.isEmpty }
        #expect(stage.selected == "c" && stage.switches[0].unseen >= 5)
    }

    @Test func withNobodyElseNothingChanges() async throws {
        let stage = try CanvasRehearsal()
        stage.cast.hidden = ["b", "c", "d", "gone"]
        try await stage.run(seconds: 100)
        #expect(stage.switches.isEmpty && stage.built.map(\.id) == ["a"])
    }

    /// Somebody has picked one by hand, and turns the Director back on much later. It has had its time by then.
    @Test func turnedBackOnItGoesOnSoon() async throws {
        let stage = try CanvasRehearsal()
        stage.isOn = false
        try await stage.run(until: 80)
        #expect(stage.switches.isEmpty)
        stage.isOn = true
        try await stage.run(until: 97)
        #expect(stage.switches.count == 1 && stage.switches[0].ended == 96)
    }

    // MARK: - Without a beat

    /// The first Hit after 30 seconds, or after 60 when little goes on.
    @Test(arguments: [(0.7, 32.0), (0.3, 64)])
    func withoutABeatItGoesByTheHits(energy: Double, time: Double) async throws {
        let stage = try CanvasRehearsal(to: MadeUpMusic(energy: { _ in energy }, gaps: [4]))
        try await stage.run { !stage.switches.isEmpty }
        #expect(abs(stage.now - time) < 1e-6)
        #expect(stage.lineup.fade?.lands == false, "it begins with the Hit")
        try await stage.run { stage.lineup.fade == nil }
        #expect(abs(stage.now - time - Crossfade.duration) < 2 / stage.fps)
    }

    /// In a new song it takes up to 16 seconds until the beat is known. Nobody changes on any old Hit until then.
    @Test func aBeatThatIsAwayForAMomentIsWaitedFor() async throws {
        let (beat, hits) = (MadeUpMusic(sections: [0, 100]), MadeUpMusic(gaps: [0.5]))
        let stage = try CanvasRehearsal(to: {
            (40..<56).contains($0) ? hits.moment(at: $0) : beat.moment(at: $0)
        })
        try await stage.run(until: 70)
        #expect(stage.switches.map(\.ended) == [64])
    }
}
