import Foundation
import Metal
import simd

/// Fireworks over a city by the water: shells that open on the beat, smoke that is lit by the next ones, and all of
/// it once more on the waves.
///
/// Bass makes the shells large and the water rough, the middle makes them dense and says of what kind they are, and
/// treble is whatever crackles and glitters, and the fountains on the quay. `FireworkShow` is the crew that fires
/// them, and the comment at the top of Fireworks.metal walks through the passes.
final class FireworksVisualizer: Visualizer {
    /// Shader slots for this visualizer's options. Fireworks.metal reads none of them: they reach it as numbers of
    /// shells, as smoke, as wind and as the height of the houses.
    enum Opt {
        static let shells = 0
        static let smoke = 1
        static let city = 2
        static let wind = 3
    }

    static let descriptor = VisualizerDescriptor(
        id: "fireworks",
        name: "Fireworks",
        tagline: "Fireworks on the beat over a city by the water",
        palette: Palettes.own,
        ownColors: [
            SIMD3(1.00, 0.72, 0.32), SIMD3(1.00, 0.20, 0.25), SIMD3(0.35, 0.95, 0.50),
            SIMD3(0.30, 0.50, 1.00),
        ],
        energy: 0.35...1.0, isBright: false,
        options: [
            VisualizerOption(
                id: "shells", name: "Shells", range: 0.5...2.0, defaultValue: 1.0, slot: Opt.shells),
            VisualizerOption(
                id: "smoke", name: "Smoke", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.smoke),
            VisualizerOption(id: "city", name: "City", range: 0.0...1.5, defaultValue: 1.0, slot: Opt.city),
            VisualizerOption(id: "wind", name: "Wind", range: -1.0...1.0, defaultValue: 0.35, slot: Opt.wind),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    // MARK: - What the shaders get

    /// Mirrored by `FireworksFrame` in Fireworks.metal.
    nonisolated struct Frame {
        var zenith: SIMD4<Float>
        var horizon: SIMD4<Float>
        var lamp: SIMD4<Float>
        var cool: SIMD4<Float>
        var spark: SIMD4<Float>
        var first: SIMD4<Float>
        var second: SIMD4<Float>
        var air: FireworkShow.Air
        var room: Float = 0
    }

    /// Mirrored by `FireworksShell`.
    nonisolated struct Shell {
        var at: SIMD2<Float>
        var from: SIMD2<Float>
        var age: Float
        var rise: Float
        var pace: Float
        var seed: Float
        var size: Float
        var kind: Float
        var life: Float
        var stars: Float
        var burst: Float
        var swell: Float
        var flare: Float
        var first: SIMD4<Float>
        var second: SIMD4<Float>

        init(_ shell: FireworkShow.Shell, _ colors: FireworkColors) {
            let order = shell.order
            // Of a rocket the shader wants to know where it is going to, because its tail is on the way there. One
            // that has opened is there.
            at = shell.age == nil ? order.apex + (shell.at - shell.risen) : shell.place
            from = order.from
            age = shell.age ?? (shell.isHeld ? -2 : -1)
            (rise, pace) = shell.age == nil ? (shell.rise, shell.waited > 0 ? 0 : shell.pace) : (1, 0)
            seed = Float(order.number % 4096)
            (size, kind, life) = (order.size, Float(order.kind.rawValue), order.life)
            (stars, burst, swell, flare) = (Float(order.stars), shell.burst, shell.swell, shell.flare)
            first = SIMD4(colors.color(order.first), order.crackle)
            second = SIMD4(colors.color(order.second), shell.light)
        }
    }

    /// Mirrored by `FireworksPuff`.
    nonisolated struct Puff {
        var at: SIMD2<Float>
        var foot: SIMD2<Float>
        var size: Float
        var amount: Float
        var seed: Float
        var age: Float

        init(_ puff: FireworkShow.Puff) {
            (at, foot, size) = (puff.at, puff.foot ?? puff.at, puff.size)
            (amount, seed, age) = (puff.amount * puff.shows, puff.seed, puff.age)
        }
    }

    /// Mirrored by `FireworksLight`.
    nonisolated struct Light {
        var color: SIMD4<Float>
        var at: SIMD2<Float>
        var reach: Float
        var room: Float = 0

        init(_ light: FireworkShow.Light, _ colors: FireworkColors) {
            let burning = simd_mix(
                colors.color(light.first), colors.color(light.second), SIMD3(repeating: light.turned))
            let color = simd_mix(burning, SIMD3(1, 0.86, 0.68), SIMD3(repeating: 0.55 * light.white))
            self.color = SIMD4(color * light.strength, 0)
            (at, reach) = (light.at, light.reach)
        }
    }

    /// One of the fountains on the quay. Mirrored by `FireworksFountain`.
    nonisolated struct Fountain {
        var x: Float
        /// How high it gets, up to 1.
        var high: Float
        /// The part of the spectrum that it listens to, 0 to 1.
        var band: Float
        var seed: Float

        /// For a picture that is so wide to either side of the middle. They stand at uneven distances and are of
        /// uneven heights, because five alike looked like a fence. The lowest is the one in front of the towers.
        static func all(_ half: Float) -> [Fountain] {
            let places: [(x: Float, high: Float, band: Float)] = [
                (0.27, 0.86, 0.74), (-0.65, 1.0, 0.82), (0.69, 0.66, 0.90), (-0.25, 0.52, 0.78),
                (-1.02, 0.62, 0.88), (1.16, 0.94, 0.80), (-1.52, 0.90, 0.76), (1.69, 0.60, 0.86),
            ]
            let narrow = min(half / 0.8, 1)
            return places.enumerated().map { index, place in
                Fountain(
                    x: place.x * narrow, high: place.high * narrow, band: place.band, seed: Float(index))
            }.filter { abs($0.x) < half - 0.08 * narrow }
        }
    }

    // MARK: - Drawing

    /// Smoke and air are drawn at a quarter of the size, and what the water mirrors at half of it. Close by, where
    /// the waves throw it about the most, the water reads small copies of that.
    private nonisolated static let airScale = 4
    private nonisolated static let mirrorScale = 2
    private nonisolated static let softScale = 8
    private nonisolated static let softestScale = 32
    private nonisolated static let noiseSize = 512
    private nonisolated static let fountainSparks = 420
    /// What `setVertexBytes` takes at once.
    private nonisolated static let puffsPerDraw = 4096 / MemoryLayout<Puff>.stride
    /// As in Fireworks.metal, in heights of the picture.
    nonisolated static let horizon: Float = 0.27
    nonisolated static let cityHeight: Float = 0.36
    /// Water reads this six times for a pixel, and half floats with an alpha would take twice as long.
    private nonisolated static let mirrorFormat = MTLPixelFormat.rg11b10Float
    private nonisolated static let smokeFormat = MTLPixelFormat.r16Float
    private nonisolated static let airFormats: [MTLPixelFormat] = [HDRFinish.format, .rg11b10Float]
    private nonisolated static let cityFormats: [MTLPixelFormat] = [.rgba8Unorm, .rg8Unorm]

    private enum Binding {
        static let frame = 3
        static let heights = 4
        static let list = 5
        static let detail = 6
        static let noise = 0
        static let air = 1
        static let near = 2
        static let far = 3
        static let shine = 4
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let noise: any MTLComputePipelineState
        fileprivate let city: any MTLRenderPipelineState
        fileprivate let puff: any MTLRenderPipelineState
        fileprivate let air: any MTLRenderPipelineState
        fileprivate let sky: any MTLRenderPipelineState
        fileprivate let houses: any MTLRenderPipelineState
        fileprivate let star: any MTLRenderPipelineState
        fileprivate let golden: any MTLRenderPipelineState
        fileprivate let bang: any MTLRenderPipelineState
        fileprivate let rocket: any MTLRenderPipelineState
        fileprivate let fountain: any MTLRenderPipelineState
        fileprivate let mirror: any MTLRenderPipelineState
        fileprivate let quarter: any MTLRenderPipelineState
        fileprivate let water: any MTLRenderPipelineState
        fileprivate let finish: HDRFinish.Pipelines

        init(device: any MTLDevice, library: any MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(
                _ vertex: String, _ fragment: String, _ formats: [MTLPixelFormat] = [HDRFinish.format],
                _ blend: Blend? = nil
            ) throws -> any MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library, vertex: vertex, fragment: fragment,
                    pixelFormats: formats, blend: blend)
            }
            func sparks(
                _ vertex: String, _ fragment: String = "fireworksSparkFragment"
            ) throws -> any MTLRenderPipelineState {
                try pipeline(vertex, fragment, [HDRFinish.format], .additive)
            }
            noise = try makeComputePipeline(
                device: device, library: library, function: "fireworksNoiseKernel")
            city = try pipeline("fullscreenVertex", "fireworksCityFragment", FireworksVisualizer.cityFormats)
            puff = try pipeline(
                "fireworksPuffVertex", "fireworksPuffFragment", [FireworksVisualizer.smokeFormat], .additive)
            air = try pipeline("fullscreenVertex", "fireworksAirFragment", FireworksVisualizer.airFormats)
            sky = try pipeline("fireworksBandVertex", "fireworksSkyFragment")
            houses = try pipeline(
                "fireworksBandVertex", "fireworksHousesFragment", [HDRFinish.format],
                Blend(source: .one, destination: .oneMinusSourceAlpha))
            star = try sparks("fireworksStarVertex")
            golden = try sparks("fireworksStarVertex", "fireworksEmberFragment")
            bang = try sparks("fireworksBangVertex")
            rocket = try sparks("fireworksRocketVertex")
            fountain = try sparks("fireworksFountainVertex")
            mirror = try pipeline(
                "fullscreenVertex", "fireworksMirrorFragment", [FireworksVisualizer.mirrorFormat])
            quarter = try pipeline(
                "fullscreenVertex", "fireworksQuarterFragment", [FireworksVisualizer.mirrorFormat])
            water = try pipeline("fireworksBandVertex", "fireworksWaterFragment")
            finish = try HDRFinish.Pipelines(device: device, library: library, pixelFormat: pixelFormat)
        }

        func prepare(device: any MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try FireworksVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let pipelines: Pipelines
    private let finish: HDRFinish
    /// Unsafe only to the compiler, as in `OffscreenTarget`.
    private nonisolated(unsafe) let clouds: any MTLTexture
    private nonisolated(unsafe) let waves: any MTLTexture
    private let smoke: OffscreenTarget
    private let air: OffscreenTarget
    private let shine: OffscreenTarget
    private let mirror: OffscreenTarget
    private let soft: OffscreenTarget
    private let softest: OffscreenTarget
    private let near: OffscreenTarget
    private let far: OffscreenTarget
    private var hasNoise = false
    /// What the city was last drawn for.
    private var city = SIMD3<Float>.zero

    private var show = FireworkShow()
    private var afterglow = Afterglow()

    private nonisolated init(_ pipelines: Pipelines, device: any MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        finish = try HDRFinish(pipelines.finish, device: device, width: width, height: height)
        func noise(_ label: String, _ format: MTLPixelFormat) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: Self.noiseSize, height: Self.noiseSize, mipmapped: true)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed(label)
            }
            texture.label = label
            return texture
        }
        clouds = try noise("Clouds", .rg16Unorm)
        waves = try noise("Waves", .rg16Snorm)
        func target(
            _ label: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int
        ) throws -> OffscreenTarget {
            try OffscreenTarget(device: device, format: format, label: label, width: width, height: height)
        }
        smoke = try target("Smoke", Self.smokeFormat, width / Self.airScale, height / Self.airScale)
        air = try target("Air", Self.airFormats[0], width / Self.airScale, height / Self.airScale)
        shine = try target("Shine", Self.airFormats[1], width / Self.airScale, height / Self.airScale)
        mirror = try target("Mirror", Self.mirrorFormat, width / Self.mirrorScale, height / Self.mirrorScale)
        soft = try target("Mirror, soft", Self.mirrorFormat, width / Self.softScale, height / Self.softScale)
        softest = try target(
            "Mirror, softest", Self.mirrorFormat, width / Self.softestScale, height / Self.softestScale)
        near = try target("City", Self.cityFormats[0], width, Self.cityRows(height))
        far = try target("Hills", Self.cityFormats[1], width, Self.cityRows(height))
    }

    private nonisolated static func cityRows(_ height: Int) -> Int {
        Int((cityHeight * Float(height)).rounded(.up))
    }

    func draw(_ frame: VisualizerFrame) {
        let (width, height) = (frame.target.width, frame.target.height)
        let wishes = FireworkShow.Wishes(
            shells: frame.uniforms[parameter: Opt.shells], smoke: frame.uniforms[parameter: Opt.smoke],
            wind: frame.uniforms[parameter: Opt.wind])
        show.advance(frame.uniforms, wishes, now: frame.music.now)
        let slow = afterglow.soften(frame)
        guard let scene = finish.scene(for: frame.target),
            let smoke = smoke.sized(width / Self.airScale, height / Self.airScale),
            let air = air.sized(width / Self.airScale, height / Self.airScale),
            let shine = shine.sized(width / Self.airScale, height / Self.airScale),
            let mirror = mirror.sized(width / Self.mirrorScale, height / Self.mirrorScale),
            let soft = soft.sized(width / Self.softScale, height / Self.softScale),
            let softest = softest.sized(width / Self.softestScale, height / Self.softestScale),
            let near = near.sized(width, Self.cityRows(height)),
            let far = far.sized(width, Self.cityRows(height))
        else { return }

        let colors = FireworkColors(
            wave: frame.uniforms.paletteWave, isOwn: Int(frame.uniforms.palette + 0.5) == Palettes.own)
        let values = colors.frame(show.air, show.colors(frame.uniforms))
        bakeNoise(frame.commandBuffer)

        /// A pass in which everything knows the frame, the uniforms and the slow spectrum.
        func pass(
            _ label: String, _ descriptor: MTLRenderPassDescriptor,
            _ draw: (any MTLRenderCommandEncoder) -> Void
        ) {
            guard let encoder = frame.commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                return
            }
            encoder.label = label
            encoder.setVertexInputs(frame.uniforms, frame.snapshot)
            encoder.setFragmentInputs(slow.uniforms, slow.snapshot)
            encoder.setVertexBytes(of: values, index: Binding.frame)
            encoder.setFragmentBytes(of: values, index: Binding.frame)
            draw(encoder)
            encoder.endEncoding()
        }

        let grown = frame.uniforms[parameter: Opt.city]
        let wanted = SIMD3(Float(width), Float(height), grown)
        if city != wanted {
            pass("City", .offscreen([near, far])) { encoder in
                encoder.setFragmentBytes(of: SIMD2(grown, Float(near.height)), index: Binding.heights)
                encoder.drawFullscreen(pipelines.city)
            }
            city = wanted
        }

        let black = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let puffs = show.puffs.map(Puff.init)
        pass("Smoke", .offscreen([smoke], clear: black)) { encoder in
            encoder.setRenderPipelineState(pipelines.puff)
            encoder.setFragmentTexture(clouds, index: Binding.noise)
            for start in stride(from: 0, to: puffs.count, by: Self.puffsPerDraw) {
                let some = Array(puffs[start..<min(start + Self.puffsPerDraw, puffs.count)])
                encoder.setVertexBytes(of: some, index: Binding.list)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: some.count)
            }
        }
        var lights = show.lights.map { Light($0, colors) }
        if lights.isEmpty { lights = [.dark] }
        pass("Air", .offscreen([air, shine])) { encoder in
            encoder.setFragmentBytes(of: lights, index: Binding.list)
            encoder.setFragmentTextures([clouds, smoke], range: 0..<2)
            encoder.drawFullscreen(pipelines.air)
        }

        pass("Fireworks", .offscreen([scene], clear: black)) { encoder in
            encoder.setFragmentTexture(air, index: Binding.air)
            encoder.setFragmentTexture(shine, index: Binding.shine)
            encoder.setFragmentTexture(near, index: Binding.near)
            encoder.setFragmentTexture(far, index: Binding.far)
            encoder.setVertexTexture(frame.music.past, index: 0)
            band(encoder, pipelines.sky, 0, 1 - Self.horizon)
            band(encoder, pipelines.houses, 0, Self.cityHeight)
            // What falls behind the edge of the water is out.
            let rows = Int(((1 - Self.horizon) * Float(height)).rounded(.up))
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: width, height: min(rows, height)))
            sparks(encoder, frame.uniforms, colors)
        }

        pass("Mirror", .offscreen([mirror])) { encoder in
            encoder.setFragmentTexture(scene, index: 0)
            encoder.drawFullscreen(pipelines.mirror)
        }
        for (whole, quarter) in [(mirror, soft), (soft, softest)] {
            pass("Mirror, softer", .offscreen([quarter])) { encoder in
                encoder.setFragmentTexture(whole, index: 0)
                encoder.drawFullscreen(pipelines.quarter)
            }
        }
        let onto = MTLRenderPassDescriptor.offscreen([scene])
        onto.colorAttachments[0].loadAction = .load
        pass("Water", onto) { encoder in
            encoder.setFragmentTexture(waves, index: 0)
            encoder.setFragmentTexture(mirror, index: 1)
            encoder.setFragmentTexture(soft, index: 2)
            encoder.setFragmentTexture(softest, index: 3)
            band(encoder, pipelines.water, -Self.horizon, 0)
        }

        finish.draw(
            frame, HDRFinish.Look(exposure: 0.95 * simd_smoothstep(0, 1, frame.uniforms.intro), bloom: 0.36))
    }

    /// Everything between two heights, over the whole width.
    private func band(
        _ encoder: any MTLRenderCommandEncoder, _ pipeline: any MTLRenderPipelineState, _ from: Float,
        _ to: Float
    ) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(of: SIMD2(from, to), index: Binding.heights)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// All that burns. An instance is one star or spark. Every draw is for one shell and brings that along, so there
    /// can be as many as there are.
    private func sparks(_ encoder: any MTLRenderCommandEncoder, _ u: VizUniforms, _ colors: FireworkColors) {
        let shells = show.shells.map { ($0, Shell($0, colors)) }
        func draw(
            _ pipeline: any MTLRenderPipelineState, _ isIn: (FireworkShow.Shell) -> Bool = { $0.age != nil },
            vertices: (FireworkShow.Order) -> Int, _ count: (FireworkShow.Order) -> Int
        ) {
            encoder.setRenderPipelineState(pipeline)
            for (shell, bytes) in shells where isIn(shell) && count(shell.order) > 0 {
                encoder.setVertexBytes(of: bytes, index: Binding.list)
                encoder.setVertexBytes(of: UInt32(shell.order.kind.steps), index: Binding.detail)
                encoder.drawPrimitives(
                    type: .triangleStrip, vertexStart: 0, vertexCount: vertices(shell.order),
                    instanceCount: count(shell.order))
            }
        }
        let strip = { (order: FireworkShow.Order) in 2 * (order.kind.steps + 2) }
        draw(pipelines.star, vertices: strip) { $0.kind.isGolden ? 0 : $0.stars }
        draw(pipelines.golden, vertices: strip) { $0.kind.isGolden ? $0.stars : 0 }
        draw(pipelines.bang, vertices: { _ in 4 }, \.bangs)
        draw(pipelines.rocket, { $0.age == nil || $0.flare > 0.01 }, vertices: { _ in 18 }, { _ in 16 })

        encoder.setRenderPipelineState(pipelines.fountain)
        let half = 0.5 * u.resolution.x / u.resolution.y
        for fountain in Fountain.all(half) {
            encoder.setVertexBytes(of: fountain, index: Binding.detail)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Self.fountainSparks)
        }
    }

    /// Once, with the first frame.
    private func bakeNoise(_ commands: any MTLCommandBuffer) {
        guard !hasNoise, let kernel = commands.makeComputeCommandEncoder() else { return }
        kernel.label = "Fireworks noise"
        kernel.setTextures([clouds, waves], range: 0..<2)
        kernel.dispatch(pipelines.noise, width: Self.noiseSize, height: Self.noiseSize)
        kernel.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: clouds)
        blit.generateMipmaps(for: waves)
        blit.endEncoding()
        hasNoise = true
    }
}

