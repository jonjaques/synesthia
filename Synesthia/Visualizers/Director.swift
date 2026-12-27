import Foundation

/// Decides when the canvas goes on to another visualizer, to which one, and how.
///
/// The best moment is a Drop that a Song Map has announced. The next visualizer is there with a Cut then, on the very
/// frame. Otherwise it goes where a new Section begins, with a Crossfade that is over on the bar line. A Drop that
/// comes as a surprise belongs to the visualizer that is on, and the Cut follows four bars later or when its time is
/// over. Where nobody knows the beat, a Crossfade begins with a Hit. Every visualizer has at least 20 seconds to itself.
///
/// It says ahead of time who is next, because that one has to be built and then draws along unseen (see `Lineup`). What
/// it can't know is whether that works out in time. So it is told in every frame who is ready, and when the moment
/// comes and nobody is, it takes the next bar line on which somebody is.
///
/// A plain value that is told about each frame and reads no clock, so the tests can run an hour of music past it.
struct Director {
    enum Step: Equatable {
        case stay
        /// This one comes on in about so many seconds. Once said it is said in every frame until then, but the seconds
        /// can go up.
        case prepare(String, in: Double)
        /// This one fades in and has the canvas to itself in so many seconds, on a bar line. That is said again in every
        /// frame until then, because the beat can bend and the bar line can move. Nil if nobody knows where a bar line
        /// is, and then a Crossfade takes its own time.
        case fade(to: String, in: Double?)
        /// This one has the canvas from this very frame on.
        case cut(to: String)

        /// Whoever comes on in this frame, or is on the way in.
        var arriving: String? {
            switch self {
            case .fade(let id, _), .cut(let id): id
            case .stay, .prepare: nil
            }
        }
    }

    /// Who is on the canvas, as the last frame has left it.
    struct Canvas {
        /// The one that is selected, whoever did that.
        var current: String
        /// Whether it is there already and has the canvas to itself.
        var isSettled: Bool
        /// Whether somebody has the gallery, its options or a menu open. Nothing switches under their hand.
        var isBusy: Bool
        /// Seconds since there was last anything to hear.
        var silence = 0.0
        /// The one that could come on in this frame.
        var ready: String?
        /// One that has turned out not to work.
        var failed: String?

        var isSilent: Bool { silence > Director.silence }
    }

    // MARK: - The rules

    /// How long a visualizer is on at least, in seconds, from when it has the canvas to itself until there is anything
    /// to see of another. It is also how far away a Drop has to be for a switch before it.
    static let least = 20.0
    /// Energy below this means that little goes on. A verse has 0.6 to 0.8, and a break without drums 0.1 to 0.35.
    static let little = 0.4
    /// How long it stays without a beat to go by, and when little goes on.
    static let leastByHits = (usually: 30.0, quietly: 60.0)
    /// For so long after it was last known, the beat can be back at any moment. A new song takes up to 16 seconds.
    static let patience = 20.0
    /// The Count goes on for a while after somebody has paused the music, and after so many seconds of silence nothing
    /// changes any more. A stop of a bar or two is part of a song.
    static let silence = 3.0
    /// A Drop that came too soon or as a surprise is followed by the Cut after so many bars. If the visualizer hasn't
    /// had its 20 seconds by then, it takes as many more fours as that needs, because bars come in fours.
    static let barsAfterDrop = 4
    /// Some songs go on in one Section for minutes. After so many bars it no longer waits for the next one, unless that
    /// begins within half as many.
    static let longSection = 32
    /// How many seconds ahead it names the next one: what it takes to draw along, and some more to build it.
    static let headStart = Lineup.secondsUnseen + Lineup.margin + 2.5
    /// How many it takes at least. A build is over in half a second.
    static let shortNotice = Lineup.secondsUnseen + 1

    // MARK: - What it keeps

    /// The one on the canvas, and those before it, the newest last.
    private var current: String?
    private var recent: [String] = []
    /// How long that one has had the canvas to itself, in seconds and in bar lines, and how many Sections have begun.
    private var on = 0.0
    private var bars = 0
    private var begun = 0
    /// Whom it has asked for, and who couldn't be built since the last switch.
    private var next: String?
    private var unable: Set<String> = []
    /// The moment has come and gone, because something stood in the way. The next bar line will do.
    private var isDue = false
    /// The Drop that the visualizer on the canvas has played: its beat, and the bar lines since.
    private var played: (beat: Double, bars: Int)?
    /// The Crossfade under way, and the beat of the Count on which it is to end.
    private var fade: (id: String, line: Double)?
    /// Energy over the last few seconds.
    private var mood = 0.5
    /// Seconds since the beat was last known.
    private var withoutBeat = 0.0
    private var last = SongMoment()
    private let dice: () -> Double

