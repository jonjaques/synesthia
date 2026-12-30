import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// What Pulsar.metal makes of the paper and of the sound. `PulsarChartTests` ends where the shaders begin, and a line
/// that doesn't rise with its band, or an option that is never read, would show in no number there.
@MainActor
@Suite(.takesTurns)
struct PulsarPictureTests {
    private static let (width, height) = (320, 200)

    /// Six seconds of the same sound, at 120 beats a minute.
    private struct Scene {
        /// How loud each band is, from the bass at 0 to the treble at 1.
        var bands: (_ place: Float) -> Float = { 0.6 - 0.35 * $0 + 0.1 * sin(40 * $0) }
        var level: Float = 0.5
        var song: (inout SongMoment) -> Void = { _ in }
        /// Reduce Motion, so that the camera stays where it is.
        var isCalm = false
        var tuning = VisualizerTuning.defaults(for: PulsarVisualizer.descriptor)
    }

    /// The last frame. All of it is light, and not sRGB.
    private struct Picture {
        var pixels: [SIMD3<Float>] = []

        var light: Float { light { _, _ in true } }

        /// How much light there is in the pixels for which `isIn` holds: x from -1 to 1, y from 0 at the top to 1.
        func light(_ isIn: (_ x: Float, _ y: Float) -> Bool) -> Float {
            var (sum, count) = (Float(0), Float(0))
            for (index, pixel) in pixels.enumerated() {
                let x = (Float(index % width) + 0.5) / Float(width) * 2 - 1
                guard isIn(x, (Float(index / width) + 0.5) / Float(height)) else { continue }
                (sum, count) = (sum + PulsarColors.luminance(pixel), count + 1)
            }
            return sum / count
        }

        /// How much of the light has a color.
        var color: Float {
            pixels.reduce(0) { $0 + $1.max() - $1.min() } / pixels.reduce(0) { $0 + $1.max() }
        }

        /// How far down the light lies on the average.
        var depth: Float {
            var (sum, all) = (Float(0), Float(0))
            for (index, pixel) in pixels.enumerated() {
                sum += pixel.y * Float(index / width) / Float(height)
                all += pixel.y
            }
            return sum / all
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
            await workshop.build(PulsarVisualizer.descriptor.make, width: Self.width, height: Self.height))
        return try draw(visualizer, scene, context)
    }

