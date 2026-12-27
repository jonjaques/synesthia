import Foundation

/// Moves the count where nobody listens for the beat, which is what a shipped app does with system audio.
///
/// A Hit takes it to its next beat within 50 ms. Until the next one it goes on at the pace of the last few and
/// waits just short of the beat after. So what is meant for the beat happens on the bass. After two seconds
/// without a Hit it runs freely at that pace. A bar has four beats, and a Section begins with the first Hit after
/// 30 seconds.
///
/// A count that ran at 120 BPM whatever the music did was tried first. Then a visualizer that only goes by the
/// count takes no notice of the music at all.
nonisolated struct HitCount: Sendable {
    /// How long a Hit stands for the beat, in seconds.
    private static let memory = 2.0
    /// How long a Section is at least.
    private static let sectionLength = 30.0
    /// Beats per second on the way to the one that a Hit has called for.
    private static let rush = 20.0

    /// The beat that the last Hit has called for.
    private var goal = 0.0
    private var sinceHit = Double.infinity
    private var sinceSection = 0.0

    /// Whether there have been Hits lately.
    var hasHits: Bool { sinceHit < Self.memory }
    /// The way through the Section, as far as it is known how long it takes.
    var sectionPhase: Double { min(sinceSection / Self.sectionLength, 0.999) }

    /// Moves the count on by `passed` seconds, and says whether a Section begins.
    mutating func lead(_ count: inout BeatCount, hit: Bool, passed: Double) -> Bool {
        sinceHit += passed
        sinceSection += passed
        var (period, beginsSection) = (count.period, false)
        if hit, sinceHit >= Pulse.distance {
            if sinceHit < 1 { period += 0.3 * (sinceHit - period) }
            goal = count.beats.rounded(.down) + 1
            sinceHit = 0
            if sinceSection >= Self.sectionLength { (beginsSection, sinceSection) = (true, 0) }
        }
        let next =
            if count.beats < goal {
                min(goal, count.beats + Self.rush * passed)
            } else if hasHits {
                min(count.beats + passed / period, goal + 0.95)
            } else {
                count.beats + passed / period
            }
        _ = count.move(to: next, period: period, passed: passed)
        return beginsSection
    }
}
