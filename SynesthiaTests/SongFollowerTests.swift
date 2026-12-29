import Foundation
import Testing

@testable import Synesthia

/// What the frame loop is told about songs whose bass was written down by hand, and about one song after another.
nonisolated struct SongFollowerTests {
    /// A song at 120 BPM that begins at the host time 0, with a clock that is sure of it from the start. A bar takes
    /// two seconds.
    private struct Song {
        /// Loud everywhere, and with bass in the bars that this says.
        var hasBass: (_ bar: Int) -> Bool
        var bars: Int

        /// Plays it and returns every frame, the first at 1/60 s. Frames in `missing` don't come.
        func play(missing: Range<Double> = 0..<0) -> [(time: Double, moment: SongMoment)] {
            var state = SongListener.State()
            let beats = Array(stride(from: -16, to: 0, by: 0.5))
            for _ in 0..<5 {
                state.clock.read(
                    beats: beats, bars: beats.filter { $0.remainder(dividingBy: 2) == 0 }, end: 0)
            }
            state.playing = .init(drum: 0.8)
            let levels = HeardLevels()
            var (follower, frames) = (SongFollower(), [(time: Double, moment: SongMoment)]())
            follower.advance(
                to: 0, hearing: AudioSnapshot(), of: .init(state: state, levels: levels), most: 1)
            for frame in 1...bars * 120 {
                let time = Double(frame) / 60
                let bass = hasBass((frame - 1) / 120) ? 0.05 : 0.0001
                // Sixteen or seventeen milliseconds.
                let count = frame * 1_000 / 60 - (frame - 1) * 1_000 / 60
                levels.append(
                    .init(repeating: .init(all: 0.1, bass: bass), count: count), rate: 1_000, until: time)
                guard !missing.contains(time) else { continue }
                follower.advance(
                    to: time, hearing: AudioSnapshot(), of: .init(state: state, levels: levels), most: 1)
                frames.append((time, follower.moment))
            }
            return frames
        }
    }

    /// When a value goes up, in seconds.
    private func rises(
        _ frames: [(time: Double, moment: SongMoment)], of value: (SongMoment) -> Double
    ) -> [Double] {
        zip(frames, frames.dropFirst()).filter { value($0.moment) < value($1.moment) }.map(\.1.time)
    }

    /// When a Drop is told of.
    private func drops(_ frames: [(time: Double, moment: SongMoment)]) -> [Double] {
        rises(frames) { -$0.sinceDrop }
    }

    // MARK: - Sections

    /// One begins after 16 bars. The Drop on that very bar line is known 0.06 seconds later, and belongs to it. In any
    /// other bar it begins one of its own, and the next 16 bars count from there.
    @Test(arguments: [(16, [32.0, 64]), (17, [32, 34.06, 66]), (15, [30.06, 62])])
    func aDropOnANewSectionBeginsNoOther(bar: Int, sections: [Double]) {
        let frames = Song(hasBass: { $0 < 9 || $0 >= bar }, bars: 40).play()
        #expect(drops(frames).count == 1)
        #expect(abs(drops(frames)[0] - Double(2 * bar) - 0.06) < 0.02)
        let actual = rises(frames) { Double($0.section) }
        #expect(actual.count == sections.count)
        for (actual, expected) in zip(actual, sections) { #expect(abs(actual - expected) < 0.02) }
        // A Section begins on a multiple of four bars and its phase at 0, or a little later with a Drop.
        for (before, frame) in zip(frames, frames.dropFirst()) {
            if frame.moment.section > before.moment.section {
                #expect(frame.moment.bar % 4 == 0 && frame.moment.sectionPhase < 0.003)
            } else {
                #expect(frame.moment.sectionPhase >= before.moment.sectionPhase)
            }
        }
    }

    // MARK: - Drops

    /// Everything is as strong as can be with the Drop, and then the bass brings what the song has.
    @Test func aDropSetsOffEverything() throws {
        let frames = Song(hasBass: { !(8..<14).contains($0) }, bars: 24).play()
        let drop = try #require(frames.firstIndex { $0.moment.sinceDrop == 0 })
        let (before, now) = (frames[drop - 1].moment, frames[drop].moment)
        #expect(before.build > 0.35 && before.build <= 0.6 && before.sinceDrop == SongMoment.farAway)
        #expect(now.drop == 1 && now.strength == 1 && now.toDrop == SongMoment.farAway)
        #expect(frames[drop + 12].moment.energy > 0.95 && frames[drop + 12].moment.build < 0.05)
        // No Pulse that has begun gets any stronger.
        #expect(now.pulses == before.pulses && now.pulseStrength == before.pulseStrength)
        #expect(abs(frames[drop + 72].moment.drop - 1 / 3) < 0.01)
        // Loud all the time, and four fifths drums.
        #expect(abs(frames[drop + 600].moment.energy - 0.9) < 0.01)
    }

    /// The display stood still while the bass came back. The Drop is known all the same, and how long ago it was.
    @Test(arguments: [0.2, 0.4, 3, 9])
    func aDropIsHeardAlthoughNobodyLooked(gap: Double) throws {
        let song = Song(hasBass: { !(8..<14).contains($0) }, bars: 24)
        let frames = song.play(missing: 27.95..<28 + gap)
        let drop = try #require(frames.first { $0.moment.sinceDrop < SongMoment.farAway })
        #expect(drop.time < 28 + max(gap, 0.06) + 0.6)
        #expect(abs(drop.moment.sinceDrop - (drop.time - 28) / 0.5) < 0.6)
        #expect(drops(frames).count == 1)
    }

    /// After a minute without a frame there is only sound of the last 16 seconds. It mustn't find a Drop where the rest
    /// is gone.
    @Test func whatNobodyHeardIsNoDrop() {
        let frames = Song(hasBass: { _ in true }, bars: 60).play(missing: 20..<80)
        #expect(drops(frames).isEmpty)
    }

    /// After a gap the levels are emptied a moment before they are filled again, on another thread. A frame can come in
    /// between, on either grid.
    @Test func aFrameCanComeWhileThereAreNoLevels() throws {
        var known = SongListener.State()
        known.known = KnownSong(
            try TestSong(name: "waltz").map(), number: 1, at: SongPlace(position: 20, time: 1_000),
            repeats: true)
        var clocked = SongListener.State()
        for end in [8.0, 10] {
            let beats = Array(stride(from: 1_000.0, to: 1_000 + end, by: 0.5))
            clocked.clock.read(beats: beats, bars: [], end: 1_000 + end)
        }
        #expect(clocked.clock.isRunning)
        for state in [known, clocked, SongListener.State()] {
            var follower = SongFollower()
            for frame in 0..<60 {
                follower.advance(
                    to: 1_010 + Double(frame) / 60, hearing: AudioSnapshot(),
                    of: .init(state: state, levels: HeardLevels()), most: 1)
                #expect(follower.moment.energy.isFinite && follower.moment.beats.isFinite)
            }
            #expect(follower.moment.hasGrid == (state.known != nil || state.clock.isRunning))
        }
    }

    // MARK: - What is to come

    /// Whoever wants to be there with a bar line, a Section or a Drop can go by what is said beforehand, however the
    /// Count has to bend on the way.
    @Test(arguments: [true, false])
    func whatIsSaidToComeComes(isKnown: Bool) throws {
        let songs = try TestSong.all.map { try Playlist.Song($0, isKnown: isKnown) }
        let frames = Playlist(songs).frames()
        var (bars, sections, drops, wrong) = (0, 0, 0, 0)
        for (before, frame) in zip(frames, frames.dropFirst()) where before.song == frame.song {
            let (last, now) = (before.moment, frame.moment)
            let begins = now.beatInBar == 0 && Int(now.beats) > Int(last.beats)
            // The Count goes up to a quarter faster or slower than the music.
            let frames = last.toBar * last.period * 60
            #expect(begins ? frames < 1.251 : frames > 0.749)
            if begins { bars += 1 }
            if now.section > last.section {
                // On a First Play a Drop can come before that.
                let isOnTime = last.ahead.sections.first.map { $0.seconds < 0.05 } ?? false
                if isOnTime { sections += 1 } else if now.sinceDrop > 0.1 { wrong += 1 }
            }
            if now.sinceDrop < last.sinceDrop {
                #expect((last.ahead.drop.map { $0.seconds <= 1 / 59 } ?? false) == isKnown)
                drops += 1
            }
        }
        #expect(bars > 100 && drops == 5 && sections >= (isKnown ? 15 : 3))
        #expect(wrong == 0)
    }

    // MARK: - Another song

    /// A new Track right after a Drop, while a Reading of the old song is still being made. Its values are those that it
    /// has when it is the first song of all. The count goes on, so its beats, bars and tempo are the only ones that
    /// remember anything.
    @Test func aNewTrackKnowsNothingOfTheOneBefore() async throws {
        let (house, waltz) = (TestSong(name: "house"), TestSong(name: "waltz"))
        let ((old, rate), (new, _)) = try (house.sound(), waltz.sound())
        let readings = try (house: house.readings(), waltz: waltz.readings())
        let change = 1_038.0
        let play = SongPlay {
            ($0.start < change - 0.01
                ? readings.house.reading(of: $0, from: 1_000) : readings.waltz.reading(of: $0, from: change))
                ?? Reading()
        }
        let clock = SongClock(
            source: .systemAudio, listener: play.listener, playerIntegration: true, dimsFlashing: { false })
        var (moments, start) = ([SongMoment](), 1_000.0)
        play.onStep = { _, now in
            while start + Double(moments.count + 1) / 60 <= now {
                let time = start + Double(moments.count + 1) / 60
                moments.append(clock.advance(to: time, hearing: AudioSnapshot()))
            }
        }
        func hear(_ sound: ArraySlice<Float>) async {
            await play.play(sound, rate: rate) { block, time in
                block.withUnsafeBufferPointer {
                    play.listener.hear($0.baseAddress!, count: $0.count, sampleRate: rate, at: time)
                }
            }
        }
        clock.advance(to: start, hearing: AudioSnapshot())
        await hear(old[..<Int(30 * rate)])
        // So that the next Reading is asked for with the Drop.
        play.listener.rest(true)
        await hear(old[Int(30 * rate)..<Int(37.95 * rate)])
        play.listener.rest(false)
        await hear(old[Int(37.95 * rate)..<Int(38 * rate)])
        let before = try #require(moments.last)
        #expect(
            play.reader.isHolding && before.sinceDrop < 0.2 && before.strength == 1 && before.energy > 0.5)

        clock.playerReports(
            NowPlayingTrack(title: "Waltz", artist: "", album: "", identity: "", isPlaying: true), at: change)
        #expect(play.listener.state.isAsking && play.reader.isHolding)
        (moments, start) = ([], play.now)
        await hear(new[..<Int(30 * rate)])

        let alone = await SongRehearsal(
            Array(new.prefix(Int(30 * rate))), rate: rate, readings: readings.waltz)
        #expect(moments.count > 1_700)
        // It begins a Section, and is in its first bar.
        #expect(moments[0].section == before.section + 1 && moments[0].sectionPhase < 1 / 16.0)
        var (wrong, compared) = ([:] as [String: Int], 0)
        for (index, (moment, fresh)) in zip(moments, alone.moments).enumerated() {
            #expect(moment.section >= before.section + 1 && moment.beats > before.beats)
            #expect(moment.hasGrid == fresh.hasGrid && moment.confidence == fresh.confidence)
            #expect(moment.beatsPerBar == fresh.beatsPerBar)
            #expect(moment.sinceDrop == SongMoment.farAway && moment.toDrop == SongMoment.farAway)
            #expect(
                moment.ahead.drop == nil && moment.ahead.sections.count == fresh.ahead.sections.count)
            // Without a beat of its own it has none.
            if !moment.hasGrid { #expect(moment.strength == 0) }
            // What is eased takes a third of a second to get there.
            guard index >= 20 else { continue }
            var values = [
                "energy": (moment.energy, fresh.energy), "build": (moment.build, fresh.build),
                "vocal": (moment.vocal, fresh.vocal), "drum": (moment.drum, fresh.drum),
                "bassLine": (moment.bassLine, fresh.bassLine), "other": (moment.other, fresh.other),
            ]
            // The count is on the beats of the new song after a few of them.
            if index > 15 * 60 {
                values["strength"] = (moment.strength, fresh.strength)
                values["period"] = (moment.period, fresh.period)
                values["beatInBar"] = (Double(moment.beatInBar), Double(fresh.beatInBar))
                values["toBar"] = (moment.toBar, fresh.toBar)
                compared += 1
            }
            for (name, value) in values where abs(value.0 - value.1) > 0.03 { wrong[name, default: 0] += 1 }
        }
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(compared > 800 && moments.last?.hasGrid == true)
        // How far through a Section it is can be a bar off, because the Count ran on at another tempo until the grid came. But
        // there are as many.
        let (last, fresh) = (moments[moments.count - 1], alone.moments[moments.count - 1])
        #expect(last.section == before.section + 1 + fresh.section)
    }

    /// As long as nobody knows its beat, a Hit sets off a Pulse from the first frame of a new song on. So it does after
    /// a change from a Source that nobody listened to.
    @Test(arguments: [true, false])
    func aNewSongPulsesWithItsHits(listened: Bool) {
        var state = SongListener.State()
        let beats = Array(stride(from: 0, to: 10, by: 0.5))
        for _ in 0..<5 { state.clock.read(beats: beats, bars: [], end: 10) }
        var (follower, hit) = (SongFollower(), AudioSnapshot())
        hit.beat = 1
        func advance(to time: Double, _ snapshot: AudioSnapshot, listens: Bool = true) {
            follower.advance(
                to: time, hearing: snapshot, of: listens ? .init(state: state, levels: HeardLevels()) : nil,
                most: 1)
        }
        advance(to: 10, listened ? AudioSnapshot() : hit, listens: listened)
        for frame in 1...70 { advance(to: 10 + Double(frame) / 60, AudioSnapshot(), listens: listened) }
        #expect(follower.moment.strength > 0)

        if listened { state.song += 1 } else { follower.startOver() }
        state.clock = BeatClock()
        let before = follower.moment.pulses
        advance(to: 11.5, AudioSnapshot())
        #expect(follower.moment.strength == 0)
        advance(to: 11.52, hit)
        #expect(follower.moment.pulses == before + 1 && follower.moment.pulseStrength == 1)
    }

    /// Three Readings in a row miss, somewhere between two beats. The next Hit sets off a Pulse again, also before the beat
    /// that has begun is over, and the Count runs on without any.
    @Test func whoLosesTheBeatGoesByTheHitsAtOnce() {
        var state = SongListener.State()
        let beats = Array(stride(from: 0, to: 10, by: 0.5))
        for _ in 0..<5 { state.clock.read(beats: beats, bars: [], end: 10) }
        var (follower, time) = (SongFollower(), 10.0)
        func advance(isHit: Bool = false) -> SongMoment {
            var snapshot = AudioSnapshot()
            snapshot.beat = isHit ? 1 : 0
            time += 1.0 / 60
            follower.advance(
                to: time, hearing: snapshot, of: .init(state: state, levels: HeardLevels()), most: 1)
            return follower.moment
        }
        for _ in 0..<120 { _ = advance() }
        while !(0.35..<0.4).contains(follower.moment.sincePulse) { _ = advance() }
        let known = follower.moment
        #expect(known.isOnTheBeat && known.pulses > 2 && known.pulseStrength < 1)
        // As long as there is a beat, a Hit between two of them sets off nothing.
        var other = follower
        var hit = AudioSnapshot()
        hit.beat = 1
        other.advance(to: time, hearing: hit, of: .init(state: state, levels: HeardLevels()), most: 1)
        #expect(other.moment.pulses == known.pulses)

        for _ in 0..<3 { state.clock.read(beats: [], bars: [], end: time) }
        #expect(!state.clock.isRunning)
        let lost = advance(isHit: true)
        #expect(!lost.isOnTheBeat && lost.beats.rounded(.down) == known.beats.rounded(.down))
        #expect(lost.pulses == known.pulses + 1 && lost.pulseStrength == 1)
        for _ in 0..<120 { _ = advance() }
        #expect(follower.moment.beats > lost.beats + 3 && follower.moment.pulses == lost.pulses)
        #expect(advance(isHit: true).pulses == lost.pulses + 1)
    }

    /// The map of a song is there from its first moment, and its first kick is on its first beat. The Count can be anywhere
    /// by then, and gets to a beat of that song only later. Until then there is no beat for a visualizer either, and the Hit
    /// sets off the Pulse. After that no other does.
    @Test(arguments: [0, 0.2, 0.4, 0.6, 0.8])
    func aKnownSongPulsesWithItsFirstKick(count: Double) throws {
        let map = try TestSong(name: "house").map()
        let period = map.beats[9] - map.beats[8]
        var (state, follower) = (SongListener.State(), SongFollower())
        func advance(to time: Double, isHit: Bool = false) -> SongMoment {
            var snapshot = AudioSnapshot()
            snapshot.beat = isHit ? 1 : 0
            follower.advance(
                to: time, hearing: snapshot, of: .init(state: state, levels: HeardLevels()), most: 1)
            return follower.moment
        }
        // Two beats a second as long as there is no grid.
        _ = advance(to: 1_000)
        var last = advance(to: 1_002 + count / 2)
        #expect(abs(last.beatPhase - count) < 1e-6 && last.pulses == 0)

        let start = 1_002 + count / 2
        state.song += 1
        state.known = KnownSong(
            map, number: 1, at: SongPlace(position: map.beats[8], time: start), repeats: false)
        var (pulses, firstBeat) = ([Double](), nil as Double?)
        for frame in 1...180 {
            let time = Double(frame) / 60
            // A kick is heard a moment after its beat, and here is another one between every two beats.
            let kicks = [0.02, 1.5 * period, 2.5 * period, 3.5 * period]
            let now = advance(to: start + time, isHit: kicks.contains { time - 1 / 60 < $0 && $0 <= time })
            #expect(now.hasGrid)
            let isBeat = Int(now.beats) > Int(last.beats)
            if isBeat, firstBeat == nil { firstBeat = time }
            #expect(now.isOnTheBeat == (firstBeat != nil), "\(time)")
            if now.pulses > last.pulses {
                pulses.append(time)
                #expect(isBeat || firstBeat == nil, "a Hit at \(time)")
            }
            last = now
        }
        #expect(abs(try #require(pulses.first) - 0.02) < 1 / 60 + 0.001)
        // At three quarters of the tempo.
        #expect(try #require(firstBeat) < period / 0.75 + 1 / 60)
        #expect(pulses.count >= 5)
    }

    // MARK: - How strong a Pulse may be

    /// System Settings can ask for less, and a map that the last Reading didn't fit is only half as good. On a Drop too.
    @Test(arguments: [(1, false, 1), (0.25, false, 0.25), (1, true, 0.5), (0.25, true, 0.125)])
    func aMapKeepsToWhatIsAllowed(most: Double, isInDoubt: Bool, strongest: Double) throws {
        let map = try TestSong(name: "house").map()
        var state = SongListener.State()
        var song = KnownSong(map, number: 1, at: SongPlace(position: 20, time: 1_000), repeats: true)
        if isInDoubt {
            song.hold(stride(from: 1_000, to: 1_010, by: 60 / 128.0).map { $0 + 0.2 }, clockFits: true)
        }
        #expect(song.standing == .trusted && (song.confidence < 1) == isInDoubt)
        state.known = song
        var (follower, strengths) = (SongFollower(), [Double]())
        for frame in 0..<20 * 60 {
            follower.advance(
                to: 1_000 + Double(frame) / 60, hearing: AudioSnapshot(),
                of: .init(state: state, levels: HeardLevels()), most: most)
            strengths += [follower.moment.strength, follower.moment.pulseStrength]
        }
        // There is a Drop in it.
        #expect(follower.moment.sinceDrop < 8)
        #expect(strengths.max() == strongest)
    }

    // MARK: - Where nobody listens

    /// Only the Analyzer says how loud it is. There is nobody to say who plays, and no Drop is heard.
    @Test func withoutTheListenerEnergyIsLoudness() {
        var follower = SongFollower()
        var snapshot = AudioSnapshot()
        func play(_ loudness: Float, from start: Double, for seconds: Double) -> SongMoment {
            snapshot.loudness = loudness
            for frame in 1...Int(seconds * 60) {
                follower.advance(to: start + Double(frame) / 60, hearing: snapshot, of: nil, most: 1)
            }
            return follower.moment
        }
        #expect(play(AudioSnapshot.silence, from: 0, for: 5).energy == 0)
        let loud = play(-12, from: 5, for: 15)
        #expect(loud.energy > 0.999)
        // Loudness is that of the last eight beats, and only half of them were quieter.
        #expect(play(-21, from: 20, for: 2).energy > 0.8)
        #expect(abs(play(-21, from: 22, for: 6).energy - 0.5) < 0.01)
        let quiet = play(-40, from: 28, for: 8)
        #expect(quiet.energy < 0.01)
        for moment in [loud, quiet] {
            #expect(moment.build == 0 && moment.drop < 1e-9 && !moment.hasGrid && moment.strength == 0)
            #expect(moment.sinceDrop == SongMoment.farAway && moment.toDrop == SongMoment.farAway)
            #expect(moment.drum == 0 && moment.vocal == 0 && moment.bassLine == 0 && moment.other == 0)
        }
        // It takes a Hit to begin a Section, and it is known how long one takes.
        #expect(
            quiet.section == 0 && quiet.sectionPhase == 0.999 && abs(loud.sectionPhase - 20.0 / 30) < 0.01)
        snapshot.beat = 1
        follower.advance(to: 36.1, hearing: snapshot, of: nil, most: 1)
        #expect(follower.moment.section == 1 && follower.moment.sectionPhase == 0)
        // Another Source plays, and nothing is known about how loud that one gets.
        follower.startOver()
        #expect(play(-40, from: 36.1, for: 5).energy > 0.99)
    }
}
