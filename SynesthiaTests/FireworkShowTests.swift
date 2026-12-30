import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the crew of Fireworks, for its colors, and for what the shaders read out of what Swift has written.
@MainActor @Suite(.takesTurns)
struct FireworkShowTests {

    /// A show as the app has it: frame by frame, with the uniforms that `FrameComposer` makes.
    private struct Night {
        /// The song. `go` moves its Count on.
        var moment = SongMoment()
        var snapshot = AudioSnapshot()
        var isCalm = false
        var resolution = SIMD2<Float>(1920, 1200)
        var wishes = FireworkShow.Wishes()
        var speed = 1.0
        /// The beat with a Drop on it, and the one of the Drop before that.
        var drop: Double?
        var dropBefore: Double?
        /// Whether a Song Map told everybody about it. Without one the Build is a guess, and the Drop is known a
        /// moment after it was.
        var isForeseen = true

        private(set) var show = FireworkShow()
        private(set) var u = VizUniforms()
        private var composer = FrameComposer()
        private var follower = SongFollower()
        private var time = 0.0

        /// 120 beats a minute from the first beat of a bar on, and everybody knows it.
        init(perBar: Int = 4) {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.beatsPerBar, moment.pulseStrength, moment.energy) = (perBar, 1, 0.7)
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.6, 0.25, 0.15, 0.7)
        }

        /// The next frame of a song whose beat is known.
        mutating func go(_ dt: Double = 1.0 / 64) {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.bar = Int(beat) / moment.beatsPerBar
            moment.sincePulse += dt
            if beat > before, moment.strength > 0 {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            if let drop {
                let left = drop - moment.beats
                let isKnown = left <= (isForeseen ? 0 : -0.14)
                moment.toDrop = isForeseen && left > 0 ? left : SongMoment.farAway
                let before = dropBefore.map { moment.beats - $0 } ?? SongMoment.farAway
                moment.sinceDrop = isKnown ? -left : before
                let build = isKnown ? 0 : min(max(1 - max(left, 0) / 16, 0), isForeseen ? 1 : 0.35)
                moment.build =
                    build < moment.build ? moment.build * exp(-dt / (isForeseen ? 0.05 : 0.3)) : build
            }
            draw(dt)
        }

        /// The next frame where nobody listens, as in a shipped app with system audio. `sinceHit` is how long ago the
        /// last one was, in seconds.
        mutating func roll(sinceHit: Double, _ dt: Double = 1.0 / 64) {
            time += dt
            var heard = snapshot
            heard.beat = Float(exp(-8 * sinceHit))
            follower.advance(to: time, hearing: heard, of: nil, most: 1)
            moment = follower.moment
            draw(dt)
        }

        private mutating func draw(_ dt: Double) {
            composer.advance(
                snapshot: snapshot, moment: moment, time: 0, dt: Float(dt), reduceMotion: isCalm, music: nil)
            var tuning = VisualizerTuning.defaults(for: FireworksVisualizer.descriptor)
            tuning.speed = speed
            u = composer.uniforms(
                tuning: tuning, descriptor: FireworksVisualizer.descriptor, resolution: resolution,
                sinceBuild: 1)
            show.advance(u, wishes)
        }

        var rockets: [FireworkShow.Shell] { show.shells.filter { $0.age == nil } }
        var mines: [FireworkShow.Shell] { show.shells.filter { $0.order.kind == .mine } }
        /// The shells, without mines, that have opened in this frame, if `before` was the last one.
        func opened(since before: Night) -> [FireworkShow.Shell] {
            let waiting = Set(before.rockets.map(\.order.number))
            return show.shells.filter { $0.age != nil && waiting.contains($0.order.number) }
        }

        /// Everything that is sent up in the next seconds.
        mutating func orders(_ seconds: Int) -> [FireworkShow.Order] {
            var all: [Int: FireworkShow.Order] = [:]
            for _ in 0..<(seconds * 64) {
                go()
                for shell in rockets { all[shell.order.number] = shell.order }
            }
            return all.sorted { $0.key < $1.key }.map(\.value)
        }
    }

    private func mean(_ orders: [FireworkShow.Order], _ value: (FireworkShow.Order) -> Float) -> Float {
        orders.map(value).reduce(0, +) / Float(orders.count)
    }

    // MARK: - A rocket has a memory

    /// The plan asks for this one. The sketch worked the rockets out anew in every frame, so they jumped about in the sky
    /// whenever the music changed.
    @Test func aRocketInTheAirSurvivesAChangeOfTheMusic() {
        var night = Night()
        for _ in 0..<(8 * 64) { night.go() }
        var orders: [Int: FireworkShow.Order] = [:]
        var places: [Int: SIMD2<Float>] = [:]
        var changes = 0
        for step in 0..<(20 * 64) {
            // A new song every 0.3 seconds, as it were.
            if step % 19 == 0 {
                let chance = { (salt: Int) in FireworkShow.chance(step, salt) }
                night.moment.energy = Double(chance(1))
                night.moment.section = Int(9 * chance(2))
                night.moment.period = 0.4 + 0.3 * Double(chance(3))
                night.snapshot.bass = chance(4)
                night.snapshot.mid = chance(5)
                night.snapshot.treble = chance(6)
                night.wishes.shells = 0.5 + 1.5 * chance(7)
                changes += 1
            }
            night.go()
            for shell in night.show.shells {
                let number = shell.order.number
                #expect(shell.order == orders[number] ?? shell.order)
                orders[number] = shell.order
                if let place = places[number] {
                    // The fastest are at the top after half a second. That is 0.03 of the picture in a frame.
                    #expect(simd_distance(shell.at, place) < 0.05, "\(shell)")
                }
                places[number] = shell.at
            }
        }
        #expect(changes > 60 && orders.count > 60)
    }

    /// The clock finds out that the beats are farther apart or closer together. Every rocket hurries or takes its
    /// time, gets to the top for its beat, and nothing else about it is new.
    @Test(arguments: [0.4, 0.44, 0.58, 0.8])
    func aRocketMakesItWhenTheClockChangesItsMind(period: Double) {
        var night = Night()
        for _ in 0..<(6 * 64) { night.go() }
        night.moment.period = period
        for _ in 0..<(6 * 64) {
            let before = night
            night.go()
            let opened = night.opened(since: before)
            #expect(opened.count == (night.u.beatHit > 0.5 ? 2 : 0), "beat \(night.moment.beats)")
            for shell in opened {
                #expect(shell.rise > 0.9, "\(shell)")
                let last = before.show.shells.first { $0.order == shell.order }!
                #expect(simd_distance(shell.place, last.at) < 0.05)
            }
        }
    }

    // MARK: - The beat

    @Test(arguments: [3, 4])
    func shellsOpenOnTheBeatAndLargerOnesOnTheFirstOfABar(perBar: Int) {
        var night = Night(perBar: perBar)
        for _ in 0..<(4 * 64) { night.go() }
        var (first, others): ([Float], [Float]) = ([], [])
        for _ in 0..<(24 * 32) {
            let before = night
            night.go()
            let opened = night.opened(since: before)
            #expect(opened.isEmpty == (night.u.beatHit < 0.5), "beat \(night.moment.beats)")
            guard !opened.isEmpty else { continue }
            // The same number on every beat, or nobody could tap along.
            #expect(opened.count == 2)
            #expect(opened.allSatisfy { $0.rise > 0.9 && $0.age! < 0.04 })
            let largest = opened.map(\.order.size).max()!
            if night.moment.beatInBar == 0 { first.append(largest) } else { others.append(largest) }
        }
        #expect(first.min()! > 1.1 * others.max()!)
    }

    /// Where only the Hits lead, nobody knows when the next one is. Every one of them has to open something all the
    /// same, and as long as it isn't loud nothing opens between them.
    @Test(arguments: [0.5, 1, 1.5])
    func everyHitOpensSomethingAndNothingElseDoes(every distance: Double) {
        var night = Night()
        var hits = 0
        for step in 0..<(24 * 64) {
            let (time, before) = (Double(step) / 64, night)
            night.roll(sinceHit: time.truncatingRemainder(dividingBy: distance))
            for shell in night.rockets {
                guard let last = before.rockets.first(where: { $0.order == shell.order }), last.rise < 1
                else { continue }
                #expect(shell.rise > last.rise, "a rocket that stands still at \(last.rise)")
            }
            guard time > 4 else { continue }
            let numbers = Set(before.show.shells.filter { $0.age != nil }.map(\.order.number))
            let new = night.show.shells.filter { $0.age != nil && !numbers.contains($0.order.number) }
            #expect(new.isEmpty == (night.u.beatHit < 0.5), "at \(time) s")
            if night.u.beatHit > 0.5 { hits += 1 }
        }
        #expect(abs(Double(hits) - 20 / distance) <= 1.5)
    }

    /// A Hit that nobody hears is no reason for a rocket to fall down again. It opens by itself, softly, and the next
    /// Hit gets mines on top, because nobody saw it coming.
    @Test func aRocketDoesNotWaitForeverForAHit() {
        var night = Night()
        var (soft, mines) = (0, 0)
        for step in 0..<(24 * 64) {
            let (time, before) = (Double(step) / 64, night)
            night.roll(sinceHit: time.truncatingRemainder(dividingBy: 1.9))
            #expect(night.rockets.allSatisfy { $0.waited < 1.1 })
            guard time > 4 else { continue }
            if night.u.beatHit > 0.5 {
                mines += night.mines.count { $0.age! < 0.01 }
            } else {
                let opened = night.opened(since: before)
                soft += opened.count
                #expect(opened.allSatisfy { $0.light < 0.5 })
            }
        }
        #expect(soft >= 5 && mines >= 10, "\(soft), \(mines)")
    }

    /// Hits are rarest in the loudest mix, and the sky was emptiest there. While it is loud, groups open by
    /// themselves, softly, in step with the last Hit and never close to another.
    @Test func whereItIsLoudTheSkyIsNeverEmptyBetweenTwoHits() {
        func play(_ level: Float) -> (openings: [Double], soft: Int, burning: Double) {
            var night = Night()
            night.snapshot.level = level
            var (openings, soft, burning): ([Double], Int, Int) = ([], 0, 0)
            for step in 0..<(24 * 64) {
                let (time, before) = (Double(step) / 64, night)
                night.roll(sinceHit: time.truncatingRemainder(dividingBy: 3))
                burning += night.show.shells.count { $0.age != nil }
                let opened = night.opened(since: before)
                guard !opened.isEmpty else { continue }
                openings.append(time)
                guard night.u.beatHit < 0.5 else { continue }
                soft += 1
                #expect(opened.allSatisfy { $0.light < 0.7 })
            }
            return (openings, soft, Double(burning) / (24 * 64))
        }
        let (loud, less) = (play(1), play(0.5))
        let gaps = zip(loud.openings.dropFirst(), loud.openings).map { $0 - $1 }
        #expect(loud.soft > 20 && gaps.min()! > 1.0 / 3 && gaps.max()! < 1, "\(gaps)")
        #expect(loud.burning > 12 && loud.burning > 1.5 * less.burning, "\(loud.burning), \(less.burning)")
    }

    /// A song without a beat, and not one Hit in it: the show goes on, and never so fast that it flickers.
    @Test func withoutABeatTheShowGoesOn() {
        var night = Night()
        (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (false, 0, 0)
        var times: [Double] = []
        for step in 0..<(30 * 64) {
            let before = night
            night.go()
            if !night.opened(since: before).isEmpty { times.append(Double(step) / 64) }
        }
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
        #expect(times.count > 25)
        #expect(gaps.min()! > 1.0 / 3 && gaps.max()! < 2)
    }

    /// While somebody listens, a loud song has about half of its Energy until the first Reading hears the drums. It gets as
    /// many rockets as where nobody listens.
    @Test func aSongBeginsAsLoudAsItIs() {
        func rockets(energy: Double, isListenedTo: Bool) -> Int {
            var night = Night()
            (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (false, 0, 0)
            (night.moment.energy, night.moment.isListenedTo) = (energy, isListenedTo)
            night.snapshot.level = 0.5
            return night.orders(10).count
        }
        let (loud, quiet) = (
            rockets(energy: 0.9, isListenedTo: false), rockets(energy: 0.45, isListenedTo: false)
        )
        let start = rockets(energy: 0.45, isListenedTo: true)
        #expect(loud > 2 * quiet && abs(start - loud) < 4, "\(loud), \(quiet), \(start)")
    }

    /// Silence is a night with a shell now and then.
    @Test func silenceIsNotTheEnd() {
        var night = Night()
        night.snapshot = AudioSnapshot()
        (night.moment.strength, night.moment.hasGrid, night.moment.confidence) = (0, false, 0)
        night.moment.energy = 0
        var opened = 0
        for step in 0..<(30 * 64) {
            let before = night
            night.go()
            if step > 10 * 64 { opened += night.opened(since: before).count }
        }
        #expect((8...24).contains(opened), "\(opened)")
    }

    /// When little goes on, half of the beats have a shell. In a waltz that is the first of every bar.
    @Test(arguments: [3, 4])
    func aQuietSongIsPlayedOnFewerBeats(perBar: Int) {
        var night = Night(perBar: perBar)
        (night.moment.energy, night.snapshot.level) = (0.1, 0.1)
        for _ in 0..<(8 * 64) { night.go() }
        for _ in 0..<(24 * 32) {
            let before = night
            night.go()
            let opened = night.opened(since: before)
            let isItsTurn = perBar == 3 ? night.moment.beatInBar == 0 : night.moment.beatInBar % 2 == 0
            #expect(opened.count == (night.u.beatHit > 0.5 && isItsTurn ? 1 : 0))
        }
    }

    /// With Reduce Motion there is one in a bar, and it is larger.
    @Test func withReduceMotionThereIsOneInABar() {
        var (calm, usual) = (Night(), Night())
        calm.isCalm = true
        for _ in 0..<(4 * 64) {
            calm.go()
            usual.go()
        }
        var (opened, sizes): ([Int], [Float]) = ([], [])
        for _ in 0..<(8 * 4 * 32) {
            let (before, other) = (calm, usual)
            calm.go()
            usual.go()
            if !calm.opened(since: before).isEmpty { opened.append(calm.moment.beatInBar) }
            sizes += calm.opened(since: before).map(\.order.size)
            #expect(usual.opened(since: other).count <= 2)
        }
        #expect(opened == Array(repeating: 0, count: 8))
        #expect(sizes.min()! > 0.25)
        // And everything about it takes longer.
        let (slow, fast) = (
            calm.show.shells.first { $0.age != nil }!, usual.show.shells.first { $0.age != nil }!
        )
        calm.go()
        usual.go()
        let passed = (
            calm.show.shells.first { $0.order == slow.order }!.age! - slow.age!,
            usual.show.shells.first { $0.order == fast.order }!.age! - fast.age!
        )
        #expect(passed.0 < 0.5 * passed.1)
    }

    // MARK: - A Build and a Drop

    @Test func aBuildHangsRocketsInTheSkyAndTheDropOpensThemAll() {
        var night = Night()
        night.drop = 40
        var (most, dark) = (0, Float(0))
        while night.moment.beats < 39.96 {
            let before = night
            night.go()
            let held = night.show.shells.filter(\.isHeld)
            let opened = night.opened(since: before)
            #expect(opened.allSatisfy { !held.map(\.order.number).contains($0.order.number) })
            #expect(held.count >= most)
            most = held.count
            // It gets darker all the time, and one shell in a bar is all that opens.
            #expect(night.show.air.dark >= dark)
            dark = night.show.air.dark
            guard night.moment.beats > 28 else { continue }
            #expect(opened.count == (night.u.beatHit > 0.5 && night.moment.beatInBar == 0 ? 1 : 0))
        }
        #expect(most == FireworkShow.mostHeld && dark > 0.95)
        // They hang where they were sent, side by side, and stand still.
        let held = night.show.shells.filter { $0.isHeld && $0.rise > 0.95 }
        #expect(held.count >= most - 4)
        let across = held.map(\.at.x).sorted()
        #expect(zip(across.dropFirst(), across).allSatisfy { $0 - $1 > 0.04 })
        // Two next to one another don't have the same colors.
        let colors = held.filter { $0.order.kind != .willow }.map(\.order).sorted { $0.apex.x < $1.apex.x }
        #expect(zip(colors.dropFirst(), colors).count { $0.first == $1.first } <= colors.count / 3)

        while night.moment.sinceDrop > 1 { night.go() }
        #expect(night.show.shells.allSatisfy { !$0.isHeld })
        #expect(night.mines.count == 6)
        #expect(night.show.shells.filter { ($0.age ?? 1) < 0.1 }.count >= held.count + 6)
        #expect(night.show.lights.count == FireworkShow.mostLights)
        for _ in 0..<32 { night.go() }
        #expect(night.show.air.dark < 0.1)
    }

    /// The beats after a Drop are the ones that everybody dances to. All of them open something, also if nobody knew
    /// that it was coming, and from the third on it is a shell more than before.
    @Test(arguments: [true, false], [120.0, 174])
    func everyBeatAfterADropOpensSomething(isForeseen: Bool, tempo: Double) {
        var night = Night()
        (night.drop, night.isForeseen, night.moment.period) = (40, isForeseen, 60 / tempo)
        while night.moment.sinceDrop > 1 { night.go() }
        // What nobody knew of until now is as old as the Drop is.
        let new = night.show.shells.compactMap(\.age).filter { $0 < 0.1 }
        let since = Float(night.moment.sinceDrop * night.moment.period)
        #expect(new.count >= 12 && new.allSatisfy { abs($0 - since) < 0.001 })
        #expect(isForeseen ? since < 0.02 : since > 0.048)
        var beats: [Int] = []
        while night.moment.beats < 56.5 {
            let before = night
            night.go()
            #expect(night.show.shells.allSatisfy { !$0.isHeld })
            let opened = night.opened(since: before).count
            guard night.u.beatHit > 0.5 else {
                #expect(opened == 0, "beat \(night.moment.beats)")
                continue
            }
            beats.append(opened)
            #expect(opened > 0 || night.mines.contains { $0.age! < 0.02 }, "beat \(night.moment.beats)")
        }
        #expect(beats.count == 16 && beats.dropFirst(isForeseen ? 0 : 2).allSatisfy { $0 == 3 }, "\(beats)")
    }

    /// Drops can be eight bars apart. A map knows the next one before the beats of the last one are over, and those have
    /// their three shells all the same, until the next Build begins.
    @Test func theNextDropTakesNothingFromTheBeatsAfterTheLastOne() {
        var night = Night()
        night.drop = 40
        while night.moment.beats < 41 { night.go() }
        (night.dropBefore, night.drop) = (40, 72)
        var opened: [Int: Int] = [:]
        while night.moment.beats < 80 {
            let before = night
            night.go()
            if night.u.beatHit > 0.5 { opened[Int(night.moment.beats)] = night.opened(since: before).count }
        }
        #expect((42..<57).allSatisfy { opened[$0] == 3 }, "\(opened)")
        #expect((60..<72).allSatisfy { opened[$0] == ($0 % 4 == 0 ? 1 : 0) }, "\(opened)")
        #expect((73..<80).allSatisfy { opened[$0] == 3 }, "\(opened)")
    }

    /// What hangs there makes another picture each time.
    @Test func noDropLooksLikeTheLastOne() {
        var night = Night()
        var pictures: [[SIMD2<Float>]] = []
        var large: [FireworkShow.Order] = []
        for turn in 1...5 {
            (night.dropBefore, night.drop) = (night.drop, Double(turn * 40))
            while night.moment.beats < Double(turn * 40) - 0.1 { night.go() }
            let held = night.show.shells.filter(\.isHeld).map(\.order)
            #expect(held.count == FireworkShow.mostHeld)
            let half = 0.43 * Float(1.6)
            #expect(held.allSatisfy { abs($0.apex.x) <= half && (0.25...0.6).contains($0.apex.y) })
            pictures.append(held.map(\.apex).sorted { $0.x < $1.x })
            large.append(held.max { $0.size < $1.size }!)
            while night.moment.beats < Double(turn * 40) + 1 { night.go() }
        }
        for (one, next) in zip(pictures, pictures.dropFirst()) {
            #expect(zip(one, next).map { abs($0.y - $1.y) }.max()! > 0.08)
        }
        #expect(zip(large, large.dropFirst()).allSatisfy { simd_distance($0.apex, $1.apex) > 0.04 })
        #expect(Set(large.map(\.kind)).count >= 3)
    }

    /// Sixteen at once out of the dark would be a flash if each were as hot as the one or two of any other beat. Without
    /// a Song Map it doesn't get quite as dark before, and a quarter of that heat was a flash in Violet.
    @Test(arguments: [true, false])
    func aDropSwellsOutOfTheDark(isForeseen: Bool) {
        var night = Night()
        (night.drop, night.isForeseen) = (40, isForeseen)
        var opened: [(beat: Int, shell: FireworkShow.Shell)] = []
        var mines: [FireworkShow.Shell] = []
        while night.moment.beats < 48.5 {
            let before = night
            night.go()
            opened += night.opened(since: before).map { (Int(night.moment.beats), $0) }
            if night.moment.sinceDrop < 1 { mines += night.mines.filter { $0.age! < 0.1 && mines.isEmpty } }
        }
        let withDrop = opened.filter { $0.beat == 40 }.map(\.shell)
        #expect(withDrop.count >= (isForeseen ? FireworkShow.mostHeld : 9))
        #expect(withDrop.allSatisfy { $0.burst < 0.1 })
        #expect(mines.count == 6 && mines.allSatisfy { $0.burst < 0.1 })
        #expect(opened.contains { $0.beat < 20 } && opened.contains { $0.beat > 42 })
        #expect(opened.filter { $0.beat < 20 || $0.beat > 42 }.allSatisfy { $0.shell.burst > 0.9 })
    }

    /// What such shells throw on the smoke, the houses and the water swells with their stars. It used to be there within
    /// three frames, all sixteen at once.
    @Test(arguments: [true, false])
    func theLightOfADropSwellsAsWell(isForeseen: Bool) {
        var night = Night()
        (night.drop, night.isForeseen) = (40, isForeseen)
        while night.moment.sinceDrop > 1 { night.go() }
        func light() -> Float { night.show.lights.map(\.strength).reduce(0, +) }
        var seen: [Float] = [light()]
        for _ in 0..<20 {
            night.go()
            seen.append(light())
        }
        #expect(seen[0] < 0.3 * seen.max()!, "\(seen)")
        #expect(zip(seen.dropFirst(), seen).map { $0 - $1 }.max()! < 0.2 * seen.max()!, "\(seen)")
    }

    /// The flares went out in the frame in which their shells opened, and those are small and dim at first. So right on
    /// the Drop everything over the city was gone for a frame.
    @Test(arguments: [true, false])
    func aFlareBurnsOnUntilItsShellCanBeSeen(isForeseen: Bool) {
        var night = Night()
        (night.drop, night.isForeseen) = (40, isForeseen)
        func flares() -> Float { night.show.shells.map(\.flare).reduce(0, +) }
        var hung: Float = 0
        while night.moment.sinceDrop > 1 {
            hung = flares()
            night.go()
        }
        #expect(hung > 6 && night.show.shells.allSatisfy { !$0.isHeld })
        #expect(abs(flares() - hung) < 0.05 * hung)
        // It takes the stars a third of a second.
        for _ in 0..<6 { night.go() }
        #expect((0.2...0.6).contains(flares() / hung))
        for _ in 0..<26 { night.go() }
        #expect(flares() < 0.02 * hung)
        // A rocket that didn't hang there is none.
        #expect(night.rockets.count > 2 && night.rockets.allSatisfy { $0.flare == 0 })
    }

    /// At three times the Speed stars fly and burn faster. When they swelled faster as well, a Drop was closer to a flash
    /// than at the usual Speed.
    @Test func aDropSwellsNoFasterAtAHighSpeed() {
        /// How much of their light the stars have, and the flares, a tenth of a second into the Drop.
        func afterATenth(_ speed: Double) -> (stars: Float, flares: Float) {
            var night = Night()
            (night.drop, night.isForeseen, night.speed) = (40, false, speed)
            while night.moment.sinceDrop > 1 { night.go() }
            for _ in 0..<6 { night.go() }
            let opened = night.show.shells.filter { $0.flare > 0 }
            #expect(opened.count > 6 && opened.allSatisfy { $0.age != nil && $0.burst < 0.1 })
            return (opened.map(\.swell).max()!, opened.map(\.flare).max()!)
        }
        let (usual, fast) = (afterATenth(1), afterATenth(3))
        #expect((0.1...0.7).contains(usual.stars) && (0.1...0.7).contains(usual.flares), "\(usual)")
        #expect(
            abs(fast.stars - usual.stars) < 0.05 && abs(fast.flares - usual.flares) < 0.05, "\(usual) \(fast)"
        )
    }

    /// The same in pictures. Nobody knew of the Drop, so the flares have had their Pulse when it comes, and the shells
    /// have only just opened. The sky got bright, went dark and came back within a tenth of a second, and macOS's
    /// detector took that for a flash.
    @Test func nothingGoesDarkWhenADropOpensTheFlares() throws {
        let context = try #require(MetalRenderContext.shared)
        let (width, height) = (320, 200)
        let visualizer = try FireworksVisualizer.descriptor
            .make(context.device, context.library, .bgra8Unorm)
            .prepare(device: context.device, width: width, height: height)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        let music = try MusicTextures(device: context.device)
        var night = Night()
        night.resolution = SIMD2(Float(width), Float(height))
        (night.moment.beats, night.moment.build) = (28, 0.35)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var light: [Double] = []
        while night.moment.beats < 40.7 {
            if night.moment.beats > 40.1 {
                night.moment.sinceDrop = night.moment.build < 0.35 ? night.moment.sinceDrop + 1.0 / 32 : 0
                night.moment.build *= 0.8
            }
            night.go(night.moment.beats < 39.9 ? 1.0 / 32 : 1.0 / 64)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: night.u,
                    snapshot: night.snapshot, music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            guard night.moment.beats >= 40 else { continue }
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            // Green has most of the light, and its square is about what a display makes of it.
            let green = stride(from: 1, to: bytes.count, by: 4).map { Double(bytes[$0]) }
            light.append(green.reduce(0) { $0 + $1 * $1 } / 1e6)
        }
        #expect(light.count > 16 && light.last! > 2 * light[0], "\(light)")
        #expect(zip(light.dropFirst(), light).allSatisfy { $0 > 0.96 * $1 }, "\(light)")
    }

    /// With Reduce Motion one large rocket hangs there alone, and the Drop opens that and nothing else. Where nobody
    /// knew of the Drop, the shell of that bar was on its way already.
    @Test(arguments: [true, false])
    func withReduceMotionOneRocketWaitsForTheDrop(isForeseen: Bool) {
        var night = Night()
        (night.isCalm, night.drop, night.isForeseen) = (true, 40, isForeseen)
        while night.moment.beats < 39.96 {
            night.go()
            #expect(night.show.shells.filter(\.isHeld).count <= 1)
        }
        let held = night.show.shells.first(where: \.isHeld)
        #expect(held.map { $0.order.size > 0.4 && $0.rise > 0.9 } == true)
        var opened: [(beat: Int, shell: FireworkShow.Shell)] = []
        while night.moment.beats < 48.5 {
            let before = night
            night.go()
            opened += night.opened(since: before).map { (Int(night.moment.beats), $0) }
        }
        #expect(opened.map(\.beat) == (isForeseen ? [40, 44, 48] : [40, 40, 44, 48]))
        #expect(opened.contains { $0.beat == 40 && $0.shell.order == held?.order })
        #expect(night.mines.isEmpty)
    }

    /// Without a Song Map a Build is a guess, and it can be wrong. Nothing stays up there for good, and what hung there
    /// opens on the beat like everything else.
    @Test func ifTheDropDoesNotComeTheyOpenTwoByTwo() {
        var night = Night()
        night.moment.build = 0.4
        for _ in 0..<(8 * 64) { night.go() }
        let held = Set(night.show.shells.filter(\.isHeld).map(\.order.number))
        #expect(held.count >= 8)
        var opened = 0
        for _ in 0..<(8 * 64) {
            let before = night
            night.moment.build *= 0.97
            night.go()
            let new = night.opened(since: before)
            #expect(new.isEmpty || night.u.beatHit > 0.5, "beat \(night.moment.beats)")
            #expect(new.count { held.contains($0.order.number) } <= 2)
            #expect(new.allSatisfy { $0.rise > 0.9 })
            opened += new.count { held.contains($0.order.number) }
        }
        #expect(opened == held.count)
        #expect(night.rockets.allSatisfy { !$0.isHeld })
    }

    /// Somebody pauses in a Build. After a while nobody knows the beat any more, and no Hit comes either. The flares used
    /// to hang there until the next one, for as long as that took.
    @Test(arguments: [true, false], [true, false])
    func whatHangsThereOpensWhenTheMusicStops(isCalm: Bool, isBuildOverFirst: Bool) {
        var night = Night()
        night.isCalm = isCalm
        let playing = night.moment
        night.moment.build = 0.4
        for _ in 0..<(8 * 64) { night.go() }
        let held = Set(night.show.shells.filter(\.isHeld).map(\.order.number))
        #expect(isCalm ? held.count == 1 : held.count >= 8)
        if isBuildOverFirst {
            night.moment.build = 0
            for _ in 0..<4 { night.go() }
        }
        (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (false, 0, 0)
        (night.moment.build, night.moment.energy, night.snapshot) = (0, 0, AudioSnapshot())
        func hanging() -> Int { night.show.shells.count(where: \.isHeld) }
        func play(_ seconds: Int, _ check: ([FireworkShow.Shell]) -> Void) {
            for _ in 0..<(seconds * 64) {
                let before = night
                night.go()
                check(night.opened(since: before).filter { held.contains($0.order.number) })
            }
        }
        // Two by two, and softly.
        play(2) { #expect($0.count <= 2 && $0.allSatisfy { $0.light < 0.5 }) }
        #expect(hanging() < held.count && (isCalm || hanging() > 0))
        var other = night
        play(10) { #expect($0.count <= 2) }
        #expect(hanging() == 0)
        guard !isCalm else { return }

        // The same if the music goes on before they are gone. Then they open on its beats again.
        swap(&night, &other)
        (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (true, 1, 1)
        (night.moment.energy, night.moment.period) = (playing.energy, playing.period)
        play(6) { #expect($0.isEmpty || $0.count <= 2 && night.u.beatHit > 0.5) }
        #expect(hanging() == 0)
    }

    /// Nobody knows the beat, and a rocket has just got to the top. Then somebody finds it, which is on a beat, and that one
    /// opens the shell. It would hang there for another one otherwise, on a beat that everybody hears.
    @Test func theBeatThatIsFoundOpensWhatIsUp() {
        var night = Night()
        (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (false, 0, 0)
        func up() -> Set<Int> {
            Set(night.rockets.filter { $0.rise > FireworkShow.least }.map(\.order.number))
        }
        for _ in 0..<(4 * 64) { night.go() }
        while up().isEmpty { night.go() }
        night.moment.beats = night.moment.beats.rounded(.down) + 0.99
        (night.moment.hasGrid, night.moment.confidence, night.moment.strength) = (true, 1.0 / 3, 0.5)
        let (before, waiting) = (night, up())
        night.go()
        #expect(night.u.beatHit == 1 && night.u.clockConfidence > 0)
        #expect(Set(night.opened(since: before).map(\.order.number)).isSuperset(of: waiting))
        // The others open on beats as well, and nothing does between two.
        for _ in 0..<(4 * 64) {
            let before = night
            night.go()
            #expect(night.opened(since: before).isEmpty || night.u.beatHit == 1)
        }
    }

    // MARK: - The light

    /// Only so many shells light the smoke, and others take the place of the dimmest. By then that has to be dark, or a
    /// cloud goes out in one frame while the shell inside it burns on.
    @Test(arguments: [true, false])
    func noLightGoesOutWhileItsShellBurns(isLed: Bool) {
        var night = Night()
        (night.resolution, night.wishes.shells) = (SIMD2(3840, 1200), 2)
        (night.moment.energy, night.snapshot.level) = (1, 1)
        var most = 0
        for step in 0..<(20 * 64) {
            let before = night.show.lights
            if isLed {
                night.go()
            } else {
                night.roll(sinceHit: (Double(step) / 64).truncatingRemainder(dividingBy: 0.7))
            }
            let now = night.show.lights
            most = max(most, night.show.shells.count { $0.age != nil })
            #expect(now.count <= FireworkShow.mostLights && now.allSatisfy { $0.strength >= 0 })
            // Smoke moves with the wind and shells don't, so each of them has a place of its own.
            let left = Set(now.map(\.at.x))
            #expect(before.allSatisfy { left.contains($0.at.x) || $0.strength < 0.08 }, "at \(step)")
        }
        #expect(most > FireworkShow.mostLights + 6)
    }

    // MARK: - The bands

    /// Bass is how large, the middle of what kind and how dense, and treble how much of it crackles.
    @Test func theBandsMakeTheShells() {
        func orders(_ change: (inout AudioSnapshot) -> Void) -> (all: [FireworkShow.Order], chop: Float) {
            var night = Night()
            change(&night.snapshot)
            let all = night.orders(20)
            return (all.suffix(60), night.show.air.chop)
        }
        let (all, chop) = orders { _ in }
        let (noBass, calmWater) = orders { $0.bass = 0 }
        let (noMiddle, noTreble) = (orders { $0.mid = 0 }.all, orders { $0.treble = 0 }.all)
        #expect(mean(all, \.size) > 1.4 * mean(noBass, \.size))
        #expect(chop > 0.7 && calmWater < 0.05)
        #expect(Set(all.map(\.kind)) != Set(noMiddle.map(\.kind)))
        #expect(mean(all, \.crackle) > 0.3 && mean(noTreble, \.crackle) < 0.01)
        // Whatever doesn't come from a band stays what it was.
        #expect(all.map(\.apex) == noTreble.map(\.apex))
        // A little less in the middle is still the same shells, with fewer stars.
        let (much, less) = (orders { $0.mid = 0.36 }.all, orders { $0.mid = 0.29 }.all)
        #expect(much.map(\.kind) == less.map(\.kind))
        #expect(mean(much) { Float($0.stars) } > 1.03 * mean(less) { Float($0.stars) })
    }

    /// Each Section has an hour of its own and two acts, and no two of the six look the same.
    @Test func everySectionLooksDifferent() {
        var looks: [String] = []
        for section in 0..<3 {
            for phase in [0.2, 0.7] {
                var night = Night()
                (night.moment.section, night.moment.sectionPhase, night.snapshot.mid) = (section, phase, 0.4)
                let orders = night.orders(8)
                let air = night.show.air
                #expect(abs([air.dusk, air.night, air.haze][section] - 1) < 0.01)
                let colored = orders.filter { $0.kind != .palm && $0.kind != .willow }
                looks.append(Set(colored.map { "\($0.first) \($0.second)" }).sorted().joined(separator: ", "))
                // Two rings at once are a tangle.
                let rings = orders.count { $0.kind == .ring }
                #expect(rings <= 3)
            }
        }
        #expect(Set(looks).count == 6, "\(looks)")
    }

    /// The Options that the crew listens to.
    @Test func moreShellsAndMoreWindAreThat() {
        func count(_ shells: Float, _ width: Float = 1920) -> Int {
            var night = Night()
            (night.wishes.shells, night.resolution.x) = (shells, width)
            return night.orders(10).count
        }
        let usual = count(1)
        #expect(count(0.5) < usual * 2 / 3 && count(2) > usual * 3 / 2 && count(1, 4270) > usual * 5 / 4)
        func smoke(_ wind: Float) -> (x: Float, drift: Float) {
            var night = Night()
            night.wishes.wind = wind
            for _ in 0..<(8 * 64) { night.go() }
            let old = night.show.puffs.filter { $0.age > 3 }
            return (old.map(\.at.x).reduce(0, +) / Float(old.count), night.show.air.wind)
        }
        #expect(smoke(1).x - smoke(-1).x > 0.4 && smoke(1).drift == 1)
    }

    // MARK: - At any time and at any size

    /// Whoever comes in finds it under way, with smoke and with rockets for the next beats.
    @Test func theFirstFrameIsInTheMiddleOfIt() {
        for beats in [0.2, 7.9, 1000.5] {
            var night = Night()
            night.moment.beats = beats
            night.go()
            let open = night.show.shells.compactMap(\.age)
            #expect(open.count >= 6 && open.max()! > 1 && open.min()! < 0.6)
            #expect(night.rockets.count >= 2 && night.rockets.allSatisfy { $0.rise < 1 })
            #expect(night.show.puffs.count > 20)
        }
    }

    /// Fast music after a Drop in the widest window with the Shells at 2 is as many as there can be. That is so in the
    /// first frame already, if somebody picks Fireworks just then.
    @Test(arguments: [true, false])
    func theFirstFrameHasNoMoreThanFitIn(isLed: Bool) {
        for speed in [0.2, 1, 3] {
            var night = Night()
            (night.resolution, night.wishes.shells, night.speed) = (SIMD2(5120, 1440), 2, speed)
            (night.moment.beats, night.moment.period, night.drop) = (100, 60 / 174, 98)
            (night.moment.hasGrid, night.moment.confidence) = (isLed, isLed ? 1 : 0)
            (night.moment.energy, night.snapshot.level) = (1, 1)
            night.go()
            #expect((30...FireworkShow.mostShells).contains(night.show.shells.count), "\(speed)")
            #expect(night.show.puffs.count <= FireworkShow.mostPuffs)
        }
    }

    /// Whatever has been lit burns until it is out, and smoke goes away slowly. There is a limit to both, and it is
    /// kept by firing less.
    @Test(arguments: [0.2, 1, 3])
    func nothingIsTakenFromTheSky(speed: Double) {
        var night = Night()
        (night.resolution, night.speed) = (SIMD2(5120, 1440), speed)
        night.wishes = FireworkShow.Wishes(shells: 2, smoke: 2, wind: -1)
        (night.moment.period, night.moment.energy, night.snapshot.level) = (60 / 174, 1, 1)
        for step in 0..<(60 * 64) {
            // A Drop every now and then, and half a minute in which nobody knows the beat.
            if step % 1300 == 0, night.moment.hasGrid { night.drop = night.moment.beats + 30 }
            if step == 30 * 64 {
                (night.moment.hasGrid, night.moment.confidence) = (false, 0)
                (night.drop, night.moment.build) = (nil, 0)
            }
            let before = night.show
            night.go()
            let show = night.show
            #expect(show.shells.count { $0.order.kind != .mine } <= FireworkShow.mostShells)
            #expect(show.puffs.count <= 2 * FireworkShow.mostPuffs)
            let numbers = Set(show.shells.map(\.order.number))
            for gone in before.shells where !numbers.contains(gone.order.number) {
                #expect(gone.age.map { $0 > gone.order.life } == true, "\(gone)")
            }
            let puffs = Set(show.puffs.map { SIMD2($0.seed, $0.foot == nil ? 0 : 1) })
            for gone in before.puffs where !puffs.contains(SIMD2(gone.seed, gone.foot == nil ? 0 : 1)) {
                #expect(gone.shows < 0.04, "\(gone)")
            }
        }
    }

    /// Everything that turns evenly gets back to where it began after so many seconds, or it would jump there.
    @Test func thereAreNeverTooManyLightsAndTheClocksGoAround() {
        var night = Night()
        night.wishes.wind = -1
        for step in 0..<(20 * 60 * 10) {
            if step % 700 == 0 { night.drop = night.moment.beats + 30 }
            night.go(1.0 / 10)
            let show = night.show
            #expect(show.lights.count <= FireworkShow.mostLights)
            #expect((0..<Float(FireworkShow.circle)).contains(show.air.clock))
            #expect((0..<Float(FireworkShow.circle)).contains(show.air.drift))
        }
    }

    /// Many more or many fewer frames, and the same rockets for the same beats.
    @Test func aSlowDisplayGetsTheSameShow() {
        func show(_ rate: Double) -> [Int: FireworkShow.Order] {
            var night = Night()
            var orders: [Int: FireworkShow.Order] = [:]
            for _ in 0..<Int(20 * rate) {
                night.go(1 / rate)
                for shell in night.show.shells { orders[shell.order.number] = shell.order }
            }
            return orders
        }
        let (slow, fast) = (show(32), show(128))
        #expect(abs(slow.count - fast.count) <= 2)
        for (number, one) in slow {
            guard let other = fast[number] else { continue }
            #expect(one.kind == other.kind && one.apex == other.apex)
            #expect(abs(one.size - other.size) < 0.01)
        }
    }

    // MARK: - The colors

    /// Own is what chemistry allows. The colors of any other Palette burn as bright as those and no brighter, because
    /// a sky full of pale stars flashes much sooner than one full of red ones.
    @Test func noColorBurnsBrighterThanThoseOfItsOwn() {
        let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        // A cover can have a black in it, and that has to burn as well.
        let cover = CoverColors([0.9, 0.9, 1], .zero, [0.1, 0.02, 0], [1, 0.9, 0])
        for palette in 0..<Palettes.names.count {
            let colors = FireworkColors(
                wave: Palettes.wave(palette, through: cover), isOwn: palette == Palettes.own)
            for step in 0..<32 {
                let color = colors.color(Float(step) / 32)
                #expect(color.min() >= 0 && color.max() <= 1.001)
                #expect(simd_dot(color, luma) < 0.77, "\(Palettes.names[palette]) at \(step)")
                #expect(color.max() > 0.3)
            }
        }
    }

    /// The sky has the coolest color of a Palette in it, and no more light than a night has. From a fixed place in the
    /// Palette it was green in Prism.
    @Test func everyPaletteHasANight() {
        let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        func skies(_ colors: FireworkColors) -> [SIMD3<Float>] {
            [SIMD3<Float>(1, 0, 0), [0, 1, 0], [0, 0, 1]].flatMap { hour in
                var air = FireworkShow.Air()
                (air.dusk, air.night, air.haze) = (hour.x, hour.y, hour.z)
                let frame = colors.frame(air, (0, 0.5))
                return [frame.zenith, frame.horizon].map { SIMD3($0.x, $0.y, $0.z) }
            }
        }
        let own = skies(.gold)
        // A pale cover, and one without a cool color.
        let covers = [
            CoverColors([0.95, 0.9, 0.85], [0.9, 0.92, 0.95], [0.85, 0.8, 0.75], [1, 1, 1]),
            CoverColors([0.9, 0.2, 0.1], [0.05, 0, 0], [1, 0.8, 0.2], [0.6, 0.3, 0.1]),
        ]
        for palette in 0..<Palettes.names.count {
            for cover in covers {
                let colors = FireworkColors(
                    wave: Palettes.wave(palette, through: cover), isOwn: palette == Palettes.own)
                for (sky, usual) in zip(skies(colors), own) {
                    #expect(simd_dot(sky, luma) < 1.31 * simd_dot(usual, luma), "\(Palettes.names[palette])")
                    #expect(sky.y < 1.05 * max(sky.x, sky.z), "\(Palettes.names[palette]): \(sky)")
                }
            }
        }
    }

    // MARK: - What the shaders make of it

    /// What Swift writes into a field is what the shader reads out of the one with the same name. The sizes are checked
    /// on the other side, by `static_assert`.
    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        let shell = FireworkShow.Shell(
            order: .init(
                number: 1, kind: .palm, from: .zero, apex: .zero, size: 1, stars: 1, first: 0, second: 0,
                crackle: 0, life: 1), pace: 1)
        let light = FireworkShow.Light(
            at: .zero, reach: 1, strength: 1, first: 0, second: 0, turned: 0, white: 0)
        try check(FireworksVisualizer.Shell(shell, .gold), "FireworksShell", 96)
        try check(
            FireworksVisualizer.Puff(.init(at: .zero, size: 1, amount: 1, seed: 1)), "FireworksPuff", 32)
        try check(FireworksVisualizer.Fountain.all(0.8)[0], "FireworksFountain", 16)
        try check(FireworksVisualizer.Light(light, .gold), "FireworksLight", 32)
        try check(FireworkColors.gold.frame(FireworkShow.Air(), (0, 0.5)), "FireworksFrame", 176)
    }

    private func check<Value: BitwiseCopyable>(_ value: Value, _ name: String, _ size: Int) throws {
        #expect(MemoryLayout<Value>.stride == size)
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        var fields: [(name: String, value: Any)] = []
        for child in Mirror(reflecting: value).children {
            if child.value is FireworkShow.Air {
                fields += Mirror(reflecting: child.value).children.map { ("air.\($0.label!)", $0.value) }
            } else {
                fields.append((child.label!, child.value))
            }
        }
        let asked = fields.enumerated().map { index, field in
            let value =
                switch field.value {
                case is SIMD4<Float>: "f.\(field.name)"
                case is SIMD2<Float>: "f.\(field.name).xyxy"
                default: "float4(f.\(field.name))"
                }
            return "x == \(index) ? \(value) : "
        }
        let answers = try SharedShader.answers(
            asked.joined() + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Fireworks.metal", name, [value]))
        for (field, answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch field.value {
                case let four as SIMD4<Float>: four
                case let two as SIMD2<Float>: SIMD4(two.x, two.y, two.x, two.y)
                default: SIMD4(repeating: try #require(field.value as? Float))
                }
            #expect(answer == expected, "\(name).\(field.name)")
        }
    }

    /// The shader draws a rocket and its tail by itself, and the shell opens where Swift says. If they didn't agree, it
    /// would jump when it opens.
    @Test func aRocketIsWhereTheShaderDrawsIt() throws {
        var night = Night()
        var (shells, places): ([FireworksVisualizer.Shell], [SIMD2<Float>]) = ([], [])
        for step in 0..<(10 * 64) {
            night.go()
            guard step % 20 == 0 else { continue }
            shells += night.rockets.map { FireworksVisualizer.Shell($0, .gold) }
            places += night.rockets.map(\.at)
        }
        let answers = try SharedShader.answers(
            "float4(fireworksClimb(f, f.rise), 0.0, 0.0)", shells.map { _ in (VizUniforms(), 0) },
            in: SharedShader.File("Fireworks.metal", "FireworksShell", shells))
        #expect(shells.count > 30)
        for (answer, place) in zip(answers, places) {
            #expect(simd_distance(SIMD2(answer.x, answer.y), place) < 1e-3)
        }
    }

    /// Five alike at even distances looked like a fence.
    @Test func noTwoFountainsAreAlike() {
        for half in [Float(0.3), 0.5, 0.8, 1.78] {
            let all = FireworksVisualizer.Fountain.all(half)
            #expect(all.count >= 3 && all.allSatisfy { abs($0.x) < half })
            #expect(Set(all.map(\.high)).count == all.count && Set(all.map(\.band)).count == all.count)
            let places = all.map(\.x).sorted()
            let gaps = zip(places.dropFirst(), places).map { $0 - $1 }.sorted()
            #expect(zip(gaps.dropFirst(), gaps).allSatisfy { $0 - $1 > 0.005 }, "\(gaps)")
        }
    }

    /// Every star begins where its shell opens, gets about as far as that is large, and only falls after that.
    @Test(arguments: FireworkShow.Kind.allCases)
    func starsStayWithTheirShell(kind: FireworkShow.Kind) throws {
        let order = FireworkShow.Order(
            number: 7, kind: kind, from: .zero, apex: SIMD2(0.1, 0.4), size: 0.2, stars: 128, first: 0,
            second: 0, crackle: 0, life: kind.life)
        var shell = FireworkShow.Shell(order: order, beat: 0, rise: 1, pace: 0)
        (shell.place, shell.age) = (order.apex, 0)
        let file = SharedShader.File(
            "Fireworks.metal", "FireworksShell", [FireworksVisualizer.Shell(shell, .gold)])
        func places(_ time: Float) throws -> [SIMD2<Float>] {
            try SharedShader.answers(
                "float4(fireworksWay(f, fireworksStar(f, uint(x)), 0.0, \(time)) - f.at, 0.0, 0.0)",
                (0..<128).map { (VizUniforms(), Float($0)) }, in: file
            ).map { SIMD2($0.x, $0.y) }
        }
        #expect(try places(0).allSatisfy { simd_length($0) < 1e-4 })
        let half = try places(0.5 * kind.life).map { simd_length($0) }.max()!
        #expect((0.1...0.34).contains(half), "\(half)")
        let last = try places(kind.life)
        #expect(last.allSatisfy { abs($0.x) < 0.33 && $0.y < 0.33 })
        // Without the way that it flies there would only be the one that it falls.
        let mean = last.reduce(.zero, +) / 128
        #expect(kind == .mine ? mean.y > -0.1 : mean.y < 0.02, "\(mean)")
    }

    /// Swift and the shader draw the same lots.
    @Test func chanceIsTheSameOnBothSides() throws {
        let numbers = (0..<64).map { Float($0 * 37) }
        let answers = try SharedShader.answers(
            "float4(scatter(uint(x)))", numbers.map { (VizUniforms(), $0) })
        for (number, answer) in zip(numbers, answers) {
            #expect(abs(FireworkShow.chance(Int(number) / 64, Int(number) % 64) - answer.x) < 1e-6)
        }
    }
}
