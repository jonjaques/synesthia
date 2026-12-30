import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for which way up the shaders of Bars put what `MeterBridge` says, in pictures of 640 × 400.
@MainActor
@Suite(.takesTurns)
struct BarsPictureTests {
    private static let plate = Faceplate(aspect: 1.6, hasDesk: true)

    /// Every picture has a canvas of its own. So the camera and the lights are in the same place in all of
    /// them, and what is different comes from the sound.
    private func picture(of sound: (Stage) -> Void = { _ in }) async throws -> Picture {
        let stage = try await Stage()
        sound(stage)
        return try stage.picture()
    }

    /// A canvas with the machine on it, and a second `MeterBridge` that says where the camera stands.
    private final class Stage {
        private let context: MetalRenderContext
        private let visualizer: any Visualizer
        private let music: MusicTextures
        private var composer = FrameComposer()
        private var bridge = MeterBridge()
        var moment = SongMoment()
        var snapshot = AudioSnapshot()
        var tuning = VisualizerTuning.defaults(for: BarsVisualizer.descriptor)

        init() async throws {
            context = try #require(MetalRenderContext.shared)
            let workshop = VisualizerWorkshop(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer = try #require(
                await workshop.build(BarsVisualizer.descriptor.make, width: 640, height: 400))
            music = try MusicTextures(device: context.device)
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
            moment.sincePulse = 10
        }

        /// A tone in either channel, with so much of the full scale.
        func play(left: Float, right: Float) {
            snapshot.stereo = (0..<AudioSnapshot.stereoCount).map {
                SIMD2(left, right) * sin(2 * .pi * 500 * Float($0) / 48_000)
            }
            let loudness = 20 * log10(max(left, right) / Float(2).squareRoot())
            (snapshot.loudness, snapshot.level) = (loudness, (loudness + 60) / 60)
        }

