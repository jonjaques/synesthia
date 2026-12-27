import AVFAudio
import Foundation
import QuartzCore
import Synchronization

/// Hears the last 16 seconds of whatever plays, has Music Understanding read them every so often, and keeps the
/// Beat Clock by what it says. If a song has a Song Map, it says where in it the music is, and puts the map aside as
/// long as the sound says something else.
///
/// The work is done off the main thread. A Source hands its sound to `hear` from whatever thread it is on, and a
/// Reading is made in the background. The frame loop asks for the `state` when it wants to know, because like
/// everything about sound, it is pulled (see `docs/adr/0001-pull-not-publish.md`). All that the main thread does in
/// here is end a song and bring a map.
///
/// A new song starts it over, and so do ten seconds without any sound, unless a file with a Song Map says that they are
/// part of it. Its sound, a Reading that is still under way and the clock's grid all belong to the one before. So every
/// song gets a number, and a Reading with the wrong one is thrown away.
///
/// What has just been handed over needn't have been heard yet. So for three seconds it also remembers what it knew
/// about the song before, for a frame that is still about that one (see `FrameMoment`).
nonisolated final class SongListener: Sendable {
    /// Less sound than this says nothing about a beat.
    static let least = 4.0
    /// After so many seconds without a sound comes another song.
    private static let longSilence = 10.0
    /// Without any sound for so long, the music has stopped, and what the map says comes next doesn't come.
    private static let pause = 0.5
    /// How often a song with a map gets a Reading, in seconds.
    private static let pace = 6.0

    /// What the frame loop gets.
    struct State: Sendable {
        var clock = BeatClock()
        /// The song that is playing, if it has a map that is trusted. The clock then goes along, and is there when it no
        /// longer is.
        var known: KnownSong?
        /// Another number, and another song has begun.
        var song = 0
        /// What was playing in the last two seconds of the last Reading.
        var playing = Reading.Playing()
        /// Whether a Reading is being made. There is only one at a time, whichever song it is for.
        var isAsking = false {
            didSet { if isAsking { asked += 1 } }
        }
        /// How many there have been, with that one.
        private(set) var asked = 0
        #if DEBUG
        /// The last ones, for the overlay.
        var answers: [Answer] = []
        /// Whoever knows best where the beats are, for the overlay too.
        var grid: any BeatGrid { known ?? clock }
        #endif
    }

    #if DEBUG
    /// A Reading and what the clock made of it.
    struct Answer: Sendable {
        /// Where its sound ended, in host time, and how long it took.
        var end: Double
        var took: Double
        var beats: Int
        var verdict: BeatClock.Verdict
        /// Seconds per beat, as the clock has it after this one.
        var period: Double?
        /// What it said about the map, if there was one, trusted or not.
        var map: KnownSong.Verdict?
    }
    #endif

    /// What was known until the music went somewhere else.
    private struct Past {
        /// In host time, like all of these.
        var until: Double
        var heardFrom: Double?
        var heardUntil: Double
        var state: State
    }

    private struct Work {
        var state = State()
        /// The oldest first.
        var past: [Past] = []
        /// The earliest end of the sound for the next Reading.
        var due = -Double.infinity
        /// When the last sound of this song ended, as `SongSound` has it. Nil until there has been some.
        var soundUntil: Double?
        /// When the first block of this song began, silent or not, and when the last one ended.
        var heardFrom: Double?
        var heardUntil = -Double.infinity
        /// The song that is playing, if it has a map, whether that is trusted or not.
        var song: KnownSong? {
            didSet {
                state.known = song.flatMap { $0.standing == .trusted ? $0 : nil }
                if let song { suspect = song.standing == .trusted ? nil : (song.map, song.standing) }
            }
        }
        /// The last map there was, if it wasn't trusted in the end.
        private var suspect: (map: SongMap, standing: KnownSong.Standing)?
        /// Whether the sound says where in that song the music is, as a file's does, and not somebody else.
        private(set) var goesByTheSound = false
        /// A map for this song that waits for a source to say where the music is.
        var waiting: (map: SongMap, repeats: Bool)?
        private var mapsSoFar = 0
        var isResting = false
        var isPrepared = false
        #if PLAYER_INTEGRATION
        /// Those of the last Reading.
        var beats: [Double] = []
        #endif

        /// Whatever happens next, this was right up to the host time `time`.
        private mutating func keep(_ state: State, until time: Double) {
            past.removeAll { $0.until < time - FrameMoment.memory }
            past.append(Past(until: time, heardFrom: heardFrom, heardUntil: heardUntil, state: state))
        }

        /// Another song begins at the host time `time`. As long as nobody has heard anything of a song, there is nothing
        /// to forget and no other one can begin.
        mutating func startOver(at time: Double) {
            if soundUntil != nil { keep(state, until: time) }
            (song, waiting, heardFrom) = (nil, nil, nil)
            guard soundUntil != nil else { return }
            state.clock.startOver()
            state.song += 1
            state.playing = .init()
            (due, soundUntil) = (-.infinity, nil)
            #if PLAYER_INTEGRATION
            beats = []
            #endif
        }

        /// Somebody has said where the music is.
        mutating func begin(_ map: SongMap, at place: SongPlace, repeats: Bool) {
            begin(map, at: place, repeats: repeats, standing: .trusted, bySound: false)
        }

        private mutating func begin(
            _ map: SongMap, at place: SongPlace, repeats: Bool, standing: KnownSong.Standing, bySound: Bool
        ) {
            mapsSoFar += 1
            (goesByTheSound, waiting) = (bySound, nil)
            song = KnownSong(map, number: mapsSoFar, at: place, repeats: repeats, standing: standing)
        }

        /// The source says where in the song the block from the host time `time` was, or that it doesn't know. If somebody
        /// else has said where it is, neither makes a difference.
        mutating func locate(_ position: Double?, at time: Double) {
            let place = position.map { SongPlace(position: $0, time: time) }
            if let place, let (map, repeats) = waiting {
                // Nothing about it has got any better since somebody has paused the file or gone somewhere else in it.
                let standing = suspect.flatMap { $0.map.isOfTheSameSong(as: map) ? $0.standing : nil }
                begin(map, at: place, repeats: repeats, standing: standing ?? .trusted, bySound: true)
            } else if goesByTheSound, let known = song {
                if let place {
                    move(to: place)
                } else {
                    // Somebody has paused the file.
                    keep(state, until: time)
                    (song, waiting) = (nil, (known.map, known.repeats))
                }
            }
        }

        /// Somebody says where in the song the music is again.
        mutating func move(to place: SongPlace) {
            let (before, leaps) = (state, song?.leaps)
            song?.move(to: place)
            if song?.leaps != leaps { keep(before, until: place.time) }
        }

        /// Nobody knows where in the song the music is any more. What has been handed over by now was still right.
        mutating func putMapAside() {
            if song != nil { keep(state, until: heardUntil) }
            (song, waiting) = (nil, nil)
            askSoon()
        }

        /// The clock has had few Readings as long as there was a map, and wants the next one soon.
        mutating func askSoon() { due = min(due, state.clock.nextReading(after: heardUntil)) }
    }

    /// How loud it all was. Not in the state, because it is much more.
    let levels: HeardLevels
    private let reader: any SoundReader
    /// Whoever needs both takes the sound first.
    private let sound: Mutex<SongSound>
    /// The frame loop waits for this one, so nothing slow may happen with it in hand.
    private let work = Mutex(Work())

    init(reader: any SoundReader = MusicUnderstandingReader()) {
        self.reader = reader
        levels = HeardLevels()
        sound = Mutex(SongSound(levels: levels))
    }

    /// What is known about the song, as of the last sound.
    var state: State { work.withLock { $0.state } }

    /// What is known about the song that played at the host time `time`, for the frame loop. It is what notices that
    /// nobody sends any sound any more, because a Source that has stopped doesn't send silence either.
    ///
    /// A map goes only as far as its song. Over AirPlay the first two seconds of frames are about a time when nothing
    /// had been played yet, and there would be beats in a silence otherwise.
    func state(at time: Double) -> State {
        func look() -> (state: State, soundUntil: Double?) {
            work.withLock { work in
                let past = work.past.first { time < $0.until }
                var state = past?.state ?? work.state
                let from = past.map(\.heardFrom) ?? work.heardFrom
                let until = past?.heardUntil ?? work.heardUntil
                if time < from ?? .infinity || time - until > Self.pause { state.known = nil }
                return (state, past == nil ? work.soundUntil : nil)
            }
        }
        let (state, soundUntil) = look()
        // Silence that a map knows is part of the song. If it isn't, the next block of it ends the song in `hear`.
        guard state.known == nil, let soundUntil, time - soundUntil >= Self.longSilence else { return state }
        // Once in every silence. It can wait for a block to be resampled, but by then hardly any come.
        sound.withLock { endSong(in: &$0, ifSilentAt: time) }
        return look().state
    }

    /// How much sound it holds, in seconds. Never more than 16.
    var held: Double { sound.withLock { $0.length } }
    var isResting: Bool { work.withLock { $0.isResting } }

    // MARK: - What it hears

    /// One channel of samples, the first of them from the host time `time`, and if the source knows it, from the place
    /// `position` in the song. It takes a lock and resamples, so not on Core Audio's own thread.
    func hear(
        _ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double,
        position: Double? = nil
    ) {
        let question: (window: SoundWindow, song: Int)? = sound.withLock { sound in
            endSong(in: &sound, ifSilentAt: time)
            sound.append(samples, count: count, sampleRate: sampleRate, at: time)
            let (soundUntil, from, until) = (sound.soundUntil, sound.heardFrom, sound.heardUntil)
            levels.read { levels in
                work.withLock { work in
                    (work.soundUntil, work.heardFrom, work.heardUntil) = (soundUntil, from, until)
                    work.locate(position, at: time)
                    let wasKnown = work.state.known != nil
                    work.song?.check(levels)
                    if wasKnown, work.state.known == nil { work.askSoon() }
                }
            }
            // Silence doesn't become any clearer from being read again.
            guard sound.length >= Self.least, sound.silence < 1, let song = claim(sound.end) else {
                return nil
            }
            return (sound.window(), song)
        }
        if let question { ask(question.window, for: question.song) }
    }

    /// Another song begins with the sound from host time `time` on. Nothing of the last one stays, but for what a frame
    /// wants to know that is about the time before.
    ///
    /// With `isElsewhere` the sound comes from another Source, and nobody asks about that time any more.
    func startOver(at time: Double, isElsewhere: Bool = false) {
        sound.withLock { sound in
            sound.startOver(at: time)
            work.withLock { work in
                work.startOver(at: time)
                if isElsewhere { work.past = [] }
            }
            if isElsewhere { levels.forget() }
        }
    }

    /// Whether somebody has been playing silence or nothing at all makes no difference. The next song begins where the
    /// silence got too long, so nothing of it is lost if it is already on its way.
    ///
    /// A file that goes on playing says so, and with a map that is trusted the silence is known to be part of the song.
    /// With one that isn't, the clock starts over and the map goes on waiting for its chance.
    private func endSong(in sound: inout SongSound, ifSilentAt time: Double) {
        guard let last = sound.soundUntil, time - last >= Self.longSilence else { return }
        let isPlaying = time - sound.heardUntil <= Self.pause
        let isOver = work.withLock { work in
            let song = isPlaying && work.goesByTheSound ? work.song : nil
            guard song?.standing != .trusted else { return false }
            work.startOver(at: last + Self.longSilence)
            work.waiting = song.map { ($0.map, $0.repeats) }
            return true
        }
        if isOver { sound.startOver(at: last + Self.longSilence) }
    }

    /// Nobody can see the canvas, so nobody needs to know the beat. Sources that go on playing are still heard,
    /// and the next Reading comes as soon as somebody is back.
    func rest(_ rests: Bool) {
        work.withLock { $0.isResting = rests }
    }

    #if PLAYER_INTEGRATION
    // MARK: - For whoever wants to know which song it is

    /// What there is of a song at one moment.
    struct Heard: Sendable {
        /// Its number.
        var song = 0
        /// How many grids the clock has had so far, in all songs. One more, and the beat is another one.
        var grids = 0
        /// How much of it is in here, in seconds.
        var length = 0.0
        /// How long ago the last sound was.
        var silence = Double.infinity
    }

    /// Not for the frame loop, because it can wait for a block to be resampled.
    func heard(at time: Double) -> Heard {
        // Which also ends a song that has been silent for too long.
        _ = state(at: time)
        return sound.withLock { sound in
            let (length, soundUntil) = (sound.length, sound.soundUntil)
            return work.withLock { work in
                Heard(
                    song: work.state.song, grids: work.state.clock.grids, length: length,
                    silence: soundUntil.map { time - $0 } ?? .infinity)
            }
        }
    }

    /// The song that is playing, if it has a map, whether that is trusted or not.
    var song: KnownSong? { work.withLock { $0.song } }

    /// Holds what the last Reading has heard since the host time `since` against a map, as if this was its song and the
    /// music was at this place in it. Nil if that is too little to tell.
    func hold(_ map: SongMap, at place: SongPlace, since: Double) -> KnownSong.Verdict? {
        let start = SongPlace(position: place.position - (place.time - since), time: since)
        var song = KnownSong(map, number: 0, at: start, repeats: false)
        return song.hold(work.withLock { $0.beats }, clockFits: true)
    }

    /// The last `seconds` of sound, or what there is of them, and the number of the song that they are from.
    func latest(_ seconds: Double) -> (sound: SoundWindow, song: Int) {
        sound.withLock { sound in (sound.window(seconds), work.withLock { $0.state.song }) }
    }
    #endif

    // MARK: - With a map

    /// The song that is playing has this map.
    ///
    /// Whoever knows where in it the music is says so: at this position, as of this host time, to within a few
    /// milliseconds. From there on it runs by itself. They can say so again whenever they know better. The map stays the
    /// same then, with everything that is held against it, unless the music turns out to be somewhere else (see
    /// `KnownSong.move`).
    ///
    /// Without a place it waits for sound that says its position. If that kind wasn't trusted in the end, it isn't when
    /// it comes back.
    ///
    /// `repeats` is for a song that goes round and round.
    func know(_ map: SongMap, at place: SongPlace? = nil, repeats: Bool = false) {
        work.withLock { work in
            guard let place else {
                work.waiting = (map, repeats)
                return
            }
            if let song = work.song, song.repeats == repeats, song.map.isOfTheSameSong(as: map) {
                work.move(to: place)
            } else {
                work.begin(map, at: place, repeats: repeats)
            }
        }
    }

    /// The music is somewhere else, or nobody is sure any more that it is this song. The Beat Clock takes over until
    /// somebody says anew what is playing.
    func putMapAside() {
        work.withLock { $0.putMapAside() }
    }

    // MARK: - Asking

    /// The number of the song, if a Reading is due and nobody is making one.
    private func claim(_ end: Double) -> Int? {
        work.withLock { work in
            guard end >= work.due, !work.state.isAsking, !work.isResting else { return nil }
            work.state.isAsking = true
            return work.state.song
        }
    }

    private func ask(_ window: SoundWindow, for song: Int) {
        Task(priority: .utility) {
            #if DEBUG
            let asked = CACurrentMediaTime()
            #endif
            // One that fails has found no beat either.
            let reading = (try? await reader.read(window)) ?? Reading()
            work.withLock { work in
                work.state.isAsking = false
                guard work.state.song == song else { return }
                let verdict = work.state.clock.read(beats: reading.beats, bars: reading.bars, end: window.end)
                work.state.playing = reading.playing
                #if PLAYER_INTEGRATION
                work.beats = reading.beats
                #endif
                let map = work.song?.hold(reading.beats, clockFits: verdict != .misses)
                // Nothing can be held against a Reading without a beat. If it is the first one, the next comes soon.
                let isInDoubt = work.state.known.map { map == nil && $0.fitting == 0 } ?? true
                work.due =
                    isInDoubt ? work.state.clock.nextReading(after: window.end) : window.end + Self.pace
                #if DEBUG
                let answer = Answer(
                    end: window.end, took: CACurrentMediaTime() - asked, beats: reading.beats.count,
                    verdict: verdict, period: work.state.clock.period, map: map)
                work.state.answers = work.state.answers.suffix(5) + [answer]
                #endif
            }
        }
    }

    /// Has macOS prepare the models of Music Understanding, which takes about 20 seconds the first time an app
    /// uses it, and again after an update. There is no call for that. So this has a few seconds of a file read
    /// and forgets what comes of it. Once is enough.
    func prepare(with file: URL) {
        let isNeeded = work.withLock { work in
            guard !work.isPrepared, !work.state.isAsking else { return false }
            (work.isPrepared, work.state.isAsking) = (true, true)
            return true
        }
        guard isNeeded else { return }
        Task(priority: .utility) {
            if let window = try? Self.beginning(of: file) { _ = try? await reader.read(window) }
            work.withLock { $0.state.isAsking = false }
        }
    }

    private static func beginning(of url: URL) throws -> SoundWindow {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let buffer = AVAudioPCMBuffer(
            pcmFormat: format, frameCapacity: AVAudioFrameCount(6 * format.sampleRate))!
        try file.read(into: buffer)
        var sound = SongSound()
        sound.append(
            buffer.floatChannelData![0], count: Int(buffer.frameLength), sampleRate: format.sampleRate, at: 0)
        return sound.window()
    }
}
