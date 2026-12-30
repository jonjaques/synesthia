import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for what the shaders of Lissajous make of an `Oscilloscope.Frame`, in pictures of 320 × 200.
@MainActor
@Suite(.takesTurns)
struct LissajousPictureTests {

    /// A canvas on which it draws a song of three intervals, with a beat every half second.
    private final class Stage {
        let context: MetalRenderContext
        private let visualizer: any Visualizer
        private let music: MusicTextures
        private var composer = FrameComposer()
        private var snapshot = AudioSnapshot()
        private var frame = 0
        /// What the sound consists of: hertz, and how much of it.
        var tones: [(Float, Float)] = [
            (100, 0.3), (150, 0.2), (400, 0.1), (800, 0.08), (3_000, 0.02), (4_000, 0.01),
        ]
        /// How many samples it moves on with every frame.
        var pace = 0
        /// Whether the shaders get it.
        var isSeen = true
        private let places: ClosedRange<Float>
        /// How much there is of the bass, the middle and the treble.
        var levels = SIMD3<Float>(0.8, 0.6, 0.4)
        var moment = SongMoment()
        var tuning: VisualizerTuning
        var size: (width: Int, height: Int)

        /// The two notes of each third come from the middle, or from one side only.
        init(places: ClosedRange<Float> = 0...0, size: (width: Int, height: Int) = (320, 200)) async throws {
            (self.places, self.size) = (places, size)
            context = try #require(MetalRenderContext.shared)
            let workshop = VisualizerWorkshop(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer = try #require(
                await workshop.build(
                    LissajousVisualizer.descriptor.make, width: size.width, height: size.height))
            music = try MusicTextures(device: context.device)
            tuning = VisualizerTuning.defaults(for: LissajousVisualizer.descriptor)
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
        }

        private func sound(from first: Int) -> [SIMD2<Float>] {
            (0..<AudioSnapshot.stereoCount).map { sample in
                tones.enumerated().reduce(into: SIMD2<Float>.zero) { sum, tone in
                    let place = tone.offset % 2 == 0 ? places.lowerBound : places.upperBound
                    let time = Double(first + sample) / 48_000
                    let wave = tone.element.1 * Float(sin(2 * .pi * Double(tone.element.0) * time))
                    sum += wave * SIMD2(1 - place, 1 + place)
                }
            }
        }

