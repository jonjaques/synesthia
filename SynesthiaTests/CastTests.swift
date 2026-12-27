import Foundation
import Testing

@testable import Synesthia

/// Whom the Director picks. There are five visualizers today and there will be 22, so these are made up.
@MainActor
struct CastTests {
    private func visualizer(
        _ id: String, _ energy: ClosedRange<Double> = 0...1, isBright: Bool = false, month: Int? = nil
    ) -> VisualizerDescriptor {
        VisualizerDescriptor(
            id: id, name: id, tagline: "", energy: energy, isBright: isBright, month: month, options: []
        ) { _, _, _ in throw VisualizerError.allocationFailed("only a name") }
    }

    /// How often each comes up, of a thousand throws of the dice.
    private func picks(
        _ cast: Cast, after current: String, recent: [String] = [], energy: Double = 0.5
    ) -> [String: Int] {
        (0..<1_000).reduce(into: [:]) { picks, throwing in
            let id = cast.next(after: current, recent: recent, energy: energy, dice: Double(throwing) / 1_000)
            picks[id ?? "nobody", default: 0] += 1
        }
    }

    // MARK: - What never gives way

    /// Not hidden, not out of season and not the one that is on, whatever else that means.
    @Test func someNeverComeOn() {
        let all = [
            visualizer("on"), visualizer("hidden"), visualizer("log", month: 12),
            visualizer("last", 0.9...1, isBright: true),
        ]
        var cast = Cast(
            all: all, hidden: ["hidden", "gone"], favorites: ["hidden", "log", "gone"], month: 11)
        #expect(picks(cast, after: "on", recent: ["last"], energy: 0) == ["last": 1_000])
        #expect(!cast.allows("hidden") && !cast.allows("log") && !cast.allows("gone") && cast.allows("last"))

        cast.hidden.insert("last")
        #expect(picks(cast, after: "on") == ["nobody": 1_000])
        // Somebody can have picked a hidden one by hand and turned the Director on again.
        #expect(picks(cast, after: "last") == ["on": 1_000])
        #expect(picks(Cast(all: [], month: 1), after: "on") == ["nobody": 1_000])

        cast = Cast(all: all, hidden: ["hidden", "last"], month: 12)
        #expect(picks(cast, after: "on") == ["log": 1_000])
    }

    /// Of those that come with the app only one has a season.
    @Test func holidaysIsForDecember() {
        let all = VisualizerRegistry.shared.all
        #expect(all.filter { $0.month != nil }.map(\.id) == ["holidays"])
        for month in 1...12 {
            #expect(Cast(all: all, month: month).allows("holidays") == (month == 12))
        }
    }

    // MARK: - What gives way

    /// Of three wishes each is only given up when nobody is left who fulfills it together with those that
    /// matter more. Tried on a thousand casts of any size.
    @Test func eachWishOnlyGivesWayWhenItHasTo() throws {
        var dice = Dice(14)
        var givenUp = [0, 0, 0]
        for _ in 0..<1_000 {
            let all = (0..<Int.random(in: 2...12, using: &dice)).map { number in
                let low = Double.random(in: 0...0.7, using: &dice)
                return visualizer("\(number)", low...low + 0.3, isBright: dice.roll() < 0.4)
            }
            let energy = dice.roll()
            let current = try #require(all.randomElement(using: &dice))
            let recent = (0..<Int.random(in: 0...8, using: &dice)).map { _ in
                all.randomElement(using: &dice)!.id
            }
            let id = Cast(all: all, month: 1)
                .next(after: current.id, recent: recent, energy: energy, dice: dice.roll())
            let next = try #require(all.first { $0.id == id })
            #expect(next.id != current.id)

            let others = all.filter { $0.id != current.id }
            let isNew = { (one: VisualizerDescriptor) in !recent.suffix(5).contains(one.id) }
            let isCalm = { (one: VisualizerDescriptor) in !current.isBright || !one.isBright }
            let fits = { (one: VisualizerDescriptor) in one.energy.contains(energy) }
            // The plan's order: first the energy goes, then the brightness, then who was on lately.
            if others.contains(where: { isNew($0) && isCalm($0) && fits($0) }) {
                #expect(isNew(next) && isCalm(next) && fits(next))
            } else if others.contains(where: { isNew($0) && isCalm($0) }) {
                #expect(isNew(next) && isCalm(next))
                givenUp[0] += 1
            } else if others.contains(where: isNew) {
                // And whoever fits is still taken first.
                let isBest = fits(next) || !others.contains { isNew($0) && fits($0) }
                #expect(isNew(next) && isBest)
                givenUp[1] += 1
            } else {
                givenUp[2] += 1
            }
        }
        #expect(givenUp.allSatisfy { $0 > 20 }, "\(givenUp)")
    }

    /// With five of them all but the newest have been on among the last five. Then the ones that have been away
    /// longest come first, or two of them could take turns for ever.
    @Test func withAFewTheyStillTakeTurns() {
        let cast = Cast(all: ["a", "b", "c", "d", "e"].map { visualizer($0) }, month: 1)
        #expect(Set(picks(cast, after: "a", recent: ["c", "b", "d", "e"]).keys) == ["b", "c"])
        #expect(Set(picks(cast, after: "a", recent: ["b"]).keys) == ["c", "d", "e"])
        // With two there is no choice.
        let two = Cast(all: [visualizer("a"), visualizer("b")], month: 1)
        #expect(picks(two, after: "a", recent: ["a", "b"]) == ["b": 1_000])
    }

    /// More can go on than a song has shown so far.
    @Test func anyEnergyWillDo() {
        let cast = Cast(
            all: [visualizer("a"), visualizer("quiet", 0...0.4), visualizer("loud", 0.6...1)], month: 1)
        #expect(picks(cast, after: "a", energy: -0.1) == ["quiet": 1_000])
        #expect(picks(cast, after: "a", energy: 1.1) == ["loud": 1_000])
        #expect(Set(picks(cast, after: "a", energy: 0.5).keys) == ["quiet", "loud"])
    }

    // MARK: - Favorites

    @Test func favoritesComeUpTwiceAsOften() {
        var cast = Cast(all: ["on", "a", "b", "c"].map { visualizer($0) }, month: 1)
        cast.favorites = ["b"]
        #expect(picks(cast, after: "on") == ["a": 250, "b": 500, "c": 250])
        // But not one after the other.
        #expect(picks(cast, after: "on", recent: ["b"])["b"] == nil)
    }

    /// 22 of them for a day. Nobody is left out, and none comes back before six others have been on.
    @Test func everybodyGetsATurn() {
        var dice = Dice(22)
        let all = (0..<22).map { visualizer("\($0)", isBright: $0 % 5 == 0) }
        let cast = Cast(all: all, favorites: ["3"], month: 1)
        var on = ["0"]
        for _ in 0..<2_000 {
            let last = on[on.count - 1]
            on.append(
                cast.next(after: last, recent: on.dropLast().suffix(5), energy: 0.5, dice: dice.roll())!)
        }
        for index in on.indices.dropFirst(6) { #expect(!on[index - 6..<index].contains(on[index])) }
        let counts = Dictionary(grouping: on, by: { $0 }).mapValues(\.count)
        #expect(counts.count == 22)
        let others = Double(2_000 - counts["3"]!) / 21
        #expect(Double(counts["3"]!) > 1.4 * others, "the favorite")
    }
}
