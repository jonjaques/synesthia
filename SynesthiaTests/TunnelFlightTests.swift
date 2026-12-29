import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the half of the tunnel that has a right answer: where the flight
/// is after any length of time, that the rock is there by the time the wall
/// needs it, and that the pieces the wall is cut into fit together. How the
/// rock looks is the shaders' business.
@MainActor
@Suite(.takesTurns)
struct TunnelFlightTests {

    private func uniforms(
        time: Float = 0, dt: Float = 1.0 / 60, speed: Float = 1, twist: Float = 1, bend: Float = 1
    ) -> VizUniforms {
        var u = VizUniforms()
        u.time = time
        u.dt = dt
        u.speed = speed
        u.setParameter(TunnelVisualizer.Opt.twist, to: twist)
        u.setParameter(TunnelVisualizer.Opt.bend, to: bend)
        return u
    }

    /// Where the camera is along the rock.
    private func place(_ frame: TunnelFlight.Frame) -> Double {
        Double(frame.row) / TunnelFlight.rowsPerUnit - Double(frame.start)
    }

    /// How far a wrapped value moved, taking the short way around.
    private func moved(_ from: Double, _ to: Double, period: Double) -> Double {
        (to - from).remainder(dividingBy: period)
    }

    private struct Phase {
        var value: KeyPath<TunnelFlight.Frame, Float>
        var period: Double
        /// How fast it turns, per unit flown and per second.
        var flown = 0.0
        var clock = 0.0
    }

    /// Every phase the shaders are handed, except the spiral's, which the
    /// Twist slider also turns.
    private let phases = [
        Phase(value: \.sway.x, period: 2 * .pi, flown: 0.31),
        Phase(value: \.sway.y, period: 2 * .pi, flown: 0.17),
        Phase(value: \.sway.z, period: 2 * .pi, flown: 0.23),
        Phase(value: \.sway.w, period: 2 * .pi, flown: 0.13),
        Phase(value: \.ring, period: 1, flown: 0.10),
        Phase(value: \.rib, period: 1, flown: 0.9),
        Phase(value: \.twinkle, period: 2 * .pi, flown: 3, clock: 12),
        Phase(value: \.glitter, period: 64, flown: 13, clock: 0.6),
        Phase(value: \.steam, period: 64, flown: 0.9, clock: -0.30),
        Phase(value: \.hue, period: 1, clock: 0.01),
        Phase(value: \.steamHue, period: 1, clock: 0.008),
    ]

    /// How open the bore is where the camera is, the way `tunnelRows` in
    /// Tunnel.metal reads it off the knots.
    private func breathing(_ frame: TunnelFlight.Frame) -> Float {
        let knot = Int(frame.cavernPhase)
        let along = frame.cavernPhase - Float(knot)
        return simd_mix(frame.cavern[knot], frame.cavern[knot + 1], along * along * (3 - 2 * along))
    }

    // MARK: - The flight

