import Foundation
import simd

/// The water on the window in Rain: drops that sit, grow, join and run, the tracks that they wipe into the
/// mist, and the gust of a Drop.
///
/// Heights of the picture, from its middle, x to the right and y up. Everything goes by the seconds that it
/// is told, and how far something slides in them is worked out exactly, so it is the same at 30 frames a
/// second and at 120.
nonisolated struct RainPane {
    /// A drop that sits. `size` is its radius once it has grown.
    struct Drop: Equatable {
        var at: SIMD2<Float>
        var size: Float
        var age: Float = 0
        /// Seconds until it has dried up.
        var life: Float
        /// Seconds that it takes to grow, or 0 for one that lands on a beat, which is there at once.
        var growth: Float
        var seed: Float

        /// How large it is now.
        var radius: Float {
            let dry = simd_smoothstep(0, 1, min((life - age) / (0.25 * life), 1))
            guard growth > 0 else {
                // It lands flat and pulls itself together.
                return size * dry * (1 - exp(-age / 0.018)) * (1 + 0.30 * exp(-age / 0.07))
            }
            return size * dry * simd_smoothstep(0, 1, min(age / growth, 1))
        }
    }

    /// A drop that slides.
    struct Runner: Equatable {
        var at: SIMD2<Float>
        var size: Float
        /// In heights a second, without the creeping.
        var speed: Float = 0
        var creep: Float
        var seed: Float
        var track: Int
        /// How far it still goes until it leaves a bead behind.
        var untilBead: Float
        /// Seconds since it last let go.
        var rest: Float = 0
    }

    /// One that the gust has blown off.
    struct Blown: Equatable {
        var at: SIMD2<Float>
        var way: SIMD2<Float>
        var size: Float
        var age: Float = 0
        var life: Float
        var seed: Float
        var track: Int?
    }

    /// Where something has slid: x, y, half of its width and when it was there.
    struct Track: Equatable {
        var points: [SIMD4<Float>]
        /// How long the mist stays away.
        var life: Float
    }

    /// Mirrored by `RainDrop` in Rain.metal.
    struct Shape: Equatable {
        var at: SIMD2<Float>
        /// Where its tail points, and how far it is drawn out.
        var tail: SIMD2<Float>
        var radius: Float
        var stretch: Float
        var seed: Float
        var spare: Float = 0
    }

    struct Wishes: Equatable {
        /// The Options Rain and Wind.
        var rain: Float = 1
        var wind: Float = 0
        /// Half of the width of the picture.
        var half: Float = 0.8
        /// How much larger than usual everything on the glass is, for a small window.
        var scale: Float = 1
        var speed: Float = 1
    }

    /// Only a Build in the widest window comes near this. What lands on a beat lands all the same.
    static let mostDrops = 2400
    /// The oldest one makes room for the next.
    static let mostTracks = 90
    static let pointStep: Float = 0.013
    static let mostPoints = 200

    private(set) var drops: [Drop] = []
    private(set) var runners: [Runner] = []
    private(set) var blown: [Blown] = []
    private(set) var tracks: [Int: Track] = [:]
    /// Seconds since the start. It starts over with the tracks.
    private var now: Float = 0
    private var dice: RainStreet.Dice
    private var nextTrack = 0
    private var landed: Int
    private let most: Int
    private var due: Float = 0
    private var hold: Float = 0
    /// Seconds since the last beat, and how many until a drop lands without one.
    private var sinceBeat: Float = 0
    private var untilNext: Float = 0
    /// The gust: which way it blows, and how far it has come along that way.
    private(set) var gust: (way: SIMD2<Float>, front: Float, age: Float)?
    private var sinceGust: Float = 100

    /// Another `seed` is another window. `most` is how many drops there can be on it.
    init(seed: UInt32 = 11, most: Int = mostDrops) {
        dice = RainStreet.Dice(seed &+ 1000)
        landed = Int(dice.roll() * 4096)
        self.most = most
    }

    /// How long a gust takes to cross the window.
    static let gustTime: Float = 0.42

    // MARK: - What happens

    /// A window that it has rained on for a while.
    mutating func settle(_ wishes: Wishes) {
        for step in 0..<150 {
            advance(1.0 / 15, wishes, energy: 0.4, build: 0)
            if step.isMultiple(of: 7) {
                beat(0.8, isFirst: step.isMultiple(of: 28), wishes, energy: 0.4, build: 0)
            }
        }
    }

    /// Drops land on the glass, and those that slide let go.
    mutating func beat(_ strength: Float, isFirst: Bool, _ wishes: Wishes, energy: Float, build: Float) {
        guard strength > 0 else { return }
        sinceBeat = 0
        let hold = simd_smoothstep(0.04, 0.5, build)
        let wide = wishes.half / 0.8
        // As many on every beat, or nobody could tap along. For a while after a gust the glass stays clear.
        let clear = sinceGust < 2.5
        let count = (3 + 2 * hold + 4 * build * build + (clear ? -1 : 0)) * wide * max(wishes.rain, 0.25)
        for index in 0..<max(Int(count.rounded()), 1) {
            let large = isFirst && index == 0
            let size =
                (large ? dice.roll(0.024...0.030) : dice.roll(0.013...0.021)) * (0.75 + 0.25 * strength)
                * wishes.scale
            splash(at: landing(wishes, size), size: size, wishes)
        }
        for index in runners.indices { Self.nudge(&runners[index], strength * (1 - 0.8 * hold)) }
        // And some that have sat until now.
        for _ in 0..<2 where mayRun(wishes, energy: energy, hold: hold) { release(wishes, strength) }
    }

    /// Whether there is room for one more that slides.
    private func mayRun(_ wishes: Wishes, energy: Float, hold: Float) -> Bool {
        let most = (1 + (3.5 + 6 * energy) * wishes.rain) * wishes.half / 0.8 * (1 - 0.85 * hold)
        return Float(runners.count) < most
    }

    /// Where only the Hits lead there can be half a minute between two of them, and that in the loudest part of a
    /// song. It rains on through that, one drop at a time, so that nobody takes it for a beat.
    private mutating func rainOn(_ dt: Float, _ wishes: Wishes, energy: Float) {
        sinceBeat = min(sinceBeat + dt, 100)
        guard sinceBeat > 1.25 else { return }
        untilNext -= dt
        guard untilNext <= 0 else { return }
        let rate = (0.8 + 2.4 * energy) * max(wishes.rain, 0.25) * wishes.half / 0.8
        untilNext = dice.roll(0.6...1.4) / rate * (sinceGust < 2.5 ? 3 : 1)
        let size = dice.roll(0.013...0.024) * wishes.scale
        splash(at: landing(wishes, size), size: size, wishes)
        if mayRun(wishes, energy: energy, hold: hold) { release(wishes, 0.4 + 0.5 * energy) }
    }

    private static func nudge(_ runner: inout Runner, _ strength: Float) {
        // Not all of them go equally far, and small ones stick.
        let far =
            0.5 + 0.9 * (runner.seed * 7.31 + runner.at.y * 3).truncatingRemainder(dividingBy: 1).magnitude
        runner.speed += strength * far * 0.62
        runner.rest = 0
    }

    /// One drop, and what it throws around itself.
    private mutating func splash(at place: SIMD2<Float>, size: Float, _ wishes: Wishes) {
        strike(Drop(at: place, size: size, life: dice.roll(16...30), growth: 0, seed: dice.roll()))
        for _ in 0..<4 {
            let (way, far) = (dice.roll(0...6.2832), dice.roll(1.5...3.0))
            land(
                Drop(
                    at: place + SIMD2(cos(way), sin(way)) * far * size, size: size * dice.roll(0.10...0.26),
                    life: dice.roll(3...9), growth: 0, seed: dice.roll()), wishes)
        }
    }

    /// The next place, as far from the last ones as it can be: M. Roberts' R2 sequence. Where a drop of this
    /// size would go under in a larger one it takes the one after that.
    private mutating func landing(_ wishes: Wishes, _ size: Float) -> SIMD2<Float> {
        var at = SIMD2<Float>(0, 0)
        for _ in 0..<8 {
            landed = (landed + 1) % 4096
            let place = SIMD2(
                (0.5 + 0.754_877_7 * Double(landed)).truncatingRemainder(dividingBy: 1),
                (0.5 + 0.569_840_3 * Double(landed)).truncatingRemainder(dividingBy: 1))
            at = SIMD2((2 * Float(place.x) - 1) * wishes.half, Float(place.y) - 0.47)
            guard drops.contains(where: { $0.size > 0.8 * size && Self.touch($0, at, size) }) else { break }
        }
        return at
    }

    /// Two that touch are one.
    private static func touch(_ drop: Drop, _ at: SIMD2<Float>, _ size: Float) -> Bool {
        let reach = drop.size + 0.9 * size
        return simd_distance_squared(drop.at, at) < reach * reach
    }

    /// Puts a drop there that everybody is to see. It takes in what is in its way, and if there is no room for it,
    /// the smallest one makes some.
    private mutating func strike(_ drop: Drop) {
        var drop = drop
        drops.removeAll { one in
            guard Self.touch(one, drop.at, drop.size) else { return false }
            drop.size = max(drop.size, min(cbrt(pow(drop.size, 3) + pow(one.size, 3)), 1.3 * drop.size))
            return true
        }
        if drops.count >= most, let least = drops.indices.min(by: { drops[$0].radius < drops[$1].radius }) {
            drops.swapAt(least, drops.count - 1)
            drops.removeLast()
        }
        drops.append(drop)
    }

    /// Puts a drop there, or into the one that sits there already.
    private mutating func land(_ drop: Drop, _ wishes: Wishes) {
        for index in drops.indices where Self.touch(drops[index], drop.at, drop.size) {
            let both = pow(drops[index].size, 3) + pow(drop.size, 3)
            drops[index].size = max(drops[index].size, min(cbrt(both), 0.045 * wishes.scale))
            drops[index].life = max(drops[index].life, drops[index].age + 8)
            return
        }
        if drops.count < most { drops.append(drop) }
    }

    /// The largest one of the upper part lets go.
    private mutating func release(_ wishes: Wishes, _ strength: Float) {
        var best: (index: Int, size: Float)?
        for (index, drop) in drops.enumerated() where drop.at.y > -0.25 && drop.radius > 0.010 * wishes.scale
        {
            // Not one next to another that is on its way already.
            guard !runners.contains(where: { abs($0.at.x - drop.at.x) < 0.05 }) else { continue }
            let size = drop.radius * (1 + 0.6 * drop.at.y)
            if size > best?.size ?? 0 { best = (index, size) }
        }
        guard let best else { return }
        let drop = drops.remove(at: best.index)
        run(drop, strength)
    }

    private mutating func run(_ drop: Drop, _ strength: Float) {
        var runner = Runner(
            at: drop.at, size: max(drop.radius, 0.6 * drop.size), creep: dice.roll(0.006...0.022),
            seed: drop.seed,
            track: open(at: drop.at, width: drop.radius, life: dice.roll(9...14)), untilBead: 0.03)
        Self.nudge(&runner, strength)
        runners.append(runner)
    }

    private mutating func open(at place: SIMD2<Float>, width: Float, life: Float) -> Int {
        // In a gust that can be one that something still draws, and `note` lets it go.
        if tracks.count >= Self.mostTracks,
            let oldest = tracks.min(by: { $0.value.points.last!.w < $1.value.points.last!.w })
        {
            tracks[oldest.key] = nil
        }
        nextTrack += 1
        tracks[nextTrack] = Track(points: [SIMD4(place.x, place.y, 0.8 * width, now)], life: life)
        return nextTrack
    }

    /// Blows everything off, the way that `way` points.
    mutating func blow(_ way: SIMD2<Float>) {
        gust = (way, -10, 0)
        sinceGust = 0
    }

    // MARK: - A frame

    /// `build` is how far a Build has come. The water is held back then, and what sits there swells.
    mutating func advance(_ dt: Float, _ wishes: Wishes, energy: Float, build: Float) {
        guard dt > 0 else { return }
        now += dt
        sinceGust = min(sinceGust + dt, 100)
        let holding = simd_smoothstep(0.04, 0.5, build)
        hold += (holding - hold) * (1 - exp(-dt / (holding > hold ? 0.8 : 0.25)))

        for index in drops.indices { drops[index].age += dt }
        drops.removeAll { $0.age >= $0.life }

        // Drizzle, which never shows on its own: it grows slowly.
        due +=
            dt * (3 + 4 * energy + 8 * hold + 14 * build * build) * wishes.rain * wishes.half / 0.8
            * (sinceGust < 2 ? 0.2 : 1)
        while due >= 1 {
            due -= 1
            let size = 0.0045 + 0.012 * pow(dice.roll(), 3)
            let place = SIMD2(dice.roll(-1...1) * wishes.half, dice.roll(-0.5...0.5))
            // Less of it over the dark sky, so that the picture has a quiet part.
            guard dice.roll() > simd_smoothstep(0.02, 0.38, place.y) * 0.5 * (1 - hold) else { continue }
            land(
                Drop(
                    at: place,
                    size: size * wishes.scale,
                    life: dice.roll(12...26), growth: dice.roll(0.8...2.5), seed: dice.roll()), wishes)
        }

        rainOn(dt, wishes, energy: energy)
        slide(dt, wishes)
        sweep(dt, wishes)

        for (id, track) in tracks where now - (track.points.last?.w ?? 0) > track.life { tracks[id] = nil }
        if now > 2048 {
            now -= 1024
            for id in tracks.keys {
                for index in tracks[id]!.points.indices { tracks[id]!.points[index].w -= 1024 }
            }
        }
    }

    private mutating func slide(_ dt: Float, _ wishes: Wishes) {
        /// Per second. What a beat gives is used up before the next one.
        let brake: Float = 6
        var left: [Runner] = []
        for index in runners.indices {
            var runner = runners[index]
            runner.rest += dt
            // Where no beat comes, they go on by themselves.
            if runner.rest > 1.1 + 0.9 * runner.seed { Self.nudge(&runner, 0.45) }
            let fade = exp(-brake * dt)
            var way = runner.speed * (1 - fade) / brake + runner.creep * dt * (1 - 0.7 * hold)
            way *= wishes.speed.squareRoot()
            runner.speed *= fade
            while way > 0 {
                let step = min(way, 0.012)
                way -= step
                let y = runner.at.y * 40 + runner.seed * 600
                // Straight for a while, and then around something that nobody sees.
                let bent = sin(y * 0.17) * sin(y * 0.47 + 1)
                let lean = 0.70 * bent * abs(bent) + 0.06 * sin(y * 1.9 + 2) - 0.6 * wishes.wind
                runner.at += SIMD2(-lean, -1) * step
                absorb(&runner, wishes)
                runner.untilBead -= step
                if runner.untilBead < 0 { leaveBead(&runner, wishes) }
                note(runner.at, 0.78 * runner.size, in: runner.track)
            }
            if runner.at.y < -0.5 - 2 * runner.size { continue }
            if runner.size < 0.0055 * wishes.scale {
                // It has used itself up and sticks.
                land(
                    Drop(at: runner.at, size: runner.size, age: 9, life: 24, growth: 1, seed: runner.seed),
                    wishes)
            } else {
                left.append(runner)
            }
        }
        runners = left
    }

    /// Takes in what is in its way.
    private mutating func absorb(_ runner: inout Runner, _ wishes: Wishes) {
        var index = 0
        while index < drops.count {
            let away = drops[index].at - runner.at
            let reach = runner.size * 0.95 + drops[index].size * 0.7
            if abs(away.x) < reach, abs(away.y) < reach, simd_length_squared(away) < reach * reach {
                let drop = drops[index].radius
                let both = pow(runner.size, 3) + 0.6 * pow(drop, 3)
                // It is drawn toward a large one.
                runner.at.x += away.x * min(0.5 * pow(drop / runner.size, 3), 0.5)
                runner.size = max(runner.size, min(cbrt(both), 0.036 * wishes.scale))
                drops.swapAt(index, drops.count - 1)
                drops.removeLast()
            } else {
                index += 1
            }
        }
    }

    private mutating func leaveBead(_ runner: inout Runner, _ wishes: Wishes) {
        let size = runner.size * dice.roll(0.14...0.34)
        runner.untilBead = runner.size * dice.roll(1.1...3.4)
        // Behind it, where it can't be taken in again.
        let at = runner.at + SIMD2(dice.roll(-0.35...0.35) * runner.size, 1.5 * runner.size + size)
        if drops.count < most {
            drops.append(Drop(at: at, size: size, life: dice.roll(5...13), growth: 0.12, seed: dice.roll()))
        }
        runner.size = cbrt(max(pow(runner.size, 3) - 2.2 * pow(size, 3), 0))
    }

    private mutating func note(_ place: SIMD2<Float>, _ width: Float, in id: Int) {
        guard var track = tracks[id], let last = track.points.last else { return }
        let point = SIMD4(place.x, place.y, width, now)
        // The last one always is where the drop is.
        let before = track.points.count > 1 ? track.points[track.points.count - 2] : last
        if track.points.count == 1
            || simd_distance(SIMD2(before.x, before.y), place) > Self.pointStep
                && track.points.count < Self.mostPoints
        {
            track.points.append(point)
        } else {
            track.points[track.points.count - 1] = point
        }
        tracks[id] = track
    }

    /// The gust, and what flies before it.
    private mutating func sweep(_ dt: Float, _ wishes: Wishes) {
        for index in blown.indices {
            blown[index].age += dt
            blown[index].at += blown[index].way * dt
            if let id = blown[index].track { note(blown[index].at, 0.5 * blown[index].size, in: id) }
        }
        blown.removeAll { $0.age > $0.life }
        guard var gust else { return }
        gust.age += dt
        let reach = abs(gust.way.x) * wishes.half + abs(gust.way.y) * 0.5 + 0.1
        gust.front = reach * (2 * gust.age / Self.gustTime - 1)
        func isTaken(_ place: SIMD2<Float>, _ seed: Float) -> Bool {
            simd_dot(place, gust.way) + 0.06 * (seed - 0.5) < gust.front
        }
        func fly(_ at: SIMD2<Float>, _ size: Float, _ seed: Float) {
            guard size > 0.004, blown.count < 260 else { return }
            let across = SIMD2(-gust.way.y, gust.way.x)
            let way = gust.way * dice.roll(1.3...2.6) + across * dice.roll(-0.16...0.16) - SIMD2(0, 0.12)
            let track = size > 0.012 ? open(at: at, width: 0.6 * size, life: 0.9) : nil
            blown.append(
                Blown(at: at, way: way, size: size, life: dice.roll(0.18...0.42), seed: seed, track: track))
        }
        var left: [Drop] = []
        for drop in drops {
            // The smallest are gone without being seen to fly.
            if drop.age > 0.05, isTaken(drop.at, drop.seed) {
                fly(drop.at, drop.radius, drop.seed)
            } else {
                left.append(drop)
            }
        }
        drops = left
        for runner in runners where isTaken(runner.at, runner.seed) {
            fly(runner.at, runner.size, runner.seed)
        }
        runners.removeAll { isTaken($0.at, $0.seed) }
        self.gust = gust.age > Self.gustTime * 1.1 ? nil : gust
    }

    // MARK: - What the shaders get

    /// Every drop there is, for this frame. `shake` is how much the pane trembles, 0 to 1.
    func shapes(shake: Float) -> [Shape] {
        var shapes: [Shape] = []
        shapes.reserveCapacity(drops.count + runners.count + blown.count)
        let up = SIMD2<Float>(0, 1)
        for drop in drops {
            // Water that is held back sags.
            let swell = 1 + hold * 0.22 * min(drop.size / 0.02, 1)
            shapes.append(
                Shape(
                    at: drop.at, tail: up,
                    radius: drop.radius * swell * (1 + 0.10 * shake * (drop.seed - 0.3)),
                    stretch: 0.10 + 0.25 * hold, seed: drop.seed))
        }
        for runner in runners {
            shapes.append(
                Shape(
                    at: runner.at, tail: up, radius: runner.size,
                    stretch: 0.35 + min(runner.speed * 3.2, 1.7), seed: runner.seed))
        }
        for one in blown {
            let left = 1 - one.age / one.life
            shapes.append(
                Shape(
                    at: one.at, tail: -simd_normalize(one.way), radius: one.size * 0.75 * left.squareRoot(),
                    stretch: 1.6, seed: one.seed))
        }
        return shapes
    }

    /// The tracks for this frame. Each point has its place, half of the width there, and how fresh it is, 1
    /// to 0.
    func strips() -> [[SIMD4<Float>]] {
        tracks.sorted { $0.key < $1.key }.compactMap { _, track in
            guard track.points.count > 1 else { return nil }
            return track.points.map { SIMD4($0.x, $0.y, $0.z, max(1 - (now - $0.w) / track.life, 0)) }
        }
    }
}
