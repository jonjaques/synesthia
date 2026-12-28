import Foundation
import Testing

@testable import Synesthia

/// Tests for the half of the Yule log that has a right answer: the fuel
/// history, the spark showers, and the clock. How the fire *looks* is the
/// shader's business.
@MainActor
@Suite(.takesTurns)
struct HearthFireTests {

    private func uniforms(
        dt: Float = 1.0 / 60, speed: Float = 1, beatHit: Bool = false, trebleHit: Bool = false,
        reduceMotion: Bool = false
    ) -> VizUniforms {
        var u = VizUniforms()
        u.dt = dt
        u.speed = speed
        u.beatHit = beatHit ? 1 : 0
        u.trebleHit = trebleHit ? 1 : 0
        u.reduceMotion = reduceMotion ? 1 : 0
        return u
    }

    /// A snapshot with one register (four bands) at full and the rest silent.
    private func snapshot(register: Int) -> AudioSnapshot {
        var snapshot = AudioSnapshot()
        for band in (register * 4)..<(register * 4 + 4) { snapshot.bands[band] = 1 }
        return snapshot
    }

    private func fuel(_ fire: HearthFire, row: Int, lane: Int) -> Float {
        fire.state[HearthFire.Slot.fuel + row * HearthFire.laneCount + lane]
    }

    private func burst(_ fire: HearthFire, _ index: Int) -> (age: Float, strength: Float) {
        let slot = HearthFire.Slot.bursts + index * 4
        return (fire.state[slot], fire.state[slot + 2])
    }

    // MARK: - Layout

    /// Hand-transcribed from the `kHearth…` constants in Holidays.metal, for the
    /// same reason as `optionSlotsMatchTheShaderConstants`: restating the Swift
    /// side against itself would assert nothing.
    @Test func stateLayoutMatchesTheShaderConstants() {
        #expect(HearthFire.laneCount == 16)
        #expect(HearthFire.historySteps == 48)
        #expect(HearthFire.Slot.fuel == 0)
        #expect(HearthFire.Slot.bursts == 768)
        #expect(HearthFire.Slot.clock == 800)
        #expect(HearthFire.Slot.phase == 801)
        #expect(HearthFire.Slot.flare == 802)
        #expect(HearthFire.Slot.glow == 803)
        #expect(HearthFire.Slot.embers == 804)
        #expect(HearthFire.Slot.lean == 805)
        #expect(HearthFire.Slot.pace == 806)
        #expect(HearthFire.burstsPerKind == 4)
        #expect(HearthFire.ambientSparks == 48)
        #expect(HearthFire.sparksPerBeat == 36)
        #expect(HearthFire.sparksPerCrackle == 10)
    }

    /// `setFragmentBytes` refuses more than 4 KB.
    @Test func stateFitsInlineBytes() {
        #expect(HearthFire().state.count * MemoryLayout<Float>.stride <= 4096)
    }

    // MARK: - Fuel

    @Test func everyRegisterBurnsSomewhereWithTheBassInTheMiddle() {
        let registers = (0..<HearthFire.laneCount).map(HearthFire.register(ofLane:))
        #expect(Set(registers) == Set(0..<HearthFire.laneCount))
        #expect(registers[8] == 0)
        #expect(registers[7] == 1)
        #expect(registers.first == 15)
        #expect(registers.last == 14)
    }

    @Test func aBandFeedsOnlyItsOwnStrip() {
        var fire = HearthFire()
        for _ in 0..<10 { fire.advance(uniforms: uniforms(), snapshot: snapshot(register: 0)) }
        #expect(fuel(fire, row: 0, lane: 8) > 0.5)
        for lane in 0..<HearthFire.laneCount where lane != 8 {
            #expect(fuel(fire, row: 0, lane: lane) == 0)
        }
    }

    /// The point of the history: a hit shows up at the logs first and is found
    /// further back (which is to say, higher up the flame) as time passes.
    @Test func aHitClimbsTheHistory() {
        var fire = HearthFire()
        for _ in 0..<3 { fire.advance(uniforms: uniforms(), snapshot: snapshot(register: 0)) }
        #expect(fuel(fire, row: 0, lane: 8) > 0.5)
        #expect(fuel(fire, row: 20, lane: 8) == 0)

        for _ in 0..<60 where fuel(fire, row: 20, lane: 8) <= 0.5 {
            fire.advance(uniforms: uniforms(), snapshot: AudioSnapshot())
        }
        #expect(fuel(fire, row: 20, lane: 8) > 0.5)
        #expect(fuel(fire, row: 0, lane: 8) < 0.5)
    }

    /// The history is sampled on a fixed tick, so the music climbs at the same
    /// speed on a ProMotion display as on a 60 Hz one.
    @Test func climbSpeedDoesNotDependOnFrameRate() {
        func rowsReached(fps: Int) -> Int {
            var fire = HearthFire()
            for _ in 0..<(fps / 4) {
                fire.advance(
                    uniforms: uniforms(dt: 1 / Float(fps)), snapshot: snapshot(register: 0))
            }
            return (0..<HearthFire.historySteps).filter { fuel(fire, row: $0, lane: 8) > 0 }.count
        }
        let slow = rowsReached(fps: 60)
        #expect((13...16).contains(slow))
        #expect(abs(rowsReached(fps: 120) - slow) <= 1)
        #expect(abs(rowsReached(fps: 32) - slow) <= 2)
    }

