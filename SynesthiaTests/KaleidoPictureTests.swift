import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// What Kaleido.metal makes of it. `KaleidoScopeTests` ends where the shaders begin, and an option that ends
/// up in the wrong slot or corners that stay black would show in no number there.
@MainActor
@Suite(.takesTurns)
struct KaleidoPictureTests {

    /// Four seconds of the same sound at 120 beats a minute, in twentieths of a second.
    private struct Scene {
        var tuning = VisualizerTuning.defaults(for: KaleidoVisualizer.descriptor)
        var song: (inout SongMoment) -> Void = { _ in }
        var isSilent = false
        var isCalm = false
        var frames = 80
        var (width, height) = (320, 200)
    }

    /// The last frame. All of it is light, and not sRGB.
    private struct Picture {
        var pixels: [SIMD3<Float>]
        var (width, height) = (320, 200)

        var light: Float { light { _ in true } }

        /// How much light there is where `isIn` holds. It gets a place in half heights from the middle.
        func light(_ isIn: (SIMD2<Float>) -> Bool) -> Float {
            var (sum, count) = (Float(0), Float(0))
            for (index, pixel) in pixels.enumerated() {
                let place = SIMD2(Float(index % width) + 0.5, Float(index / width) + 0.5) * 2 / Float(height)
                guard isIn(place - SIMD2(Float(width) / Float(height), 1)) else { continue }
                (sum, count) = (sum + KaleidoColors.lightness(pixel), count + 1)
            }
            return sum / count
        }

        func difference(to other: Picture) -> Float {
            var sum = SIMD3<Float>()
            for (one, two) in zip(pixels, other.pixels) { sum += abs(one - two) }
            return sum.sum() / 3 / Float(pixels.count)
        }
    }