        /// The picture after half a second of it.
        func picture() throws -> Picture {
            let size = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: 640, height: 400, mipmapped: false)
            size.usage = .renderTarget
            size.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: size))
            var view = MeterBridge.Frame()
            for frame in 0..<30 {
                composer.advance(
                    snapshot: snapshot, moment: moment, time: Float(frame) / 60, dt: 1 / 60,
                    reduceMotion: false, music: music)
                let uniforms = composer.uniforms(
                    tuning: tuning, descriptor: BarsVisualizer.descriptor, resolution: SIMD2(640, 400),
                    sinceBuild: 10)
                view = bridge.advance(uniforms, snapshot, on: BarsPictureTests.plate, now: music.now)
                let commands = try #require(context.queue.makeCommandBuffer())
                visualizer.draw(
                    VisualizerFrame(
                        target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                        snapshot: snapshot, music: music))
                commands.commit()
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
            }
            var bytes = [UInt8](repeating: 0, count: 640 * 400 * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: 640 * 4, from: MTLRegionMake2D(0, 0, 640, 400), mipmapLevel: 0)
            let light = stride(from: 0, to: bytes.count, by: 4).map { Int(bytes[$0..<$0 + 3].max()!) }
            return Picture(light: light, view: view)
        }
    }

    private struct Picture {
        /// The strongest channel of each pixel, from 0 to 255.
        let light: [Int]
        let view: MeterBridge.Frame

        /// The pixel at a place on the front of the machine, or so far above it.
        func pixel(_ x: Float, _ y: Float, _ z: Float = 0) -> (x: Int, y: Int) {
            func way(_ axis: SIMD4<Float>) -> Float {
                simd_dot(
                    SIMD3(x, y, z) - SIMD3(view.eye.x, view.eye.y, view.eye.z), SIMD3(axis.x, axis.y, axis.z))
            }
            let place = SIMD2(way(view.right) * view.right.w, way(view.up) * view.up.w) / way(view.ahead)
            return (Int((place.x * 0.5 + 0.5) * 640), Int((0.5 - place.y * 0.5) * 400))
        }

        /// How much light there is around a place, on 3 × 3 pixels.
        func around(_ x: Float, _ y: Float, _ z: Float = 0) -> Double {
            let at = pixel(x, y, z)
            return Double((0..<9).map { light[(at.y + $0 / 3 - 1) * 640 + at.x + $0 % 3 - 1] }.reduce(0, +))
                / 9
        }

        /// How much more there is than in another one, in a box on the front, all of it or the part that
        /// `isIn` it.
        func gain(
            over other: Picture, in box: Faceplate.Box, where isIn: (SIMD2<Float>) -> Bool = { _ in true }
        ) -> Double {
            var sum = 0
            for index in 0..<1_600 {
                let at = SIMD2(Float(index % 40), Float(index / 40)) / 19.5 - 1
                guard isIn(at) else { continue }
                let place = pixel(box.middle.x + at.x * box.half.x, box.middle.y + at.y * box.half.y)
                sum += abs(light[place.y * 640 + place.x] - other.light[place.y * 640 + place.x])
            }
            return Double(sum) / 1_600
        }
    }

    /// The bass is at the left, and it fills its column from the bottom. The metal gets its light from there
    /// too.
    @Test func aColumnStandsOnItsFoot() async throws {
        func picture(_ loud: Float) async throws -> Picture {
            try await self.picture { stage in
                for (id, value) in [("columns", 8.0), ("segments", 16), ("display", 1)] {
                    stage.tuning.options[id] = value
                }
                stage.snapshot.bands = (0..<64).map { $0 < 8 ? loud : 0 }
            }
        }
        let (dark, lit) = (try await picture(0), try await picture(0.5))
        let (field, display) = (Self.plate.field, Self.plate.display)
        func place(_ column: Int, _ height: Float) -> (Float, Float) {
            // The middle of the segment at so much of the height.
            let row = (height * 16).rounded(.down) + 0.5
            return (
                field.left + 2 * field.half.x * (Float(column) + 0.5) / 8,
                field.bottom + 2 * field.half.y * row / 16
            )
        }
        let (below, above) = (place(0, 0.4), place(0, 0.8))
        #expect(lit.around(below.0, below.1) > 110)
        #expect(lit.around(above.0, above.1) < 60)
        #expect(lit.around(place(7, 0.2).0, place(7, 0.2).1) < 60)
        // On the metal under the glass and over it.
        let (under, over) = (
            Faceplate.Box(below.0, display.bottom - 0.012, 0.05, 0.004),
            Faceplate.Box(below.0, display.top + 0.012, 0.05, 0.004)
        )
        let (near, far) = (lit.gain(over: dark, in: under), lit.gain(over: dark, in: over))
        #expect(near > 4 && near > 1.5 * far, "\(near) under it and \(far) over it")
    }

    /// One picture of a quiet part, half a second after it has come on, and whatever in it has a direction.
    /// The left channel stands at 0 VU and the right one far below, the second beat of a bar is on, and a
    /// Build is halfway through.
    @Test func everythingGoesTheRightWay() async throws {
        let picture = try await picture { stage in
            for (id, value) in [("columns", 8.0), ("segments", 16), ("display", 3)] {
                stage.tuning.options[id] = value
            }
            stage.play(left: 0.5, right: 0.01)
            stage.snapshot.bands = [Float](repeating: 0.9, count: 64)
            (stage.moment.beatInBar, stage.moment.build, stage.moment.toDrop) = (1, 0.5, 8)
        }
        let plate = Self.plate

        // A needle goes to the right as it gets louder. It is dark, and so is its shadow beside it.
        for (meter, isLoud) in zip(plate.meters, [true, false]) {
            func light(_ deflection: Float) -> Double {
                stride(from: deflection - 0.02, through: deflection + 0.06, by: 0.01).map {
                    let (turn, along) = (Engraving.turn * ($0 - 0.5), 0.8 * Engraving.needle)
                    return picture.around(
                        meter.middle.x + meter.half.y * along * sin(turn),
                        meter.middle.y + meter.half.y * (Engraving.pivot + along * cos(turn)), -0.011)
                }.min()!
            }
            let (at, across) = (picture.view.needles[isLoud ? 0 : 1], picture.view.needles[isLoud ? 1 : 0])
            #expect(isLoud ? at > 0.65 : at < 0.35)
            #expect(light(at) < 0.92 * light(across), "\(light(at)) and \(light(across))")
        }

        // The knob points at the word SCROLL, on its upper right. The line on it is dark.
        let knob = plate.knobs[1]
        let around = [Float(-0.62), 0, 0.62].map { turn in
            [Float(0.55), 0.65, 0.75].map {
                picture.around(
                    knob.middle.x + $0 * knob.radius * sin(turn),
                    knob.middle.y + $0 * knob.radius * cos(turn),
                    0.056)
            }.reduce(0, +)
        }
        #expect(around[2] < 0.8 * min(around[0], around[1]), "\(around)")

        // The second lamp is on, and half of the row, from both ends.
        let lamps = (0..<4).map { index in
            picture.around(
                plate.lamps.middle.x + (Float(index) - 1.5) * plate.lamps.pitch, plate.lamps.middle.y)
        }
        #expect(lamps[1] == lamps.max() && lamps[1] > 1.5 * lamps[2] && lamps[2] < 120, "\(lamps)")
        for side in [Float(-1), 1] {
            let row = (0..<MeterBridge.rowLamps).map { index in
                picture.around(
                    plate.row.middle.x + side * plate.rowLamp(index, of: MeterBridge.rowLamps),
                    plate.row.middle.y)
            }
            #expect(row.prefix(6).min()! > 2 * row.suffix(6).max()!, "\(row)")
        }

        // The newest row is at the bottom, where it says NOW, and nothing was heard before it.
        let rows = (0..<16).map { row in
            picture.around(
                plate.field.left + 2 * plate.field.half.x * 2.5 / 8,
                plate.field.bottom + 2 * plate.field.half.y * (Float(row) + 0.5) / 16)
        }
        #expect(rows[0] > 110 && rows.dropFirst(2).max()! < 0.5 * rows[0], "\(rows)")
    }

    /// The Options in the picture, one after the other.
    @Test func theOptionsAreSeen() async throws {
        func picture(_ options: [String: Double] = [:], build: Double = 0) async throws -> Picture {
            try await self.picture { stage in
                for (id, value) in [("columns", 8.0), ("segments", 10), ("display", 1)] {
                    stage.tuning.options[id] = value
                }
                stage.tuning.options.merge(options) { $1 }
                stage.snapshot.bands = [Float](repeating: 0.8, count: 64)
                (stage.snapshot.level, stage.moment.energy) = (0.8, 0.8)
                (stage.moment.build, stage.moment.toDrop) = (build, build > 0 ? 1 : SongMoment.farAway)
            }
        }
        let (field, plate) = (Self.plate.field, Self.plate.plate)
        /// The light along the third column, from a tenth of its height to half of it.
        func column(_ picture: Picture) -> [Double] {
            (0...80).map {
                picture.around(
                    field.left + 2 * field.half.x * 2.5 / 8,
                    field.bottom + 2 * field.half.y * (0.1 + 0.4 * Float($0) / 80))
            }
        }
        let black = try await picture()
        let segments = column(black)

        // Between two segments it is dark, and a tube is in one piece.
        let tube = column(try await picture(["segments": 0]))
        #expect(segments.min()! < 0.6 * segments.max()!, "\(segments.min()!) to \(segments.max()!)")
        #expect(zip(tube, tube.dropFirst()).allSatisfy { $1 > $0 - 1 }, "\(tube)")

        // Silver has more light than black, and Champagne is less blue than Silver.
        let metal = Faceplate.Box(0, plate.top - 0.010, 0.5 * plate.half.x, 0.006)
        let (silver, champagne) = (try await picture(["finish": 1]), try await picture(["finish": 2]))
        #expect(silver.gain(over: black, in: metal) > 15 && champagne.gain(over: black, in: metal) > 15)
        #expect(champagne.gain(over: silver, in: metal) > 4)

        // The display is as bright in a full Build, when the room around it is dark.
        let build = try await picture(build: 1)
        let (rest, dark) = (segments.max()!, column(build).max()!)
        #expect(abs(dark - rest) < 0.07 * rest, "\(rest) and \(dark)")
        let wall = (0..<640 * 20).reduce(into: (0, 0)) {
            $0.0 += black.light[$1]; $0.1 += build.light[$1]
        }
        #expect(Double(wall.1) < 0.7 * Double(wall.0), "\(wall)")

        // The desk has the light of the display in it. Without one there is only the machine and the wall
        // behind it.
        let wide = try await picture(["deskPanel": 0])
        let (desk, none) = (black.light.suffix(640 * 12).max()!, wide.light.suffix(640 * 12).max()!)
        #expect(desk > 60 && Double(none) < 0.6 * Double(desk), "\(desk) and \(none)")
    }

    /// The Pulse is in the lights around the instruments. A segment is as bright as the sound says, or it
    /// would look as if that had changed.
    @Test func aPulseLightsTheMachineAndNotTheDisplay() async throws {
        func picture(sincePulse: Double) async throws -> Picture {
            try await self.picture { stage in
                stage.tuning.options["columns"] = 8
                stage.tuning.options["segments"] = 16
                stage.snapshot.bands = [Float](repeating: 0.8, count: 64)
                stage.moment.sincePulse = sincePulse
            }
        }
        let (rest, pulse) = (try await picture(sincePulse: 10), try await picture(sincePulse: 0))
        let (field, meter) = (Self.plate.field, Self.plate.meters[0])
        // Far below the top, where there is less light and any more of it would be seen.
        for column in [1, 6] {
            let place = SIMD2(
                field.left + 2 * field.half.x * (Float(column) + 0.5) / 8,
                field.bottom + 2 * field.half.y * 2.5 / 16)
            let (before, after) = (rest.around(place.x, place.y), pulse.around(place.x, place.y))
            #expect(before > 90 && abs(after - before) < 0.03 * before, "\(before) and \(after)")
        }
        let paper = SIMD2(meter.left + 0.35 * meter.half.x, meter.bottom + 0.35 * meter.half.y)
        #expect(pulse.around(paper.x, paper.y) > 1.2 * rest.around(paper.x, paper.y))
    }

    @Test func theRightNeedleIsForTheRightChannel() async throws {
        // As loud as the others for the light in the room.
        let rest = try await picture { stage in
            stage.play(left: 0.5, right: 0.5)
            stage.snapshot.stereo = AudioSnapshot().stereo
        }
        let right = try await picture { $0.play(left: 0.0001, right: 0.5) }
        let left = try await picture { $0.play(left: 0.5, right: 0.0001) }
        let ofRight = Self.plate.meters.map { right.gain(over: rest, in: $0) }
        let ofLeft = Self.plate.meters.map { left.gain(over: rest, in: $0) }
        #expect(ofRight[1] > 3 * ofRight[0], "\(ofRight)")
        #expect(ofLeft[0] > 3 * ofLeft[1], "\(ofLeft)")
    }

    /// The same sound on both sides is a line that stands upright. What comes from the left leans to the
    /// left.
    @Test func aMonoSoundStandsUprightOnTheScope() async throws {
        let rest = try await picture()
        let mono = try await picture { $0.play(left: 0.8, right: 0.8) }
        let left = try await picture { $0.play(left: 0.8, right: 0.0001) }
        let tube = try #require(Self.plate.scope).box
        // Inside the tube and away from its middle, where all lines cross.
        func share(_ picture: Picture, _ isIn: (SIMD2<Float>) -> Bool) -> Double {
            picture.gain(over: rest, in: tube) { simd_length($0) < 0.6 && simd_length($0) > 0.2 && isIn($0) }
        }
        let (up, across) = (share(mono) { abs($0.x) < 0.12 }, share(mono) { abs($0.y) < 0.12 })
        #expect(up > 4 * across, "\(up) up and \(across) across")
        let (toLeft, toRight) = (share(left) { $0.x * $0.y < 0 }, share(left) { $0.x * $0.y > 0 })
        #expect(toLeft > 4 * toRight, "\(toLeft) to the left and \(toRight) to the right")
    }
}