nonisolated extension FireworksVisualizer.Light {
    /// For when there is none, because the shader wants to have something bound.
    static let dark = Self(
        FireworkShow.Light(at: .zero, reach: 1, strength: 0, first: 0, second: 0, turned: 0, white: 0),
        FireworkColors.gold)
}

nonisolated extension FireworkShow.Kind {
    /// How many places on its way the strip of a star goes through. The longer its tail, the more.
    var steps: Int {
        switch self {
        case .peony, .ring, .crackle: 5
        case .crossette, .mine: 7
        case .chrysanthemum: 9
        case .palm: 16
        case .willow: 16
        }
    }
}

nonisolated extension FireworkShow.Order {
    /// How many small bangs and glints there are at most.
    var bangs: Int {
        switch kind {
        case .crackle: Int(Float(stars) * (1.6 + 2.4 * crackle))
        case .palm: stars / 2
        case .mine: stars
        default: stars / 2
        }
    }
}

/// What the light of a burning star is like at a place in the Palette, and the rest of the colors.
///
/// Own has the colors that chemistry allows: charcoal and iron for gold, calcium, strontium, copper, sodium and
/// barium. Everything here is linear light.
nonisolated struct FireworkColors {
    private let wave: PaletteWave
    private let isOwn: Bool
    /// The place in the Palette with the coolest color, which is that of the sky. In Prism a sky from anywhere else is
    /// green or red, and no night.
    private let coolest: Float

    static let gold = FireworkColors(wave: Palettes.wave(Palettes.prism), isOwn: true)

    init(wave: PaletteWave, isOwn: Bool) {
        (self.wave, self.isOwn) = (wave, isOwn)
        func warmth(_ place: Float) -> Float {
            let color = simd_clamp(wave.color(place), .zero, .one)
            // One that is nearly black has no temperature.
            return simd_dot(color, [1, 0.8, -1.2]) / max(color.max(), 0.3)
        }
        coolest = isOwn ? 0 : (0..<24).map { Float($0) / 24 }.min { warmth($0) < warmth($1) } ?? 0
    }

    private static let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    private static let burning: [SIMD3<Float>] = [
        [1.00, 0.56, 0.17],  // gold
        [1.00, 0.33, 0.07],  // orange
        [1.00, 0.10, 0.12],  // red
        [1.00, 0.13, 0.42],  // pink
        [0.46, 0.14, 1.00],  // violet
        [0.10, 0.27, 1.00],  // blue
        [0.05, 0.72, 0.86],  // aqua
        [0.10, 0.88, 0.20],  // green
    ]

    func color(_ place: Float) -> SIMD3<Float> {
        guard isOwn else { return lit(wave.color(place)) }
        let index = Int((place * 8).rounded(.down))
        return Self.burning[((index % 8) + 8) % 8]
    }

    /// A color of the Palette as strong as a star, but no brighter than one of those above.
    private func lit(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let color = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1))
        // Black can't burn, so a black in a cover gets to be white.
        var light = SIMD3(pow(color.x, 2.2), pow(color.y, 2.2), pow(color.z, 2.2)) + 0.004
        light /= light.max()
        let brightness = simd_dot(light, Self.luma)
        return light * min(0.62 / max(brightness, 0.01), 1)
    }

    /// `own`, or on the way from there to a color of the Palette, as strong as that. By luminance alone a blue would
    /// come out glaring, and by its strongest part alone a green night would be as bright as a day.
    private func like(_ own: SIMD3<Float>, _ place: Float, by share: Float = 0.75) -> SIMD4<Float> {
        guard !isOwn else { return SIMD4(own, 0) }
        let light = lit(wave.color(place)) + 0.08
        let color = simd_mix(own, light * own.max() / light.max(), SIMD3(repeating: share))
        let most = 1.3 * simd_dot(own, Self.luma) / simd_dot(color, Self.luma)
        return SIMD4(color * min(most, 1), 0)
    }

    /// `act` has the two colors that everything else is played in.
    func frame(_ air: FireworkShow.Air, _ act: (Float, Float)) -> FireworksVisualizer.Frame {
        func hours(_ dusk: SIMD3<Float>, _ night: SIMD3<Float>, _ haze: SIMD3<Float>) -> SIMD3<Float> {
            dusk * air.dusk + night * air.night + haze * air.haze
        }
        return FireworksVisualizer.Frame(
            zenith: like(
                hours([0.0045, 0.009, 0.026], [0.0022, 0.0036, 0.010], [0.008, 0.005, 0.020]), coolest,
                by: 0.5),
            horizon: like(
                hours([0.022, 0.036, 0.074], [0.008, 0.013, 0.028], [0.034, 0.018, 0.044]), coolest,
                by: 0.5),
            lamp: like([1.0, 0.56, 0.22], 0.08), cool: like([0.62, 0.80, 1.0], 0.70),
            spark: SIMD4(color(0), 0), first: SIMD4(color(act.0), 0), second: SIMD4(color(act.1), 0), air: air
        )
    }
}