        /// So many frames, sixty of them a second, and the last one as BGRA bytes.
        @discardableResult func play(_ frames: Int) throws -> Picture {
            let size = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size.width, height: size.height, mipmapped: false)
            size.usage = .renderTarget
            size.storageMode = .shared
            let canvas = try #require(context.device.makeTexture(descriptor: size))
            (snapshot.bass, snapshot.mid, snapshot.treble) = (levels.x, levels.y, levels.z)
            snapshot.level = 0.6
            for _ in 0..<frames {
                if frame == 0 || pace > 0 { snapshot.stereo = sound(from: frame * pace) }
                var seen = snapshot
                if !isSeen { seen.stereo = AudioSnapshot().stereo }
                let beat = moment.beats.rounded(.down)
                moment.beats += 1 / 30
                moment.sincePulse += 1 / 60
                moment.sinceDrop += 1 / 30
                if moment.beats.rounded(.down) > beat {
                    (moment.pulses, moment.sincePulse) = (moment.pulses + 1, 0)
                }
                moment.beatInBar = Int(moment.beats) % 4
                composer.advance(
                    snapshot: seen, moment: moment, time: Float(frame) / 60, dt: 1 / 60,
                    reduceMotion: false, music: music)
                frame += 1
                let uniforms = composer.uniforms(
                    tuning: tuning, descriptor: LissajousVisualizer.descriptor,
                    resolution: SIMD2(Float(canvas.width), Float(canvas.height)), sinceBuild: 10)
                let commands = try #require(context.queue.makeCommandBuffer())
                visualizer.draw(
                    VisualizerFrame(
                        target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                        snapshot: snapshot, music: music))
                commands.commit()
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
            }
            return Picture(canvas)
        }
    }

    private struct Picture {
        let (width, height): (Int, Int)
        /// Blue, green, red and nothing, pixel by pixel.
        let bytes: [UInt8]
        /// The strongest channel of each pixel, from 0 to 255.
        let light: [Int]

        init(_ canvas: any MTLTexture) {
            (width, height) = (canvas.width, canvas.height)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            light = stride(from: 0, to: bytes.count, by: 4).map { Int(bytes[$0..<$0 + 3].max()!) }
            self.bytes = bytes
        }

        /// How different the two are, as a part of the light in this one.
        func differs(from other: Picture) -> Double {
            let apart = zip(bytes, other.bytes).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            return Double(apart) / Double(bytes.indices.reduce(0) { $0 + ($1 % 4 == 3 ? 0 : Int(bytes[$1])) })
        }

        subscript(x: Int, y: Int) -> Int { light[y * width + x] }
        var brightness: Double { Double(light.reduce(0, +)) / Double(light.count) }

        /// How far the two halves are from each other's mirror image, on average.
        var leaning: Double {
            let apart = (0..<height).reduce(0) { sum, y in
                sum + (0..<width / 2).reduce(0) { $0 + abs(self[$1, y] - self[width - 1 - $1, y]) }
            }
            return Double(apart) / Double(width / 2 * height)
        }
    }

    /// Every Section has another tube, and none of them may be a dark one. In most Palettes the places a third of
    /// the way from each other aren't equally bright, and pure blue is hardly brighter than nothing.
    @Test func everyTubeIsAsBrightAsTheOthers() throws {
        let frames = (0..<3).map { tube in
            var frame = Oscilloscope.Frame()
            frame.tube = Float(tube)
            return frame
        }
        let file = SharedShader.File("Lissajous.metal", "ScopeFrame", frames)
        for palette in Palettes.names.indices where palette != Palettes.cover {
            var u = VizUniforms()
            u.palette = Float(palette)
            for beam in 0..<3 {
                let colors = try SharedShader.answers(
                    "float4(scopeColor(u, f.tube, \(beam)), 1.0)", Array(repeating: (u, 0), count: 3),
                    in: file)
                let bright = colors.map { simd_dot($0, [0.2126, 0.7152, 0.0722, 0]) }
                let (least, most) = (bright.min()!, bright.max()!)
                #expect(
                    least > 0.45 && most < 1.35 * least, "\(Palettes.names[palette]), beam \(beam): \(bright)"
                )
            }
        }
    }

    /// The phosphor is a texture as large as the window, half of it, and when that changes there is another one.
    @Test func whatGlowsOnIsStillThereInALargerWindow() async throws {
        let (one, other) = (try await Stage(), try await Stage())
        for stage in [one, other] {
            stage.tuning.options["afterglow"] = 3
            try stage.play(44)
        }
        let same = try one.play(1)
        other.size = (400, 250)
        let larger = try other.play(1)
        #expect(
            abs(larger.brightness / same.brightness - 1) < 0.1, "\(larger.brightness), \(same.brightness)")
    }

    /// Each of them at one end against the other end.
    @Test(arguments: ["tube", "afterglow", "focus", "grid"])
    func everyOptionChangesThePicture(id: String) async throws {
        #expect(LissajousVisualizer.descriptor.options.count == 4)
        let option = try #require(LissajousVisualizer.descriptor.options.first { $0.id == id })
        var pictures: [Picture] = []
        for value in [option.range.lowerBound, option.range.upperBound] {
            // Large enough that the lines are wider than a pixel.
            let stage = try await Stage(size: (1_280, 800))
            stage.tuning.options[id] = value
            pictures.append(try stage.play(40))
        }
        let far = pictures[0].differs(from: pictures[1])
        #expect(far > 0.08, "\(id): \(far)")
    }

    /// It shows both channels and not only which notes there are.
    @Test func theSoundItselfShakesTheBeams() async throws {
        let (one, other) = (try await Stage(size: (1_280, 800)), try await Stage(size: (1_280, 800)))
        other.isSeen = false
        let far = try one.play(40).differs(from: try other.play(40))
        #expect(far > 0.05, "\(far)")
    }

    /// As on a real one there is a trigger. A tone that lasts is another 800 samples in every frame, and yet what it
    /// draws stands still.
    @Test func aToneThatLastsStandsStill() async throws {
        let (one, other) = (try await Stage(), try await Stage())
        for stage in [one, other] { stage.tones = [(100, 0.3), (437, 0.1), (3_310, 0.02)] }
        other.pace = 803
        let far = try one.play(40).differs(from: try other.play(40))
        #expect(far < 0.02, "\(far)")
    }

    /// The sound moves a place of a beam only across the way that the beam takes there, never far, and the bass not at
    /// all. Along it there would be beads on the line, and with much more there would be knots.
    @Test func theSoundMovesABeamALittleAndOnlyToTheSide() throws {
        let context = try #require(MetalRenderContext.shared)
        func points(_ loudness: Float, beam: Int) throws -> [SIMD2<Float>] {
            var state: UInt64 = 7
            var snapshot = AudioSnapshot()
            snapshot.stereo = snapshot.stereo.map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return SIMD2(Float(state >> 40 & 0xff), Float(state >> 50 & 0xff)) / 127.5 * loudness
                    - loudness
            }
            let music = try MusicTextures(device: context.device)
            music.advance(to: SongMoment(), hearing: snapshot, passed: 1 / 60)
            var frame = Oscilloscope.Frame()
            (frame.size, frame.tremor) = (.one, SIMD4(repeating: 1))
            (frame.start, frame.span) = (SIMD4(repeating: 3_000), SIMD4(repeating: 2_000))
            frame.fine = SIMD4(repeating: 6)
            let values =
                [frame].withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float>.self)) }
                + Array(repeating: Oscilloscope.figure(.init(low: 2, high: 3), turn: 0.1), count: 3).flatMap {
                    $0
                }
            // As an array, because on its own the frame ends before its padding, and then every wave was one too far on and
            // the last one was whatever came after the buffer.
            try #require(values.count == 12 + 3 * Oscilloscope.waves)
            let here = "*(constant ScopeFrame*)structs, structs + 12"
            return try SharedShader.answers(
                "scopePoint(\(here), \(here), stereo, \(beam), x)",
                (0...800).map { (VizUniforms(), Float($0) / 800) }, music: music,
                in: SharedShader.File("Lissajous.metal", "float4", values)
            ).map { SIMD2($0.x, $0.y) }
        }
        for (beam, most) in [Float(0), 0.06, 0.08].enumerated() {
            let (still, shaken) = (try points(0, beam: beam), try points(1, beam: beam))
            var farthest: Float = 0
            for place in 1..<800 {
                let (moved, way) = (shaken[place] - still[place], still[place + 1] - still[place - 1])
                farthest = max(farthest, simd_length(moved))
                #expect(abs(simd_dot(moved, simd_normalize(way))) < 0.05 * simd_length(moved) + 1e-4)
            }
            #expect(farthest <= most + 1e-4 && farthest >= 0.6 * most, "\(beam): \(farthest)")
        }
    }

    // MARK: - What glows on

    /// What the light of a beam adds up to across its line is the same wherever it was a frame ago, and between there
    /// and here it is even. When the phosphor had one line for each frame, everything that grew was a set of rings.
    @Test func aLineThatMovesLeavesAnEvenGlow() throws {
        let places = stride(from: Float(-3), to: 15, by: 0.05).map { $0 }
        func light(_ swept: Float) throws -> [Float] {
            try SharedShader.answers(
                "float4(scopeLight(ScopeBeamOut{float4(0.0), float2(5.0, x), 10.0, u.time, 1.0, 1.0, 0.0, float3(0.0)}))",
                places.map {
                    var u = VizUniforms()
                    u.time = swept
                    return (u, $0)
                }, in: SharedShader.File("Lissajous.metal", "ScopeFrame", [Oscilloscope.Frame()])
            ).map(\.x)
        }
        let still = try light(0).reduce(0, +)
        for swept: Float in [0.1, 0.25, 1, 3, 10] {
            let moved = try light(swept)
            #expect(abs(moved.reduce(0, +) / still - 1) < 0.06, "\(swept): \(moved.reduce(0, +) / still)")
            let between = zip(places, moved).filter { $0.0 > 2.5 && $0.0 < swept - 2.5 }.map(\.1)
            #expect((between.max() ?? 1) < 1.02 * (between.min() ?? 1))
        }
    }

    /// The same in the picture: the ring of a Drop runs over an empty glass, 15 pixels in a frame.
    @Test func theRingOfADropLeavesNoLinesBehind() async throws {
        let stage = try await Stage(size: (1_280, 800))
        stage.levels = SIMD3(0, 0, 0.8)
        for id in ["tube", "grid"] { stage.tuning.options[id] = 0 }
        stage.tuning.options["afterglow"] = 3
        try stage.play(60)
        stage.moment.sinceDrop = 0
        let picture = try stage.play(16)
        // Straight up from the middle, where nothing else is.
        let line = (60...180).map { picture[640, $0] }
        let bumps = (7..<line.count - 7).map { abs(2 * line[$0] - line[$0 - 7] - line[$0 + 7]) }
        #expect(line.min()! > 20 && bumps.max()! < 6, "\(line)")
    }

    /// Where it gets to the rim, that lights up.
    @Test func theRingOfADropLightsUpTheRim() async throws {
        let stage = try await Stage()
        stage.levels = SIMD3(0, 0, 0.8)
        for id in ["tube", "grid"] { stage.tuning.options[id] = 0 }
        try stage.play(60)
        stage.moment.sinceDrop = 0
        // At the top, at the side and in between: the ring is there at different times.
        var most = [0, 0, 0]
        var before = [0, 0, 0]
        for frame in 0..<48 {
            let picture = try stage.play(1)
            let rim = [picture[160, 2], picture[60, 2], picture[2, 100]]
            if frame == 10 { before = rim }
            most = zip(most, rim).map { max($0, $1) }
        }
        for (lit, unlit) in zip(most, before) { #expect(lit > unlit + 30, "\(most), \(before)") }
    }

    /// A twin is the other way around on the other side, so all of it is as in a mirror.
    @Test func aDropMakesTheTwoSidesAlike() async throws {
        let stage = try await Stage(places: -0.6...0.6)
        let before = try stage.play(130)
        stage.moment.sinceDrop = 0
        // Four beats later the phosphor has forgotten what was there before.
        let after = try stage.play(130)
        #expect(before.leaning > 4, "\(before.leaning)")
        #expect(after.leaning < 1, "\(after.leaning) of \(after.brightness)")
        #expect(after.brightness > 0.8 * before.brightness)
    }

    /// Neither a beam nor the ring of a Drop gets past the rim of the glass.
    @Test(arguments: [2, 10, 20, 30, 36, 40, 44]) func nothingIsDrawnBesideTheGlass(frames: Int) async throws
    {
        let stage = try await Stage()
        try stage.play(60)
        stage.moment.sinceDrop = 0
        let picture = try stage.play(frames)
        // The corners, which are round.
        let corner = [(0, 0), (4, 1), (1, 4), (3, 3)]
        let light = corner.flatMap { x, y in
            [picture[x, y], picture[319 - x, y], picture[x, 199 - y], picture[319 - x, 199 - y]]
        }
        #expect(light.max()! < 20, "\(light)")
        #expect(picture.light.max()! > 150)
    }
}
