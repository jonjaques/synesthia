import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the grains of Cymatics, which only the GPU knows: where they are, and what they look like.
@MainActor
@Suite(.takesTurns)
struct SandPictureTests {

    // MARK: - Where the grains are

    /// The kernel by itself, with a figure to go to. Nobody can read the grains of the visualizer.
    private final class Tray {
        static let count = 40_000
        let context: MetalRenderContext
        var plate = SandPlate()
        var u = VizUniforms()
        private let sand: GPUParticleSystem
        private let field: OffscreenTarget
        private let wave: any MTLRenderPipelineState
        private var (known, drawn) = (0, -1)

        init() throws {
            context = try #require(MetalRenderContext.shared)
            let (device, library) = (context.device, context.library)
            sand = try GPUParticleSystem(
                GPUParticleSystem.Kernels(
                    device: device, library: library, seed: "cymaticsSeed", step: "cymaticsStep"),
                device: device, capacity: Self.count,
                stateStride: MemoryLayout<CymaticsVisualizer.Grain>.stride)
            field = try OffscreenTarget(
                device: device, format: .rgba16Float, label: "Tray", width: 614, height: 384)
            wave = try makeRenderPipeline(
                device: device, library: library, vertex: "fullscreenVertex",
                fragment: "cymaticsFieldFragment", pixelFormat: .rgba16Float)
            u.resolution = SIMD2(1920, 1200)
            (u.beatsPerBar, u.bpm, u.sensitivity, u.clockConfidence) = (4, 120, 1, 1)
            (u.bass, u.mid, u.treble, u.energy) = (0.6, 0.3, 0.3, 0.5)
        }

        /// Goes on by so many frames. `change` says what is different in each of them.
        func go(_ frames: Int, _ change: (inout VizUniforms, Int) -> Void = { _, _ in }) throws {
            let commands = try #require(context.queue.makeCommandBuffer())
            for frame in 0..<frames {
                u.dt = 1 / 60
                (u.beatHit, u.trebleHit) = (0, 0)
                change(&u, frame)
                let steps = plate.advance(u)
                let texture = try #require(field.texture)
                if drawn != plate.figures {
                    let encoder = try #require(
                        commands.makeRenderCommandEncoder(descriptor: .offscreen([texture])))
                    encoder.setFragmentInputs(u, AudioSnapshot())
                    encoder.setFragmentBytes(of: plate.waves, index: 3)
                    encoder.setFragmentBytes(of: steps[0], index: 4)
                    encoder.drawFullscreen(wave)
                    encoder.endEncoding()
                    drawn = plate.figures
                }
                let encoder = try #require(commands.makeComputeCommandEncoder())
                encoder.setTexture(texture, index: 0)
                for var step in steps {
                    step.known = Float(known)
                    encoder.setBytes(of: step, index: GPUParticleSystem.Binding.custom)
                    sand.step(on: encoder, count: Self.count, uniforms: u, snapshot: AudioSnapshot())
                    known = Self.count
                }
                encoder.endEncoding()
            }
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }

        /// Where every grain is, and how high.
        func grains() throws -> (sand: [SIMD3<Float>], dust: [SIMD3<Float>]) {
            let length = Self.count * MemoryLayout<CymaticsVisualizer.Grain>.stride
            let copy = try #require(context.device.makeBuffer(length: length, options: .storageModeShared))
            let commands = try #require(context.queue.makeCommandBuffer())
            let encoder = try #require(commands.makeBlitCommandEncoder())
            encoder.copy(from: sand.state, sourceOffset: 0, to: copy, destinationOffset: 0, size: length)
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
            let grains = copy.contents().assumingMemoryBound(to: CymaticsVisualizer.Grain.self)
            let size = SIMD2(u.resolution.x / u.resolution.y, 1) * CymaticsVisualizer.margin
            var seen: (sand: [SIMD3<Float>], dust: [SIMD3<Float>]) = ([], [])
            for id in 0..<Self.count {
                let place = SIMD3(grains[id].place * size, Float(grains[id].height))
                if id % 8 == 7 { seen.dust.append(place) } else { seen.sand.append(place) }
            }
            return seen
        }

