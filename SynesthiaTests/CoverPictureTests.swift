import Foundation
import Metal
import Testing

@testable import Synesthia

/// Whether a cover gets as far as the canvas. `FrameComposerTests` has the colors that every visualizer is handed, and a
/// shader that takes its color from somewhere else, or one that keeps an old picture, would never show there.
@MainActor
@Suite(.takesTurns)
struct CoverPictureTests {
    private static let red = CoverColors(
        [0.9, 0.2, 0.2], [0.9, 0.5, 0.2], [0.7, 0.2, 0.4], [0.9, 0.8, 0.7])
    private static let blue = CoverColors(
        [0.2, 0.4, 0.9], [0.3, 0.8, 0.9], [0.5, 0.4, 0.9], [0.8, 0.8, 0.9])

    private static let (width, height) = (320, 200)

    /// Two seconds of the same sound, and the last frame of them as BGRA bytes. `cover` says which one is there at a
    /// time.
    private func picture(
        of descriptor: VisualizerDescriptor, _ cover: (_ time: Float) -> CoverColors
    ) async throws -> [UInt8] {
        let context = try #require(MetalRenderContext.shared)
        let workshop = VisualizerWorkshop(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let visualizer = try #require(
            await workshop.build(descriptor.make, width: Self.width, height: Self.height))
        return try draw(visualizer, descriptor, context, cover)
    }

    private func draw(
        _ visualizer: any Visualizer, _ descriptor: VisualizerDescriptor, _ context: MetalRenderContext,
        _ cover: (_ time: Float) -> CoverColors
    ) throws -> [UInt8] {
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .shared
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        var tuning = VisualizerTuning(paletteIndex: Palettes.cover)
        // In Holidays the palette is one of several things to color the fire by.
        if descriptor.id == HolidaysVisualizer.descriptor.id {
            tuning.options["flameColor"] = try Double(
                #require(HolidaysVisualizer.flameColors.firstIndex(of: "Match Palette")))
        }
        var snapshot = AudioSnapshot()
        snapshot.bands = snapshot.bands.indices.map { 0.5 + 0.3 * sin(Float($0)) }
        snapshot.waveform = snapshot.waveform.indices.map { 0.4 * sin(Float($0) / 8) }
        (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.6, 0.5, 0.4, 0.5)
        // A song as loud as that isn't a quiet one, in which the trails of Kaleido go out more slowly.
        var moment = SongMoment()
        moment.energy = 0.8
        var composer = FrameComposer()
        let music = try MusicTextures(device: context.device)
        for frame in 0..<52 {
            let time = Float(frame) / 20
            composer.advance(
                snapshot: snapshot, moment: moment, cover: cover(time), time: time, dt: 1 / 20,
                reduceMotion: false, music: music)
            let uniforms = composer.uniforms(
                tuning: tuning, descriptor: descriptor,
                resolution: SIMD2(Float(Self.width), Float(Self.height)), sinceBuild: 10)
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                    snapshot: snapshot, music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }
        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        canvas.getBytes(
            &bytes, bytesPerRow: Self.width * 4,
            from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return bytes
    }

    /// The song changes and nothing else does. Two seconds later the picture is the one that the new cover makes
    /// by itself, so nothing in it is left of the old one, and that isn't the old picture. Whoever has painted something in the
    /// colors of the first cover has to do it again.
    @Test func anotherCoverIsAnotherPicture() async throws {
        func differences(_ one: [UInt8], _ other: [UInt8]) -> [Int] {
            zip(one, other).map { abs(Int($0) - Int($1)) }
        }
        for descriptor in VisualizerRegistry.shared.all {
            let red = try await picture(of: descriptor) { _ in Self.red }
            let blue = try await picture(of: descriptor) { _ in Self.blue }
            let changed = try await picture(of: descriptor) { $0 < 0.6 ? Self.red : Self.blue }
            let apart = differences(red, blue).count { $0 > 10 }
            let left = differences(changed, blue).max()!
            #expect(apart > Self.width * Self.height / 50, "\(descriptor.id): \(apart) bytes")
            #expect(left <= 2, "\(descriptor.id) is \(left) of 255 from it")
        }
    }
}
