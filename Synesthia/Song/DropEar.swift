import Foundation

/// How loud the bass of one beat was, in dB.
nonisolated struct BeatBass: Sendable {
    /// Less sound than that says nothing about the bass, in seconds.
    static let least = 0.06
    /// As often as a picture is drawn.
    private static let step = 1 / 60.0

    /// On average over its first 0.06 seconds, over one step more, and so on for half the beat.
    private let beginnings: [Double]
    /// Over all of it.
    private let whole: Double

    init(of levels: Levels, from start: Double, to end: Double) {
        let steps = max(Int(((end - start) / 2 - Self.least) / Self.step), 0)
        beginnings = (0...steps).map { step in
            levels.bass(from: start, to: start + Self.least + Double(step) * Self.step)
        }
        whole = levels.bass(from: start, to: end)
    }

    /// One that was equally loud all the time.
    init(_ level: Double) { (beginnings, whole) = ([level], level) }

    /// Which of the beginnings a beat is in after so many seconds.
    static func beginning(after seconds: Double) -> Int { Int(((seconds - least) / step).rounded()) }

    var count: Int { beginnings.count }
    subscript(beginning: Int) -> Double { beginnings[min(beginning, count - 1)] }

    /// What the same beginning of another beat is held against. All of it counts too, because a beat can have its bass
    /// at the end.
    func most(upTo beginning: Int) -> Double { max(self[beginning], whole) }

    /// By how much it is louder than all of these, in the beginning in which it is by most.
    func rise(over others: some Collection<BeatBass>) -> Double {
        beginnings.indices.map { beginning in
            self[beginning] - (others.map { $0.most(upTo: beginning) }.max() ?? Levels.nothing)
        }.max() ?? 0
    }
}

/// Hears the bass go and come back. Takes its level, 30 to 150 Hz, in dB, once per beat.
///
/// A Drop is the beat on which the bass comes back, nearly as loud as the song gets. On a bar line it has to be 6 dB
/// louder than on any beat of the four bars before. On other beats it takes 12 dB, because the clock may be wrong
/// about the bar. Another one can't come for eight bars. A Build is the time the bass stays away.
///
/// Beats are compared over the same time. What has just begun is held against the beginnings of the others, because a
/// kick is loudest there, by 6 dB and more in a slow song. Next to the average of the beat before, every one of them
/// would be a jump.
///
/// `DropEar` in `scripts/songs/first_play.py` is the reference, and so are `BeatBass` and `Energy` for the other two.
/// Change them there first. A test compares every frame of three songs.
nonisolated struct DropEar: Sendable {
    /// How far below the loudest bass is as good as none, in dB.
    private static let quiet = 8.0

    private var beats: [BeatBass] = []
    /// The loudest of every beginning, and the loudest beat.
    private var loudest: [Double] = []
    private var loudestBeat = Levels.nothing
    /// In dB per beat. A song that has become quieter can still have a Drop. Whoever knows the loudest beat of all
    /// doesn't forget it.
    private var decay = 0.025
    private var sinceDrop = 0
    private var withBass = 0
    /// So many beats in a row have had none.
    private(set) var withoutBass = 0

    init() {}

    /// For a whole song, whose loudest beats are known from the beginning.
    init(whole song: [BeatBass]) {
        decay = 0
        for beat in song { note(beat) }
    }

    /// `level` is the average since the beat, `beginning` how long ago that was, and `bar` the number of beats in one.
    mutating func hearsDrop(_ level: Double, beginning: Int, bar: Int, onBarLine: Bool) -> Bool {
        guard beats.count >= 4 * bar, sinceDrop >= 8 * bar,
            let before = beats.suffix(4 * bar).map({ $0.most(upTo: beginning) }).max(),
            level >= before + (onBarLine ? 6 : 12),
            level >= loudest[min(beginning, loudest.count - 1)] - Self.quiet
        else { return false }
        // The bass is back, and that is the end of the Build. The beat itself has only just begun.
        (sinceDrop, withoutBass) = (0, 0)
        return true
    }

    /// The same for a beat that is over, as if it had been played frame by frame.
    mutating func hearsDrop(in beat: BeatBass, bar: Int, onBarLine: Bool) -> Bool {
        (0..<beat.count).contains {
            hearsDrop(beat[$0], beginning: $0, bar: bar, onBarLine: onBarLine)
        }
    }

    mutating func endBeat(_ beat: BeatBass) {
        // Four bars of seven beats at most.
        beats = beats.suffix(31) + [beat]
        sinceDrop += 1
        // The bass is there if the beat is about as loud as the loudest, whatever part of it that is.
        if note(beat) > loudestBeat - Self.quiet {
            withBass += 1
            withoutBass = 0
        } else {
            withoutBass += 1
        }
    }

    /// Notes how loud this song gets, and says how loud the beat was.
    @discardableResult
    private mutating func note(_ beat: BeatBass) -> Double {
        // One that is longer than all the others begins with what they had.
        while loudest.count < beat.count { loudest.append(loudest.last ?? Levels.nothing) }
        for beginning in loudest.indices {
            loudest[beginning] = max(loudest[beginning] - decay, beat.most(upTo: beginning))
        }
        let level = beat.most(upTo: beat.count)
        loudestBeat = max(loudestBeat - decay, level)
        return level
    }

    /// 0.38 after 12 seconds and never above 0.6. In seconds, because the clock may count at half tempo. After 32
    /// bars it isn't a Build but the way the song goes on.
    func build(bar: Int, period: Double) -> Double {
        // Bass that was never there can't stay away, so a song without any never builds.
        guard withBass >= 4 * bar, withoutBass >= bar, withoutBass <= 32 * bar else { return 0 }
        return 0.6 * (1 - exp(-Double(withoutBass) * period / 12))
    }
}

/// How much is going on: half loudness of the last two bars, 18 dB down from the loudest so far, and half drums from
/// the last Reading. Both come late, so a Drop counts as full for four bars. Where nobody listens there are no drums
/// to go by, and it is loudness alone.
nonisolated struct Energy: Sendable {
    /// Silence isn't the loudest that a song has been, or nothing at all would be as much as there can be.
    static let silence = -60.0

    private var loudest = Energy.silence

    /// `level` is the loudness in dB. `passed` seconds after the last time, the loudest has gone down a little.
    mutating func now(_ level: Double, drums: Double?, barsSinceDrop: Double, passed: Double) -> Double {
        loudest = max(loudest - passed * 0.1 / 60, level, Self.silence)
        return Self.of(level, loudest: loudest, drums: drums, barsSinceDrop: barsSinceDrop)
    }

    static func of(_ level: Double, loudest: Double, drums: Double?, barsSinceDrop: Double) -> Double {
        let loud = min(max(1 + (level - loudest) / 18, 0), 1)
        return max(drums.map { (loud + $0) / 2 } ?? loud, 1 - barsSinceDrop / 4)
    }
}