    private func draw(
        _ visualizer: any Visualizer, _ scene: Scene, _ context: MetalRenderContext
    ) throws -> Picture {
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        size.usage = .renderTarget
        size.storageMode = .shared
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        var snapshot = AudioSnapshot()
        snapshot.bands = snapshot.bands.indices.map { scene.bands(Float($0) / 63) }
        func mean(_ range: Range<Int>) -> Float { snapshot.bands[range].reduce(0, +) / Float(range.count) }
        (snapshot.bass, snapshot.mid, snapshot.treble) = (mean(0..<16), mean(16..<40), mean(40..<64))
        snapshot.level = scene.level

        var (composer, song) = (FrameComposer(), MadeUpMusic())
        song.energy = { _ in 0.7 }
        let music = try MusicTextures(device: context.device)
        for frame in 1...60 {
            let time = Double(frame) / 10
            var moment = song.moment(at: time)
            moment.pulseStrength = 1
            scene.song(&moment)
            composer.advance(
                snapshot: snapshot, moment: moment, time: Float(time), dt: 0.1, reduceMotion: scene.isCalm,
                music: music)
            let uniforms = composer.uniforms(
                tuning: scene.tuning, descriptor: PulsarVisualizer.descriptor,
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
        var bytes = [SIMD4<UInt8>](repeating: SIMD4(), count: Self.width * Self.height)
        canvas.getBytes(
            &bytes, bytesPerRow: Self.width * 4,
            from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        func light(_ byte: UInt8) -> Float { pow(Float(byte) / 255, 2.2) }
        return Picture(pixels: bytes.map { SIMD3(light($0.z), light($0.y), light($0.x)) })
    }

    /// Each of them at both of its ends.
    @Test func everyOptionShows() async throws {
        func ends(_ id: String) async throws -> (Picture, Picture) {
            let range = try #require(PulsarVisualizer.descriptor.options.first { $0.id == id }).range
            return (
                try await picture { $0.tuning.options[id] = range.lowerBound },
                try await picture { $0.tuning.options[id] = range.upperBound }
            )
        }
        let (low, high) = try await ends("height")
        #expect(high.depth < low.depth - 0.06, "\(low.depth) and \(high.depth)")
        let usual = try await picture()
        // Flat lines hide none of the others, so there is less light on all of them.
        #expect(low.light < 0.5 * usual.light, "\(low.light)")
        let (flat, steep) = try await ends("tilt")
        #expect(steep.difference(to: flat) > 0.015, "\(steep.difference(to: flat))")
        let (gray, colorful) = try await ends("color")
        #expect(gray.color < 0.6 * usual.color && colorful.color > 1.6 * usual.color)
    }

    /// Without any there is a flat line for every beat, and at a fifth of the Sensitivity it is still a picture.
    @Test func theBandsAreTheMountains() async throws {
        let (usual, flat) = (try await picture(), try await picture { $0.bands = { _ in 0 } })
        let small = try await picture { $0.tuning.sensitivity = 0.2 }
        #expect(usual.light > 12 * flat.light, "\(usual.light) and \(flat.light)")
        #expect(small.light > 3 * flat.light && small.light < 0.5 * usual.light, "\(small.light)")
    }

    /// The automatic gain makes a break as loud as a chorus. The song's energy tells them apart.
    @Test func aQuietPartIsLowerAndDarker() async throws {
        let quiet = try await picture { $0.song = { $0.energy = 0.1 } }
        let loud = try await picture { $0.song = { $0.energy = 0.95 } }
        #expect(loud.light > 2.5 * quiet.light, "\(quiet.light) and \(loud.light)")
    }

    /// The bass in the middle, on both sides, or on the left, and the treble where the bass isn't.
    @Test(arguments: [0, 1, 2])
    func everySectionPutsTheBassSomewhereElse(section: Int) async throws {
        for isBass in [true, false] {
            let picture = try await picture {
                $0.song = { $0.section = section }
                $0.bands = { (isBass ? $0 < 0.2 : $0 > 0.75) ? 0.7 : 0.08 }
            }
            let left = picture.light { x, _ in x < -0.33 }, right = picture.light { x, _ in x > 0.33 }
            let middle = picture.light { x, _ in abs(x) < 0.33 }
            switch (section, isBass) {
            case (0, true), (1, false): #expect(middle > 3 * max(left, right), "\(left), \(middle), \(right)")
            case (0, false), (1, true): #expect(middle < min(left, right) / 2, "\(left), \(middle), \(right)")
            case (_, true): #expect(left > 3 * max(middle, right), "\(left), \(middle), \(right)")
            case (_, false): #expect(right > 3 * max(left, middle), "\(left), \(middle), \(right)")
            }
        }
    }

    /// With a quiet hi-hat a break is narrow, because that has its place. Without one it gets all of the width.
    @Test func aBreakIsAsWideAsTheRest() async throws {
        func sides(treble: Float) async throws -> Float {
            try await picture { $0.bands = { $0 < 0.62 ? 0.6 : treble } }.light { x, _ in abs(x) > 0.6 }
        }
        let (narrow, wide) = (try await sides(treble: 0.08), try await sides(treble: 0))
        #expect(wide > 1.5 * narrow, "\(narrow) and \(wide)")
    }

    /// The last frame is one with a beat, and its light has just set out.
    @Test func aBeatLightsUpTheFront() async throws {
        let (beat, none) = (try await picture(), try await picture { $0.song = { $0.pulseStrength = 0 } })
        let front = (beat.light { _, y in y > 0.8 }, none.light { _, y in y > 0.8 })
        #expect(front.0 > 1.1 * front.1, "\(front)")
    }

    /// The plot on the sleeve has all its peaks in the middle.
    @Test func silenceIsTheStar() async throws {
        let star = try await picture {
            $0.bands = { _ in 0 }
            $0.level = 0
        }
        let (middle, sides) = (star.light { x, _ in abs(x) < 0.33 }, star.light { x, _ in abs(x) > 0.6 })
        #expect(middle > 5 * sides, "\(middle) and \(sides)")
    }

    /// It lights up the lines at the back, which are gray otherwise. In a Build they are the first to go.
    @Test func aDropReachesTheLinesAtTheBack() async throws {
        func back(_ song: @escaping (inout SongMoment) -> Void) async throws -> Float {
            try await picture {
                $0.song = song
                $0.isCalm = true
            }.light { _, y in y < 0.45 }
        }
        let usual = try await back { _ in }
        let build = try await back { $0.build = 0.5 }
        let drop = try await back { $0.sinceDrop = $0.beats < 11 ? SongMoment.farAway : $0.beats - 11 }
        #expect(build < 0.6 * usual && drop > 2 * usual, "\(build), \(usual), \(drop)")
    }

    /// And its own ridge rises whatever the bands do.
    @Test func aDropHasARidge() async throws {
        func mountains(sinceDrop: Double) async throws -> Float {
            try await picture {
                $0.bands = { _ in 0 }
                $0.song = { $0.sinceDrop = $0.beats < 11 ? SongMoment.farAway : $0.beats - 11 + sinceDrop }
            }.light
        }
        let (ridge, none) = (try await mountains(sinceDrop: 0), try await mountains(sinceDrop: 100))
        #expect(ridge > 4 * none, "\(none) and \(ridge)")
    }

    /// The first Section has orange bars, and the second one blue ones.
    @Test func everySectionHasItsAccent() async throws {
        func warmth(section: Int) async throws -> Float {
            let sum = try await picture { $0.song = { $0.section = section } }.pixels.reduce(SIMD3(), +)
            return (sum.x - sum.z) / sum.sum()
        }
        let (orange, blue) = (try await warmth(section: 0), try await warmth(section: 1))
        #expect(orange > blue + 0.1, "\(orange) and \(blue)")
    }

    /// The song has just become loud, and behind the mountains in front lie the low lines from before. One doesn't see
    /// them there.
    @Test func whatIsBehindAMountainIsHidden() async throws {
        let picture = try await picture {
            $0.bands = { $0 < 0.3 ? 0.9 : 0.08 }
            $0.song = { $0.energy = $0.beats < 9 ? 0.1 : 0.95 }
            $0.tuning.options["height"] = 2
        }
        let below = picture.light { x, y in abs(x) < 0.12 && (0.6...0.8).contains(y) }
        let crests = picture.light { x, y in abs(x) < 0.12 && (0.4...0.55).contains(y) }
        #expect(below < 1e-4 && crests > 0.03, "\(below) and \(crests)")
    }

    /// A line that is half as thick leaves half as much light, also where it is thinner than a pixel.
    @Test func aThinLineIsADimOne() throws {
        for half in [0.1, 0.37, 0.5, 0.8, 2.3] as [Float] {
            let places = (-400..<400).map { (VizUniforms(), (Float($0) + 0.5) / 100) }
            let light = try SharedShader.answers(
                "float4(pulsarStroke(abs(x), \(half)))", places,
                in: SharedShader.File("Pulsar.metal", "PulsarFrame", [PulsarChart.Frame()]))
            let sum = light.reduce(0) { $0 + $1.x } / 100
            #expect(abs(sum - 2 * half) < 0.01, "\(sum)")
        }
    }
}
