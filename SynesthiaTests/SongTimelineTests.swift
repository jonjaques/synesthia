import Foundation
import Testing

@testable import Synesthia

/// What is on the timeline, where a click on it goes, and what VoiceOver says about it.
nonisolated struct SongTimelineTests {
    /// Two minutes, a beat every half second. The second Section begins with the first Drop, and the last Drop is in the
    /// middle of one.
    private static func map(
        sections: [Double] = [0, 30, 62, 90], drops: [Double] = [30, 100]
    ) throws -> SongMap {
        let beats = Array(stride(from: 0.0, to: 120, by: 0.5))
        return try #require(
            SongMap(
                length: 120, beats: beats, bars: Array(stride(from: 0.0, to: 120, by: 2)), sections: sections,
                drops: drops, builds: drops.map { $0 - 8 }, playing: Data(count: 2_400),
                loudness: [Float](repeating: 0, count: beats.count)))
    }

    private static func timeline() throws -> SongTimeline { try SongTimeline(map()) }

    // MARK: - What is on it

    @Test func aTickForEachSectionAndADotForEachDrop() throws {
        let timeline = try Self.timeline()
        #expect(timeline.marks.map(\.position) == [0, 30, 62, 90, 100])
        #expect(timeline.marks.map(\.kind) == [.section, .drop, .section, .section, .drop])
        // The numbers count those too that aren't there because a Drop is.
        #expect(timeline.marks.map(\.number) == [1, 1, 3, 4, 2] && timeline.sections == 4)
        #expect(Set(timeline.marks.map(\.id)).count == 5)
        #expect(
            timeline.marks.map { timeline.fraction(of: $0.position) * 12 }.map { $0.rounded() } == [
                0, 3, 6, 9, 10,
            ])
    }

    /// The Demo Track, whose map comes with the app.
    @Test func theDemoTrackHasOne() throws {
        let map = try #require(DemoTrack.url.flatMap { SongMapper().bundledMap(of: $0) })
        let timeline = SongTimeline(map)
        #expect(timeline.marks.filter { $0.kind == .drop }.map(\.position) == map.drops && !map.drops.isEmpty)
        for section in map.sections {
            #expect(timeline.marks.contains { abs($0.position - section) < 0.25 })
        }
    }

    @Test func outOfTheSongIsAtItsEnds() throws {
        let timeline = try Self.timeline()
        #expect(timeline.fraction(of: -3) == 0 && timeline.fraction(of: 130) == 1)
        #expect(timeline.target(at: -0.1, reach: 0).position == 0)
        #expect(timeline.target(at: 1.1, reach: 0).position == 120)
    }

    // MARK: - Where a click goes

    /// Whoever clicks next to a mark means the mark, and lands on it and not beside it.
    @Test(arguments: [-0.019, -0.01, 0, 0.01, 0.019])
    func aClickNextToAMarkGoesToIt(off: Double) throws {
        let timeline = try Self.timeline()
        for mark in timeline.marks {
            let target = timeline.target(at: timeline.fraction(of: mark.position) + off, reach: 0.02)
            #expect(target.mark == mark && target.position == mark.position)
        }
        let elsewhere = timeline.target(at: 0.4 + off, reach: 0.02)
        #expect(elsewhere.mark == nil && abs(elsewhere.position - 48 - off * 120) < 0.001)
    }

    /// The Section at 90 and the Drop at 100 are both within reach of a click between them.
    @Test func theDropWinsOverTheSectionNextToIt() throws {
        let timeline = try Self.timeline()
        #expect(timeline.target(at: 95.0 / 120, reach: 0.1).mark?.kind == .drop)
        #expect(timeline.target(at: 91.0 / 120, reach: 0.1).mark?.kind == .section)
    }

    // MARK: - From mark to mark

    @Test func theNextOneAndTheOneBefore() throws {
        let timeline = try Self.timeline()
        // From the start to the end, and each time it is a moment before or behind the mark by then.
        for late in [-0.1, 0, 0.1] {
            var (position, passed) = (late, [Double]())
            while let next = timeline.next(after: position) {
                passed.append(next.position)
                position = next.position + late
            }
            #expect(passed == [30, 62, 90, 100])
        }
        #expect(timeline.next(after: 31, .drop)?.position == 100 && timeline.next(after: 100, .drop) == nil)
        #expect(timeline.next(after: 119) == nil)

        // Right after one it goes to the one before it, and later on to its beginning.
        #expect(timeline.place(.previous, from: 95) == 90 && timeline.place(.previous, from: 91) == 62)
        #expect(timeline.place(.previous, from: 0.5) == 0 && timeline.place(.previous, from: 0) == nil)
    }

    /// What the menu bar offers in a song, and that a file without a map can still be skipped through
    /// (`timeline-commands-that-never-work`).
    @Test func aSongHasTheStepsThatLeadSomewhere() throws {
        let steps: [SongTimeline.Step] = [.next, .previous, .nextDrop, .forward, .back]
        let (all, none) = (try Self.timeline(), SongTimeline(try Self.map(drops: [])))
        #expect(steps.allSatisfy(all.has))
        #expect(steps.filter(none.has) == [.next, .previous, .forward, .back])

        func skips(_ position: Double) -> [Double?] {
            steps.map { SongTimeline.skip($0, from: position, in: 10_800) }
        }
        #expect(skips(5_400) == [nil, nil, nil, 5_405, 5_395])
        #expect(skips(0) == [nil, nil, nil, 5, nil] && skips(3)[4] == 0 && skips(10_797)[3] == nil)
    }

    /// The first bar line isn't always at the start of the song. Going back in what comes before it goes back.
    @Test func beforeTheFirstMarkIsTheStart() throws {
        let timeline = SongTimeline(try Self.map(sections: [12, 44], drops: []))
        #expect(timeline.marks.map(\.position) == [12, 44])
        for position in [5.0, 11, 13] { #expect(timeline.place(.previous, from: position) == 0) }
        #expect(timeline.place(.previous, from: 15) == 12 && timeline.place(.previous, from: 0) == nil)
        #expect(timeline.place(.next, from: 5) == 12)
    }

    /// What the arrow keys, the menu bar and VoiceOver do.
    @Test func everyStepGoesSomewhereOrNowhere() throws {
        let timeline = try Self.timeline()
        #expect(timeline.place(.next, from: 31) == 62 && timeline.place(.next, from: 101) == nil)
        // Round and round, for whoever wants to see the same Drop once more.
        #expect(timeline.place(.nextDrop, from: 31) == 100 && timeline.place(.nextDrop, from: 101) == 30)
        #expect(try SongTimeline(Self.map(drops: [])).place(.nextDrop, from: 0) == nil)
        // Places between two marks, which nothing else reaches without a pointer.
        #expect(timeline.place(.forward, from: 40) == 45 && timeline.place(.back, from: 40) == 35)
        #expect(timeline.place(.back, from: 3) == 0 && timeline.place(.back, from: 0) == nil)
        #expect(timeline.place(.forward, from: 117) == nil)
    }

    /// The time next to the line has room for the longest that there can be, and no more.
    @Test(arguments: [(599.0, 24.0), (600, 31), (3_599, 31), (3_600, 40)])
    func theLineGetsWhatTheTimeLeaves(length: Double, time: CGFloat) {
        #expect(SongTimelineView.timeWidth(length: length) == time)
        #expect(SongTimelineView.lineWidth(in: 360, length: length) == 352 - time)
    }

    // MARK: - In words

    /// VoiceOver has every mark as something to do, and no two of them are called the same.
    @Test func everyMarkHasANameOfItsOwn() throws {
        let timeline = try Self.timeline()
        let actions = timeline.marks.map { String(localized: SongTimeline.action(for: $0)) }
        #expect(
            actions == [
                "Go to Section 1 at 0:00", "Go to Drop at 0:30", "Go to Section 3 at 1:02",
                "Go to Section 4 at 1:30",
                "Go to Drop at 1:40",
            ])
        #expect(timeline.marks.map { String(localized: SongTimeline.name(of: $0)) }.contains("Drop at 1:40"))
        #expect(String(localized: SongTimeline.name(of: timeline.target(at: 0.4, reach: 0))) == "Go to 0:48")
    }

    @Test func itSaysWhereTheMusicIs() throws {
        let timeline = try Self.timeline()
        #expect(String(localized: timeline.value(at: 0)) == "0:00 of 2:00, Section 1 of 4")
        #expect(String(localized: timeline.value(at: 72.9)) == "1:12 of 2:00, Section 3 of 4")
    }

    @Test(arguments: [
        (0.0, "0:00"), (59.99, "0:59"), (60, "1:00"), (754, "12:34"), (3_599, "59:59"), (3_661, "1:01:01"),
    ])
    func timesReadLikeThoseOfAPlayer(seconds: Double, text: String) {
        #expect(SongTimeline.time(seconds) == text)
    }
}
