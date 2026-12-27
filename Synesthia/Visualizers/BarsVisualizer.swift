import Metal

/// The studio console: a mixing desk seen from the producer's chair, where
/// every piece of hardware is playing the track.
///
/// The meter bridge stands vertically at the back — a wall of segmented LED
/// columns reading the 64-band spectrum, with peak-hold caps, over-lamps, and
/// a printed dB scale — flanked by two lamp-lit analog VU meters (program on
/// the left, peak on the right) with a phosphor scope between them carrying
/// the waveform. In front of it the desk surface recedes in perspective:
/// one channel strip per slice of the spectrum, each with a moving fader, an
/// EQ knob with an LED collar, and a channel lamp, all lit by the colored
/// spill of the meter wall above.
///
/// Everything a real console does with a *time constant* is simulated on the
/// CPU here rather than in the shader, because those behaviors need memory
/// between frames: attack/release ballistics per column, peak-hold caps that
/// hang and then accelerate downward, fader smoothing, slow knob drift, and
/// the second-order spring that gives the VU needles their overshoot and
/// bounce. `state` is the result — one small float buffer handed to the
/// shaders each frame, which do little but draw it.
///
/// Nearly all of the console is furniture, so it is drawn once: `barsBakeFragment`
/// renders everything that never moves into `baked`, which stays good until the
/// window, the palette or an option changes. A frame is one pass that reads it back
/// and lays opaque quads over the places where something is moving.
final class BarsVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kBarsOpt…`
    /// constants in Bars.metal. Same idea as `Slot` below, applied to the
    /// option block instead of the state buffer — and the reason the descriptor
    /// declares `slot:` by name rather than relying on the array's order.
    /// `optionSlotsMatchTheShaderConstants` pins these against the MSL table.
    private enum Opt {
        static let columns = 0
        static let segments = 1
        static let peakHold = 2
        static let glow = 3
        static let showDesk = 4
        static let desk = 5
        static let channels = 6
        static let meters = 7
    }

    static let descriptor = VisualizerDescriptor(
        id: "bars",
        name: "Bars",
        tagline: "A producer's console: a wall of LED meters, VU needles, and moving faders",
        energy: 0.2...1, isBright: false,
        options: [
            VisualizerOption(
                id: "columns", name: "Columns", range: 8...64, defaultValue: 40, slot: Opt.columns),
            VisualizerOption(
                id: "segments", name: "LED segments", range: 0...40, defaultValue: 22,
                slot: Opt.segments),
            VisualizerOption(
                id: "peaks", name: "Peak hold", range: 0.0...2.0, defaultValue: 1.0,
                slot: Opt.peakHold),
            VisualizerOption(
                id: "glow", name: "Glow", range: 0.3...2.5, defaultValue: 1.0, slot: Opt.glow),
            .toggle(
                id: "deskPanel", name: "Show desk panel", defaultOn: true, slot: Opt.showDesk),
            VisualizerOption(
                id: "desk", name: "Desk", range: 0.0...1.0, defaultValue: 0.6, slot: Opt.desk),
            VisualizerOption(
                id: "channels", name: "Channels", range: 4...16, defaultValue: 8,
                slot: Opt.channels),
            VisualizerOption(
                id: "meters", name: "Meters", range: 0.0...2.0, defaultValue: 1.0,
                slot: Opt.meters),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    /// Offsets into `state`, in floats. Mirrored by the `kBars…` constants in
    /// Bars.metal — the two must stay in sync.
    nonisolated enum Slot {
        /// 64 column heights after attack/release ballistics, 0…1.
        static let heights = 0
        /// 64 peak-hold caps, 0…1.
        static let peaks = 64
        /// 16 channel-strip fader positions, 0…1.
        static let faders = 128
        /// 16 slow-drifting knob values, 0…1.
        static let knobs = 144
        /// The two VU needle positions (program, peak), 0…1.
        static let vu = 160
        /// Console lamp brightness (the Pulse, smoothed), 0…1.
        static let lamp = 162
        /// 64 colors as r, g, b: the light each column throws onto the desk.
        static let spill = 163
        static let count = 355
    }

    static let maxChannels = 16

    /// How the quads of a frame are dealt out, as ranges of instances of the
    /// vertex function that places them. Mirrored by how the vertex functions in
    /// Bars.metal split up the instance index, and by their `kBarsSweepStrips`,
    /// `kBarsTubeRows` and `kBarsCapRows`.
    struct Quads {
        static let sweepStrips = 16
        static let tubeRows = 40
        static let capRows = 3

        /// Strips across the metal, then the floor on both sides of the desk and
        /// one wedge of desk per column.
        let console: Range<Int>
        /// `barsStripVertex` places these: the fader of every channel strip, then
        /// the other end, with the knob and the lamp.
        let faders: Range<Int>
        let knobs: Range<Int>
        /// `barsBayVertex` places these: two VU meters and their cards, two
        /// needles, two clusters of indicators, the scope, and the bay as a whole.
        let meters = 0..<4
        let needles = 4..<6
        let clusters = 6..<8
        let scope = 8..<9
        let bay = 9..<10
        /// `barsLedVertex` places these: a row per LED segment, or slice of an
        /// unsegmented tube, then a row of over-lamps and the LEDs behind the peak
        /// caps, then the rows the gloss shelf reflects. At its shortest the
        /// ladder is a little over three shelves tall.
        let leds: Range<Int>
        let lamps: Range<Int>
        let reflection: Range<Int>

        init(columns: Int, segments: Int, channels: Int) {
            let rows = segments >= 2 ? segments : Self.tubeRows
            console = 0..<(Self.sweepStrips + columns + 2)
            faders = 0..<channels
            knobs = channels..<(2 * channels)
            leds = 0..<(columns * rows)
            lamps = leds.upperBound..<(leds.upperBound + columns * (1 + Self.capRows))
            reflection = lamps.upperBound..<(lamps.upperBound + columns * (rows / 3 + 1))
        }
    }

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let bake: MTLRenderPipelineState
        // One per kind of quad: a fragment function that knows only what can show
        // up in it is a good deal faster than one that knows the whole console.
        fileprivate let console, fader, knob, meter, needle, cluster: MTLRenderPipelineState
        fileprivate let scope, bay, led, tube, lamp, mirror: MTLRenderPipelineState

        init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                try makeRenderPipeline(
                    device: device, library: library,
                    vertex: vertex, fragment: fragment, pixelFormat: pixelFormat)
            }
            console = try pipeline("barsConsoleVertex", "barsConsoleFragment")
            fader = try pipeline("barsStripVertex", "barsFaderFragment")
            knob = try pipeline("barsStripVertex", "barsKnobFragment")
            meter = try pipeline("barsBayVertex", "barsMeterFragment")
            needle = try pipeline("barsBayVertex", "barsNeedleFragment")
            cluster = try pipeline("barsBayVertex", "barsClusterFragment")
            scope = try pipeline("barsBayVertex", "barsScopeFragment")
            bay = try pipeline("barsBayVertex", "barsBayFragment")
            led = try pipeline("barsLedVertex", "barsLedFragment")
            tube = try pipeline("barsLedVertex", "barsTubeFragment")
            lamp = try pipeline("barsLedVertex", "barsLampFragment")
            mirror = try pipeline("barsLedVertex", "barsMirrorFragment")
            bake = try makeRenderPipeline(
                device: device, library: library,
                vertex: "fullscreenVertex", fragment: "barsBakeFragment",
                pixelFormat: BarsVisualizer.bakedFormat)
        }

        func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try BarsVisualizer(self, device: device, width: width, height: height)
        }
    }

    private nonisolated static let bakedFormat = MTLPixelFormat.bgra8Unorm_srgb

    private let pipelines: Pipelines
    /// The console with everything on it switched off, as linear light. The sRGB
    /// format spends its eight bits the way the exposure curve will, so the dark
    /// panel doesn't band; `a` is a mask (see the comment at the top of Bars.metal).
    private let baked: OffscreenTarget
    /// What `baked` was drawn for.
    private var bakedFor: Furniture?
    /// The whole per-frame simulation result; copied to the GPU as one small
    /// constant buffer (well under the 4 KB `setFragmentBytes` limit).
    private var state = [Float](repeating: 0, count: Slot.count)
    /// Remaining hang time per column before its peak cap starts to fall.
    private var holdTimers = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// Downward velocity of each peak cap; grows while falling, so caps drop
    /// slowly at first and then accelerate, like a real PPM's release.
    private var fallSpeed = [Float](repeating: 0, count: AudioSnapshot.bandCount)
    /// Needle angular velocities for the second-order VU ballistics.
    private var needleVelocity = SIMD2<Float>(0, 0)
    /// Last frame's column/channel counts, so changing them re-zeroes the
    /// meters instead of leaving a stale cap hanging over a new column.
    private var columnCount = 0
    private var channelCount = 0

    /// Everything the parts that don't move depend on. All of the options, not
    /// just the ones the bake reads today: redrawing it is cheap enough to do on
    /// every frame of a drag, while a missed option is a picture that stays wrong.
    struct Furniture: Equatable {
        let resolution: SIMD2<Float>
        /// The colors and not the palette's index, or a new cover would leave the console
        /// in the colors of the last one.
        let palette: PaletteWave
        let options: [Float]

        init(_ u: VizUniforms) {
            resolution = u.resolution
            palette = u.paletteWave
            options = (0..<VizUniforms.parameterCount).map { u[parameter: $0] }
        }
    }

    private nonisolated init(_ pipelines: Pipelines, device: MTLDevice, width: Int, height: Int) throws {
        self.pipelines = pipelines
        baked = try OffscreenTarget(
            device: device, format: Self.bakedFormat, label: "Bars furniture", width: width, height: height)
    }

    func draw(_ frame: VisualizerFrame) {
        let (target, commandBuffer) = (frame.target, frame.commandBuffer)
        let (uniforms, snapshot) = (frame.uniforms, frame.snapshot)
        update(uniforms: uniforms, snapshot: snapshot)
        guard let furniture = bakeIfStale(uniforms: uniforms, commandBuffer: commandBuffer) else { return }

        // Last, because this blocks until Core Animation hands a drawable over.
        guard let pass = target.pass(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        encoder.setVertexInputs(uniforms, snapshot)
        encoder.setVertexBytes(of: state, index: 3)
        encoder.setFragmentInputs(uniforms, snapshot)
        encoder.setFragmentBytes(of: state, index: 3)
        encoder.setFragmentTexture(furniture, index: 0)

        func draw(_ quads: Range<Int>, with pipeline: MTLRenderPipelineState) {
            encoder.setRenderPipelineState(pipeline)
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: quads.count, baseInstance: quads.lowerBound)
        }
        // Back to front. Every quad is opaque, so where two overlap an Apple GPU
        // shades only the later one.
        let segments = Self.segments(uniforms)
        let quads = Quads(columns: columnCount, segments: segments, channels: channelCount)
        draw(quads.console, with: pipelines.console)
        draw(quads.faders, with: pipelines.fader)
        draw(quads.knobs, with: pipelines.knob)
        draw(quads.meters, with: pipelines.meter)
        draw(quads.needles, with: pipelines.needle)
        draw(quads.clusters, with: pipelines.cluster)
        draw(quads.scope, with: pipelines.scope)
        draw(quads.bay, with: pipelines.bay)
        draw(quads.leds, with: segments >= 2 ? pipelines.led : pipelines.tube)
        draw(quads.lamps, with: pipelines.lamp)
        draw(quads.reflection, with: pipelines.mirror)
        encoder.endEncoding()
    }

    /// The baked console, redrawn first if the window, the colors or an option
    /// changed. Nil only if the texture can't be allocated.
    private func bakeIfStale(uniforms: VizUniforms, commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let wanted = Furniture(uniforms)
        guard bakedFor != wanted else { return baked.texture }
        // Forgotten before anything can fail, because a new size throws the old
        // picture away even when there is no new one to follow it.
        bakedFor = nil
        guard let texture = baked.sized(Int(uniforms.resolution.x), Int(uniforms.resolution.y)),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: .offscreen([texture]))
        else { return nil }
        encoder.setFragmentBytes(of: uniforms, index: 0)
        encoder.drawFullscreen(pipelines.bake)
        encoder.endEncoding()
        bakedFor = wanted
        return texture
    }

    static func segments(_ u: VizUniforms) -> Int {
        Int(u[parameter: Opt.segments] + 0.5)
    }

    static func columns(_ u: VizUniforms) -> Int {
        min(max(Int(u[parameter: Opt.columns].rounded()), 8), AudioSnapshot.bandCount)
    }

    static func channels(_ u: VizUniforms) -> Int {
        min(max(Int(u[parameter: Opt.channels].rounded()), 4), maxChannels)
    }

    // MARK: - Meter simulation

    /// Advances one frame of console physics.
    ///
    /// Audio arrives already smoothed by `AudioAnalyzer`, but a meter's
    /// character *is* its ballistics, so the bands get a second, deliberately
    /// hardware-shaped envelope here: a ~12 ms attack so hits snap up instantly
    /// and a ~300 ms release so they fall back at a readable rate.
    ///
    /// Accents read from `uniforms` rather than `snapshot` wherever both
    /// carry the value, because the host damps the uniform copy when Reduce
    /// Motion is on; the per-band data has no uniform equivalent, so it is
    /// scaled by `sensitivity` (also damped) instead.
    private func update(uniforms u: VizUniforms, snapshot: AudioSnapshot) {
        let dt = min(max(u.dt, 0), 1.0 / 20)
        let cols = Self.columns(u)
        let chans = Self.channels(u)
        if cols != columnCount || chans != channelCount {
            columnCount = cols
            channelCount = chans
            resetMeters()
        }

        let sensitivity = max(u.sensitivity, 0.01)
        let attack = 1 - exp(-dt / 0.012)
        let release = 1 - exp(-dt / 0.30)
        // Peak hold slider: how long a cap hangs before it falls, and how
        // fast it accelerates once it does — caps drop slowly at first and
        // then run, like a real PPM's release. At 0 they collapse onto the
        // bars, and the shader fades them out entirely on the same slider.
        let holdAmount = min(max(u[parameter: Opt.peakHold], 0), 2)
        let hangTime = 0.85 * holdAmount
        let fallAcceleration = 0.55 / max(holdAmount, 0.25)

        let palette = u.paletteWave
        var loudest: Float = 0
        for column in 0..<cols {
            let range = Self.bandRange(column, of: cols)
            var sum: Float = 0
            var peak: Float = 0
            for band in range {
                let value = snapshot.bands[band]
                sum += value
                peak = max(peak, value)
            }
            let mean = sum / Float(range.count)
            // Analyzer "slope": music is pink, so the top of the spectrum
            // sits well below the bottom. A gentle tilt toward the treble is
            // what hardware analyzers do to make the whole wall live.
            let tilt = 1 + 0.38 * Float(column) / Float(max(cols - 1, 1))
            let target = min(1, (0.35 * mean + 0.65 * peak) * tilt * sensitivity * 1.05)

            var height = state[Slot.heights + column]
            height += (target - height) * (target > height ? attack : release)
            state[Slot.heights + column] = height
            loudest = max(loudest, height)

            var cap = state[Slot.peaks + column]
            if height >= cap {
                cap = height
                holdTimers[column] = hangTime
                fallSpeed[column] = 0
            } else if holdTimers[column] > 0 {
                holdTimers[column] -= dt
            } else {
                fallSpeed[column] += fallAcceleration * dt
                cap = max(height, cap - fallSpeed[column] * dt)
            }
            state[Slot.peaks + column] = cap

            let across = (Float(column) + 0.5) / Float(cols)
            let hue = palette.color(0.17 + 0.48 * across + 0.16 * u.centroid)
            let spill = hue * height * 0.30 * u[parameter: Opt.glow]
            for channel in 0..<3 { state[Slot.spill + 3 * column + channel] = spill[channel] }
        }

        // Channel strips: faders ride their slice of the spectrum with the
        // lag of a motorized fader, knobs drift on a multi-second average as
        // if someone were slowly riding the EQ.
        let faderAttack = 1 - exp(-dt / 0.10)
        let faderRelease = 1 - exp(-dt / 0.40)
        let knobDrift = 1 - exp(-dt / 2.2)
        for channel in 0..<chans {
            let range = Self.bandRange(channel, of: chans)
            var sum: Float = 0
            for band in range { sum += snapshot.bands[band] }
            let target = min(1, sum / Float(range.count) * sensitivity * 1.6)
            var fader = state[Slot.faders + channel]
            fader += (target - fader) * (target > fader ? faderAttack : faderRelease)
            state[Slot.faders + channel] = fader
            state[Slot.knobs + channel] += (target - state[Slot.knobs + channel]) * knobDrift
        }

        // The needles. A VU movement is a damped mass on a spring, which is
        // why it overshoots a hit and settles back — an exponential smoother
        // can't do that at any coefficient. Left reads program level at the
        // standard VU ballistic (~300 ms to full scale, so it reports average
        // loudness and ignores transients); right is a peak-reading meter,
        // 50 ms to rise and deliberately slow to return.
        integrateNeedle(0, target: min(1, u.level * sensitivity * 1.15), dt: dt, rise: 9.5, fall: 9.5)
        integrateNeedle(1, target: min(1, loudest), dt: dt, rise: 44, fall: 7)

        // The console lamp: a smoothed Pulse that lights up the VU backlights and
        // lifts the whole room a little.
        let lampFollow = 1 - exp(-dt / 0.11)
        let lampTarget = min(1, max(u.beat, 0.55 * u.flux) * 0.85 + 0.15 * u.level)
        state[Slot.lamp] += (lampTarget - state[Slot.lamp]) * lampFollow
    }

    /// One needle of the VU pair, integrated as a damped harmonic oscillator.
    ///
    /// `rise`/`fall` are the spring's natural frequencies while the needle is
    /// chasing upward vs. falling back; the asymmetry is what separates a VU
    /// (symmetric) from a peak meter (snap up, drift down). Damping ratio
    /// 0.68 gives about 5% overshoot — more ring than the real ±1.5% VU spec,
    /// because on a screen that small kick is what reads as a live needle.
    ///
    /// The damping term uses at least half the *rise* frequency even in the
    /// falling regime. Without that floor a needle that overshoots its target
    /// suddenly loses 40× of its restoring force and coasts on past the end
    /// of the scale; the peak meter overshot by 40% instead of 5%.
    ///
    /// Stepped at a fixed 1/240 s because an explicit integrator goes unstable
    /// once `omega * dt` approaches 1, and the peak needle's omega is 44.
    private func integrateNeedle(_ index: Int, target: Float, dt: Float, rise: Float, fall: Float) {
        let slot = Slot.vu + index
        var position = state[slot]
        var velocity = needleVelocity[index]
        let steps = max(1, Int((dt * 240).rounded(.up)))
        let step = dt / Float(steps)
        for _ in 0..<steps {
            let omega = target > position ? rise : fall
            let damping = 2 * 0.68 * max(omega, rise * 0.5)
            velocity += (omega * omega * (target - position) - damping * velocity) * step
            position += velocity * step
        }
        state[slot] = min(max(position, 0), 1.15)
        needleVelocity[index] = velocity
    }

    /// The contiguous slice of the 64 bands that column/channel `index` of
    /// `count` displays.
    private static func bandRange(_ index: Int, of count: Int) -> Range<Int> {
        let low = index * AudioSnapshot.bandCount / count
        let high = max((index + 1) * AudioSnapshot.bandCount / count, low + 1)
        return low..<min(high, AudioSnapshot.bandCount)
    }

    /// Zeroes the meters so a changed column count can't leave a peak cap
    /// hanging over a column that now shows a different part of the spectrum.
    private func resetMeters() {
        for i in 0..<AudioSnapshot.bandCount {
            state[Slot.heights + i] = 0
            state[Slot.peaks + i] = 0
            holdTimers[i] = 0
            fallSpeed[i] = 0
        }
    }
}