    /// A day in, the cave has to stream past as evenly as in the first second.
    /// Speed 1 is 2.2 units a second, so this flies 22 units: over a few
    /// periods of most phases, and past a knot of the bore's breathing.
    @Test(arguments: [0, 86_400, 1_000_000] as [Float])
    func everyFrameMovesByTheSameAmount(start: Float) {
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: start))
        var last = flight.frame(uniforms: uniforms())
        for _ in 0..<600 {
            flight.advance(uniforms: uniforms())
            let frame = flight.frame(uniforms: uniforms())
            let flown = 2.2 / 60
            #expect(abs(place(frame) - place(last) - flown) < 1e-5)
            for phase in phases {
                let step = moved(
                    Double(last[keyPath: phase.value]), Double(frame[keyPath: phase.value]),
                    period: phase.period)
                #expect(abs(step - phase.flown * flown - phase.clock / 60) < 2e-5)
                #expect(
                    frame[keyPath: phase.value] >= 0 && Double(frame[keyPath: phase.value]) < phase.period)
            }
            let spin = moved(Double(last.spin), Double(frame.spin), period: 2 * .pi)
            #expect(abs(spin - (1.5 / 60 - 0.4 * flown)) < 2e-5)
            #expect(simd_length(frame.forward - last.forward) < 0.02)
            #expect(simd_length(frame.right - last.right) < 0.02)
            #expect(abs(breathing(frame) - breathing(last)) < 0.01)
            last = frame
        }
    }

    /// The app switches visualizers in the middle of a session, and the flight
    /// takes up wherever the clock is.
    @Test func theFirstFrameIsWhereTheClockSays() {
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: 40, speed: 1.5))
        let frame = flight.frame(uniforms: uniforms())
        #expect(abs(place(frame) - 40 * 1.5 * 2.2) < 1e-5)
    }

    /// Speed and Twist are rates, so dragging them must not teleport anything.
    @Test func changingARateMovesNothingByItself() {
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: 5_000))
        let before = flight.frame(uniforms: uniforms())
        let fast = uniforms(dt: 0, speed: 3, twist: 3)
        flight.advance(uniforms: fast)
        let after = flight.frame(uniforms: fast)
        #expect(after.row == before.row)
        #expect(after.start == before.start)
        #expect(after.spin == before.spin)
        #expect(after.right == before.right)
        for phase in phases { #expect(after[keyPath: phase.value] == before[keyPath: phase.value]) }

        flight.advance(uniforms: uniforms(speed: 3))
        let next = flight.frame(uniforms: uniforms())
        #expect(abs(place(next) - place(after) - 3 * 2.2 / 60) < 1e-5)
    }

    /// A beat makes the flight faster for a moment. It used to put the camera ahead in one frame and then let it slide
    /// back, which looked like a hiccup.
    @Test func aBeatSpeedsTheFlightUpAndNeverTurnsItAround() {
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: 100))
        var (last, steps) = (place(flight.frame(uniforms: uniforms())), [] as [Double])
        for frame in 0..<120 {
            var u = uniforms()
            u.beat = exp(-7 * Float(frame % 30) / 60)
            flight.advance(uniforms: u)
            let now = place(flight.frame(uniforms: u))
            steps.append(now - last)
            last = now
        }
        #expect(steps.allSatisfy { $0 > 2.2 / 60 && $0 < 3 * 2.2 / 60 })
        for beat in stride(from: 0, to: 120, by: 30) {
            #expect(steps[beat] > 2 * steps[beat + 29])
            for frame in beat..<beat + 29 { #expect(steps[frame + 1] < steps[frame] + 1e-4) }
        }
    }

    /// The bore bends along `tunnelCenter` in Tunnel.metal, transcribed here by
    /// hand, and the camera flies along `TunnelFlight.center`. If the two came
    /// apart, it would fly off center or through the rock.
    @Test(arguments: [0, 1, 2] as [Float])
    func theCameraStaysInTheMiddleOfTheBore(bend: Float) {
        func middle(_ z: Float, _ frame: TunnelFlight.Frame) -> SIMD2<Float> {
            let s = sin(frame.sway + z * SIMD4(0.31, 0.17, 0.23, 0.13))
            return SIMD2(s.x + 0.6 * s.y, s.z + 0.6 * s.w) * 0.55 * bend - frame.eye
        }
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: 100))
        for _ in 0..<600 {
            flight.advance(uniforms: uniforms())
            var u = uniforms(bend: bend)
            u.beat = 0.5  // a beat moves the camera along the bore, not out of it
            let frame = flight.frame(uniforms: u)
            #expect(simd_length(middle(0, frame)) < 1e-5)
            // It looks at the middle of the bore two units ahead.
            let ahead = frame.forward * (2 / frame.forward.z)
            #expect(simd_distance(SIMD2(ahead.x, ahead.y), middle(2, frame)) < 1e-5)
        }
    }

    /// The wall may only move over the rock by whole texels of its coarsest
    /// level, or the crags crawl. That leaves its start up to one such move
    /// further behind the camera than it has to be.
    @Test func theWallMovesOverTheRockInSteps() {
        var flight = TunnelFlight()
        flight.advance(uniforms: uniforms(time: 20))
        for _ in 0..<2_000 {
            flight.advance(uniforms: uniforms())
            let frame = flight.frame(uniforms: uniforms())
            #expect(frame.row % 8 == 0)
            #expect(Double(frame.start) <= -TunnelFlight.behind + 1e-6)
            #expect(Double(frame.start) > -TunnelFlight.behind - 8 / 76.8 - 1e-6)
        }
    }

    // MARK: - The rock

    /// What a row of a rock texture holds.
    private struct Carving: Equatable {
        var row: Int
        var ripple: Float
    }

    /// Whatever the flight does, every row of rock that the wall reads must have
    /// been carved for the current Ripple by then, and not been written over
    /// since. This plays the textures and leaves it to `TunnelRock` to fill them.
    @Test func theRockIsThereWhenTheWallNeedsIt() {
        // The rows `tunnelRows` in Tunnel.metal reads at each mip level,
        // transcribed by hand and counted from the row the wall starts at.
        let reads = TunnelVisualizer.sections.dropLast().map { section in
            let texel = Double(1 << section.shift)
            let rows = (section.first..<section.first + section.rows).flatMap { index in
                let y = (Double(index) + 0.5) * texel
                let depth = y - 0.5 * min(max(y - 32, 0), 192) + max(y - 560, 0)
                let above = Int((depth / texel - 0.5).rounded(.down))
                return [above, above + 1]
            }
            return Set(rows)
        }

        // The wall starts at a multiple of eight rows. First a flight at normal
        // speed, from the very beginning and many times around the textures…
        var starts = Array(stride(from: -8, to: 4_000, by: 8))
        // …then back to rock that has been written over since…
        starts += [3_704, 3_712]
        // …a window that is put away for a while and comes back, and a few steps the wrong way, which nothing does now…
        for start in stride(from: 4_000, to: 6_000, by: 200) {
            starts += [start, start + 32, start + 24, start + 16, start + 8, start + 8, start + 48]
        }
        // …top speed at a crawling frame rate, and somewhere else altogether.
        starts += stride(from: 6_000, to: 12_000, by: 104)
        starts += [170_000_000, 170_000_008, 80, 88, 80]

        var rock = TunnelRock()
        let ring = TunnelRock.ring
        #expect(ring.nonzeroBitCount == 1)
        var textures = reads.map { _ in [Carving?](repeating: nil, count: ring) }
        for (index, start) in starts.enumerated() {
            // now and then someone drags the Ripple slider
            let ripple: Float = index % 90 < 85 ? 1 : 1 + Float(index % 90) / 100
            for patch in rock.patches(at: start, ripple: ripple) {
                #expect(patch.rows <= ring)
                for row in Int(patch.first)..<Int(patch.first) + Int(patch.rows) {
                    textures[Int(patch.shift)][row & (ring - 1)] = Carving(row: row, ripple: patch.ripple)
                }
            }
            for (level, rows) in reads.enumerated() {
                let missing = rows.map { (start >> level) + $0 }.filter {
                    textures[level][$0 & (ring - 1)] != Carving(row: $0, ripple: ripple)
                }
                #expect(missing.isEmpty, "level \(level) of a wall that starts at \(start)")
            }
        }
    }

    /// Carving is the most expensive thing the tunnel does, which is why it
    /// carves more than it needs and then rests.
    @Test func aSteadyFlightSeldomCarves() {
        var flight = TunnelFlight()
        var rock = TunnelRock()
        var busy = 0
        for _ in 0..<1_200 {
            flight.advance(uniforms: uniforms())
            let row = Int(flight.frame(uniforms: uniforms()).row)
            if !rock.patches(at: row, ripple: 1).isEmpty { busy += 1 }
        }
        #expect(busy < 1_200 / 16)
    }

    // MARK: - Layout

    /// Hand-transcribed from the structs of the same names in Tunnel.metal,
    /// for the same reason as `optionSlotsMatchTheShaderConstants`: restating
    /// the Swift side against itself would assert nothing.
    @Test func layoutsMatchTheShaderStructs() {
        typealias Frame = TunnelFlight.Frame
        #expect(MemoryLayout<Frame>.stride == 144)
        #expect(MemoryLayout<Frame>.offset(of: \.right) == 0)
        #expect(MemoryLayout<Frame>.offset(of: \.up) == 16)
        #expect(MemoryLayout<Frame>.offset(of: \.forward) == 32)
        #expect(MemoryLayout<Frame>.offset(of: \.sway) == 48)
        #expect(MemoryLayout<Frame>.offset(of: \.cavern) == 64)
        #expect(MemoryLayout<Frame>.offset(of: \.eye) == 80)
        #expect(MemoryLayout<Frame>.offset(of: \.cavernPhase) == 88)
        #expect(MemoryLayout<Frame>.offset(of: \.start) == 92)
        #expect(MemoryLayout<Frame>.offset(of: \.spin) == 96)
        #expect(MemoryLayout<Frame>.offset(of: \.ring) == 100)
        #expect(MemoryLayout<Frame>.offset(of: \.rib) == 104)
        #expect(MemoryLayout<Frame>.offset(of: \.twinkle) == 108)
        #expect(MemoryLayout<Frame>.offset(of: \.glitter) == 112)
        #expect(MemoryLayout<Frame>.offset(of: \.steam) == 116)
        #expect(MemoryLayout<Frame>.offset(of: \.hue) == 120)
        #expect(MemoryLayout<Frame>.offset(of: \.steamHue) == 124)
        #expect(MemoryLayout<Frame>.offset(of: \.row) == 128)

        typealias Section = TunnelVisualizer.Section
        #expect(MemoryLayout<Section>.stride == 20)
        #expect(MemoryLayout<Section>.offset(of: \.shift) == 0)
        #expect(MemoryLayout<Section>.offset(of: \.first) == 4)
        #expect(MemoryLayout<Section>.offset(of: \.rows) == 8)
        #expect(MemoryLayout<Section>.offset(of: \.column) == 12)
        #expect(MemoryLayout<Section>.offset(of: \.row) == 16)

        typealias Patch = TunnelRock.Patch
        #expect(MemoryLayout<Patch>.stride == 16)
        #expect(MemoryLayout<Patch>.offset(of: \.ripple) == 0)
        #expect(MemoryLayout<Patch>.offset(of: \.shift) == 4)
        #expect(MemoryLayout<Patch>.offset(of: \.first) == 8)
        #expect(MemoryLayout<Patch>.offset(of: \.rows) == 12)

        #expect(TunnelVisualizer.lookStride == 88)
        #expect(TunnelVisualizer.columnStride == 32)
        #expect(TunnelVisualizer.rowStride == 40)
    }

    // MARK: - The wall and its mesh

    @Test func theSectionsShareTheTablesWithoutOverlapping() {
        var column: UInt32 = 0
        var row: UInt32 = 0
        for section in TunnelVisualizer.sections {
            #expect(section.column == column)
            #expect(section.row == row)
            column += UInt32(section.columns)
            row += section.rows
        }
        // the steam map covers the wall from end to end
        let steam = TunnelVisualizer.sections[3]
        #expect(steam.first == 0)
        #expect(Int(steam.rows) << Int(steam.shift) == TunnelVisualizer.rows)
    }

    /// Texels outside a section are never lit, so a triangle that reached past
    /// its section would show whatever the texture's edge is. Filtering reaches
    /// half a texel beyond a vertex.
    @Test func everyTriangleStaysInsideItsSection() {
        let mesh = TunnelMesh()
        #expect(mesh.parts.count == 3)
        #expect(mesh.parts.first?.lowerBound == 0)
        #expect(mesh.parts.last?.upperBound == mesh.indices.count)
        #expect(mesh.indices.allSatisfy { Int($0) < mesh.points.count })

        for (index, part) in mesh.parts.enumerated() {
            if index > 0 { #expect(part.lowerBound == mesh.parts[index - 1].upperBound) }
            let section = TunnelVisualizer.sections[index]
            let texel = Double(1 << section.shift)
            var nearest = Double.infinity
            var farthest = 0.0
            for point in mesh.indices[part].map({ mesh.points[Int($0)] }) {
                // `tunnelVertex` moves a ring with a span back by up to this
                let back = max(Double(point.z) - TunnelFlight.step, 0) / 2
                nearest = min(nearest, Double(point.y) - back)
                farthest = max(farthest, Double(point.y))
            }
            let end = Double(TunnelVisualizer.rows) / texel
            #expect(max(nearest / texel - 0.5, 0) >= Double(section.first))
            #expect(min(farthest / texel + 0.5, end) <= Double(section.first + section.rows))
        }
    }

    /// Holes would show as black specks between the crags. In a closed surface
    /// every edge is run along twice, once in each direction, by the triangles
    /// on either side of it; only the two open ends of the tube are exempt.
    @Test func theMeshIsClosed() {
        let mesh = TunnelMesh()
        // The first and last vertex of a ring are the same place.
        func corner(_ index: UInt16) -> SIMD2<UInt16> {
            let point = mesh.points[Int(index)]
            return SIMD2(point.x % UInt16(TunnelVisualizer.columns), point.y)
        }
        var edges = Set<[SIMD2<UInt16>]>()
        for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
            let corners = (0..<3).map { corner(mesh.indices[triangle + $0]) }
            for side in 0..<3 {
                let edge = [corners[side], corners[(side + 1) % 3]]
                #expect(edges.insert(edge).inserted, "two triangles face opposite ways at \(edge)")
            }
        }
        let ends: Set<UInt16> = [0, UInt16(TunnelVisualizer.rows)]
        let open = edges.filter { !edges.contains([$0[1], $0[0]]) }
        #expect(open.allSatisfy { ends.contains($0[0].y) && $0[0].y == $0[1].y })
    }
}
