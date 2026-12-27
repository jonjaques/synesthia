import Foundation
import Testing

@testable import Synesthia

/// Tests for the canvas moving on by itself.
///
/// The one thing nobody can check by looking is what it does *not* do: switch
/// between two beats, switch early, or switch at all for somebody who never
/// asked or who has Reduce Motion on.
@MainActor
struct AutomaticSwitchTests {

    private func rules(
        isOn: Bool = true, beats: Int = 16, seconds: Double = 10,
        order: [String] = ["a", "b", "c", "d"], excluded: Set<String> = []
    ) -> AutomaticSwitch.Rules {
        AutomaticSwitch.Rules(isOn: isOn, beats: beats, seconds: seconds, order: order, excluded: excluded)
    }

    /// Runs a steady kick past it at 60 frames a second, and says when it first
    /// wants to move on. The first kick lands one interval in.
    private func firstSwitch(
        _ rules: AutomaticSwitch.Rules, current: String = "a", secondsPerBeat: Double, limit: Double = 200
    ) -> (time: Double, beat: Int, to: String, preparedAt: Double?)? {
        var automatic = AutomaticSwitch()
        var beat = 0
        var preparedAt: Double?
        for frame in 1...Int(limit * 60) {
            let time = Double(frame) / 60
            let hit = Int(time / secondsPerBeat + 1e-9) > beat
            if hit { beat += 1 }
            switch automatic.advance(current: current, hasBeatHit: hit, dt: 1.0 / 60, rules: rules) {
            case .stay: break
            case .prepare(let id, _):
                if preparedAt == nil { preparedAt = time }
                #expect(id == rules.next(after: current))
            case .go(let id):
                #expect(hit, "switched between two beats")
                return (time, beat, id, preparedAt)
            }
        }
        return nil
    }

    // MARK: - When

    @Test func aSlowSongSwitchesOnTheLastOfItsBeats() throws {
        // 16 beats at 60 to the minute take 16 s, which is past the minimum.
        let first = try #require(firstSwitch(rules(), secondsPerBeat: 1))
        #expect(first.beat == 16)
        #expect(first.to == "b")
    }

    @Test func aFastSongWaitsForTheMinimumTimeAndThenForABeat() throws {
        // 16 beats at 150 to the minute are over after 6.4 s.
        let first = try #require(firstSwitch(rules(), secondsPerBeat: 0.4))
        #expect(first.time >= 10)
        #expect(first.time <= 10.4 + 1.0 / 60)
    }

    /// The first build after an update takes half a second, and then the next one has
    /// five seconds to draw along.
    @Test(arguments: [0.35, 0.47, 1, 2])
    func theNextOneIsAskedForEightSecondsAhead(pace: Double) throws {
        let first = try #require(firstSwitch(rules(beats: 32, seconds: 30), secondsPerBeat: pace))
        let preparedAt = try #require(first.preparedAt)
        #expect(abs(first.time - preparedAt - AutomaticSwitch.headStart) < 0.05)
    }

    /// How long it still takes, by what it said in every frame of the last eight
    /// seconds. The kicks come a little early and late, as they do. None is due close to
    /// the last second, see the next test.
    @Test(arguments: [
        (pace: 0.4, beats: 32, seconds: 10.0), (pace: 0.6, beats: 8, seconds: 30.3),
        (pace: 0.7, beats: 16, seconds: 0), (pace: 1.7, beats: 8, seconds: 10),
    ])
    func itKnowsWhenThatWillBe(pace: Double, beats: Int, seconds: Double) throws {
        var automatic = AutomaticSwitch()
        let rules = rules(beats: beats, seconds: seconds)
        var said: [(at: Double, left: Double)] = []
        var kicks = 0
        var switched: Double?
        for frame in 1...(60 * 60) where switched == nil {
            let time = Double(frame) / 60
            let kick = Double(kicks + 1) * pace + (kicks.isMultiple(of: 2) ? 0.02 : -0.02)
            if time >= kick { kicks += 1 }
            switch automatic.advance(current: "a", hasBeatHit: time >= kick, dt: 1.0 / 60, rules: rules) {
            case .stay: break
            case .prepare(_, let left): said.append((time, left))
            case .go: switched = time
            }
        }
        let time = try #require(switched)
        #expect(said.count > 300)
        let worst = said.map { abs($0.at + $0.left - time) }.max() ?? .infinity
        #expect(worst < 0.4)
    }

    /// Ten seconds at 120 to the minute end right on a kick, and which side of it is up
    /// to rounding. If it says anything wrong, then too soon.
    @Test func aTieIsTakenForTheEarlierKick() throws {
        var automatic = AutomaticSwitch()
        var said: [(at: Double, left: Double)] = []
        for frame in 1...(20 * 60) {
            let time = Double(frame) / 60
            let step = automatic.advance(
                current: "a", hasBeatHit: frame.isMultiple(of: 30), dt: 1.0 / 60, rules: rules())
            if case .prepare(_, let left) = step { said.append((time, left)) }
            if case .go = step {
                #expect(said.count > 300)
                #expect(said.allSatisfy { $0.at + $0.left < time + 0.05 })
                #expect(said.allSatisfy { $0.at + $0.left > time - 0.55 })
                return
            }
        }
        Issue.record("it never switched")
    }

