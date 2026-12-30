import Foundation
import Metal
import Testing

@testable import Synesthia

/// Tests for the end of a picture that is made of light.
@MainActor
@Suite(.takesTurns)
struct HDRFinishTests {

    // MARK: - The curve and the canvas's bytes

    /// `encoded` is the sRGB curve, and `dithered` puts less than a step of noise on it.
    @Test func whatIsDisplayedIsSRGB() throws {
        let levels: [Float] = [0, 0.001, 0.0031, 0.0032, 0.05, 0.18, 0.5, 0.9, 1]
        let answers = try SharedShader.answers(
            "float4(encoded(float3(x)) + dithered(float2(11.5, 7.5)), 0)", levels.map { (VizUniforms(), $0) })
        for (level, answer) in zip(levels, answers) {
            let encoded = level <= 0.0031308 ? 12.92 * level : 1.055 * pow(level, 1 / 2.4) - 0.055
            #expect(abs(answer.x - encoded) <= 1.01 / 255, "\(level)")
        }
        let beyond = try SharedShader.answers(
            "float4(encoded(float3(x)) + dithered(float2(11.5, 7.5)), 0)",
            [(VizUniforms(), -3), (VizUniforms(), 40)])
        #expect(beyond[0].x < 0.005 && beyond[1].x > 0.995)
    }

    /// The noise is as often above as below, or it would make the picture lighter.
    @Test func theNoiseAddsNothing() throws {
        let answers = try SharedShader.answers(
            "float4(encoded(float3(0.2)) + dithered(float2(fmod(x, 256.0), floor(x / 256.0)) + 0.5), 0)",
            (0..<65536).map { (VizUniforms(), Float($0)) })
        let encoded = 1.055 * pow(Float(0.2), 1 / 2.4) - 0.055
        let noise = answers.map { ($0.x - encoded) * 255 }
        #expect(abs(noise.reduce(0, +) / Float(noise.count)) < 0.02)
        #expect(noise.max()! > 0.8 && noise.min()! < -0.8)
    }

    /// More light is never darker, nothing is brighter than white, and black stays black.
    @Test func theFilmTakesAnyLight() throws {
        let levels = stride(from: Float(0), to: 60, by: 0.05).map(\.self)
        let answers = try SharedShader.answers(
            "float4(filmed(float3(x)), 0)", levels.map { (VizUniforms(), $0) })
        #expect(answers[0].x == 0)
        #expect(answers.last!.x > 0.99)
        for (dark, light) in zip(answers, answers.dropFirst()) {
            #expect(light.x >= dark.x && light.x <= 1)
        }
    }

    // MARK: - The passes

    /// A small bright square on black: it is white in the canvas, it glows around itself and equally to all
    /// sides, and the corners stay dark.
    @Test func whatIsBrightGlows() throws {
        let canvas = try finished(HDRFinish.Look(exposure: 1, bloom: 0.6, vignette: 0))
        #expect(canvas[128, 80] > 250)
        #expect(canvas[128, 80 - 16] > 20)
        #expect(canvas[2, 2] < 12)
        #expect(canvas[128, 64] < canvas[128, 70])
        for off in [10, 16, 30] {
            let (left, right) = (canvas[127 - off, 80], canvas[128 + off, 80])
            #expect(abs(left - right) <= 3, "\(off) pixels to either side: \(left) and \(right)")
        }
    }

    /// The glow is as much of the light as `bloom` says, all of its sizes together. On an even gray that is easy to see,
    /// because what a place gives away it gets back from its neighbors.
    @Test(arguments: [0.05, 0.3])
    func theGlowIsAsMuchAsBloomSays(light: Double) throws {
        let canvas = try finished(
            HDRFinish.Look(exposure: 1, bloom: 0.5, vignette: 0), around: light, hasSquare: false)
        for (x, y) in [(0, 0), (128, 80), (20, 150)] {
            #expect(abs(Double(canvas[x, y]) - Self.byte(1.5 * light)) < 2.5, "\(x), \(y)")
        }
    }

    @Test func withoutBloomNothingGlows() throws {
        let canvas = try finished(HDRFinish.Look(exposure: 1, bloom: 0, vignette: 0))
        #expect(canvas[128, 80] > 250)
        #expect(canvas[128, 80 - 16] <= 1)
    }

    /// What ends up in the canvas is the light on film, in the bytes of sRGB. Curves that were left out, or there
    /// twice, would still glow and still be black and white at the ends. With the noise it is two bytes and not one.
    @Test(arguments: [0.02, 0.18, 0.6])
    func grayIsTheGrayOfTheFilm(light: Double) throws {
        let canvas = try finished(HDRFinish.Look(exposure: 1, bloom: 0, vignette: 0), around: light)
        let bytes = Set((0..<40).flatMap { y in (0..<100).map { canvas[$0, y] } })
        #expect(bytes.allSatisfy { abs(Double($0) - Self.byte(light)) < 1.51 }, "\(bytes)")
        #expect(bytes.count > 1)
    }

    /// In light and not in bytes, as a lens does it: the corner loses as much as `vignette` says and the middle nothing.
    @Test func theCornersAreDarker() throws {
        let look = HDRFinish.Look(exposure: 0.5, bloom: 0, vignette: 0.4)
        let canvas = try finished(look, around: 0.6)
        #expect(abs(Double(canvas[0, 0]) - Self.byte(0.6 * 0.5 * 0.6)) < 2.5)
        #expect(abs(Double(canvas[128, 60]) - Self.byte(0.6 * 0.5)) < 2.5)
        #expect(canvas[0, 80] > canvas[0, 0] + 5)
    }