    /// `dice` gives numbers from 0 up to but not including 1.
    init(dice: @escaping () -> Double = { .random(in: 0..<1) }) { self.dice = dice }

    /// One frame, `dt` seconds after the last. `moment` is where the music is in it. It is told while it is off, too,
    /// and then knows how long the visualizer has been on when somebody turns it on.
    mutating func advance(
        by dt: Double, moment: SongMoment, canvas: Canvas, isOn: Bool, cast: () -> Cast
    ) -> Step {
        defer { last = moment }
        if canvas.current != current { begin(canvas.current) }
        let isBarLine = moment.beatInBar == 0 && moment.beats.rounded(.down) > last.beats.rounded(.down)
        // Heard a moment late, or told of by a map. After a jump to somewhere else it can be long ago.
        let isDrop = moment.hasGrid && moment.sinceDrop < min(last.sinceDrop, 2)
        hear(moment, for: dt, isBarLine: isBarLine, isSilent: canvas.isSilent)
        if canvas.isSettled { on += dt }

        guard isOn else {
            (next, fade, isDue, played) = (nil, nil, false, nil)
            return .stay
        }
        if let failed = canvas.failed { unable.insert(failed) }
        // Somebody can have hidden it since.
        if let next, unable.contains(next) || !cast().allows(next) { self.next = nil }
        // After a jump in the song the Drop that has gone by isn't the one that was to come.
        let wasDueNow = last.ahead.drop.map { $0.seconds < 1 } ?? false
        if isDrop, wasDueNow, hasHadItsTime() {
            // It is due until it has happened. The frame can still get lost.
            (isDue, played) = (true, nil)
            if let next, canTake(next, on: canvas) { return .cut(to: next) }
        } else if isDrop {
            // The visualizer that is on plays it. Much goes on from here, and whoever comes next has to suit that.
            (isDue, played, mood) = (false, (moment.beats - moment.sinceDrop, 0), 1)
        }
        if let step = steer(moment, on: canvas) { return step }
        guard canvas.isSettled else { return .stay }

        let plan =
            if canvas.isSilent {
                Plan()
            } else if moment.hasGrid {
                plan(moment, isBarLine: isBarLine)
            } else {
                planByHits(moment)
            }
        // Whoever was to come after a surprise was picked for the way there, when little went on. In a fast song there
        // is no time to get anybody else.
        let isSurprise = isDrop && last.ahead.drop == nil
        if canvas.isBusy || isSurprise && plan.seconds >= Self.shortNotice { next = nil }
        guard !canvas.isBusy else {
            if plan.isNow { isDue = true }
            return .stay
        }
        if next == nil, plan.seconds <= Self.headStart {
            var cast = cast()
            cast.hidden.formUnion(unable)
            next = cast.next(
                after: canvas.current, recent: recent, energy: plan.energy ?? mood, dice: dice())
        }
        guard let next else { return .stay }
        guard plan.isNow else { return .prepare(next, in: plan.seconds) }
        isDue = true
        guard canTake(next, on: canvas) else { return .prepare(next, in: plan.seconds) }
        if plan.isCut { return .cut(to: next) }
        fade = plan.line.map { (next, $0) }
        return .fade(to: next, in: plan.line.map { ($0 - moment.beats) * moment.period })
    }

    // MARK: - What it hears

    private mutating func begin(_ id: String) {
        if let current { recent = (recent + [current]).suffix(Cast.memory) }
        current = id
        (on, bars, begun, next, unable, isDue, played) = (0, 0, 0, nil, [], false, nil)
    }

    private mutating func hear(_ moment: SongMoment, for dt: Double, isBarLine: Bool, isSilent: Bool) {
        mood += (moment.energy - mood) * (1 - exp(-dt / 4))
        withoutBeat = moment.hasGrid ? 0 : withoutBeat + dt
        if !moment.hasGrid { isDue = false }
        // Without a beat there is nothing left of the Drop, and another song hasn't had one.
        if !moment.hasGrid || moment.sinceDrop == SongMoment.farAway { played = nil }
        // While the music is paused, nothing that the Count passes is in the song.
        guard !isSilent else { return }
        // The one on which it came doesn't count, and for a map that can be some frames later than for the Count.
        let counts = on > 1
        if counts, moment.section > last.section { begun += 1 }
        if isBarLine {
            if counts { bars += 1 }
            // The Count can get to the bar line of the Drop a moment after the Drop.
            if let played, moment.beats > played.beat + 0.5 { self.played?.bars += 1 }
        }
    }

    /// Two Drops can be exactly so far apart, and then a frame can be missing to it.
    private func hasHadItsTime(in seconds: Double = 0) -> Bool { on + seconds > Self.least - 0.02 }

    private func canTake(_ id: String, on canvas: Canvas) -> Bool {
        canvas.isSettled && !canvas.isBusy && canvas.ready == id
    }

