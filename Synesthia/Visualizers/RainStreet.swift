import Foundation
import simd

/// The street behind the glass in Rain: where its houses stand and where its lights hang. All of it is
/// settled once, and Rain.metal looks at it from the window.
///
/// Meters, with the eye at x 0, `eye` above the road, looking down the street. What the shaders get is where
/// that is in the picture: the slope to the right and the slope up, seen from the eye.
nonisolated struct RainStreet {
    /// Mirrored by `kRainEye`, `kRainWall` and `kRainCurb` in Rain.metal, and the lamps by `kRainLamp…`.
    static let eye: Float = 4.6
    static let wall: Float = 10.5
    static let curb: Float = 6.6
    /// How far the lamps stand apart, and where the first one stands to the left and to the right.
    static let lampStep: Float = 17
    static let lampStart = SIMD2<Float>(14, 6.5)
    /// Over the road, and how high.
    static let lampAt = SIMD2<Float>(5.9, 7.4)
    /// How far the light of a car reaches on the road. Mirrored by `kRainBeam`.
    static let beam: Float = 15
    /// Behind it there are only the towers.
    static let end: Float = 230

    /// Mirrored by `RainHouse`.
    struct House: Equatable {
        /// -1 to the left of the street, 1 to the right.
        var side: Float
        var start: Float
        var end: Float
        var height: Float
        /// Windows on a floor.
        var bays: Float
        /// How bright its wall is.
        var tone: Float
        /// 1 if light falls out of its shop.
        var shop: Float
        var seed: Float
    }

    /// Mirrored by `RainTower`.
    struct Tower: Equatable {
        /// Slopes: the middle, half of its width, and the top.
        var middle: Float
        var half: Float
        var top: Float
        /// 0 for the one in front, 1 for the one furthest away.
        var depth: Float
    }

    /// What a light looks like when the street is in focus. Mirrored by the `kRainKind…` in Rain.metal.
    enum Kind: Float {
        case lamp, window, shop, sign, bulb, signal, far, front, back, car, person, board, post, beam, ahead
    }

    /// A wire across the street. Mirrored by `RainWire`.
    struct Wire: Equatable {
        var z: Float
        /// How high it hangs at either wall, and how far it sags.
        var left: Float
        var right: Float
        var sag: Float

        func height(_ way: Float) -> Float { left + (right - left) * way - 4 * way * (1 - way) * sag }
    }

    /// Mirrored by `RainLight`. All of its places are slopes.
    struct Light: Equatable {
        var at: SIMD2<Float>
        var size: SIMD2<Float>
        /// In meters.
        var depth: Float
        var kind: Float
        /// How much further up its right side is than its left, for what hangs on a wall.
        var skew: Float = 0
        var seed: Float
        /// Its color in Own, in linear light. A lamp has that of the Section instead.
        var red: Float
        var green: Float
        var blue: Float
        /// And its place in any other Palette.
        var place: Float
        /// The place in the spectrum that it listens to, 0 to 1.
        var band: Float
        var power: Float
        /// The slope at which the wet road mirrors it, and half of how long that is drawn out.
        var mirror: Float
        var streak: Float
    }

    let houses: [House]
    let towers: [Tower]
    let wires: [Wire]
    /// From the last to the first.
    let lights: [Light]
    /// The lamps along the street, each with its post. They stand between the people, so whoever draws those draws
    /// them as well.
    let lamps: [Light]

    // MARK: - Colors

    static let amber = SIMD3<Float>(1.00, 0.47, 0.12)
    static let tungsten = SIMD3<Float>(1.00, 0.50, 0.16)
    static let warm = SIMD3<Float>(1.00, 0.58, 0.24)
    static let cool = SIMD3<Float>(0.60, 0.80, 1.00)
    static let pink = SIMD3<Float>(1.00, 0.10, 0.38)
    static let cyan = SIMD3<Float>(0.06, 0.66, 1.00)
    static let red = SIMD3<Float>(1.00, 0.10, 0.06)
    static let green = SIMD3<Float>(0.10, 0.95, 0.50)
    static let violet = SIMD3<Float>(0.50, 0.20, 1.00)

    // MARK: - Laying it out

    /// The same numbers every time, one after the other. M. O'Neill's PCG, as `scramble` in Shared.h.
    struct Dice {
        private var state: UInt32
        init(_ seed: UInt32) { state = seed &* 7919 }

        static func scramble(_ value: UInt32) -> UInt32 {
            let state = value &* 747_796_405 &+ 2_891_336_453
            let word = ((state >> ((state >> 28) + 4)) ^ state) &* 277_803_737
            return (word >> 22) ^ word
        }

        mutating func roll() -> Float {
            state &+= 1
            return Float(Self.scramble(state) >> 8) / 16_777_216
        }
        mutating func roll(_ range: ClosedRange<Float>) -> Float {
            range.lowerBound + (range.upperBound - range.lowerBound) * roll()
        }
        mutating func pick<Value>(_ values: [Value]) -> Value {
            values[min(Int(roll() * Float(values.count)), values.count - 1)]
        }
    }

    /// Which part of the spectrum a light belongs to. The street is the spectrum: bass is next to the window,
    /// and treble where the towers are.
    static func band(depth: Float) -> Float {
        // 11 m is the bottom and 300 m the top.
        0.02 + 0.93 * min(max(log(depth / 11) / log(300 / 11), 0), 1)
    }

    static func band(depth: Float, _ dice: inout Dice) -> Float {
        min(max(band(depth: depth) + dice.roll(-0.05...0.05), 0), 1)
    }

    /// A light that faces the window, at a place in the street.
    static func facing(
        _ x: Float, _ y: Float, _ z: Float, _ size: SIMD2<Float>, _ kind: Kind, _ color: SIMD3<Float>,
        place: Float, band: Float, power: Float, seed: Float
    ) -> Light {
        let mirror = mirror(y: y, half: size.y, z: z)
        return Light(
            at: SIMD2(x, y - eye) / z, size: size / z, depth: z, kind: kind.rawValue, seed: seed,
            red: color.x, green: color.y, blue: color.z, place: place, band: band, power: power,
            mirror: mirror.at, streak: mirror.half)
    }

    /// One on a wall: `along` and `up` are half of how long and how high it is.
    static func hanging(
        _ side: Float, _ y: Float, _ z: Float, along: Float, up: Float, _ kind: Kind, _ color: SIMD3<Float>,
        place: Float, band: Float, power: Float, seed: Float
    ) -> Light {
        let (near, far) = (max(z - along, 1), z + along)
        let (left, right) = (side * wall / near, side * wall / far)
        let (low, high) = ((y - eye) / near, (y - eye) / far)
        let mirror = mirror(y: y, half: up, z: z)
        return Light(
            at: SIMD2(left + right, low + high) / 2,
            size: SIMD2(abs(left - right) / 2, up * (1 / near + 1 / far) / 2), depth: z,
            kind: kind.rawValue, skew: (low - high) / (left - right), seed: seed, red: color.x,
            green: color.y,
            blue: color.z, place: place, band: band, power: power, mirror: mirror.at, streak: mirror.half)
    }

    /// Where a wet road shows a light. It is rough, so the light is drawn out from there toward its own foot.
    static func mirror(y: Float, half: Float, z: Float) -> (at: Float, half: Float) {
        let (foot, image) = (-eye / z, -(max(y, 0) + eye) / z)
        return (foot + 0.6 * (image - foot), 0.34 * (foot - image) + half / z)
    }

    init(seed: UInt32 = 5) {
        var dice = Dice(seed)
        var houses: [House] = []
        for side: Float in [-1, 1] {
            var start: Float = side < 0 ? 2 : 3.5
            while start < Self.end {
                let length = dice.roll(9...19)
                // Low ones to the left, so that one can see the towers over them.
                let floors =
                    side < 0 ? (dice.roll() * 2.6 + 1).rounded(.down) : (dice.roll() * 3 + 3).rounded(.down)
                houses.append(
                    House(
                        side: side, start: start, end: start + length,
                        height: 4.2 + 3.2 * floors + dice.roll(0.5...1.1),
                        bays: (length / 2.7).rounded(), tone: dice.roll(0.35...1),
                        shop: dice.roll() < 0.66 ? 1 : 0,
                        seed: Float(houses.count)))
                start += length
            }
        }
        self.houses = houses

        var towers: [Tower] = []
        var middle: Float = -1.5
        while middle < 1.2 {
            let half = dice.roll(0.030...0.062)
            let near = abs(middle + 0.24) < 0.5
            towers.append(
                Tower(
                    middle: middle + half, half: half, top: dice.roll(near ? 0.20...0.44 : 0.14...0.30),
                    depth: dice.roll()))
            middle += 2 * half + dice.roll(-0.03...0.05)
        }
        self.towers = towers.sorted { $0.depth > $1.depth }

        var lights: [Light] = []
        lamps = Self.hangLamps(&dice)
        Self.lightHouses(houses, &lights, &dice)
        wires = Self.hangStrings(&lights, &dice)
        Self.lightTowers(self.towers, houses, &lights, &dice)
        self.lights = lights.sorted { $0.depth > $1.depth }
    }

    private static func hangLamps(_ dice: inout Dice) -> [Light] {
        var lamps: [Light] = []
        for (side, start) in [(Float(-1), lampStart.x), (1, lampStart.y)] {
            for index in 0..<14 {
                let z = start + Float(index) * lampStep
                lamps.append(
                    facing(
                        side * lampAt.x, lampAt.y, z, SIMD2(0.30, 0.17), .lamp, amber, place: 0.02,
                        band: band(depth: z, &dice), power: 9, seed: dice.roll()))
                // Its post, which has its side of the street in `seed`.
                lamps.append(
                    facing(
                        side * 6.45, 3.90, z + 0.1, SIMD2(1.30, 3.90), .post, .zero, place: 0, band: 0,
                        power: 1, seed: side))
            }
        }
        return lamps
    }

    private static func lightHouses(_ houses: [House], _ lights: inout [Light], _ dice: inout Dice) {
        let shops: [(SIMD3<Float>, Float)] = [
            (warm, 0.05), (tungsten, 0.08), (warm, 0.04), (cool, 0.55), (SIMD3(1, 0.42, 0.40), 0.9),
        ]
        let neons: [(SIMD3<Float>, Float)] = [
            (pink, 0.80), (cyan, 0.52), (red, 0.95), (green, 0.35), (violet, 0.66),
        ]
        var sign = 0
        for house in houses where house.start < 150 {
            let length = house.end - house.start
            let bay = length / house.bays
            let floors = Int((house.height - 4.2) / 3.2)
            // Some houses are awake and some asleep.
            let awake = dice.roll(0.08...0.34)
            for floor in 0..<floors {
                for index in 0..<Int(house.bays) {
                    let (is_, hue, seed) = (dice.roll() < awake, dice.roll(), dice.roll())
                    let z = house.start + (Float(index) + 0.5) * bay
                    guard is_, z < 120, z > 4 else { continue }
                    let (color, place) =
                        hue < 0.72 ? (tungsten, 0.06) : hue < 0.9 ? (cool, 0.56) : (warm, 0.03)
                    lights.append(
                        hanging(
                            house.side, 4.2 + 3.2 * Float(floor) + 1.65, z, along: 0.58, up: 0.80, .window,
                            color,
                            place: Float(place) + 0.06 * (seed - 0.5), band: band(depth: z, &dice),
                            power: dice.roll(0.22...0.6), seed: seed))
                }
            }
            let (color, place) = dice.pick(shops)
            if house.shop > 0 {
                let panes = max(Int((length - 2.4) / 2.1), 2)
                for pane in 0..<panes {
                    let z = house.start + 1.2 + (Float(pane) + 0.5) * (length - 2.4) / Float(panes)
                    guard z > 4 else { continue }
                    lights.append(
                        hanging(
                            house.side, 1.75, z, along: 0.45 * (length - 2.4) / Float(panes), up: 1.25, .shop,
                            color,
                            place: place, band: band(depth: z, &dice), power: 0.50,
                            seed: house.seed + 0.98 * dice.roll()))
                }
                // The board over the shop.
                let z = (house.start + house.end) / 2
                let (neon, hue) = neons[sign % neons.count]
                if z > 7, dice.roll() < 0.6 {
                    lights.append(
                        hanging(
                            house.side, 3.55, z, along: length * dice.roll(0.18...0.32), up: 0.30, .board,
                            neon,
                            place: hue, band: band(depth: z, &dice), power: 2.6, seed: Float(sign)))
                    sign += 1
                }
            }
            // A sign that stands out from the wall and faces up the street.
            if house.end > 9, house.end < 110, dice.roll() < 0.85 {
                let (neon, hue) = neons[sign % neons.count]
                let half = SIMD2(dice.roll(0.42...0.62), dice.roll(1.1...2.0))
                lights.append(
                    facing(
                        house.side * (wall - 0.5 - half.x), 4.6 + half.y + dice.roll(0...1.2),
                        house.end - 0.6, half,
                        .sign, neon, place: hue, band: band(depth: house.end, &dice), power: 2.4,
                        seed: Float(sign)))
                sign += 1
            }
        }
        // Over the crossing.
        for (x, z) in [
            (Float(3.4), crossing), (-3.4, crossing + 6), (3.4, crossing + 62), (-3.4, crossing + 68),
        ] {
            lights.append(
                facing(
                    x, 5.6, z, SIMD2(0.24, 0.24), .signal, green, place: 0.35, band: band(depth: z, &dice),
                    power: 7,
                    seed: 0))
        }
    }

    /// Where the cars wait for the lights.
    static let crossing: Float = 36

    /// Small lamps on wires, from house to house.
    private static func hangStrings(_ lights: inout [Light], _ dice: inout Dice) -> [Wire] {
        [Float(11.5), 21, 33, 52].enumerated().map { index, z in
            let wire = Wire(
                z: z, left: 7.6 + dice.roll(-0.9...0.6), right: 8.6 + dice.roll(-0.9...0.6),
                sag: dice.roll(1.0...1.7))
            let count = 12
            for bulb in 0..<count {
                let way = (Float(bulb) + 0.5) / Float(count)
                lights.append(
                    facing(
                        (2 * way - 1) * wall, wire.height(way) - 0.12, z, SIMD2(0.075, 0.09), .bulb, tungsten,
                        place: 0.09,
                        band: band(depth: z * 1.5, &dice), power: 5, seed: Float(index) + way))
            }
            return wire
        }
    }

    private static func lightTowers(
        _ towers: [Tower], _ houses: [House], _ lights: inout [Light], _ dice: inout Dice
    ) {
        for (index, tower) in towers.enumerated() {
            let columns = max(Int(2 * tower.half / 0.0165), 2)
            let step = 2 * tower.half / Float(columns)
            let lit = dice.roll(0.26...0.50)
            let rows = Int(tower.top / 0.0195)
            for row in 0..<rows {
                for column in 0..<columns {
                    let (is_, hue, seed) = (dice.roll() < lit, dice.roll(), dice.roll())
                    let at = SIMD2(
                        tower.middle - tower.half + (Float(column) + 0.5) * step,
                        tower.top - 0.012 - Float(row) * 0.0195)
                    guard is_, at.y > 0.004, !isHidden(at, by: houses),
                        // One in front of this one.
                        !towers[(index + 1)...].contains(where: {
                            abs(at.x - $0.middle) < $0.half + 0.002 && at.y < $0.top + 0.002
                        })
                    else { continue }
                    let (color, place) =
                        hue < 0.52 ? (tungsten, Float(0.07)) : hue < 0.84 ? (cool, 0.55) : (warm, 0.03)
                    lights.append(
                        Light(
                            at: at, size: SIMD2(0.0030, 0.0042), depth: 330 + 260 * tower.depth,
                            kind: Kind.far.rawValue, seed: seed, red: color.x, green: color.y, blue: color.z,
                            place: place + 0.08 * (seed - 0.5), band: 0.70 + 0.29 * dice.roll(),
                            power: dice.roll(1.3...3.0), mirror: 0, streak: 0))
                }
            }
        }
    }

    /// Whether a house stands in the way there. The same as `rainHit` in the shader.
    static func isHidden(_ slope: SIMD2<Float>, by houses: [House]) -> Bool {
        let side: Float = slope.x < 0 ? -1 : 1
        let reached = wall / max(abs(slope.x), 1e-4)
        return houses.contains { house in
            guard house.side == side, house.end > reached else { return false }
            return eye + slope.y * max(house.start, reached) < house.height
        }
    }
}
