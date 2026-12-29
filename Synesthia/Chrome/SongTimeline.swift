import Foundation

/// A song laid out from its start to its end, with a tick for each Section and a dot for each Drop. It is what the
/// timeline draws, what a click on it means, and what VoiceOver says about it.
///
/// It is made of a Song Map, so there is one wherever there is a map and nowhere else.
nonisolated struct SongTimeline: Equatable, Sendable {
    enum Kind: Sendable {
        case section, drop
    }

    struct Mark: Equatable, Identifiable, Sendable {
        let kind: Kind
        /// Seconds from the start of the song. For a Drop it is the Drop itself, so a click on it is heard at once.
        let position: Double
        /// Which of its kind it is, from 1.
        let number: Int

        var id: String { "\(kind)-\(number)" }
    }

    /// Where a click goes.
    struct Target: Equatable, Sendable {
        let position: Double
        /// The mark that is there. Nil for a click anywhere else on the line.
        var mark: Mark?
    }

    /// In seconds.
    let length: Double
    /// In the order of the song. A Section that begins with a Drop is only there as the Drop.
    let marks: [Mark]
    /// How many Sections there are, with those.
    let sections: Int

    /// So close together, in seconds, a Section and a Drop are the same place. A map puts both on the same beat, but
    /// nobody could click on one and miss the other anyway.
    private static let samePlace = 0.25
    /// Somebody who goes back within so many seconds after a mark means the one before.
    private static let justPassed = 2.0

    init(_ map: SongMap) {
        length = map.length
        sections = map.sections.count
        let drops = map.drops.enumerated().map {
            Mark(kind: .drop, position: $0.element, number: $0.offset + 1)
        }
        let sections = map.sections.enumerated()
            .map { Mark(kind: .section, position: $0.element, number: $0.offset + 1) }
            .filter { section in !drops.contains { abs($0.position - section.position) < Self.samePlace } }
        marks = (sections + drops).sorted { $0.position < $1.position }
        starts = map.sections
    }

    private let starts: [Double]

    // MARK: - Where something is

    /// How far along the line a position is, from 0 to 1.
    func fraction(of position: Double) -> Double { min(max(position / length, 0), 1) }

    /// Which Section is on at a position, from 1.
    func section(at position: Double) -> Int { max(starts.count { $0 <= position }, 1) }

    // MARK: - Where a click goes

    /// What is at a place on the line, from 0 to 1. A mark within `reach`, as a part of the line, is what was meant, and
    /// of several the closest. A Drop wins over a Section that is as near, because it is the smaller target of the two.
    func target(at fraction: Double, reach: Double) -> Target {
        let position = min(max(fraction, 0), 1) * length
        func distance(_ mark: Mark) -> Double {
            abs(mark.position - position) - (mark.kind == .drop ? 0.3 * reach * length : 0)
        }
        let near = marks.filter { abs($0.position - position) <= reach * length }
        guard let mark = near.min(by: { distance($0) < distance($1) }) else {
            return Target(position: position)
        }
        return Target(position: mark.position, mark: mark)
    }

    /// The next mark after a position. Nil after the last.
    func next(after position: Double, _ kind: Kind? = nil) -> Mark? {
        // Whoever has just gone to one is a moment before or behind it.
        marks.first { $0.position > position + Self.samePlace && (kind == nil || $0.kind == kind) }
    }

    /// The place before a position, as a CD player goes back: to the beginning of what is on, and right after that to
    /// the one before. The first bar line needn't be at the start of the song, so before the first mark it goes there.
    private func previous(before position: Double) -> Double? {
        marks.last { $0.position < position - Self.justPassed }?.position ?? (position > 0 ? 0 : nil)
    }

    /// Along the line without a pointer: with the arrow keys, from the menu bar and with VoiceOver.
    enum Step: Sendable {
        /// From mark to mark.
        case next, previous
        /// From the last Drop it goes to the first.
        case nextDrop
        /// A few seconds, for whatever is between two marks.
        case forward, back
    }

    /// How far those go, in seconds.
    static let stride = 5.0

    /// Where a step from a position goes. Nil if there is nothing in that direction.
    func place(_ step: Step, from position: Double) -> Double? {
        switch step {
        case .next: next(after: position)?.position
        case .previous: previous(before: position)
        case .nextDrop: (next(after: position, .drop) ?? marks.first { $0.kind == .drop })?.position
        case .forward, .back: Self.skip(step, from: position, in: length)
        }
    }

    /// The same for the two steps that need no marks, in a song that has no map.
    static func skip(_ step: Step, from position: Double, in length: Double) -> Double? {
        switch step {
        case .next, .previous, .nextDrop: nil
        case .forward: position + stride < length ? position + stride : nil
        case .back: position > 0 ? max(position - stride, 0) : nil
        }
    }

    /// Whether a step goes anywhere from at least one place in this song.
    func has(_ step: Step) -> Bool {
        switch step {
        case .next, .previous: !marks.isEmpty
        case .nextDrop: marks.contains { $0.kind == .drop }
        case .forward, .back: true
        }
    }

    // MARK: - In words

    /// A time in a song, like 1:16.
    static func time(_ seconds: Double) -> String {
        let time = Duration.seconds(max(seconds, 0).rounded(.down))
        return time.formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }

    /// What a mark is and where, for a tooltip or a menu.
    static func name(of mark: Mark) -> LocalizedStringResource {
        switch mark.kind {
        case .drop: "Drop at \(time(mark.position))"
        case .section: "Section \(mark.number) at \(time(mark.position))"
        }
    }

    static func name(of target: Target) -> LocalizedStringResource {
        target.mark.map(name) ?? "Go to \(time(target.position))"
    }

    /// The same as something to do.
    static func action(for mark: Mark) -> LocalizedStringResource {
        switch mark.kind {
        case .drop: "Go to Drop at \(time(mark.position))"
        case .section: "Go to Section \(mark.number) at \(time(mark.position))"
        }
    }

    /// Where the music is, for VoiceOver.
    func value(at position: Double) -> LocalizedStringResource {
        "\(Self.time(position)) of \(Self.time(length)), Section \(section(at: position)) of \(sections)"
    }
}