    // MARK: - Showers

    @Test func nothingIsInTheAirAtLaunch() {
        let fire = HearthFire()
        for index in 0..<8 { #expect(burst(fire, index).age == HearthFire.burstLifetime) }
    }

    /// Hi-hats land several times a second. They must not evict a beat whose
    /// sparks are still rising.
    @Test func crackleNeverEvictsABeat() {
        var fire = HearthFire()
        fire.advance(uniforms: uniforms(beatHit: true), snapshot: AudioSnapshot())
        for _ in 0..<12 {
            fire.advance(uniforms: uniforms(trebleHit: true), snapshot: AudioSnapshot())
        }
        let shower = burst(fire, 0)
        #expect(shower.strength > 0)
        #expect(abs(shower.age - 12.0 / 60) < 0.001)
        for index in 4..<8 { #expect(burst(fire, index).age < HearthFire.burstLifetime) }
    }

    /// The ring only holds four beats. At the bottom of the Speed slider the
    /// first one still has to be nearly burnt out by the time the fifth lands
    /// on it, or its sparks all vanish at once in mid-air.
    @Test func aSlowFireDoesNotEvictABrightShower() {
        var fire = HearthFire()
        fire.advance(uniforms: uniforms(speed: 0.2, beatHit: true), snapshot: AudioSnapshot())
        // Two seconds: four beats at 120 BPM.
        for _ in 0..<120 { fire.advance(uniforms: uniforms(speed: 0.2), snapshot: AudioSnapshot()) }
        #expect(burst(fire, 0).age > 0.95)
    }

    /// A shower is a flash with nothing in it to damp, so it doesn't happen.
    @Test func reduceMotionThrowsNoShowers() {
        var fire = HearthFire()
        fire.advance(
            uniforms: uniforms(beatHit: true, trebleHit: true, reduceMotion: true),
            snapshot: AudioSnapshot())
        for index in 0..<8 { #expect(burst(fire, index).strength == 0) }
    }

    /// …and the flames swell instead of jumping.
    @Test func reduceMotionSlowsTheFlames() {
        var lively = HearthFire()
        var calm = HearthFire()
        for _ in 0..<4 {
            lively.advance(uniforms: uniforms(), snapshot: snapshot(register: 0))
            calm.advance(uniforms: uniforms(reduceMotion: true), snapshot: snapshot(register: 0))
        }
        #expect(fuel(calm, row: 0, lane: 8) > 0)
        #expect(fuel(calm, row: 0, lane: 8) < fuel(lively, row: 0, lane: 8) * 0.25)
    }

    // MARK: - Clock

    /// Speed changes the rate, never the position: the old `time * speed`
    /// idiom throws the fire to a different frame on every slider tick.
    @Test func changingSpeedDoesNotJumpTheClock() {
        var fire = HearthFire()
        for _ in 0..<60 { fire.advance(uniforms: uniforms(), snapshot: AudioSnapshot()) }
        let before = fire.state[HearthFire.Slot.clock]
        fire.advance(uniforms: uniforms(speed: 3), snapshot: AudioSnapshot())
        #expect(abs(fire.state[HearthFire.Slot.clock] - before - HearthFire.pace(3) / 60) < 0.0001)
    }

    /// Below 1 the slider means what it says. Above it the flames get faster too,
    /// but at three times the pace they would flash.
    @Test func theFlamesNeverRaceAlong() {
        #expect(HearthFire.pace(0.2) == 0.2)
        #expect(HearthFire.pace(1) == 1)
        #expect(HearthFire.pace(2) > 1)
        #expect(HearthFire.pace(3) > HearthFire.pace(2))
        #expect(HearthFire.pace(3) <= 1.5)
    }

    /// An evening's burning stays inside the range the shader's noise is exact
    /// over. (`dt` is clamped, so the hours are run off with `speed`.)
    @Test func clockWraps() {
        var fire = HearthFire()
        for _ in 0..<200 {
            fire.advance(uniforms: uniforms(dt: 0.1, speed: 1000), snapshot: AudioSnapshot())
            #expect((0..<HearthFire.clockPeriod).contains(fire.state[HearthFire.Slot.clock]))
        }
    }

    // MARK: - The descriptor

    /// The flame color is persisted as an index, so this order is a file
    /// format: append to it, never reorder it.
    @Test func flameColorsKeepTheirIndices() {
        #expect(
            HolidaysVisualizer.flameColors == [
                "Natural", "Red & Green", "Blue & Silver", "Green", "Violet", "Match Palette",
            ])
    }

    @Test func theFireIsNaturalByDefault() throws {
        let descriptor = HolidaysVisualizer.descriptor
        let option = try #require(descriptor.options.first { $0.id == "flameColor" })
        #expect(VisualizerTuning.defaults(for: descriptor).value(for: option) == 0)
        #expect(option.range == 0...5)
    }
}
