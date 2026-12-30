import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for what happens in the street of Rain: the beat, the Build, the gust of a Drop, the hours and the
/// cars.
@MainActor @Suite(.takesTurns)
struct RainNightTests {

    /// An evening as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Evening {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        /// What the Analyzer says.
        var snapshot = AudioSnapshot()
        var isCalm = false
        /// The beat with a Drop on it that a Song Map knows of, and how long its Build is.
        var drop: Double?
        var building = 16.0

        private(set) var u = VizUniforms()
        private(set) var frame = RainNight.Frame()
        private(set) var events = RainNight.Events()
        private(set) var night = RainNight()
        private var composer = FrameComposer()
        private var time: Float = 0
        /// How high the canvas is.
        var height: Float = 1200

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength) = (perBar, 1)
        }

        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.bar = Int(beat) / moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                moment.toDrop = left > 0 ? left : SongMoment.farAway
                moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                // It takes a moment to go after the Drop.
                moment.build = left > 0 ? max(1 - left / building, 0) : max(0.9 + left / 2, 0)
            }
            composer.advance(
                snapshot: snapshot, moment: moment, time: time, dt: Float(dt), reduceMotion: isCalm,
                music: nil)
            time += Float(dt)
            u = composer.uniforms(
                tuning: VisualizerTuning.defaults(for: RainVisualizer.descriptor),
                descriptor: RainVisualizer.descriptor, resolution: SIMD2(1.6 * height, height), sinceBuild: 1)
            (frame, events) = night.advance(u, mist: 1)
            // The gust crosses the window in the pane, which isn't here.
            if events.gust != nil { night.follow(-1) }
        }

        mutating func go(beats: Double) { for _ in 0..<Int(beats * moment.period * 64) { go() } }

        /// Where the camera is.
        var chair: SIMD3<Float> { SIMD3(frame.look.x, frame.look.y, frame.lens) }
    }

    // MARK: - The beat

    /// Half of the lights flare on a beat, first one side of the street and then the other, and all of them
    /// on the first.
    @Test(arguments: [3, 4])
    func theBeatGoesFromSideToSide(perBar: Int) {
        var evening = Evening(perBar: perBar)
        var sides: [Float] = []
        for _ in 0..<(12 * 32) {
            evening.go()
            guard evening.events.pulse > 0 else { continue }
            #expect(evening.frame.pulseAge[0] < 0.05 && evening.frame.pulseLight[0] == evening.events.pulse)
            #expect(evening.events.isFirst == (evening.moment.beatInBar == 0))
            #expect((evening.frame.pulseSide[0] == 0) == evening.events.isFirst)
            sides.append(evening.frame.pulseSide[0])
        }
        #expect(sides.count >= 11)
        for (side, next) in zip(sides, sides.dropFirst()) where side != 0 { #expect(next != side) }
    }

    /// Without a clock a roll sets off as many Pulses as there can be, and each one lights less. With one a
    /// fast song keeps all of its light. At more than about 0.4 a neon sign next to the camera flashed in a wide window.
    @Test func aRollLightsLess() {
        func light(every frames: Int, confidence: Float) -> Float {
            var night = RainNight()
            var u = VizUniforms()
            (u.dt, u.resolution, u.bpm, u.clockConfidence) = (1 / 60, SIMD2(1920, 1200), 174, confidence)
            var frame = RainNight.Frame()
            for step in 0...(8 * frames) {
                u.beatHit = step.isMultiple(of: frames) ? 1 : 0
                u.beat = step.isMultiple(of: frames) ? 1 : 0.5
                (frame, _) = night.advance(u, mist: 1)
            }
            return frame.pulseLight[0]
        }
        #expect(light(every: 40, confidence: 0) == 1)
        #expect((0.2...0.4).contains(light(every: 20, confidence: 0)))
        #expect(light(every: 20, confidence: 1) == 1)
    }

    // MARK: - The Drop

    /// The glass gets foggy, the gust sweeps it, and the street stays in focus for a bar or two.
    @Test func aDropBringsTheStreetIntoFocus() {
        var evening = Evening()
        evening.drop = 24
        evening.go(beats: 8)
        let verse = evening.frame
        #expect(abs(verse.blur - 1) < 0.02 && verse.hush < 0.01)
        evening.go(beats: 15)
        #expect(evening.frame.blur > 1.1 && evening.frame.mist > verse.mist + 0.2 && evening.frame.hush > 0.7)
        var gusts = 0
        var sharp = 0.0
        for step in 0..<(16 * 32) {
            let last = evening.frame
            evening.go()
            if evening.events.gust != nil {
                gusts += 1
                // Behind the gust the glass is clear, and before it everything is as it was.
                #expect(evening.frame.mist < 0.01 && evening.frame.beads < 0.05)
                #expect(abs(evening.frame.mistBefore - last.mist) < 0.02)
                #expect(abs(evening.frame.beadsBefore - last.beads) < 0.02 && last.beads > 0.5)
            }
            guard evening.moment.sinceDrop < 100 else { continue }
            sharp += evening.frame.blur < 0.05 ? 1.0 / 64 : 0
            if evening.moment.sinceDrop > 0.5, evening.moment.sinceDrop < 5 {
                #expect(evening.frame.blur < 0.25 && evening.frame.mist < 0.05, "\(step)")
            }
        }
        #expect(gusts == 1)
        #expect((2.2...3.6).contains(sharp), "\(sharp) s")
        #expect(evening.frame.blur > 0.8)
    }

    /// The gust is a change of the whole picture already, so the lights don't flare with it.
    @Test func theLightsHoldBackWhileTheGustSweeps() {
        var evening = Evening()
        evening.drop = 16
        evening.go(beats: 15.5)
        while evening.events.gust == nil { evening.go() }
        #expect(evening.events.pulse > 0.9 && evening.frame.pulseLight[0] < 0.6 * evening.events.pulse)
        evening.go(beats: 3)
        #expect(evening.frame.pulseLight[0] > 0.9)
    }

    /// In most songs a Section begins with the Drop. The street is seen from the next chair in the same frame, and
    /// from then on nothing moves until it is out of focus again, whatever Section comes.
    @Test func aDropIsACutToTheNextChair() {
        var evening = Evening()
        evening.drop = 24
        evening.go(beats: 23)
        let before = evening.chair
        while evening.events.gust == nil {
            // The Section is there with the beat.
            evening.moment.section = evening.moment.beats + 0.05 >= 24 ? 1 : 0
            evening.go()
        }
        let after = evening.chair
        #expect(simd_distance(before, after) > 0.3)
        let hour = evening.frame.hour
        var (sharp, moved) = (0, Float(0))
        for step in 0..<(16 * 32) {
            // The colors are there with the end of the gust.
            if step == 40 { #expect(evening.frame.hour[1] > 0.9 && hour[1] < 0.2) }
            if step == 48 { evening.moment.section = 2 }
            let last = (chair: evening.chair, hour: evening.frame.hour)
            evening.go()
            // The colors take a moment, or they would be a flash.
            #expect(simd_distance(evening.frame.hour, last.hour) < 0.12)
            #expect(simd_distance(evening.chair, last.chair) < 0.03)
            if evening.frame.blur < 0.6 {
                sharp += 1
                moved = max(moved, simd_distance(evening.chair, after))
            }
        }
        // It sways a little.
        #expect(sharp > 128 && moved < 0.02, "\(moved)")
        #expect(simd_distance(evening.chair, after) > 0.3)
    }

    /// Every Drop looks different from the one before.
    @Test func everyGustComesFromSomewhereElse() {
        var evening = Evening()
        var ways: [SIMD2<Float>] = []
        for drop in 1...5 {
            evening.drop = Double(drop * 20)
            for _ in 0..<(20 * 32) {
                evening.go()
                if let gust = evening.events.gust { ways.append(gust) }
            }
        }
        #expect(ways.count >= 4)
        for (way, next) in zip(ways, ways.dropFirst()) { #expect(simd_dot(way, next) < 0.8) }
        #expect(ways.allSatisfy { abs(simd_length($0) - 1) < 1e-4 })
    }

    /// With Reduce Motion there is no gust and no cut. The street comes into focus slowly, and while it is, the
    /// camera stands still.
    @Test func calmHasNoGust() {
        var evening = Evening()
        (evening.isCalm, evening.drop) = (true, 20)
        evening.go(beats: 2)
        let (chair, gusts) = (evening.chair, evening.frame.gusts)
        var (sharpest, moved) = (Float(1), Float(0))
        for _ in 0..<(40 * 32) {
            let last = (blur: evening.frame.blur, chair: evening.chair)
            evening.moment.section = evening.moment.beats < 20 ? 0 : 1
            evening.go()
            #expect(evening.events.gust == nil && evening.frame.gust.w == 0 && evening.frame.gusts == gusts)
            #expect(abs(evening.frame.blur - last.blur) < 0.04)
            #expect(simd_distance(evening.chair, last.chair) < 0.02)
            sharpest = min(sharpest, evening.frame.blur)
            if evening.moment.sinceDrop < 100, evening.frame.blur < 0.6 {
                moved = max(moved, simd_distance(evening.chair, chair))
            }
        }
        #expect(sharpest < 0.05 && moved < 1e-3, "\(moved)")
        // Later it moves over, behind the mist.
        #expect(simd_distance(evening.chair, chair) > 0.3)
    }

    /// Nobody knows of a Drop where only the Hits lead, so it hears the bass come back. With a clock somebody does
    /// know, and a break that ends without a Drop is none. Reduce Motion leaves the gust out, and the street comes
    /// into focus all the same.
    @Test(arguments: [(0, false), (0.6, false), (0, true)] as [(confidence: Double, isCalm: Bool)])
    func whereNobodyListensTheBassBringsTheGust(confidence: Double, isCalm: Bool) {
        var evening = Evening()
        (evening.moment.hasGrid, evening.moment.confidence) = (confidence > 0, confidence)
        evening.isCalm = isCalm
        var (gusts, sharp) = ([] as [Double], [] as [Double])
        for step in 0..<(64 * 60) {
            let time = Double(step) / 64
            let isQuiet = (29..<41).contains(time)
            (evening.moment.energy, evening.snapshot.bass) = isQuiet ? (0.4, 0.05) : (0.8, 0.6)
            evening.go()
            if evening.events.gust != nil { gusts.append(time) }
            guard time > 5, evening.frame.blur < 0.1 else { continue }
            sharp.append(time)
            // By then the traffic light has been red for a while, and a street in focus is one with a green light.
            #expect(evening.frame.signal == 2, "\(time)")
        }
        guard confidence == 0 else { return #expect(gusts.isEmpty && sharp.isEmpty, "\(gusts)") }
        #expect(
            gusts.count == (isCalm ? 0 : 1) && gusts.allSatisfy { (40.9...41.7).contains($0) }, "\(gusts)")
        #expect((41...43).contains(sharp.first ?? 0) && sharp.count > 64, "\(sharp.count)")
    }

    // MARK: - The glass

    /// Mist belongs to the quiet parts and the Builds. Through a loud verse one sees the street.
    @Test func aQuietRoomFogsUp() {
        func mist(energy: Float, build: Float = 0, option: Float = 1) -> RainNight.Frame {
            var night = RainNight()
            var u = VizUniforms()
            (u.resolution, u.dt, u.energy, u.build) = (SIMD2(1920, 1200), 1 / 20, energy, build)
            var frame = RainNight.Frame()
            for _ in 0..<400 { frame = night.advance(u, mist: option).frame }
            return frame
        }
        let (loud, quiet, build) = (mist(energy: 0.8), mist(energy: 0.2), mist(energy: 0.8, build: 0.9))
        #expect(loud.mist < 0.6 * quiet.mist && loud.beads < quiet.beads)
        #expect(build.mist > 1.4 * quiet.mist && build.beads > quiet.beads)
        // How much of it there is, is an Option.
        #expect(mist(energy: 0.2, option: 0).mist == 0)
        #expect(mist(energy: 0.2, option: 2).mist > 1.8 * quiet.mist)
    }

    /// The Render Scale can change with every frame, and the water on the glass follows slowly. The small beads and the
    /// grain of the mist stay where they are until a gust has taken them away.
    @Test func theWaterKeepsItsPlaceWhenTheCanvasChanges() {
        var evening = Evening()
        evening.go(beats: 2)
        let before = evening.frame
        #expect(before.grain == before.scale)
        evening.height = 720
        evening.drop = 16
        for _ in 0..<(18 * 32) {
            let last = evening.frame
            evening.go()
            #expect(abs(evening.frame.scale - last.scale) < 0.01)
            // Half a second after the gust there is nothing there that could jump.
            if evening.frame.grain != last.grain {
                #expect(evening.frame.beads < 0.1 && evening.frame.mist < 0.01)
            }
            if evening.moment.sinceDrop > 100 { #expect(evening.frame.grain == before.grain) }
        }
        #expect(evening.frame.scale > before.scale + 0.1)
        #expect(abs(evening.frame.grain - evening.frame.scale) < 0.02)
        // Where the window opens, there is nothing to follow.
        var small = Evening()
        small.height = 480
        small.go()
        #expect(small.frame.scale > 1.4 && small.frame.grain == small.frame.scale)
    }

    /// The beads are others after every gust.
    @Test func aGustLeavesOtherBeadsBehind() {
        var evening = Evening()
        evening.go()
        let first = evening.frame.gusts
        evening.drop = 8
        evening.go(beats: 10)
        #expect(evening.frame.gusts == first + 1)
    }

    // MARK: - The hours

    /// Another Section is another hour, seen from another chair, and nothing jumps on the way.
    @Test func everySectionIsAnotherHour() {
        var evening = Evening()
        evening.go(beats: 8)
        var seen: [(hour: SIMD4<Float>, look: SIMD2<Float>)] = [(evening.frame.hour, evening.frame.look)]
        for section in 1...3 {
            evening.moment.section = section
            for _ in 0..<(24 * 32) {
                let before = evening.frame
                evening.go()
                #expect(simd_distance(evening.frame.look, before.look) < 0.02)
                #expect(abs(evening.frame.lens - before.lens) < 0.02)
                #expect(abs(evening.frame.hour.sum() - 1) < 1e-3)
            }
            seen.append((evening.frame.hour, evening.frame.look))
        }
        for (one, next) in zip(seen, seen.dropFirst()) {
            #expect(simd_distance(one.hour, next.hour) > 1.2 && simd_distance(one.look, next.look) > 0.15)
        }
        // The first hour comes back, and is seen from another chair. All of it comes back after fifteen Sections.
        #expect(
            simd_distance(seen[0].hour, seen[3].hour) < 0.05
                && simd_distance(seen[0].look, seen[3].look) > 0.1)
        for (index, chair) in RainNight.places.enumerated() {
            for other in RainNight.places.dropFirst(index + 1) {
                #expect(simd_distance(chair, other) > 0.15, "\(chair) and \(other)")
            }
        }
        #expect(!RainNight.places.count.isMultiple(of: RainNight.hours))
    }

    // MARK: - The street

    /// The cars wait at the traffic light while a Build goes on, and drive when it is over. None ever drives
    /// backward or into the one ahead.
    @Test func theCarsWaitForTheDrop() {
        var evening = Evening()
        evening.go(beats: 16)
        #expect(evening.night.cars.contains { $0.speed > 3 })
        evening.drop = 34
        for _ in 0..<(17 * 32) {
            evening.go()
            for isComing in [true, false] {
                let lane = evening.night.cars.filter { $0.isComing == isComing }.map(\.z).sorted()
                for (one, next) in zip(lane, lane.dropFirst()) { #expect(next - one > 3.5) }
            }
            #expect(evening.night.cars.allSatisfy { $0.speed >= 0 })
        }
        #expect(evening.frame.signal == 0)
        // Whoever hasn't passed the crossing stands, or is about to.
        let waiting = evening.night.cars.filter { !$0.isComing && $0.z < RainStreet.crossing - 5 }
        #expect(!waiting.isEmpty && waiting.allSatisfy { $0.z <= RainStreet.crossing - 5.5 })
        evening.go(beats: 3)
        #expect(evening.frame.signal == 2)
        evening.go(beats: 12)
        #expect(evening.night.cars.contains { $0.speed > 3 })
    }

    /// The light turns green with the Drop, however short it has been red.
    @Test func theDropTurnsTheLightGreen() {
        var evening = Evening()
        (evening.drop, evening.building) = (30, 8)
        var signals: [Float] = []
        while evening.moment.beats < 36 {
            let last = evening.frame.signal
            evening.go()
            if evening.events.gust != nil { signals = [last] }
            signals.append(evening.frame.signal)
        }
        #expect(signals.first == 0 && signals.dropFirst().allSatisfy { $0 == 2 }, "\(signals.prefix(3))")
    }

    private static let lamps = RainStreet().lamps

    /// Hours later there are as many cars as in the beginning. Whatever stands in front is drawn later, the posts
    /// among the people, and all of it after the light on the road.
    @Test func theTrafficGoesOn() throws {
        var evening = Evening()
        let beams = [RainStreet.Kind.beam.rawValue, RainStreet.Kind.ahead.rawValue]
        let (post, person) = (RainStreet.Kind.post.rawValue, RainStreet.Kind.person.rawValue)
        var behind = 0
        for _ in 0..<40 {
            for _ in 0..<100 { evening.go(0.1) }
            #expect((4...40).contains(evening.night.cars.count), "\(evening.night.cars.count)")
            let traffic = evening.night.traffic(Self.lamps)
            #expect(traffic.allSatisfy { $0.at.x.isFinite && $0.size.x > 0 && $0.size.y > 0 })
            let first = try #require(traffic.firstIndex { !beams.contains($0.kind) })
            #expect(first >= evening.night.cars.count)
            let standing = traffic[first...]
            #expect(!standing.contains { beams.contains($0.kind) })
            #expect(zip(standing, standing.dropFirst()).allSatisfy { $0.depth >= $1.depth })
            // Somebody further away than a post is there before it.
            for (index, one) in standing.enumerated() where one.kind == person {
                behind += standing.dropFirst(index).contains { $0.kind == post } ? 1 : 0
            }
        }
        #expect(behind > 100)
    }

    /// Cars come out of the haze or up from under the window, and leave the same way.
    @Test func noCarIsSuddenlyThere() {
        var evening = Evening()
        evening.moment.energy = 1
        var before = evening.night.cars
        var changes = 0
        for _ in 0..<(60 * 240) {
            evening.go(1.0 / 60)
            let now = evening.night.cars
            let (new, gone) = (
                now.filter { car in !before.contains { $0.seed == car.seed } },
                before.filter { car in !now.contains { $0.seed == car.seed } }
            )
            #expect(
                new.allSatisfy {
                    $0.z == ($0.isComing ? RainNight.road.upperBound : RainNight.road.lowerBound)
                })
            #expect(gone.allSatisfy { $0.isComing ? $0.z < 3.3 : $0.z > RainNight.road.upperBound - 0.3 })
            changes += new.count + gone.count
            before = now
        }
        #expect(changes > 60, "\(changes)")
    }

    /// Neither are its lamps, or what they throw on the road: all of it drives into the picture from below, or gets
    /// brighter slowly. The light of a car that drives away was there from one frame to the next.
    @Test(arguments: [true, false]) func noLampIsSuddenlyThere(isComing: Bool) {
        // The lowest that any chair looks, in the narrowest window.
        let low = RainNight.places.map { (-0.5 - $0.y) / $0.z }.min()! / RainNight.fit(aspect: 0.5)
        for seed: Float in [0.1, 0.5, 0.7, 0.9] {
            func lights(_ z: Float) -> [RainStreet.Light] {
                let car = RainNight.Car(isComing: isComing, z: z, speed: 9, seed: seed)
                return RainNight.beams(of: car) + RainNight.lights(of: car)
            }
            /// How bright each of them is and whether it reaches into the picture, by its kind and its side.
            func all(_ z: Float) -> [SIMD2<Float>: (power: Float, isIn: Bool)] {
                lights(z).reduce(into: [:]) { all, light in
                    let isLeft = light.depth == z && light.at.x < (isComing ? -2.3 : 2.3) / z
                    all[SIMD2(light.kind, isLeft ? 0 : 1)] = (light.power, light.at.y + light.size.y > low)
                }
            }
            var before: [SIMD2<Float>: (power: Float, isIn: Bool)] = [:]
            var most = 0
            for z in stride(from: RainNight.road.lowerBound, through: RainNight.road.upperBound, by: 0.2) {
                let now = all(z)
                for (one, other) in [(now, before), (before, now)] {
                    for (light, state) in one where state.isIn {
                        let change = abs(state.power - (other[light]?.power ?? 0))
                        #expect(change < 0.5, "\(light) at \(z): \(change)")
                    }
                }
                before = now
                most = max(most, now.count { $0.value.isIn })
            }
            #expect(before.values.allSatisfy { $0.power < 0.01 })
            #expect(most > 3)
        }
    }

    /// People come out of the haze and leave the picture, and nobody is suddenly there. They walk on when the
    /// clock closes its circle.
    @Test func theClockGoesInACircle() {
        var evening = Evening()
        func people(_ evening: Evening) -> [SIMD2<Float>] {
            evening.night.traffic(Self.lamps).filter { $0.kind == RainStreet.Kind.person.rawValue }
                .map { one in
                    if one.depth > RainNight.walk.upperBound - 0.5 { #expect(one.power < 0.01) }
                    return SIMD2(one.seed, one.depth)
                }.sorted { $0.x < $1.x }
        }
        // Even at 32:9 the nearest one is outside.
        for chair in RainNight.places {
            let near = (7.6 - 0.62) / RainNight.walk.lowerBound * chair.z
            #expect(near - abs(chair.x) > 16 / 9)
        }
        while evening.frame.clock < 1023.5 { evening.go(0.1) }
        var before = people(evening)
        for _ in 0..<64 {
            evening.go()
            let now = people(evening)
            #expect(now.count == before.count)
            // One may turn back at the end of its stretch.
            #expect(zip(before, now).filter { abs($0.y - $1.y) > 0.1 }.count <= 1)
            before = now
        }
        #expect(evening.frame.clock < 2)
    }
}