    private func picture(_ change: (inout Scene) -> Void = { _ in }) async throws -> Picture {
        var scene = Scene()
        change(&scene)
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let visualizer = try #require(
            await workshop.build(KaleidoVisualizer.descriptor.make, width: scene.width, height: scene.height))
        return try await draw(visualizer, scene, context)
    }

    private func draw(
        _ visualizer: any Visualizer, _ scene: Scene, _ context: MetalRenderContext
    ) async throws -> Picture {
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: scene.width, height: scene.height, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .shared
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        var snapshot = AudioSnapshot()
        if !scene.isSilent {
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.5, 0.4, 0.3, 0.5)
        }
        var (composer, song) = (FrameComposer(), MadeUpMusic())
        song.energy = { _ in 0.7 }
        // Kaleido doesn't look at the past, so nobody fills them.
        let music = try MusicTextures(device: context.device)
        for frame in 1...scene.frames {
            let time = Double(frame) / 20
            var moment = scene.isSilent ? SongMoment() : song.moment(at: time)
            moment.pulseStrength = 1
            scene.song(&moment)
            composer.advance(
                snapshot: snapshot, moment: moment, time: Float(time), dt: 0.05, reduceMotion: scene.isCalm,
                music: nil)
            let uniforms = composer.uniforms(
                tuning: scene.tuning, descriptor: KaleidoVisualizer.descriptor,
                resolution: SIMD2(Float(scene.width), Float(scene.height)), sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: snapshot, music: music))
            // While the GPU draws, others may have the main actor.
            let status = await withCheckedContinuation { done in
                commands.addCompletedHandler { @Sendable in done.resume(returning: $0.status) }
                commands.commit()
            }
            try #require(status == .completed)
        }
        var bytes = [SIMD4<UInt8>](repeating: SIMD4(), count: scene.width * scene.height)
        canvas.getBytes(
            &bytes, bytesPerRow: scene.width * 4,
            from: MTLRegionMake2D(0, 0, scene.width, scene.height), mipmapLevel: 0)
        func light(_ byte: UInt8) -> Float { pow(Float(byte) / 255, 2.2) }
        return Picture(
            pixels: bytes.map { SIMD3(light($0.z), light($0.y), light($0.x)) }, width: scene.width,
            height: scene.height)
    }

    /// Each of them at both of its ends, and each does what it says.
    @Test func everyOptionShows() async throws {
        func ends(_ id: String) async throws -> (Picture, Picture) {
            let range = try #require(KaleidoVisualizer.descriptor.options.first { $0.id == id }).range
            return (
                try await picture { $0.tuning.options[id] = range.lowerBound },
                try await picture { $0.tuning.options[id] = range.upperBound }
            )
        }
        let (short, long) = try await ends("trails")
        #expect(long.light > 1.5 * short.light, "\(short.light) and \(long.light)")
        // The farther the picture grows, the less often its light goes past the same place.
        let (near, far) = try await ends("zoom")
        #expect(far.light < near.light, "\(near.light) and \(far.light)")
        #expect(far.difference(to: near) > 0.03, "\(far.difference(to: near))")
        let (song, sixteen) = try await ends("folds")
        #expect(sixteen.difference(to: song) > 0.05, "\(sixteen.difference(to: song))")
        // Those are thin lines.
        let (none, all) = try await ends("spokes")
        #expect(all.light > none.light && all.difference(to: none) > 0.002, "\(all.difference(to: none))")
    }

    /// It would begin as a dot and take seconds to get to the corners, if the first frames didn't draw the
    /// beats before them. That is so in silence as well.
    @Test(arguments: [false, true])
    func theFirstPicturesAreFull(isSilent: Bool) async throws {
        let first = try await picture { ($0.isSilent, $0.frames) = (isSilent, 1) }
        #expect(first.light > 0.01, "\(first.light)")
        let third = try await picture { ($0.isSilent, $0.frames) = (isSilent, 3) }
        #expect(third.light { abs($0.x) > 1.2 && abs($0.y) > 0.7 } > 0.0005)
        let later = try await picture { $0.isSilent = isSilent }
        #expect(
            third.light > later.light / 3 && third.light < later.light * 6,
            "\(third.light) and \(later.light)")
    }

    /// Four and eight times as wide as it is high. In a Build and after a Drop nothing would come to its
    /// sides from the middle, and the picture itself ends at four.
    @Test(arguments: [640, 1280])
    func aWideWindowIsNeverEmpty(width: Int) async throws {
        func sides(_ song: @escaping (inout SongMoment) -> Void) async throws -> Float {
            try await picture { ($0.width, $0.height, $0.song) = (width, 160, song) }
                .light { abs($0.x) > Float(width) / 320 }
        }
        let usual = try await sides { _ in }
        let build = try await sides { $0.build = min($0.beats / 4, 1) }
        let fall = try await sides { $0.sinceDrop = $0.beats < 4 ? SongMoment.farAway : $0.beats - 4 }
        #expect(usual > 0.005 && build > 0.004 && fall > 0.01, "\(usual), \(build), \(fall)")
    }

    /// A Drop is brighter than the Build before it, also when a Song Map has announced it and all of the
    /// picture has gone into the middle. It used to be the darkest moment of both.
    @Test(arguments: [0, 3], [false, true])
    func aDropIsBrighterThanItsBuild(section: Int, isKnown: Bool) async throws {
        func light(after beats: Double) async throws -> Float {
            try await picture {
                $0.frames = Int((8 + beats) * 10)
                $0.song = { moment in
                    let left = 8 - moment.beats
                    (moment.build, moment.section) = left > 0 ? (1 - left / 8, section) : (0, section + 1)
                    moment.toDrop = left > 0 && isKnown ? left : SongMoment.farAway
                    moment.sinceDrop = left > 0 ? SongMoment.farAway : -left
                }
            }.light
        }
        let (build, drop) = (try await light(after: -2.2), try await light(after: 1.6))
        #expect(drop > 1.2 * build, "\(build) and \(drop)")
    }

    /// With Reduce Motion the next Section fades in. Halfway there it is halfway between the two, all over
    /// the canvas.
    @Test func withReduceMotionOnePictureTurnsIntoTheOther() async throws {
        func picture(changed seconds: Double) async throws -> Picture {
            try await self.picture {
                $0.isCalm = true
                $0.song = { $0.section = $0.beats * $0.period > 4 - seconds ? 1 : 0 }
            }
        }
        let (before, halfway, after) = (
            try await picture(changed: 0), try await picture(changed: 0.9), try await picture(changed: 2.5)
        )
        let (one, two) = (halfway.difference(to: before), halfway.difference(to: after))
        #expect(
            min(one, two) > 0.4 * after.difference(to: before)
                && max(one, two) < 0.9 * after.difference(to: before),
            "\(one) \(two) \(after.difference(to: before))")
    }
}
