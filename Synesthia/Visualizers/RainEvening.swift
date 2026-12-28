import Foundation
import simd

/// Rain from its first frame on: the night outside and the water on the window, which go on together.
nonisolated struct RainEvening {
    /// The seed of the street.
    let street: UInt32
    private(set) var night: RainNight
    private(set) var pane: RainPane
    /// It has rained for a while before the first frame, which knows how much.
    private var isSettled = false

    /// The streets there are. Not every seed makes a good one, so these have been looked at, from every chair.
    static let streets: [UInt32] = [5, 1, 4, 8, 12]

    /// Another `number` is another evening: another street, another picture to begin with, and other places where the
    /// drops land.
    init(_ number: Int) {
        let number = max(number, 0)
        street = Self.streets[number % Self.streets.count]
        let some = RainStreet.Dice.scramble(UInt32(truncatingIfNeeded: number))
        night = RainNight(first: number / Self.streets.count, gusts: number == 0 ? 0 : Int(some % 1024))
        pane = RainPane(seed: some)
    }

    /// One frame on. `bass` is what the Analyzer says, before Reduce Motion.
    @MainActor mutating func advance(_ u: VizUniforms, bass: Float) -> RainNight.Frame {
        var (now, events) = night.advance(u, bass: bass, mist: u[parameter: RainVisualizer.Opt.mist])
        let wishes = RainPane.Wishes(
            rain: u[parameter: RainVisualizer.Opt.rain], wind: u[parameter: RainVisualizer.Opt.wind],
            half: 0.5 * u.resolution.x / max(u.resolution.y, 1), scale: now.scale, speed: max(u.speed, 0.1))
        if !isSettled {
            pane.settle(wishes)
            isSettled = true
        }
        if let gust = events.gust { pane.blow(gust) }
        pane.advance(min(max(u.dt, 0), 0.1), wishes, energy: u.energy, build: u.build)
        if events.pulse > 0 {
            pane.beat(events.pulse, isFirst: events.isFirst, wishes, energy: u.energy, build: u.build)
        }
        night.follow(pane.gust?.front)
        if let front = pane.gust?.front { now.gust.z = front }
        return now
    }
}
