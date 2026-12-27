import AVFAudio
import Foundation
import QuartzCore
import Synchronization

/// Hears the last 16 seconds of whatever plays, has Music Understanding read them every so often, and keeps the
/// Beat Clock by what it says.
///
/// The work is done off the main thread. A Source hands its sound to `hear` from whatever thread it is on, and a
/// Reading is made in the background. The frame loop asks for the `state` when it wants to know, because like
/// everything about sound, it is pulled (see `docs/adr/0001-pull-not-publish.md`). All that the main thread does in
/// here is end a song.
///
/// A new song starts it over, and so do ten seconds without any sound. Its sound, a Reading that is still under way
/// and the clock's grid all belong to the one before. So every song gets a number, and a Reading with the wrong one is
/// thrown away.
nonisolated final class SongListener: Sendable {
    /// Less sound than this says nothing about a beat.
    private static let least = 4.0
    /// After so many seconds without a sound comes another song.
    private static let longSilence = 10.0

    /// What the frame loop gets.
    struct State: Sendable {
        var clock = BeatClock()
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
    }
    #endif

    private struct Work {
        var state = State()
        /// The earliest end of the sound for the next Reading.
        var due = -Double.infinity
        /// When the last sound of this song ended, as `SongSound` has it. Nil until there has been some.
        var soundUntil: Double?
        var isResting = false
        var isPrepared = false

        /// As long as nobody has heard anything of a song, there is nothing to forget and no other one can begin.
        mutating func startOver() {
            guard soundUntil != nil else { return }
            state.clock.startOver()
            state.song += 1
            state.playing = .init()
            (due, soundUntil) = (-.infinity, nil)
        }
    }

    private let reader: any SoundReader
    /// Whoever needs both takes the sound first.
    private let sound = Mutex(SongSound())
    /// The frame loop waits for this one, so nothing slow may happen with it in hand.
    private let work = Mutex(Work())

    init(reader: any SoundReader = MusicUnderstandingReader()) {
        self.reader = reader
    }

    /// What is known about the beat, as of the last sound.
    var state: State { work.withLock { $0.state } }

    /// What is known about the beat at the host time `time`, for the frame loop. It is what notices that nobody sends
    /// any sound any more, because a Source that has stopped doesn't send silence either.
    func state(at time: Double) -> State {
        let (state, soundUntil) = work.withLock { ($0.state, $0.soundUntil) }
        guard let soundUntil, time - soundUntil >= Self.longSilence else { return state }
        // Once in every silence. It can wait for a block to be resampled, but by then hardly any come.
        sound.withLock { endSong(in: &$0, ifSilentAt: time) }
        return self.state
    }

    /// How much sound it holds, in seconds. Never more than 16.
    var held: Double { sound.withLock { $0.length } }
    var isResting: Bool { work.withLock { $0.isResting } }

    // MARK: - What it hears

    /// One channel of samples, the first of them from the host time `time`. It takes a lock and resamples, so not
    /// on Core Audio's own thread.
    func hear(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, at time: Double) {
        let question: (window: SoundWindow, song: Int)? = sound.withLock { sound in
            endSong(in: &sound, ifSilentAt: time)
            sound.append(samples, count: count, sampleRate: sampleRate, at: time)
            let soundUntil = sound.soundUntil
            work.withLock { $0.soundUntil = soundUntil }
            // Silence doesn't become any clearer from being read again.
            guard sound.length >= Self.least, sound.silence < 1, let song = claim(sound.end) else {
                return nil
            }
            return (sound.window(), song)
        }
        if let question { ask(question.window, for: question.song) }
    }

    /// Another song begins with the sound from host time `time` on. Nothing of the last one stays.
    func startOver(at time: Double) {
        sound.withLock { sound in
            sound.startOver(at: time)
            work.withLock { $0.startOver() }
        }
    }

    /// Whether somebody has been playing silence or nothing at all makes no difference. The next song begins where the
    /// silence got too long, so nothing of it is lost if it is already on its way.
    private func endSong(in sound: inout SongSound, ifSilentAt time: Double) {
        guard let last = sound.soundUntil, time - last >= Self.longSilence else { return }
        sound.startOver(at: last + Self.longSilence)
        work.withLock { $0.startOver() }
    }

    /// Nobody can see the canvas, so nobody needs to know the beat. Sources that go on playing are still heard,
    /// and the next Reading comes as soon as somebody is back.
    func rest(_ rests: Bool) {
        work.withLock { $0.isResting = rests }
    }

    #if PLAYER_INTEGRATION
    // MARK: - For whoever wants to know the name of the song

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

    /// The last `seconds` of sound, or what there is of them, and the number of the song that they are from.
    func latest(_ seconds: Double) -> (sound: SoundWindow, song: Int) {
        sound.withLock { sound in (sound.window(seconds), work.withLock { $0.state.song }) }
    }
    #endif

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
                work.due = work.state.clock.nextReading(after: window.end)
                work.state.playing = reading.playing
                #if DEBUG
                let answer = Answer(
                    end: window.end, took: CACurrentMediaTime() - asked, beats: reading.beats.count,
                    verdict: verdict, period: work.state.clock.period)
                work.state.answers = work.state.answers.suffix(5) + [answer]
                #else
                _ = verdict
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
