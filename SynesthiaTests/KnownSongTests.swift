import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// A song whose map is known: where in it the music is, what the frame loop gets, and what happens if the map is wrong.
nonisolated struct KnownSongTests {
    /// Two minutes at 120 BPM, with Drops at 40 and 80 seconds. The first beat is at 0.
    private static func steady(repeats: Bool = true, at place: SongPlace? = nil) throws -> KnownSong {
        let bars = stride(from: 0.0, to: 120, by: 2)
        let map = try #require(
            SongMap(
                length: 120, beats: Array(stride(from: 0, to: 120, by: 0.5)), bars: Array(bars),
                sections: [0, 40, 80], drops: [40, 80], builds: [32, 72],
                playing: Data(count: 120 * 80), loudness: .init(repeating: -10, count: 240)))
        return KnownSong(map, number: 1, at: place ?? SongPlace(position: 0, time: 1_000), repeats: repeats)
    }

    // MARK: - Where it is

    /// Round and round, and also before the beginning.
    @Test func itKnowsTheRound() throws {
        let song = try Self.steady()
        #expect(
            song.position(at: 1_030) == 30 && song.position(at: 1_250) == 10 && song.position(at: 999) == -1)
        #expect(song.beat(at: 1_250) == 20 && song.when(21, near: 1_250) == 1_250.5)
        #expect(song.id(at: 1_119.9) != song.id(at: 1_120) && song.id(at: 1_120) == song.id(at: 1_239.9))
        #expect(song.nextDrop(after: 1_000) == 1_040 && song.nextDrop(after: 1_040) == 1_080)
        #expect(song.nextDrop(after: 1_100) == 1_160)
        #expect(song.situation(at: 1_100).toDrop == 120 && song.situation(at: 1_130).sinceDrop == 100)
        #expect(song.situation(at: 1_010).sinceDrop == nil)

        let once = try Self.steady(repeats: false)
        #expect(once.nextDrop(after: 1_100) == nil)
        #expect(once.situation(at: 1_100).toDrop == nil && once.position(at: 1_250) == 250)
    }

    /// The next two Sections and the next Drop, in seconds from now. In a loop those of the next round, too.
    @Test func itSaysWhatIsToCome() throws {
        let song = try Self.steady()
        for (time, sections, drop) in [
            (1_010.0, [30.0, 70], 30.0), (1_040, [40, 80], 40), (1_100, [20, 60], 60),
        ] {
            let ahead = song.ahead(of: time)
            #expect(ahead.sections.map(\.seconds) == sections && ahead.drop?.seconds == drop)
            #expect(ahead.sections.allSatisfy { $0.energy == 0.5 }, "loud, and nobody drums")
            #expect(ahead.drop?.energy == 0.5)
        }
        let once = try Self.steady(repeats: false)
        #expect(once.ahead(of: 1_050).sections.map(\.seconds) == [30])
        #expect(once.ahead(of: 1_100) == SongMoment.Ahead())
    }

    /// A clock that is a little off isn't a leap. A leap brings other beats, so the count takes it for a new grid.
    @Test func aLeapIsAnotherGrid() throws {
        var song = try Self.steady()
        let id = song.id(at: 1_010)
        song.move(to: SongPlace(position: 10.004, time: 1_010))
        #expect(song.id(at: 1_010) == id && abs(song.position(at: 1_010) - 10.004) < 1e-6)
        song.move(to: SongPlace(position: 60, time: 1_011))
        #expect(song.id(at: 1_011) != id && song.nextDrop(after: 1_011) == 1_031)
        #expect(song.section(at: 1_011).section == 1)
    }

    // MARK: - Whether it is right

    /// The beats of a Reading of the last 16 seconds, so many seconds beside those of the song.
    private func reading(until end: Double, off: Double = 0, every step: Double = 0.5) -> [Double] {
        Array(stride(from: end - 16 + off, to: end, by: step))
    }

    /// Whichever of the two counts twice as fast.
    @Test(arguments: [0.25, 0.5, 1, 1.5])
    func aReadingFitsHoweverItCounts(step: Double) throws {
        var song = try Self.steady()
        // 35 ms are the limit.
        let verdicts = [0.03, -0.03, 0.04].map {
            song.hold(reading(until: 1_050, off: $0, every: step), clockFits: true)
        }
        #expect(verdicts == [.fits, .fits, .misses])
        #expect(song.fitting == 2 && song.misses == 1 && song.confidence < 1)
        song.hold(reading(until: 1_050, every: step), clockFits: true)
        #expect(song.misses == 0 && song.confidence == 1)
    }

    /// Too few beats, or a round that has just begun, and there is nothing to hold against it. Neither is there in what
    /// was heard before a leap.
    @Test func itDoesNotJudgeByAFewBeats() throws {
        var song = try Self.steady()
        let readings = [
            [], [1_010, 1_010.7, 1_011.3], reading(until: 1_122, off: 0.1), reading(until: 1_126, off: 0.1),
        ]
        #expect(readings.map { song.hold($0, clockFits: true) } == [nil, nil, nil, .misses])
        song.move(to: SongPlace(position: 30.3, time: 1_130))
        let verdict = song.hold(reading(until: 1_132), clockFits: true)
        #expect(verdict == nil)
        // One that is only now known has nothing to do with what was before either.
        var late = try Self.steady(at: SongPlace(position: 30.3, time: 1_030))
        let verdicts = [1_032, 1_040].map { late.hold(reading(until: $0), clockFits: true) }
        #expect(verdicts == [nil, .misses])
    }

    /// Two in a row are enough. But if some have fitted before, and the clock finds no beat in these either, it is a
    /// break without a beat, and it takes four.
    @Test func itTakesTwoReadingsToGiveUpAMap() throws {
        for (fits, clockFits, needed) in [
            (0, false, 2), (0, true, 2), (2, false, 2), (3, true, 2), (3, false, 4),
        ] {
            var song = try Self.steady()
            for _ in 0..<fits { song.hold(reading(until: 1_050), clockFits: true) }
            var vain = 0
            while song.standing == .trusted {
                song.hold(reading(until: 1_050, off: 0.2), clockFits: clockFits)
                vain += 1
            }
            #expect(vain == needed && song.standing == .doubted)
        }
    }

    /// A map that is only doubted comes back when three in a row fit. From then on it is trusted like any other.
    @Test func itTakesThreeReadingsToTrustItAgain() throws {
        var song = try Self.steady()
        for (fits, standing) in [
            (false, .trusted), (false, .doubted), (true, .doubted), (true, .doubted), (false, .doubted),
            (true, .doubted), (true, .doubted), (true, .trusted), (false, .trusted), (false, .doubted),
        ] as [(Bool, KnownSong.Standing)] {
            song.hold(reading(until: 1_050, off: fits ? 0 : 0.2), clockFits: true)
            #expect(song.standing == standing)
        }
    }

    /// Somewhere else in the song a map gets another chance, because it may have been the place that was wrong. But the
    /// first Reading has to fit there, or one that leaps all the time would never be put aside.
    @Test func aLeapIsAnotherChance() throws {
        var song = try Self.steady()
        for _ in 0..<2 { song.hold(reading(until: 1_050, off: 0.2), clockFits: true) }
        song.move(to: SongPlace(position: 50.02, time: 1_050))
        #expect(song.standing == .doubted)
        song.move(to: SongPlace(position: 49.8, time: 1_050))
        #expect(song.standing == .trusted && song.confidence < 1)
        var wrong = song
        song.hold(reading(until: 1_060, off: 0.2), clockFits: true)
        #expect(song.standing == .trusted && song.confidence == 1)
        wrong.hold(reading(until: 1_060), clockFits: true)
        #expect(wrong.standing == .doubted)
    }

    /// What the bass did in 50 seconds, up to 1 s after the Drop at 40 or, if it is early, before it.
    private func levels(before: Double, after: Double, from start: Double = 0) -> Levels {
        var levels = Levels(seconds: 16)
        func add(_ level: Double, until end: Double) {
            let step = LevelMeter.Step(all: 1, bass: pow(10, level / 10))
            let count = (end - Swift.max(levels.end - 1_000, start)) * 1_000
            levels.append(.init(repeating: step, count: Int(count)), rate: 1_000, until: 1_000 + end)
        }
        add(before, until: 40)
        add(after, until: 41)
        return levels
    }

    /// The map only has Drops with 6 dB. Half of that and it hasn't kept its promise. If nobody has heard what was
    /// before, or its beat isn't over, nobody can say.
    @Test func aDropThatDoesNotComeIsNoticed() throws {
        let song = try Self.steady()
        func standing(_ levels: Levels, _ song: KnownSong) -> KnownSong.Standing {
            var song = song
            song.check(levels)
            return song.standing
        }
        #expect(standing(levels(before: -30, after: -24), song) == .trusted)
        #expect(standing(levels(before: -30, after: -28), song) == .refuted)
        #expect(standing(levels(before: -30, after: -30, from: 33), song) == .trusted)
        #expect(standing(Levels(), song) == .trusted)
        var moved = song
        moved.move(to: SongPlace(position: 36, time: 1_030))
        moved.move(to: SongPlace(position: 36, time: 1_036))
        #expect(standing(levels(before: -30, after: -30), moved) == .trusted)

        // Its beats can all be right and it is another recording all the same.
        var refuted = song
        refuted.check(levels(before: -30, after: -28))
        for _ in 0..<5 { refuted.hold(reading(until: 1_050), clockFits: true) }
        #expect(refuted.standing == .refuted)
    }

    /// Whatever the mapper takes for a Drop has to pass for one when it is heard. While the kicks are away there is a
    /// note, louder and louder until it is no Drop any more that they come back, but one that the note begins. The first
    /// 60 ms of a kick are a good deal louder than the rest of its beat, so this goes wrong as soon as the two don't
    /// measure the same.
    @Test(arguments: [90, 120.0], [0.05, 0.08, 0.15])
    func aRightMapKeepsItsPromises(bpm: Double, decay: Double) throws {
        var drops = 0
        for note in stride(from: -32.0, through: -8, by: 2) {
            let song = KickSong(bpm: bpm, bars: 18, decay: decay, away: 9..<17, note: note)
            let levels = KickSong.levels(of: song.sound)
            let map = try #require(song.map(levels: levels))
            guard !map.drops.isEmpty else { continue }
            #expect(map.drops.count == 1)
            var known = KnownSong(map, number: 1, at: SongPlace(position: 0, time: 0), repeats: true)
            known.check(levels)
            #expect(known.standing == .trusted, "with a note at \(note) dB")
            if map.drops == [song.drop] { drops += 1 }
        }
        #expect(drops > 3 && drops < 13)
    }

    // MARK: - What the picture gets

    /// From the first beat on, everything is there and exact. `toDrop` gets to 0 on every Drop, and `build` to 1. A
    /// waltz has three beats to the bar, and every beat is as strong as there is energy.
    @Test(arguments: TestSong.all)
    func aSongWithAMapHoldsNoSurprises(song: TestSong) async throws {
        let (samples, rate) = try song.sound()
        let (truth, map) = try (song.truth(), song.map())
        let played = try await SongRehearsal(samples, rate: rate, readings: song.readings(), map: map)
        let moments = played.moments
        func time(_ frame: Int) -> Double { Double(frame + 1) / played.fps }

        var (beats, drops, sections) = ([Double](), [Double](), [Double]())
        for (frame, moment) in moments.enumerated().dropFirst() {
            let before = moments[frame - 1]
            #expect(moment.beats > before.beats && moment.hasGrid && moment.confidence == 1)
            #expect(moment.beatsPerBar == (song.name == "waltz" ? 3 : 4))
            if moment.pulses > before.pulses { beats.append(time(frame) - moment.sincePulse) }
            if moment.strength != before.strength, min(moment.sinceDrop, moment.toDrop) > 0.5 {
                #expect(abs(moment.strength - 0.3 - 0.7 * moment.energy) < 1e-9)
            }
            if moment.toDrop > before.toDrop {
                drops.append(time(frame))
                #expect(before.toDrop < 0.05 && moment.sinceDrop < 0.05 && moment.strength > 0.99)
                #expect(before.build > 0.97 && moment.build < 0.75 && moments[frame + 12].build < 0.05)
            }
            if moment.section > before.section {
                sections.append(time(frame))
                #expect(moment.sectionPhase < 0.02)
            } else {
                #expect(moment.sectionPhase >= before.sectionPhase)
            }
            #expect(moment.build >= before.build || moment.sinceDrop < 1 || moment.build < 0.001)
        }
        // Every second one is enough for drum and bass. The count is on them after two at most.
        let last = try #require(truth.beats.last)
        for beat in beats where beat > 1.5 && beat < last + 0.1 {
            #expect(truth.beats.contains { abs($0 - beat) < 0.01 }, "\(beat)")
        }
        #expect(beats.count > map.beats.count - 10)
        #expect(drops.count == truth.drops.count)
        for (heard, drop) in zip(drops, truth.drops) { #expect(abs(heard - drop) < 0.035) }
        #expect(sections.count == map.sections.count - 1)
        for (heard, section) in zip(sections, map.sections.dropFirst()) {
            #expect(abs(heard - section) < 0.035)
        }
        #expect(moments.last?.toDrop == SongMoment.farAway || moments.last?.toDrop ?? 0 > 0)
    }

    /// Who plays and how much is going on come from the map, at once and for every moment, and not from the last Reading,
    /// which can be six seconds old. In house the drums and the bass come back with the Drop, and a minute into it both
    /// are gone.
    @Test func theMapSaysWhoPlays() async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        let map = try song.map()
        let played = try await SongRehearsal(samples, rate: rate, readings: song.readings(), map: map)
        for drop in map.drops {
            let (before, after) = (played.moment(at: drop - 0.1), played.moment(at: drop + 0.6))
            #expect(before.bassLine < 0.15 && before.energy < 0.7)
            #expect(after.bassLine > 0.35 && after.drum > 0.35)
            #expect(played.moment(at: drop + 0.2).energy > 0.95)
        }
        let away = played.moment(at: 60)
        #expect(away.bassLine < 0.05 && away.drum < 0.05 && away.vocal < 0.05 && away.other > 0.4)
        // Two seconds after a Section has begun, everything has eased in.
        for time in stride(from: 3, to: 90, by: 0.25)
        where map.sections.allSatisfy({ time < $0 || time > $0 + 2 }) {
            #expect(abs(played.moment(at: time).energy - map.situation(at: time).energy) < 0.1, "\(time)")
        }
    }

    /// `build` is even all the way, and what a First Play guesses stays under it.
    @Test func aBuildClimbsEvenly() async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        let played = try await SongRehearsal(samples, rate: rate, readings: song.readings(), map: song.map())
        for share in [0.1, 0.25, 0.5, 0.75, 0.9] {
            #expect(abs(played.moment(at: 22.9 + 15 * share).build - share) < 0.01)
        }
        #expect(abs(played.moment(at: 30.4).toDrop - 16) < 0.05)
        #expect(abs(played.moment(at: 30.4).sectionPhase - 0.5) < 0.01)
    }

    // MARK: - A map that is wrong

    /// What became of a map while a song played. All times are seconds from its start.
    private struct Played {
        /// When the map was put aside, how many Readings hadn't fitted by then, and whether the clock knew the beat.
        var aside: Double?
        var misses = 0
        var clockWasThere = false
        /// When it came back.
        var back: Double?
        /// When `toDrop` got to 0.
        var drops: [Double] = []
        /// Every grid of the map that the count followed.
        var grids: [GridID] = []
        var last = SongMoment()
    }

    /// Plays a song whose map is known. As a file does, the sound says where in the song it is, or somebody says so
    /// every so many seconds and may be off by a little.
    private func play(
        _ samples: ArraySlice<Float>, rate: Double, readings: [StoredReading], map: SongMap,
        saying interval: Double? = nil, wobble: Double = 0
    ) async -> (Played, SongPlay) {
        let play = SongPlay { readings.reading(of: $0, from: 1_000) ?? Reading() }
        var (follower, played, isKnown, said) = (SongFollower(), Played(), false, 0)
        if interval == nil { play.listener.know(map, repeats: true) }
        play.onStep = { before, now in
            if let interval, now - 1_000 >= Double(said) * interval {
                let off = said.isMultiple(of: 2) ? wobble : -wobble
                play.listener.know(map, at: SongPlace(position: now - 1_000 + off, time: now))
                said += 1
            }
            let state = play.listener.state(at: now)
            follower.advance(
                to: now, hearing: AudioSnapshot(), of: .init(state: state, levels: play.listener.levels),
                most: 1)
            let moment = follower.moment
            // Whoever says where the beats are, the count never jumps or goes back.
            let step = (moment.beats - played.last.beats) * moment.period / (now - before)
            #expect(step > 0.7 && step < 1.3 || before == 1_000)
            // A Section begins with the count's bar, even if the map's comes a moment later. After a jump the first one
            // is that of the new place.
            if isKnown, state.known != nil, state.song == 0 {
                let phase = moment.sectionPhase
                #expect(
                    moment.section > played.last.section
                        ? phase < 0.01 : phase > played.last.sectionPhase - 0.01)
            }
            if isKnown, state.known == nil, played.aside == nil {
                played.aside = now - 1_000
                played.misses = state.answers.count { $0.map == .misses }
                played.clockWasThere = state.clock.isRunning && moment.hasGrid
            }
            if !isKnown, state.known != nil, played.aside != nil, played.back == nil {
                played.back = now - 1_000
            }
            if moment.toDrop > played.last.toDrop, played.last.toDrop < 0.1 {
                played.drops.append(now - 1_000)
            }
            if let id = state.known?.id(at: now), played.grids.last != id { played.grids.append(id) }
            isKnown = state.known != nil
            played.last = moment
        }
        await play.play(samples, rate: rate) { block, time in
            block.withUnsafeBufferPointer {
                play.listener.hear(
                    $0.baseAddress!, count: $0.count, sampleRate: rate, at: time,
                    position: interval == nil ? time - 1_000 : nil)
            }
        }
        return (played, play)
    }

    /// The map of a song, only that it has everything 200 ms later.
    private func lateMap(of song: TestSong) throws -> SongMap {
        var analysis = try song.analysis()
        for part in [\SongAnalysis.beats, \.bars, \.sections] {
            analysis[keyPath: part] = analysis[keyPath: part].map { $0 + 0.2 }
        }
        let sound = try MonoFile(song.file())
        return try #require(
            SongMapper.map(of: analysis, levels: SongMapper.levels(of: sound), length: sound.length))
    }

    /// Whether the picture goes by the map again after somebody has gone somewhere else in the file.
    private func isKnownAfterAJump(_ map: SongMap, in play: SongPlay) async -> Bool {
        play.listener.startOver(at: play.now)
        play.listener.know(map, repeats: true)
        await play.play([Float](repeating: 0.1, count: 4_800)[...], rate: 48_000) { block, time in
            block.withUnsafeBufferPointer {
                play.listener.hear(
                    $0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time, position: time - 1_000)
            }
        }
        return play.listener.state(at: play.now).known != nil
    }

    /// It is given up after two Readings. The clock has found the beat in them by then and takes over in the same frame.
    /// None of the later ones brings it back, and neither does a jump.
    @Test(arguments: TestSong.all)
    func aMapThatIsLateIsGivenUpAfterTwoReadings(song: TestSong) async throws {
        let (samples, rate) = try song.sound()
        let map = try lateMap(of: song)
        let (played, play) = try await play(
            samples.prefix(Int(60 * rate)), rate: rate, readings: song.readings(), map: map)
        #expect(played.misses == 2)
        #expect(try #require(played.aside) < 14)
        #expect(played.clockWasThere && played.back == nil)
        let clock = play.listener.state.clock
        #expect(clock.isRunning && played.last.hasGrid && played.last.toDrop == SongMoment.farAway)
        let next = try #require(clock.beat(at: 1_059)).rounded()
        let beat = try #require(clock.when(next)) - 1_000
        #expect(try song.truth().beats.contains { abs($0 - beat) < 0.035 })
        #expect(await !isKnownAfterAJump(map, in: play))
        // There is nothing against another one.
        #expect(try await isKnownAfterAJump(song.map(), in: play))
    }

    /// The same if somebody says every second where in the song it is, as a Player can. Each time it is the same map in
    /// the same place, with everything that is held against it.
    @Test(arguments: [1, 7.0])
    func aLateMapIsGivenUpHoweverOftenItsPlaceIsSaid(interval: Double) async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        let (played, _) = try await play(
            samples.prefix(Int(60 * rate)), rate: rate, readings: song.readings(), map: lateMap(of: song),
            saying: interval, wobble: 0.01)
        #expect(played.misses == 2)
        #expect(try #require(played.aside) < 14)
        #expect(played.back == nil && played.grids.count == 1)
    }

    /// One that is right stays to the end, with a Reading every six seconds. That goes for a song whose place somebody
    /// says every second too, and as long as they are off by less than 50 ms it stays the same grid.
    @Test(arguments: TestSong.all, [nil, 1.0])
    func aMapThatIsRightStays(song: TestSong, interval: Double?) async throws {
        let (samples, rate) = try song.sound()
        let map = try song.map()
        // The last moment already belongs to the next round.
        let (played, play) = try await play(
            samples.dropLast(Int(0.1 * rate)), rate: rate, readings: song.readings(), map: map,
            saying: interval, wobble: 0.015)
        #expect(played.aside == nil && played.grids.count == 1)
        let known = try #require(play.listener.state.known)
        #expect(known.misses == 0 && known.fitting > 9)
        // The first ones can be without a beat.
        #expect(play.listener.state.asked <= Int(Double(samples.count) / rate / 6) + 2)
        #expect(played.drops.count == map.drops.count)
        if interval == nil { #expect(await isKnownAfterAJump(map, in: play)) }
    }

    /// The first Readings of a song can be wrong, before it has got going. They put aside a map that is right, and the
    /// next ones bring it back. It then says when the Drops come, as if nothing had happened.
    @Test(arguments: TestSong.all)
    func aRightMapComesBack(song: TestSong) async throws {
        let (samples, rate) = try song.sound()
        let readings = try song.readings().map { $0.end < 15 ? $0.moved(by: 0.2) : $0 }
        let (played, play) = try await play(samples[...], rate: rate, readings: readings, map: song.map())
        #expect(try #require(played.aside) < 16 && played.misses == 2)
        #expect(try #require(played.back) < 32)
        #expect(play.listener.state.known?.standing == .trusted)
        let drops = try song.truth().drops
        #expect(played.drops.count == drops.count)
        for (heard, drop) in zip(played.drops, drops) { #expect(abs(heard - drop) < 0.035) }
    }

    /// Somebody has cut the song. All the beats are where they should be, but instead of the Drop comes the break once
    /// more. The map is put aside within a beat, and the clock goes on from there. All the Readings fit, and that is no
    /// reason to bring it back.
    @Test func aDropThatCannotBeHeardEndsTheMap() async throws {
        let song = TestSong(name: "house")
        var (samples, rate) = try song.sound()
        let (start, drop) = (Int(22.9 * rate), Int(37.9 * rate))
        samples.replaceSubrange(drop..., with: samples[start..<drop] + samples[start..<drop])
        let map = try song.map()
        let (played, play) = try await play(samples[...], rate: rate, readings: song.readings(), map: map)
        let aside = try #require(played.aside)
        #expect(aside > 38.3 && aside < 38.6 && played.clockWasThere && played.back == nil)
        #expect(play.listener.state.answers.allSatisfy { $0.map == .fits })
        #expect(played.last.hasGrid && played.last.toDrop == SongMoment.farAway)
        #expect(await !isKnownAfterAJump(map, in: play))
    }

    /// Whoever isn't sure any more that it is this song says so. Then no Reading brings it back, however well it fits,
    /// but only somebody who knows anew where the music is.
    @Test func somebodyCanPutTheMapAside() async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        let (readings, map) = try (song.readings(), song.map())
        let play = SongPlay { readings.reading(of: $0, from: 1_000) ?? Reading() }
        func hear(_ seconds: Range<Double>) async {
            await play.play(
                samples[Int(seconds.lowerBound * rate)..<Int(seconds.upperBound * rate)], rate: rate
            ) { block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: rate, at: time)
                }
            }
        }
        play.listener.know(map, at: SongPlace(position: 0, time: 1_000))
        await hear(0..<15)
        #expect(play.listener.state(at: play.now).known?.fitting ?? 0 > 0)
        play.listener.putMapAside()
        #expect(play.listener.state(at: play.now).known == nil)
        await hear(15..<45)
        #expect(play.listener.state(at: play.now).known == nil && play.listener.state.clock.isRunning)
        play.listener.know(map, at: SongPlace(position: 45, time: play.now))
        #expect(play.listener.state(at: play.now).known?.standing == .trusted)
    }

    /// While a song goes by its map, the ear goes along. So when the map is put aside in the middle of it, the picture
    /// still knows when the last Drop was, here one that nobody has heard, and the next one is heard at once.
    @Test func theEarKnowsTheSongWithoutTheMap() async throws {
        let song = TestSong(name: "house")
        let (samples, rate) = try song.sound()
        let readings = try song.readings()
        // It comes in after the first Drop.
        let (begins, aside) = (40.0, 65.0)
        let play = SongPlay { readings.reading(of: $0, from: 1_000 - begins) ?? Reading() }
        var (follower, last, drops) = (SongFollower(), SongMoment(), [Double]())
        play.onStep = { _, now in
            follower.advance(
                to: now, hearing: AudioSnapshot(),
                of: .init(state: play.listener.state(at: now), levels: play.listener.levels), most: 1)
            if follower.moment.sinceDrop < last.sinceDrop, last.sinceDrop < SongMoment.farAway {
                drops.append(now - 1_000 + begins)
                #expect(last.build > 0.3)
            }
            last = follower.moment
        }
        func hear(_ seconds: Range<Double>) async {
            await play.play(
                samples[Int(seconds.lowerBound * rate)..<Int(seconds.upperBound * rate)], rate: rate
            ) { block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: rate, at: time)
                }
            }
        }
        play.listener.know(try song.map(), at: SongPlace(position: begins, time: 1_000))
        await hear(begins..<aside)
        #expect(last.toDrop < 30 && last.sinceDrop < SongMoment.farAway)
        play.listener.putMapAside()
        await hear(aside..<66)
        #expect(last.toDrop == SongMoment.farAway)
        #expect(abs(last.sinceDrop - (66 - 37.9) * 128 / 60) < 0.1)
        await hear(66..<80)
        #expect(drops.count == 1 && abs((drops.first ?? 0) - 75.4) < 0.1, "\(drops)")
    }

    /// Somebody knows what a Player plays, and where it is, before any of its sound has come in. That a file was playing
    /// until then and has always said its position changes nothing, even if its last block comes in only now.
    @Test(arguments: [false, true])
    func theNextSourceKeepsItsMap(isLate: Bool) throws {
        let listener = SongListener()
        listener.rest(true)
        let block = [Float](repeating: 0.1, count: 4_800)
        func hear(at time: Double, position: Double? = nil) {
            listener.hear(block, count: 4_800, sampleRate: 48_000, at: time, position: position)
        }
        hear(at: 1_000, position: 3)
        listener.startOver(at: 1_000.1)
        listener.know(try Self.steady().map, at: SongPlace(position: 10, time: 1_000.2))
        if isLate { hear(at: 1_000, position: 3) }
        for index in 0..<5 {
            hear(at: 1_000.2 + Double(index) / 10)
            let now = 1_000.3 + Double(index) / 10
            let known = try #require(listener.state(at: now).known)
            #expect(abs(known.position(at: now) - 10.1 - Double(index) / 10) < 1e-6 && known.leaps == 0)
        }
    }

    /// Ten seconds of silence are the end of a song from a Player, whether it has a map or not. Nobody says that it is
    /// still the same one.
    @Test func silenceEndsASongWithoutAPosition() async throws {
        let play = SongPlay { _ in Reading() }
        func hear(_ level: Float, for seconds: Double) async {
            await play.play([Float](repeating: level, count: Int(seconds * 48_000))[...], rate: 48_000) {
                block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time)
                }
                _ = play.listener.state(at: time)
            }
        }
        play.listener.know(try Self.steady().map, at: SongPlace(position: 0, time: 1_000))
        await hear(0.1, for: 5)
        await hear(0, for: 9.9)
        #expect(play.listener.state(at: play.now).known != nil && play.listener.state.song == 0)
        await hear(0, for: 0.2)
        #expect(play.listener.state(at: play.now).known == nil && play.listener.state.song == 1)
    }

    /// Nothing that a map promises comes while nobody plays. Half a second after the last sound it isn't known any more
    /// when the next Drop is, and as soon as there is sound again it is.
    @Test func nothingIsPromisedWhileNothingPlays() async throws {
        let play = SongPlay { _ in Reading() }
        var follower = SongFollower()
        func toDrop() -> Double {
            let state = play.listener.state(at: play.now)
            follower.advance(
                to: play.now, hearing: AudioSnapshot(), of: .init(state: state, levels: play.listener.levels),
                most: 1)
            return follower.moment.toDrop
        }
        func hear(_ seconds: Double) async {
            await play.play([Float](repeating: 0.1, count: Int(seconds * 48_000))[...], rate: 48_000) {
                block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time)
                }
            }
        }
        play.listener.know(try Self.steady().map, at: SongPlace(position: 0, time: 1_000))
        await hear(20)
        #expect(abs(toDrop() - 40) < 0.1)
        play.wait(0.45)
        #expect(abs(toDrop() - 39.1) < 0.1)
        play.wait(0.1)
        #expect(toDrop() == SongMoment.farAway)
        await hear(0.1)
        #expect(toDrop() < 40)
    }

    /// Ten seconds of silence are the end of a song. In a file that plays on they are part of it, if it has a map, and
    /// if whoever paused it for so long goes on, it is a new one.
    @Test(arguments: [(isKnown: true, plays: true), (true, false), (false, true)])
    func silenceInAFileIsPartOfTheSong(isKnown: Bool, plays: Bool) async throws {
        let play = SongPlay { _ in Reading() }
        if isKnown { play.listener.know(try Self.steady().map, repeats: true) }
        func hear(_ level: Float, for seconds: Double) async {
            await play.play([Float](repeating: level, count: Int(seconds * 48_000))[...], rate: 48_000) {
                block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear(
                        $0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time, position: time - 1_000
                    )
                }
            }
        }
        await hear(0.1, for: 5)
        let song = play.listener.state(at: play.now).song
        if plays { await hear(0, for: 15) } else { play.wait(15) }
        let silent = play.listener.state(at: play.now)
        #expect((silent.known != nil) == (isKnown && plays))
        #expect((silent.song == song) == (isKnown && plays))
        await hear(0.1, for: 1)
        #expect((play.listener.state(at: play.now).song == song) == (isKnown && plays))
    }

    /// With a map that is only doubted, silence ends the song like that of a file without any, and the clock starts over.
    /// But it is the same file, so the map still gets its chance afterwards.
    @Test func aDoubtedMapOutlivesSilence() async throws {
        let isRight = Mutex(false)
        let play = SongPlay { window in
            let off = isRight.withLock { $0 } ? 0 : 0.2
            let beats = stride(from: (window.start * 2).rounded(.up) / 2, to: window.end, by: 0.5)
            return Reading(beats: beats.map { $0 + off }.filter { $0 < window.end })
        }
        /// After the last Drop of the map, because none of them comes here.
        func hear(_ level: Float, for seconds: Double) async {
            await play.play([Float](repeating: level, count: Int(seconds * 48_000))[...], rate: 48_000) {
                block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear(
                        $0.baseAddress!, count: $0.count, sampleRate: 48_000, at: time, position: time - 918
                    )
                }
            }
        }
        play.listener.know(try Self.steady().map, repeats: false)
        await hear(0.1, for: 13)
        let before = play.listener.state(at: play.now)
        #expect(before.known == nil && before.clock.isRunning)
        await hear(0, for: 11)
        isRight.withLock { $0 = true }
        #expect(play.listener.state(at: play.now).song == before.song + 1)
        await hear(0.1, for: 5)
        #expect(play.listener.state(at: play.now).known == nil)
        await hear(0.1, for: 7)
        #expect(play.listener.state(at: play.now).known?.standing == .trusted)
    }
}