    /// WCAG calls a red saturated when it has 80% of the light, and one that comes and goes flashes sooner than anything
    /// else. So there is none, unless somebody asks for it, and other colors stay as they are.
    @Test(arguments: [0.05, 0.4, 3])
    func noRedIsAPureOne(light: Double) throws {
        func share(of tint: SIMD3<Double>, mildness: Float) throws -> Double {
            let look = HDRFinish.Look(exposure: 1, bloom: 0, vignette: 0, mildness: mildness)
            let canvas = try finished(look, around: light, tint: tint, hasSquare: false)
            // On average, because the noise can put a single pixel a step over it.
            let colors = (0..<100).map { Self.light(canvas.color($0, 20)) }.reduce(SIMD3(), +)
            return colors.x / colors.sum()
        }
        #expect(try share(of: [1, 0.02, 0], mildness: 1) < 0.8)
        #expect(try share(of: [1, 0, 0.02], mildness: 1) < 0.8)
        #expect(try share(of: [1, 0.02, 0], mildness: 0) > 0.9)
        let gold = SIMD3(1, 0.6, 0.1)
        #expect(try share(of: gold, mildness: 1) == share(of: gold, mildness: 0))
    }

    /// A picture fades in with it.
    @Test func withoutExposureItIsBlack() throws {
        let canvas = try finished(HDRFinish.Look(exposure: 0, bloom: 1, vignette: 0))
        #expect(canvas[128, 80] <= 1)
    }

    /// The canvas changes its size with the window and with Render Scale.
    @Test func theSceneFollowsTheCanvas() throws {
        let context = try #require(MetalRenderContext.shared)
        let pipelines = try HDRFinish.Pipelines(
            device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
        let finish = try HDRFinish(pipelines, device: context.device, width: 320, height: 200)
        let first = try #require(finish.scene(for: FrameTarget(Self.texture(context.device, 320, 200))))
        #expect(first.width == 320 && first.height == 200 && first.pixelFormat == HDRFinish.format)
        #expect(finish.scene(for: FrameTarget(try Self.texture(context.device, 320, 200))) === first)
        let second = try #require(finish.scene(for: FrameTarget(Self.texture(context.device, 200, 90))))
        #expect(second.width == 200 && second.height == 90)
        // Half as large each time, and never less than a pixel.
        #expect(HDRFinish.glowSize((40, 9), 1) == (20, 4))
        #expect(HDRFinish.glowSize((40, 9), 6) == (1, 1))
    }

    // MARK: -

    private struct Canvas {
        let bytes: [UInt8]
        /// Green, because everything here is gray.
        subscript(x: Int, y: Int) -> Int { Int(bytes[(y * 256 + x) * 4 + 1]) }
        func color(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let at = (y * 256 + x) * 4
            return SIMD3(Double(bytes[at + 2]), Double(bytes[at + 1]), Double(bytes[at])) / 255
        }
    }

    /// The byte that an amount of light ends up as, on film and in sRGB.
    private static func byte(_ light: Double) -> Double {
        let filmed = light * (2.51 * light + 0.03) / (light * (2.43 * light + 0.59) + 0.14)
        return 255 * (1.055 * pow(filmed, 1 / 2.4) - 0.055)
    }

    /// What a display makes of a color from the canvas.
    private static func light(_ color: SIMD3<Double>) -> SIMD3<Double> {
        func light(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(light(color.x), light(color.y), light(color.z))
    }

    private static func texture(_ device: MTLDevice, _ width: Int, _ height: Int) throws -> any MTLTexture {
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .shared
        return try #require(device.makeTexture(descriptor: size))
    }

    /// 256 × 160 with a square of 8 × 8 in the middle, sixteen times as bright as white, and gray around it, or
    /// another color.
    private func finished(
        _ look: HDRFinish.Look, around gray: Double = 0, tint: SIMD3<Double> = .one, hasSquare: Bool = true
    ) throws -> Canvas {
        let context = try #require(MetalRenderContext.shared)
        let canvas = try Self.texture(context.device, 256, 160)
        let finish = try HDRFinish(
            HDRFinish.Pipelines(device: context.device, library: context.library, pixelFormat: .bgra8Unorm),
            device: context.device, width: 256, height: 160)
        let commands = try #require(context.queue.makeCommandBuffer())
        let frame = VisualizerFrame(
            target: FrameTarget(canvas), commandBuffer: commands, uniforms: VizUniforms(),
            snapshot: AudioSnapshot(),
            music: try MusicTextures(device: context.device))
        let scene = try #require(finish.scene(for: frame.target))
        let light = try #require(
            context.device.makeBuffer(
                bytes: [Float16](repeating: hasSquare ? 16 : Float16(gray), count: 8 * 8 * 4),
                length: 8 * 8 * 8))
        let around = gray * tint
        let clear = MTLClearColor(red: around.x, green: around.y, blue: around.z, alpha: 1)
        try #require(commands.makeRenderCommandEncoder(descriptor: .offscreen([scene], clear: clear)))
            .endEncoding()
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(
            from: light, sourceOffset: 0, sourceBytesPerRow: 64, sourceBytesPerImage: 512,
            sourceSize: MTLSize(width: 8, height: 8, depth: 1), to: scene, destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 124, y: 76, z: 0))
        blit.endEncoding()
        finish.draw(frame, look)
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        var bytes = [UInt8](repeating: 0, count: 256 * 160 * 4)
        canvas.getBytes(&bytes, bytesPerRow: 1024, from: MTLRegionMake2D(0, 0, 256, 160), mipmapLevel: 0)
        return Canvas(bytes: bytes)
    }
}