        /// How high the wave is where most of these are.
        func height(at places: [SIMD3<Float>]) -> Float {
            let waves = plate.waves
            let heights = stride(from: 0, to: places.count, by: 19).map { index in
                abs(
                    waves.reduce(Float(0)) { sum, wave in
                        let turn = simd_dot(SIMD2(places[index].x, places[index].y), SIMD2(wave.x, wave.y))
                        return sum + wave.z * cos(turn) + wave.w * sin(turn)
                    })
            }.sorted()
            return heights[heights.count * 3 / 4]
        }
    }

    /// There is no moment in which it is on its way there from somewhere else.
    @Test func theSandLiesOnItsLinesFromTheFirstStep() throws {
        let tray = try Tray()
        try tray.go(1)
        let grains = try tray.grains()
        let (sand, dust) = (tray.height(at: grains.sand), tray.height(at: grains.dust))
        #expect(sand < 0.15 && dust > 1.5, "\(sand), \(dust)")
        #expect(grains.sand.allSatisfy { $0.z == 0 })
    }

    /// Without a beat none of it moves, or it would shimmer. The dust hops all the same.
    @Test func theSandLiesStillBetweenTwoBeats() throws {
        let tray = try Tray()
        try tray.go(60)
        let before = try tray.grains()
        try tray.go(60)
        let after = try tray.grains()
        func moved(_ one: [SIMD3<Float>], _ other: [SIMD3<Float>]) -> Float {
            Float(zip(one, other).count { simd_distance($0, $1) > 0.002 }) / Float(one.count)
        }
        let (sand, dust) = (moved(before.sand, after.sand), moved(before.dust, after.dust))
        #expect(sand < 0.02 && dust > 0.1, "\(sand), \(dust)")
        // And a beat throws up most of it.
        try tray.go(4) { u, frame in (u.beatHit, u.beat, u.beatInBar) = (frame == 0 ? 1 : 0, 1, 1) }
        let up = Float(try tray.grains().sand.count { $0.z > 0 }) / Float(before.sand.count)
        #expect(up > 0.5)
    }

    /// Hours of music, but with a figure every second: the sand still gets to all of the lines, and the dust
    /// is as far around as in the beginning. Every figure has a hill in the middle, and dust that only ever
    /// went to the next hill would stay on that one.
    @Test func theGrainsStaySpreadOut() throws {
        let tray = try Tray()
        for _ in 0..<8 {
            try tray.go(60 * 20) { u, frame in
                (u.beatHit, u.beat) = frame % 15 == 0 ? (1, 1) : (0, 0)
                (u.bpm, u.beatsPerBar, u.beatInBar) = (240, 1, 0)
            }
        }
        #expect(tray.plate.figures > 100)
        try tray.go(60)
        // The same figure as it is with grains that have just been put there.
        let fresh = try Tray()
        (fresh.plate, fresh.u) = (tray.plate, tray.u)
        try fresh.go(1)
        let (after, before) = (try tray.grains(), try fresh.grains())
        let (sand, dust) = (tray.height(at: after.sand), tray.height(at: after.dust))
        #expect(sand < 0.3 && dust > 1.5, "\(sand), \(dust)")

        /// How many are in each part of the plate, of twelve around the middle and twelve around those.
        func parts(_ places: [SIMD3<Float>]) -> [Float] {
            var parts = [Float](repeating: 0, count: 24)
            for place in places {
                let turn = atan2(place.y, place.x) / (2 * .pi) + 0.5
                let isFar = simd_length(SIMD2(place.x, place.y)) > 0.7
                parts[min(Int(turn * 12), 11) + (isFar ? 12 : 0)] += 1
            }
            return parts.map { $0 / Float(places.count) }
        }
        // It becomes a little more in the middle.
        let change = zip(parts(after.sand), parts(before.sand)).map { $0 / $1 }
        #expect(change.min()! > 0.4 && change.max()! < 2.4, "\(change)")
        let heap = Float(after.dust.count { simd_length(SIMD2($0.x, $0.y)) < 0.15 }) / Float(after.dust.count)
        #expect(heap < 0.045)
    }

    // MARK: - What they look like

    /// A canvas with the visualizer on it.
    private final class Canvas {
        let context: MetalRenderContext
        let act: any Visualizer
        let music: MusicTextures
        var u = VizUniforms()
        var (width, height): (Int, Int)

        init(_ width: Int, _ height: Int) throws {
            context = try #require(MetalRenderContext.shared)
            (self.width, self.height) = (width, height)
            act = try CymaticsVisualizer.descriptor.make(context.device, context.library, .bgra8Unorm)
                .prepare(device: context.device, width: width, height: height)
            music = try MusicTextures(device: context.device)
            (u.beatsPerBar, u.bpm, u.clockConfidence, u.dt, u.intro) = (4, 120, 1, 1 / 60, 1)
            (u.bass, u.mid, u.energy, u.palette) = (0.6, 0.3, 0.5, Float(Palettes.own))
            for option in CymaticsVisualizer.descriptor.options {
                u[parameter: option.slot] = Float(option.defaultValue)
            }
        }

        /// Draws so many frames. Returns the light of every pixel of the last one, from 0 to 1.
        func draw(_ frames: Int = 1) throws -> [Float] {
            let size = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            size.usage = .renderTarget
            size.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: size))
            u.resolution = SIMD2(Float(width), Float(height))
            for _ in 0..<frames {
                let commands = try #require(context.queue.makeCommandBuffer())
                act.draw(
                    VisualizerFrame(
                        target: FrameTarget(canvas), commandBuffer: commands, uniforms: u,
                        snapshot: AudioSnapshot(), music: music))
                commands.commit()
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
            }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return stride(from: 0, to: bytes.count, by: 4).map { Float(bytes[$0 + 2]) / 255 }
        }
    }

    private func apart(_ one: [Float], _ other: [Float]) -> Float {
        zip(one, other).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(one.count)
    }

    /// From the first frame on, and it stays until a beat comes.
    @Test func theFigureIsThereAtOnce() throws {
        let canvas = try Canvas(640, 400)
        let (first, next) = (try canvas.draw(), try canvas.draw())
        #expect(first.count { $0 > 0.4 } > first.count / 8)
        #expect(first.count { $0 < 0.2 } > first.count / 4)
        #expect(apart(first, next) < 0.008)
        let before = try canvas.draw(20)
        (canvas.u.beatHit, canvas.u.beat, canvas.u.beatInBar) = (1, 1, 1)
        #expect(try apart(before, canvas.draw()) > 0.012)
    }

    /// The canvas gets another shape while a figure is there, so the wave is drawn once more.
    @Test func theFigureIsThereAfterAnotherSize() throws {
        let (canvas, fresh) = (try Canvas(640, 400), try Canvas(400, 400))
        _ = try canvas.draw(5)
        canvas.width = 400
        _ = try canvas.draw(60)
        let (after, right) = (try canvas.draw(60), try fresh.draw(120))
        func coarse(_ picture: [Float]) -> [Float] {
            var cells = [Float](repeating: 0, count: 1600)
            for (index, light) in picture.enumerated() {
                cells[index / 4000 * 40 + index % 400 / 10] += light / 100
            }
            return cells
        }
        let (one, other) = (coarse(after), coarse(right))
        func mean(_ cells: [Float]) -> Float { cells.reduce(0, +) / 1600 }
        func product(_ a: [Float], _ b: [Float]) -> Float {
            let (x, y) = (mean(a), mean(b))
            return zip(a, b).reduce(0) { $0 + ($1.0 - x) * ($1.1 - y) }
        }
        // As far as chance lets them be, because no grain is in the same place.
        let alike = product(one, other) / (product(one, one) * product(other, other)).squareRoot()
        #expect(alike > 0.6)
    }
}
