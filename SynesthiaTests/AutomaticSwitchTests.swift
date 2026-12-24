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
            case .prepare(let id):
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

    /// The first build after an update takes half a second. Asked for on the beat
    /// itself, the switch would land well behind it.
    @Test func theNextOneIsAskedForSecondsAhead() throws {
        for pace in [0.35, 0.5, 1, 2] {
            let first = try #require(firstSwitch(rules(beats: 32, seconds: 30), secondsPerBeat: pace))
            let preparedAt = try #require(first.preparedAt)
            #expect(first.time - preparedAt > 2, "\(pace) s to a beat")
            #expect(first.time - preparedAt < 20, "\(pace) s to a beat: a second visualizer for too long")
        }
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
        #expect(automatic.advance(current: "a", hasBeatHit: false, dt: 1, rules: rules) == .prepare("b"))
        #expect(automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules) == .go("b"))
    }

    /// Whoever has just picked a visualizer gets to look at it.
    @Test func aPickByHandStartsTheCountOver() {
        var automatic = AutomaticSwitch()
        let rules = rules(beats: 20, seconds: 20)
        for _ in 0..<19 { _ = automatic.advance(current: "a", hasBeatHit: true, dt: 1, rules: rules) }
        for beat in 1...19 {
            let step = automatic.advance(current: "c", hasBeatHit: true, dt: 1, rules: rules)
            #expect(step == (beat < 15 ? .stay : .prepare("d")), "beat \(beat)")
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
        #expect(rules.order == VisualizerRegistry.all.map(\.id))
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