    /// In a break the moment moves away, and closer again when the music goes on. The next
    /// one stays asked for all the while: whoever was built for it is still needed.
    @Test func aBreakPutsItOff() throws {
        var automatic = AutomaticSwitch()
        let rules = rules(beats: 16, seconds: 0)
        for frame in 1...(7 * 60) {
            _ = automatic.advance(current: "a", hasBeatHit: frame % 30 == 0, dt: 1.0 / 60, rules: rules)
        }
        var left: [Double] = []
        for frame in 1...(21 * 60) {
            let step = automatic.advance(
                current: "a", hasBeatHit: frame == 21 * 60, dt: 1.0 / 60, rules: rules)
            guard case .prepare("b", let seconds) = step else {
                Issue.record("\(step) in frame \(frame)")
                return
            }
            left.append(seconds)
        }
        #expect(try #require(left.first) < 1.5)
        #expect(left[20 * 60 - 1] > 20)
        #expect(try #require(left.last) < 3)
    }

    @Test func musicWithoutABeatStaysWhereItIs() {
        #expect(firstSwitch(rules(), secondsPerBeat: 1000) == nil)
    }

    /// A build that isn't done in time costs a beat, and not the whole count.
    @Test func aMissedBeatIsFollowedByTheNext() {
        var automatic = AutomaticSwitch()
        let rules = rules(beats: 2, seconds: 0)
        _ = automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules)
        #expect(automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules) == .go("b"))
        let step = automatic.advance(current: "a", hasBeatHit: false, dt: 1, rules: rules)
        #expect(step == .prepare("b", in: 0), "a kick is due right now")
        #expect(automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules) == .go("b"))
    }

    /// Whoever has just picked a visualizer gets to look at it.
    @Test func aPickByHandStartsTheCountOver() {
        var automatic = AutomaticSwitch()
        let rules = rules(beats: 20, seconds: 20)
        for _ in 0..<19 { _ = automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules) }
        for beat in 1...19 {
            let step = automatic.advance(current: "c", hasBeatHit: true, dt: 1, rules: rules)
            #expect(step == (beat < 12 ? .stay : .prepare("d", in: Double(20 - beat))), "beat \(beat)")
        }
        #expect(automatic.advance(current: "c", hasBeatHit: true, dt: 1, rules: rules) == .go("d"))
    }

    // MARK: - Where to

    @Test func itGoesThroughTheMenuInOrderAndAroundAgain() {
        let rules = rules(excluded: ["b"])
        #expect(rules.next(after: "a") == "c")
        #expect(rules.next(after: "c") == "d")
        #expect(rules.next(after: "d") == "a")
        // One that doesn't take part, picked by hand, still has a place in the order.
        #expect(rules.next(after: "b") == "c")
        // One this version doesn't know.
        #expect(rules.next(after: "retired") == "a")
    }

    @Test func withNothingToSwitchToItStays() {
        #expect(rules(excluded: ["b", "c", "d"]).next(after: "a") == nil)
        #expect(rules(excluded: ["a", "b", "c", "d"]).next(after: "a") == nil)
        #expect(firstSwitch(rules(excluded: ["b", "c", "d"]), secondsPerBeat: 0.5) == nil)
    }

    // MARK: - Whether

    @Test func offMeansOffAndForgetsTheCount() {
        var automatic = AutomaticSwitch()
        for _ in 0..<100 {
            #expect(
                automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules(isOn: false)) == .stay)
        }
        // Turned on, it doesn't go off at once.
        #expect(automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules(beats: 32)) == .stay)
    }

    // MARK: - The settings

    private func makeStore(_ name: String = #function) -> UserDefaults {
        let suite = "SynesthiaTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    @Test func aFreshInstallNeverSwitchesByItself() {
        let settings = AutomaticSwitchSettings(defaults: makeStore())
        #expect(!settings.isOn)
        #expect(!settings.rules(reduceMotion: false).isOn)
        #expect(settings.hasEnough)
    }

    @Test func reduceMotionWinsOverTheSetting() {
        let settings = AutomaticSwitchSettings(defaults: makeStore())
        settings.isOn = true
        #expect(settings.rules(reduceMotion: false).isOn)
        #expect(!settings.rules(reduceMotion: true).isOn)
        #expect(settings.isOn, "the setting itself is the user's, and comes back with motion")
    }

    @Test func settingsSurviveARelaunch() {
        let store = makeStore()
        let settings = AutomaticSwitchSettings(defaults: store)
        settings.isOn = true
        settings.beats = 64
        settings.seconds = 120
        settings.setTakesPart("holidays", false)

        let rules = AutomaticSwitchSettings(defaults: store).rules(reduceMotion: false)
        #expect(rules.isOn)
        #expect(rules.beats == 64)
        #expect(rules.seconds == 120)
        #expect(rules.excluded == ["holidays"])
        #expect(rules.order == VisualizerRegistry.shared.all.map(\.id))
    }

    /// A pop-up menu without a matching entry is blank.
    @Test func aStoredNumberThatIsNotOnTheMenuFallsBack() {
        let store = makeStore()
        store.set(7, forKey: "automaticSwitchBeats")
        store.set(-1, forKey: "automaticSwitchSeconds")
        let settings = AutomaticSwitchSettings(defaults: store)
        #expect(AutomaticSwitchSettings.beatChoices.contains(settings.beats))
        #expect(AutomaticSwitchSettings.secondChoices.contains(settings.seconds))
    }
}