    /// Keeps the Crossfade that it has begun on its bar line.
    private mutating func steer(_ moment: SongMoment, on canvas: Canvas) -> Step? {
        guard let fade, fade.id == canvas.current, !canvas.isSettled else {
            fade = nil
            return nil
        }
        let beat = moment.beats.rounded(.down)
        if beat > fade.line || beat == fade.line && moment.beatInBar == 0 {
            return .fade(to: fade.id, in: 0)
        }
        // The one that is nearest to where it was. Nearly always it hasn't moved. In a fast waltz it can be the one
        // after the next, and never any later.
        let (line, bar) = ((moment.beats + moment.toBar).rounded(), Double(moment.beatsPerBar))
        let moved = line + min(max(((fade.line - line) / bar).rounded(), 0), 1) * bar
        self.fade?.line = moved
        return .fade(to: fade.id, in: (moved - moment.beats) * moment.period)
    }

    // MARK: - What it plans

    /// The next switch, as things look now.
    private struct Plan {
        /// Until there is something to see of the next one.
        var seconds = Double.infinity
        var isCut = false
        /// How much goes on after it, if anybody knows.
        var energy: Double?
        /// The beat of the bar line on which a Crossfade ends.
        var line: Double?
        var isNow = false
    }

    private func plan(_ moment: SongMoment, isBarLine: Bool) -> Plan {
        let (toBar, bar) = (moment.toBar * moment.period, Double(moment.beatsPerBar) * moment.period)
        let (sections, drop) = (moment.ahead.sections, moment.ahead.drop)

        /// Whether a switch that is over in so many seconds leaves the next one its time before the next Drop. A little
        /// more than that, because the tempo can change on the way there.
        func isClear(_ seconds: Double) -> Bool {
            drop.map { $0.seconds - seconds > Self.least + 0.5 } ?? true
        }
        /// A Crossfade that ends so many bar lines after the next one.
        func fade(on line: Double, energy: Double? = nil) -> Plan? {
            let seconds = toBar + line * bar
            let start = max(seconds - Crossfade.duration, 0)
            guard seconds >= Crossfade.shortest, hasHadItsTime(in: start), isClear(seconds) else {
                return nil
            }
            return Plan(
                seconds: start, energy: energy,
                line: (moment.beats + moment.toBar).rounded() + line * Double(moment.beatsPerBar),
                isNow: start == 0)
        }

        if let played {
            // In fours, or on the next bar line of all if its moment has gone by.
            let steps = stride(
                from: Self.barsAfterDrop, through: Self.longSection, by: isDue ? 1 : Self.barsAfterDrop)
            for bars in steps where bars > played.bars || bars == played.bars && isBarLine {
                let seconds = bars == played.bars ? 0 : toBar + Double(bars - played.bars - 1) * bar
                guard hasHadItsTime(in: seconds), isClear(seconds) else { continue }
                return Plan(seconds: seconds, isCut: true, isNow: seconds == 0)
            }
        }
        if isDue, let plan = (0...3).lazy.compactMap({ fade(on: Double($0)) }).first { return plan }
        // The first bar line that comes after so many bars and begins four more of them.
        let left = max(Self.longSection - bars - 1, 0)
        let line = Double(left + (4 - (moment.bar + 1 + left) % 4) % 4)
        let tooFar = toBar + (line + Double(Self.longSection / 2)) * bar
        for section in sections where section.seconds <= tooFar {
            // In a song that nobody knows, a Section is 16 bars. When little goes on, it takes two of them.
            if section.energy == nil, mood < Self.little, begun == 0 { return Plan() }
            // The bar line next to it.
            let line = max(((section.seconds - toBar) / bar).rounded(), 0)
            if let plan = fade(on: line, energy: section.energy) { return plan }
        }
        if sections.allSatisfy({ $0.seconds > tooFar }), let plan = fade(on: line) { return plan }
        guard let drop else { return Plan() }
        if hasHadItsTime(in: drop.seconds) {
            return Plan(seconds: drop.seconds, isCut: true, energy: drop.energy)
        }
        return Plan(
            seconds: max(drop.seconds + Double(Self.barsAfterDrop) * bar, Self.least - on), isCut: true,
            energy: drop.energy)
    }

    /// Without a beat nobody can tell when the next Hit comes. The longer ago the last one was, the longer it can take.
    /// So the next visualizer rests in a break and while the music is paused, and the first Hit brings it in.
    private func planByHits(_ moment: SongMoment) -> Plan {
        guard withoutBeat >= Self.patience else { return Plan() }
        let least = mood < Self.little ? Self.leastByHits.quietly : Self.leastByHits.usually
        guard on >= least else { return Plan(seconds: least - on) }
        return Plan(seconds: moment.sincePulse, isNow: moment.pulses > last.pulses)
    }
}
