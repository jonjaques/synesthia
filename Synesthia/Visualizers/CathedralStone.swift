import Foundation
import simd

/// The stone of Cathedral: one bay of one side of the nave, as triangles. The GPU draws it again and again,
/// to the left and to the right and further and further away.
///
/// Everything in it is the same pointed arch, wide or narrow: between the piers, in the windows, across the
/// vault. All of it is worked out here, once, so nothing has to be stored in the app. The numbers are meters.
/// x is how far something is from the middle of the nave, y how high, and z how far along, from one pier to
/// the next.
nonisolated struct CathedralStone {
    /// Mirrored by `CathedralCorner` in Cathedral.metal.
    struct Corner: Equatable {
        var x: Float = 0
        var y: Float = 0
        var z: Float = 0
        var nx: Float = 0
        var ny: Float = 0
        var nz: Float = 0
        /// Where in the pattern of the masonry it is.
        var u: Float = 0
        var v: Float = 0
        /// From here to where it is while the vault is folded up.
        var fx: Float = 0
        var fy: Float = 0
        var fz: Float = 0
        /// How much of the air around it the hollows of a molding leave to see.
        var shade: Float = 1
        /// How wide the surface is that it belongs to, where that is narrowest.
        var broad: Float = 1

        var place: SIMD3<Float> { SIMD3(x, y, z) }
        var normal: SIMD3<Float> { SIMD3(nx, ny, nz) }
    }

    // The shaders have these numbers as well, except for the vault of the aisle, and a test compares them.
    static let bay: Float = 6
    /// From the middle of the nave to its wall, how thick that is, and to the wall behind the aisle.
    static let wide: Float = 5.2
    static let wall: Float = 1.5
    static let outer: Float = 11.2
    /// Where the glass is: in the aisle, in the gallery and under the vault.
    static let glass = SIMD3<Float>(12.1, 5.92, 6.05)
    /// Where the vault begins, and how much higher its crown is.
    static let spring: Float = 20
    static let rise: Float = 7
    /// Where its ribs begin, on the capitals in front of the wall.
    static let foot: Float = 5.08
    static let aisleSpring: Float = 7.6
    static let aisleRise: Float = 4
    /// How far the molding of a window goes on below its sill.
    private static let below: Float = 0.16

    /// A pointed arch. Each side of it is a part of a circle around the foot of the other side.
    struct Arch {
        /// Its middle along the nave, and half of its width.
        var middle: Float
        var half: Float
        var sill: Float
        var spring: Float
        /// How much higher the head is than that of an arch with three equal sides.
        var stretch: Float = 1

        var top: Float { spring + stretch * 1.7320508 * half }

        /// A point of the edge, `out` further into the stone. `way` is 0 at the top and 1 at the sill, and
        /// `side` 1 or -1. Gives how far along the nave it is, and how high.
        func edge(_ way: Float, _ side: Float, out: Float = 0) -> SIMD2<Float> {
            let radius = 2 * half + out
            let head: Float = spring > sill ? 0.62 : 1
            guard way < head else {
                return [
                    middle + side * (half + out), simd_mix(spring, sill, (way - head) / max(1 - head, 1e-4)),
                ]
            }
            let angle = acos(half / radius) * (1 - way / head)
            return [middle + side * (radius * cos(angle) - half), spring + stretch * radius * sin(angle)]
        }

        /// How far it is from the sill to there, along the edge.
        func way(up way: Float) -> Float {
            let head: Float = spring > sill ? 0.62 : 1
            return way < head
                ? spring - sill + 2 * half * .pi / 3 * (1 - way / head)
                : (spring - sill) * (1 - way) / max(1 - head, 1e-4)
        }
    }

    static let arcade = Arch(middle: 3, half: 2.14, sill: 7.6, spring: 7.6)
    static let gallery = [1.72, 4.28].map { Arch(middle: $0, half: 1.02, sill: 13.0, spring: 14.5) }
    static let upper = Arch(middle: 3, half: 2.2, sill: 17.4, spring: 20.4, stretch: 1.32)
    static let lower = Arch(middle: 3, half: 1.6, sill: 1.9, spring: 6.5)

    /// The great rose, in a wall across the nave with an arch under it to fly through: how high its middle is, its
    /// radius, and where along the nave the face of that wall and the glass in it are.
    static let rose = (middle: Float(20.7), radius: Float(4), face: Float(-0.45), glass: Float(0.15))
    static let passage = Arch(middle: 0, half: 4.7, sill: 7.6, spring: 7.6)

    /// How high a pointed vault is over a place that is `t` of the way from its middle to the wall.
    static func pointed(_ t: Float) -> Float {
        let far = 1 + min(max(t, 0), 1)
        return max(4 - far * far, 0).squareRoot() / 1.7320508
    }

    /// The ceiling of the nave: two pointed vaults that go through each other, one along it and one across.
    static func ceiling(x: Float, z: Float) -> Float {
        spring + rise * pointed(min(abs(x) / wide, abs(z - bay / 2) / (bay / 2)))
    }

    private(set) var corners: [Corner] = []
    private(set) var indices: [UInt32] = []
    /// The indices from here on are the floor.
    private(set) var floorStart = 0
    private let fineness: Float
    /// Whether what is built stands across the nave. Then x and z change places.
    private var isAcross = false

    /// The wall with the great rose. It stands on two piers, and all of it is in one piece.
    static func screen() -> CathedralStone {
        var stone = CathedralStone(empty: ())
        stone.isAcross = true
        stone.roseWall()
        stone.floorStart = stone.indices.count
        return stone
    }

    private init(empty: Void) { fineness = 1 }

    /// 1 is what stands next to the camera. Far away a third of the triangles does.
    init(fineness: Float = 1) {
        self.fineness = fineness
        piers()
        shafts()
        arches()
        openings()
        courses()
        vault()
        ribs()
        aisle()
        floorStart = indices.count
        floor()
    }

    // MARK: - Surfaces

    private func steps(_ count: Int, atLeast least: Int = 1) -> Int {
        max(Int((Float(count) * fineness).rounded(.up)), least)
    }

    /// What a surface is like beside where it is.
    private struct Skin {
        /// A way from a place to the air, roughly, because a triangle has two sides.
        var toward: (SIMD3<Float>) -> SIMD3<Float>
        /// Where in the pattern of the masonry a place is. Without one the courses lie level.
        var cut: ((Float, Float, SIMD3<Float>) -> SIMD2<Float>)?
        var shade: (Float, Float) -> Float = { _, _ in 1 }
        var folded: ((Float, Float) -> SIMD3<Float>)?
    }

    /// A grid of triangles over a surface that is given as a function of two numbers from 0 to 1.
    private mutating func surface(
        _ across: Int, _ along: Int, _ skin: Skin, _ at: (Float, Float) -> SIMD3<Float>
    ) {
        let first = UInt32(corners.count)
        func length(_ way: (Float) -> SIMD3<Float>) -> Float {
            (0..<8).reduce(0) { $0 + simd_distance(way(Float($1) / 8), way(Float($1 + 1) / 8)) }
        }
        let thirds: [Float] = [0, 0.5, 1]
        let broad = min(
            thirds.map { t in length { at($0, t) } }.max()!, thirds.map { s in length { at(s, $0) } }.max()!)
        func way(_ s: Float, _ t: Float) -> SIMD3<Float>? {
            let e: Float = 0.004
            let way = simd_cross(
                at(min(s + e, 1), t) - at(max(s - e, 0), t), at(s, min(t + e, 1)) - at(s, max(t - e, 0)))
            return simd_length(way) > 1e-9 ? simd_normalize(way) : nil
        }
        // One answer for all of the surface. Many a molding turns back into the wall at its edge, where the way to
        // the air is behind it, and a normal that is turned over there is a line of light in the shadow.
        let agrees = (0...across).flatMap { i in (0...along).map { (i, $0) } }.reduce(Float(0)) {
            sum, corner in
            let (s, t) = (Float(corner.0) / Float(across), Float(corner.1) / Float(along))
            return sum + (way(s, t).map { simd_dot($0, simd_normalize(skin.toward(at(s, t)))) } ?? 0)
        }
        for j in 0...along {
            for i in 0...across {
                let (s, t) = (Float(i) / Float(across), Float(j) / Float(along))
                let place = at(s, t)
                let normal = way(s, t).map { agrees < 0 ? -$0 : $0 } ?? simd_normalize(skin.toward(place))
                let uv = skin.cut?(s, t, place) ?? Self.cut(place, normal)
                let fold = skin.folded.map { $0(s, t) - place } ?? .zero
                var corner = Corner(
                    x: place.x, y: place.y, z: place.z, nx: normal.x, ny: normal.y, nz: normal.z, u: uv.x,
                    v: uv.y, fx: fold.x, fy: fold.y, fz: fold.z, shade: skin.shade(s, t), broad: broad)
                if isAcross {
                    (corner.x, corner.z, corner.nx, corner.nz) = (corner.z, corner.x, corner.nz, corner.nx)
                }
                corners.append(corner)
            }
        }
        // Clockwise as seen from the air. The back of the stone isn't drawn, because the light on it would show along
        // the outline of every ledge as a row of dots.
        let row = UInt32(across + 1)
        let isTurned = (agrees < 0) != isAcross
        for j in 0..<UInt32(along) {
            for i in 0..<UInt32(across) {
                let corner = first + j * row + i
                let (a, b, c, d) = (corner, corner + 1, corner + row, corner + row + 1)
                indices += isTurned ? [a, c, b, b, c, d] : [a, b, c, b, d, c]
            }
        }
    }

    /// Masonry in courses lies level, whichever way the wall faces.
    private static func cut(_ place: SIMD3<Float>, _ normal: SIMD3<Float>) -> SIMD2<Float> {
        let size = abs(normal)
        if size.y > max(size.x, size.z) { return [place.z, place.x] }
        return size.x > size.z ? [place.z, place.y] : [place.x, place.y]
    }

    // MARK: - Moldings

    /// The section of a molding, in pieces that are smooth by themselves. x goes into the wall and y away
    /// from the opening.
    private struct Molding {
        enum Piece {
            case line(SIMD2<Float>, SIMD2<Float>)
            /// Middle, radius, and the angles where it begins and ends.
            case roll(SIMD2<Float>, Float, Float, Float)

            func at(_ t: Float) -> SIMD2<Float> {
                switch self {
                case .line(let a, let b): return t == 1 ? b : a + (b - a) * t
                case .roll(let middle, let radius, let from, let to):
                    let angle = simd_mix(from, to, t) * .pi / 180
                    return middle + radius * SIMD2(cos(angle), sin(angle))
                }
            }
            /// The same without the end of a roll that goes up again, for a surface that has only one side.
            func falling(_ t: Float) -> SIMD2<Float> {
                guard case .roll(let middle, let radius, let from, let to) = self else { return at(t) }
                let angle = min(simd_mix(from, to, t), 270) * .pi / 180
                return middle + radius * SIMD2(cos(angle), sin(angle))
            }
            var steps: Int {
                switch self {
                case .line: 1
                case .roll(_, _, let from, let to): Int((abs(to - from) / 32).rounded(.up))
                }
            }
        }
        let pieces: [Piece]

        /// Joins the pieces where one doesn't begin where the last one ended, or one would see through the
        /// wall. `from` and `to` are where the molding meets what is next to it. Between two that almost meet it
        /// moves the end of a line, because a strip of a few millimeters would be a row of dots.
        init(from: SIMD2<Float>? = nil, to: SIMD2<Float>? = nil, _ parts: [Piece]) {
            var pieces: [Piece] = []
            var end = from
            for part in parts {
                var part = part
                if let end, simd_distance(end, part.at(0)) > 1e-4 {
                    let isClose = simd_distance(end, part.at(0)) < 0.04
                    if isClose, case .line(_, let to) = part {
                        part = .line(end, to)
                    } else if isClose, case .line(let from, _) = pieces.last {
                        pieces[pieces.count - 1] = .line(from, part.at(0))
                    } else {
                        pieces.append(.line(end, part.at(0)))
                    }
                }
                pieces.append(part)
                end = part.at(1)
            }
            if let end, let to, simd_distance(end, to) > 1e-4 { pieces.append(.line(end, to)) }
            self.pieces = pieces
        }

        /// How far each piece is from the first one, along the section.
        var starts: [Float] {
            var way: Float = 0
            return pieces.map { piece in
                defer {
                    way += (0..<8).reduce(0) {
                        $0 + simd_distance(piece.at(Float($1) / 8), piece.at(Float($1 + 1) / 8))
                    }
                }
                return way
            }
        }

        /// How much a point of it sees of the half circle in front of it.
        func openness(_ piece: Int, _ t: Float, air: SIMD2<Float>) -> Float {
            let from = pieces[piece].at(t) + 0.012 * simd_normalize(air - pieces[piece].at(t))
            let edges = pieces.flatMap { piece in
                (0..<4).map { (piece.at(Float($0) / 4), piece.at(Float($0 + 1) / 4)) }
            }
            var open = 0
            let rays = 24
            for ray in 0..<rays {
                let angle = 2 * Float.pi * (Float(ray) + 0.5) / Float(rays)
                let way = SIMD2(cos(angle), sin(angle))
                let isBlocked = edges.contains { a, b in
                    let edge = b - a, toEdge = a - from
                    let cross = way.x * edge.y - way.y * edge.x
                    guard abs(cross) > 1e-6 else { return false }
                    let distance = (toEdge.x * edge.y - toEdge.y * edge.x) / cross
                    let place = (toEdge.x * way.y - toEdge.y * way.x) / cross
                    return distance > 0 && distance < 0.8 && place >= 0 && place <= 1
                }
                if !isBlocked { open += 1 }
            }
            return min(Float(open) / Float(rays) * 1.6, 1)
        }
    }

    /// Draws a molding along both sides of an arch in a wall at `x`. `foot` is how far it goes on below the sill.
    /// What of it stands in front of the wall is closed there, or one would look up into it and out of the church.
    private mutating func molding(
        _ molding: Molding, around arch: Arch, x: Float, foot: Float = 0, count: Int
    ) {
        let starts = molding.starts
        var arch = arch
        arch.sill -= foot
        for (index, piece) in molding.pieces.enumerated() {
            let length = simd_distance(piece.at(0), piece.at(0.5)) + simd_distance(piece.at(0.5), piece.at(1))
            let across = steps(piece.steps)
            let open = (0...across).map {
                molding.openness(index, Float($0) / Float(across), air: [-0.6, -0.6])
            }
            for side in [Float(-1), 1] {
                surface(
                    across, steps(count, atLeast: 5),
                    Skin(
                        toward: { place in
                            let q = piece.at(0.5)
                            let middle = SIMD3(
                                x + q.x - 0.5, min(place.y, arch.spring + 0.3 * arch.half), arch.middle)
                            return simd_normalize(middle - place) + SIMD3(-0.6, 0, 0)
                        },
                        // The stones of an arch lie across it.
                        cut: { s, t, _ in [starts[index] + s * length, arch.way(up: t)] },
                        shade: { s, _ in open[Int((s * Float(across)).rounded())] })
                ) { s, t in
                    let q = piece.at(s)
                    let edge = arch.edge(t, side, out: q.y)
                    return [x + q.x, edge.y, edge.x]
                }
                guard foot > 0, (0...across).contains(where: { piece.at(Float($0) / Float(across)).x < 0 })
                else {
                    continue
                }
                surface(across, 1, Skin(toward: { _ in [0, -1, 0] }, shade: { _, _ in 0.6 })) { s, t in
                    let q = piece.falling(s)
                    return [
                        x + simd_mix(q.x, max(q.x, 0.03), t), arch.sill,
                        arch.middle + side * (arch.half + q.y),
                    ]
                }
            }
        }
    }

    /// The flat wall from an arch, `out` away from its edge, to the rectangle around it. Beside a window it goes on
    /// below the sill as far as the molding does. Where it would only touch the wall under it, there are pinholes.
    private mutating func panel(
        _ arch: Arch, out: Float, x: Float, foot: Float = 0, from z0: Float, to z1: Float, bottom: Float,
        top: Float, count: Int
    ) {
        let air = { (_: SIMD3<Float>) in SIMD3<Float>(-1, 0, 0) }
        let peak = arch.edge(0, 1, out: out).y
        var beside = arch
        beside.sill -= foot
        for side in [Float(-1), 1] {
            let end = side < 0 ? z0 : z1
            // As many steps as the molding has, so there is no gap between them.
            surface(steps(3), steps(count, atLeast: 5), Skin(toward: air)) { s, t in
                let edge = beside.edge(t, side, out: out)
                return [x, edge.y, simd_mix(edge.x, end, s)]
            }
            surface(steps(3), 1, Skin(toward: air)) { s, t in
                [x, simd_mix(peak, top, t), simd_mix(arch.middle, end, s)]
            }
        }
        if bottom < arch.sill {
            surface(steps(6), 1, Skin(toward: air)) { s, t in
                [x, simd_mix(bottom, arch.sill, t), simd_mix(z0, z1, s)]
            }
        }
    }

    // MARK: - From the floor to the vault

    /// Round shafts around a round core, seen from above: how far out the stone reaches at an angle.
    private static func bundle(
        _ angle: Float, core: Float, _ shafts: [(at: Float, away: Float, radius: Float)]
    ) -> Float {
        var reach = core
        for shaft in shafts {
            let turn = angle - shaft.at
            let side = shaft.away * sin(turn)
            guard cos(turn) > 0, abs(side) < shaft.radius else { continue }
            reach = max(
                reach, shaft.away * cos(turn) + (shaft.radius * shaft.radius - side * side).squareRoot())
        }
        return reach
    }

    private static let pier: [(at: Float, away: Float, radius: Float)] =
        (0..<4).map { (Float($0) * .pi / 2, 0.62, 0.27) }
        + (0..<4).map { (Float($0) * .pi / 2 + .pi / 4, 0.70, 0.17) }

    private static func octagon(_ angle: Float) -> Float {
        let part = Float.pi / 4
        let turn = angle - (angle / part).rounded() * part
        return 1 / cos(turn)
    }

    /// A piece of a column from one height to another. `outline` says for a height from 0 to 1 how much of
    /// the bundle there is, how much of an octagon, and how far out.
    private struct Turned {
        let (from, to, rings): (Float, Float, Int)
        let outline: (Float) -> (scale: Float, square: Float, more: Float)

        init(_ from: Float, _ to: Float, _ rings: Int, _ outline: @escaping (Float) -> (Float, Float, Float))
        {
            (self.from, self.to, self.rings, self.outline) = (from, to, rings, outline)
        }
    }

    /// How far a bundle reaches on average, at the angles that it is built for. On the side of the wall, the ones
    /// that stand at a wall have no shafts.
    private static func mean(_ bundle: (Float) -> Float, _ angles: ClosedRange<Float>) -> Float {
        (0..<32).reduce(0) {
            $0 + bundle(simd_mix(angles.lowerBound, angles.upperBound, (Float($1) + 0.5) / 32))
        } / 32
    }

    /// A column out of pieces, from the bottom up, and the ledges where one is wider than the next.
    private mutating func column(
        around axis: SIMD2<Float>, sides: Int, angles: ClosedRange<Float> = 0...(2 * .pi),
        bundle: @escaping (Float) -> Float, _ parts: [Turned]
    ) {
        func angle(_ s: Float) -> Float { simd_mix(angles.lowerBound, angles.upperBound, s) }
        let mean = Self.mean(bundle, angles)
        func reach(_ angle: Float, _ line: (scale: Float, square: Float, more: Float)) -> Float {
            simd_mix(bundle(angle) * line.scale, Self.octagon(angle) * line.scale * mean * 1.25, line.square)
                + line.more
        }
        func hollow(_ s: Float) -> Float {
            // Between the shafts.
            let most = max(bundle(angle(s) - 0.3), bundle(angle(s) + 0.3))
            return min(max(1 - 2.6 * (most - bundle(angle(s))), 0.35), 1)
        }
        func at(_ s: Float, _ y: Float, _ reach: Float) -> SIMD3<Float> {
            [axis.x + reach * cos(angle(s)), y, axis.y + reach * sin(angle(s))]
        }
        for (index, part) in parts.enumerated() {
            surface(
                steps(sides, atLeast: 10), max(steps(part.rings), 1),
                Skin(
                    toward: { [$0.x - axis.x, 0, $0.z - axis.y] },
                    cut: { s, _, place in [s * 2 * .pi * mean, place.y] }, shade: { s, _ in hollow(s) })
            ) { s, t in at(s, simd_mix(part.from, part.to, t), reach(angle(s), part.outline(t))) }
            guard index + 1 < parts.count else { continue }
            let (below, above) = (part.outline(1), parts[index + 1].outline(0))
            let wider = reach(angle(0.5), above) - reach(angle(0.5), below)
            guard abs(wider) > 1e-3 else { continue }
            surface(
                steps(sides, atLeast: 10), 1,
                Skin(
                    toward: { _ in [0, wider > 0 ? -1 : 1, 0] },
                    shade: { s, _ in hollow(s) })
            ) {
                s, t in at(s, part.to, simd_mix(reach(angle(s), below), reach(angle(s), above), t))
            }
        }
    }

    private mutating func piers() {
        let axis = SIMD2(Self.wide + Self.wall / 2, 0)
        let bundle = { (angle: Float) in Self.bundle(angle, core: 0.60, Self.pier) }
        column(
            around: axis, sides: 64, bundle: bundle,
            [
                // The base: a plinth, a slope and two rolls.
                Turned(0, 0.42, 1) { _ in (1, 1, 0.12) },
                Turned(0.42, 0.50, 1) { t in (1, 1 - 0.4 * t, 0.12 - 0.02 * t) },
                Turned(0.50, 0.72, 5) { t in (1, 0.45, 0.02 + 0.09 * sin(.pi * t)) },
                Turned(0.72, 0.92, 4) { t in (1, 0.45 * (1 - t), 0.05 * cos(.pi / 2 * t)) },
                Turned(0.92, 6.55, 5) { _ in (1, 0, 0) },
                // The capital: a ring, a bell that opens from the shafts to eight sides, and the slab on top.
                Turned(6.55, 6.68, 4) { t in (1, 0, 0.06 * sin(.pi * t)) },
                Turned(6.68, 7.28, 6) { t in (1, t * t * (3 - 2 * t), 0.03 + 0.12 * t * t) },
                Turned(7.28, 7.36, 1) { _ in (1, 1, 0.09) },
                Turned(7.36, 7.60, 1) { t in (1, 1, 0.19 + 0.03 * t) },
            ])
        let mean = Self.mean(bundle, 0...(2 * .pi))
        // In as many steps as its sides, or there would be gaps between the two.
        surface(steps(64, atLeast: 10), 1, Skin(toward: { _ in [0, 1, 0] })) { s, t in
            let angle = 2 * .pi * s
            let reach = t * (Self.octagon(angle) * mean * 1.25 + 0.22)
            return [axis.x + reach * cos(angle), 7.60, axis.y + reach * sin(angle)]
        }
    }

    /// Three thin shafts that go on up the wall, and a capital that carries the ribs.
    private mutating func shafts() {
        let axis = SIMD2(Self.wide + 0.05, 0)
        let three: [(at: Float, away: Float, radius: Float)] = [
            (.pi, 0.24, 0.21), (.pi - 0.95, 0.30, 0.13), (.pi + 0.95, 0.30, 0.13),
        ]
        let bundle = { (angle: Float) in Self.bundle(angle, core: 0.20, three) }
        column(
            around: axis, sides: 26, angles: (.pi / 2)...(1.5 * .pi), bundle: bundle,
            [
                Turned(7.6, 7.9, 1) { t in (1, 1 - t, 0.10 * (1 - t)) },
                Turned(7.9, 12.2, 3) { _ in (1, 0, 0) },
                Turned(12.2, 12.5, 4) { t in (1, 0, 0.07 * sin(.pi * t)) },
                Turned(12.5, 16.8, 3) { _ in (1, 0, 0) },
                Turned(16.8, 17.1, 4) { t in (1, 0, 0.07 * sin(.pi * t)) },
                Turned(17.1, 19.25, 2) { _ in (1, 0, 0) },
                Turned(19.25, 19.8, 5) { t in (1, t * t, 0.02 + 0.22 * t * t) },
                Turned(19.8, 20.0, 1) { _ in (1, 1, 0.31) },
            ])
        // Its top, which the ribs stand on.
        let mean = Self.mean(bundle, (.pi / 2)...(1.5 * .pi))
        surface(steps(26, atLeast: 10), 1, Skin(toward: { _ in [0, 1, 0] })) { s, t in
            let angle = Float.pi * (0.5 + s)
            let reach = t * (Self.octagon(angle) * mean * 1.25 + 0.31)
            return [axis.x + reach * cos(angle), 20.0, axis.y + reach * sin(angle)]
        }
    }

    /// The arches between the piers, and the wall over them.
    private mutating func arches() {
        let section = Molding(
            from: [0, 0.75], to: [Self.wall, 0.1],
            [
                .roll([0.02, 0.66], 0.09, 90, 250), .line([0.02, 0.56], [0.12, 0.52]),
                .roll([0.26, 0.38], 0.15, 135, 330), .line([0.40, 0.28], [0.46, 0.20]),
                .roll([0.60, 0.10], 0.13, 150, 300), .line([0.68, 0.0], [0.82, 0.0]),
                .roll([0.90, 0.10], 0.13, 240, 390),
            ])
        molding(section, around: Self.arcade, x: Self.wide, count: 24)
        panel(Self.arcade, out: 0.75, x: Self.wide, from: 0, to: Self.bay, bottom: 7.6, top: 12.3, count: 24)
    }

    /// The gallery over the arches and the windows over that.
    private mutating func openings() {
        let small = Molding(
            from: [0, 0.24],
            [
                .roll([0.02, 0.15], 0.09, 90, 285), .line([0.06, 0.07], [0.20, 0.05]),
                .roll([0.28, 0.05], 0.09, 160, 330), .line([0.36, 0.0], [Self.glass.y - Self.wide, 0.0]),
            ])
        for (index, arch) in Self.gallery.enumerated() {
            molding(small, around: arch, x: Self.wide, foot: Self.below, count: 20)
            panel(
                arch, out: 0.24, x: Self.wide, foot: Self.below, from: Float(index) * Self.bay / 2,
                to: Float(index + 1) * Self.bay / 2, bottom: 12.3, top: 16.9, count: 20)
            sill(arch, out: 0.24, from: Self.wide, to: Self.glass.y)
        }
        let large = Molding(
            from: [0, 0.38],
            [
                .roll([0.0, 0.26], 0.12, 90, 280), .line([0.05, 0.14], [0.22, 0.12]),
                .roll([0.34, 0.10], 0.12, 160, 320), .line([0.44, 0.02], [Self.glass.z - Self.wide, 0.0]),
            ])
        let arch = Self.upper
        molding(large, around: arch, x: Self.wide, foot: Self.below, count: 30)
        sill(arch, out: 0.38, from: Self.wide, to: Self.glass.z)
        // From the window up to the vault, which is a pointed arch as well, and beside it to the shafts.
        for side in [Float(-1), 1] {
            // It ends behind the vault. The steps are those of the molding, down to where the arch begins.
            surface(2, steps(30, atLeast: 5), Skin(toward: { _ in [-1, 0, 0] })) { s, t in
                let edge = arch.edge(t, side, out: 0.38)
                let over = max(Self.ceiling(x: Self.wide, z: edge.x), edge.y) + 0.4
                return [Self.wide, edge.y > arch.spring ? simd_mix(edge.y, over, s) : edge.y, edge.x]
            }
            surface(2, steps(6), Skin(toward: { _ in [-1, 0, 0] })) { s, t in
                [
                    Self.wide, simd_mix(arch.sill - 0.1, arch.spring + 3.6, t),
                    simd_mix(arch.middle + side * (arch.half + 0.375), side < 0 ? 0 : Self.bay, s),
                ]
            }
        }
        surface(steps(6), 1, Skin(toward: { _ in [-1, 0, 0] })) { s, t in
            [Self.wide, simd_mix(16.9, arch.sill, t), s * Self.bay]
        }
    }

    /// An arch from pier to pier, a round window over it, and the wall around both up to the vault.
    private mutating func roseWall() {
        let (rose, passage) = (Self.rose, Self.passage)
        let section = Molding(
            from: [0, 0.75],
            [
                .roll([0.02, 0.66], 0.09, 90, 250), .line([0.02, 0.56], [0.12, 0.52]),
                .roll([0.24, 0.38], 0.14, 135, 330), .line([0.36, 0.28], [0.42, 0.20]),
                .roll([0.56, 0.10], 0.13, 150, 300), .line([0.66, 0.0], [0.90, 0.0]),
            ])
        molding(section, around: passage, x: rose.face, count: 28)
        let ring = Molding(
            from: [0, 0.52],
            [
                .roll([0.0, 0.42], 0.10, 90, 280), .line([0.05, 0.32], [0.16, 0.28]),
                .roll([0.26, 0.20], 0.11, 150, 330), .line([0.36, 0.12], [0.66, 0.0]),
            ])
        let starts = ring.starts
        func around(_ s: Float, _ out: Float, _ depth: Float) -> SIMD3<Float> {
            let angle = 2 * .pi * s
            return [
                rose.face + depth, rose.middle + (rose.radius + out) * sin(angle),
                (rose.radius + out) * cos(angle),
            ]
        }
        for (index, piece) in ring.pieces.enumerated() {
            let open = ring.openness(index, 0.5, air: [-0.6, -0.6])
            surface(
                96, piece.steps,
                Skin(
                    toward: { simd_normalize([0, rose.middle, 0] - $0) + [-0.6, 0, 0] },
                    cut: { s, t, _ in [starts[index] + t * 0.2, s * 2 * .pi * rose.radius] },
                    shade: { _, _ in open })
            ) { s, t in around(s, piece.at(t).y, piece.at(t).x) }
        }
        // From the ring outward, until it is behind the vault, behind the walls or under the molding of the arch.
        func isWall(_ across: Float, _ y: Float) -> Bool {
            let foot = passage.half + across
            return across < Self.wide + 0.1 && y > passage.spring
                && y < Self.spring + Self.rise * Self.pointed(across / Self.wide) + 0.35
                && foot * foot + (y - passage.spring) * (y - passage.spring)
                    > (2 * passage.half + 0.66) * (2 * passage.half + 0.66)
        }
        func end(_ s: Float) -> Float {
            var (least, most) = (Float(0.5), Float(14))
            for _ in 0..<16 {
                let place = around(s, (least + most) / 2, 0)
                if isWall(abs(place.z), place.y) {
                    least = (least + most) / 2
                } else {
                    most = (least + most) / 2
                }
            }
            return least
        }
        surface(96, 5, Skin(toward: { _ in [-1, 0, 0] })) { s, t in around(s, simd_mix(0.45, end(s), t), 0) }
    }

    /// Slopes down from the glass to the edge of the wall, and begins a little behind that: in front of it there
    /// would be a bright line, and right on it one could see through. It is wider than the molding, which goes
    /// `out` from the edge of the window.
    private mutating func sill(_ arch: Arch, out: Float, from wall: Float, to glass: Float) {
        surface(steps(4), 1, Skin(toward: { _ in [-0.3, 1, 0] })) { s, t in
            [
                simd_mix(wall + 0.004, glass, t), arch.sill - 0.02 + 0.24 * t,
                arch.middle + (2 * s - 1) * (arch.half + out + 0.1),
            ]
        }
    }

    /// Two bands of stone along the wall, which cast a line of shadow.
    private mutating func courses() {
        let band = Molding([
            .line([0.02, 0.24], [-0.16, 0.12]), .roll([-0.13, 0.05], 0.08, 115, 290),
            .line([-0.10, -0.03], [0.02, -0.14]),
        ])
        for height in [Float(12.3), 16.95] {
            for piece in band.pieces {
                surface(
                    steps(piece.steps), steps(6),
                    Skin(
                        toward: { [-1, $0.y - height, 0] },
                        cut: { s, t, _ in [t * Self.bay, height + s * 0.1] },
                        shade: { _, _ in piece.at(0.5).y < 0 ? 0.55 : 1 })
                ) { s, t in
                    let q = piece.at(s)
                    return [Self.wide + q.x, height + q.y, t * Self.bay]
                }
            }
        }
    }

    // MARK: - The vault

    /// A vault between two walls: what is in between its ribs. `at` turns a place on it, from 0 in the middle
    /// to 1 at the wall and from 0 at one pier to 1 at the next, into one in the church. `length` is how long
    /// it is from the crown down to where it begins, and `middle` a place under it.
    private mutating func webs(
        length: Float, over middle: SIMD3<Float>, _ at: (Float, Float, Float) -> SIMD3<Float>
    ) {
        // Even steps of the angle, because the arch is steep where it begins.
        func reach(_ s: Float) -> Float { 2 * cos(s * .pi / 3) - 1 }
        for half in [Float(-1), 1] {
            // The courses lie level, along either vault.
            surface(
                steps(8, atLeast: 4), steps(12, atLeast: 5),
                Skin(toward: { middle - $0 }, cut: { [$2.x, $1 * length] })
            ) { s, t in
                let here = reach(t)
                return at(simd_mix(here, 1, s), 0.5 + half * 0.5 * here, Self.pointed(here))
            }
            surface(
                steps(8, atLeast: 4), steps(12, atLeast: 5),
                Skin(toward: { middle - $0 }, cut: { [$2.z, $1 * length] })
            ) { s, t in
                let here = reach(t)
                return at(here, 0.5 + half * 0.5 * simd_mix(here, 1, s), Self.pointed(here))
            }
        }
    }

    private mutating func vault() {
        webs(length: 8.6, over: [0, Self.spring - 8, Self.bay / 2]) { x, z, height in
            [x * Self.wide, Self.spring + Self.rise * height, z * Self.bay]
        }
    }

    /// A rib under the vault, from one place in the plan to another.
    private mutating func rib(
        from a: SIMD2<Float>, to b: SIMD2<Float>, foldedTo c: SIMD2<Float>? = nil, _ section: Molding,
        count: Int
    ) {
        func place(_ t: Float, _ q: SIMD2<Float>, _ end: SIMD2<Float>) -> SIMD3<Float> {
            // Even steps of the angle here as well.
            func over(_ t: Float) -> SIMD3<Float> {
                let way = 1 - (2 * cos((1 - t) * .pi / 3) - 1)
                let plan = simd_mix(a, end, SIMD2(repeating: way))
                // An arch of its own, which comes down to the capital. The vault is still a meter up there,
                // because it goes on to the wall.
                let far = min(abs(plan.x) / Self.foot, abs(plan.y - Self.bay / 2) / (Self.bay / 2 - 0.02))
                return [plan.x, Self.spring + Self.rise * Self.pointed(far), plan.y]
            }
            let ahead = over(min(t + 0.01, 1)) - over(max(t - 0.01, 0))
            let line = simd_normalize(SIMD3(end.x - a.x, 0, end.y - a.y))
            let across = SIMD3(-line.z, 0, line.x)
            var down = simd_normalize(simd_cross(ahead, across))
            if down.y > 0 { down = -down }
            return over(t) + across * q.x + down * q.y
        }
        let starts = section.starts
        for (index, piece) in section.pieces.enumerated() {
            surface(
                steps(piece.steps), steps(count, atLeast: 6),
                Skin(
                    toward: { point in
                        // Away from the line in the middle of the rib.
                        let line = simd_normalize(b - a)
                        let off = simd_dot(SIMD2(point.x, point.z) - a, SIMD2(-line.y, line.x))
                        return SIMD3(-line.y * off, 0, line.x * off) * 6 + SIMD3(-0.15 * point.x, -1, 0)
                    },
                    cut: { s, t, _ in [starts[index] + s * 0.2, t * 9] },
                    shade: { s, _ in piece.at(s).y < 0.12 ? 0.6 : 1 },
                    // On top of the other rib, two kinds of light would fight for every pixel.
                    folded: c.map { end in { s, t in place(t, piece.at(s) * 0.85, end) } })
            ) { s, t in place(t, piece.at(s), b) }
        }
    }

    private mutating func ribs() {
        func section(_ wide: Float, _ deep: Float) -> Molding {
            let roll = wide * 0.62
            return Molding([
                .line([-wide, -0.05], [-wide, deep * 0.45]),
                .line([-wide, deep * 0.45], [-roll, deep - roll * 0.8]),
                .roll([0, deep - roll * 0.4], roll, 180 + 24, -24),
                .line([roll, deep - roll * 0.8], [wide, deep * 0.45]),
                .line([wide, deep * 0.45], [wide, -0.05]),
            ])
        }
        let (foot, end, middle) = (Self.foot, Self.bay, Self.bay / 2)
        let (strong, slim, ridge) = (section(0.30, 0.52), section(0.17, 0.34), section(0.13, 0.24))
        // Across the nave from pier to pier.
        rib(from: [foot, 0], to: [0, 0], strong, count: 22)
        for near in [true, false] {
            func plan(_ x: Float, _ z: Float) -> SIMD2<Float> { [x, near ? z : end - z] }
            let pier = plan(foot, 0.02)
            let crossing = plan(0, middle)
            rib(from: pier, to: crossing, slim, count: 20)
            // These are inside that one until the vault unfolds.
            for part in [Float(1), 2] {
                rib(from: pier, to: plan(0, middle * part / 3), foldedTo: crossing, slim, count: 18)
                rib(from: pier, to: plan(Self.wide * part / 3, middle), foldedTo: crossing, slim, count: 18)
            }
        }
        // Along the crown, and from it to the windows.
        for near in [true, false] {
            straight([0, near ? 0 : middle], [0, near ? middle : end], ridge)
        }
        straight([0, middle], [Self.wide, middle], ridge)
        // Where ribs meet there is a boss.
        for z in [Float(0), middle / 3, 2 * middle / 3, middle, end - 2 * middle / 3, end - middle / 3] {
            boss([0, z], radius: z == middle ? 0.46 : z == 0 ? 0.34 : 0.25)
        }
        for part in [Float(1), 2] { boss([Self.wide * part / 3, middle], radius: 0.25) }
    }

    /// A rib that lies level at the crown.
    private mutating func straight(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ section: Molding) {
        let line = simd_normalize(b - a)
        for piece in section.pieces {
            surface(
                steps(piece.steps), steps(4),
                Skin(toward: { point in
                    let off = simd_dot(SIMD2(point.x, point.z) - a, SIMD2(-line.y, line.x))
                    return [-line.y * off * 6, -1, line.x * off * 6]
                })
            ) { s, t in
                let (q, plan) = (piece.at(s), simd_mix(a, b, SIMD2(repeating: t)))
                return [plan.x - line.y * q.x, Self.spring + Self.rise - q.y, plan.y + line.x * q.x]
            }
        }
    }

    private mutating func boss(_ plan: SIMD2<Float>, radius: Float) {
        surface(
            steps(12, atLeast: 6), steps(5, atLeast: 2), Skin(toward: { [$0.x - plan.x, -1, $0.z - plan.y] })
        ) {
            s, t in
            let angle = 2 * .pi * s
            // A petal for every eighth of the way around.
            let reach = radius * sin(t * .pi / 2) * (1 + 0.09 * cos(8 * angle) * t)
            let down = 0.10 + radius * (0.9 + 0.15 * cos(8 * angle) * t) * cos(t * .pi / 2)
            return [plan.x + reach * cos(angle), Self.spring + Self.rise - down, plan.y + reach * sin(angle)]
        }
    }

    // MARK: - The aisle and the floor

    private mutating func aisle() {
        let (inner, outer) = (Self.wide + Self.wall, Self.outer)
        let (middle, half) = ((inner + outer) / 2, (outer - inner) / 2)
        for side in [Float(-1), 1] {
            webs(length: 4.6, over: [middle, Self.aisleSpring - 5, Self.bay / 2]) { x, z, height in
                [middle + side * x * half, Self.aisleSpring + Self.aisleRise * height, z * Self.bay]
            }
        }
        let splay = Molding(
            from: [0, 0.72],
            [
                .roll([0.0, 0.62], 0.10, 90, 280), .line([0.05, 0.52], [0.86, 0.06]),
                .line([0.86, 0.06], [0.95, 0.0]),
            ])
        molding(splay, around: Self.lower, x: outer, foot: Self.below, count: 20)
        panel(
            Self.lower, out: 0.72, x: outer, foot: Self.below, from: 0, to: Self.bay, bottom: 0, top: 11.8,
            count: 20)
        sill(Self.lower, out: 0.72, from: outer, to: Self.glass.x)
        let axis = SIMD2(outer + 0.08, 0)
        let bundle = { (angle: Float) in
            Self.bundle(
                angle, core: 0.24, [(.pi, 0.30, 0.24), (.pi - 0.95, 0.34, 0.15), (.pi + 0.95, 0.34, 0.15)])
        }
        column(
            around: axis, sides: 18, angles: (.pi / 2)...(1.5 * .pi), bundle: bundle,
            [
                Turned(0, 0.7, 1) { _ in (1, 1, 0.14) },
                Turned(0.7, 6.9, 3) { _ in (1, 0, 0) },
                Turned(6.9, 7.45, 4) { t in (1, t * t, 0.02 + 0.10 * t * t) },
                Turned(7.45, 7.6, 1) { _ in (1, 1, 0.16) },
            ])
    }

    private mutating func floor() {
        surface(
            steps(12), steps(8),
            Skin(toward: { _ in [0, 1, 0] }, cut: { _, _, place in [place.x, place.z] })
        ) {
            s, t in
            // On under the wall of the aisle.
            [s * (Self.outer + 0.2), 0, t * Self.bay]
        }
    }
}
