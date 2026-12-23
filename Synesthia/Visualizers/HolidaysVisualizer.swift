import Foundation
import Metal
import MetalKit

/// The Yule log: a brick hearth, a stack of split logs on iron andirons, and a
/// fire that burns on the track instead of on wood.
///
/// The picture is the television tradition — one fixed shot of a fireplace —
/// so nothing here moves except the fire and what the fire lights. Every strip
/// of the flame burns on its own slice of the spectrum: the kick and the bass
/// feed the middle, where a real fire is tallest, and the registers climb
/// outward from there, alternating sides so the two halves never mirror each
/// other. Kicks throw a shower of sparks off the logs, hi-hats crackle, and the
/// room around the opening is lit by whatever the fire happens to be doing.
///
/// Two controls set color, and they answer for different things. **Flame
/// color** is the fire: natural, or the chemistry-set versions (red and green,
/// blue and silver, …). The shared **Palette** is the string lights on the
/// garland, unless Flame color is set to Match Palette, in which case it is
/// both.
///
/// What makes it read as fire rather than as a bar chart is that the flame
/// carries the music *upward*. `HearthFire` remembers the last 0.8 s of fuel
/// for every strip, and the shader looks further back in that history the
/// higher up the flame it is drawing — so a kick is a bulge that leaves the
/// logs and climbs, instead of the whole flame growing at once. A fragment
/// shader has no memory, which is why that half is simulated on the CPU, the
/// same split `BarsVisualizer` makes for its meter ballistics.
///
/// Two draws in one pass: `holidaysFragment` paints the room, the logs and the
/// flames, then the sparks go over it as additive instanced quads.
final class HolidaysVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kHolidays…`
    /// constants in Shaders.metal. `optionSlotsMatchTheShaderConstants` pins
    /// the two against each other.
    private enum Opt {
        static let flameColor = 0
        static let flameHeight = 1
        static let flicker = 2
        static let sparks = 3
        static let firelight = 4
        static let decorations = 5
    }

    /// The fires on offer, in the order `hearthHue` in Shaders.metal switches
    /// on. **Append only**: a tuning persists the index, so reordering these
    /// would change the color of somebody's fire on their next launch.
    static let flameColors = [
        "Natural", "Red & Green", "Blue & Silver", "Green", "Violet", "Match Palette",
    ]

    static let descriptor = VisualizerDescriptor(
        id: "holidays",
        name: "Holidays",
        tagline: "A Yule log that burns on the music, in natural or festive colors",
        options: [
            .choice(
                id: "flameColor", name: "Flame color", choices: flameColors, slot: Opt.flameColor),
            VisualizerOption(
                id: "flameHeight", name: "Flame height", range: 0.4...1.6, defaultValue: 1.0,
                slot: Opt.flameHeight),
            VisualizerOption(
                id: "flicker", name: "Flicker", range: 0.0...2.0, defaultValue: 1.0,
                slot: Opt.flicker),
            VisualizerOption(
                id: "sparks", name: "Sparks", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.sparks),
            VisualizerOption(
                id: "firelight", name: "Firelight", range: 0.3...2.0, defaultValue: 1.0,
                slot: Opt.firelight),
            .toggle(
                id: "decorations", name: "Decorations", defaultOn: true, slot: Opt.decorations),
        ],
        make: { try HolidaysVisualizer(device: $0, library: $1, pixelFormat: $2) })

    private let hearthPipeline: MTLRenderPipelineState
    private let sparkPipeline: MTLRenderPipelineState
    private var fire = HearthFire()

    init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        hearthPipeline = try makeRenderPipeline(
            device: device, library: library,
            vertex: "fullscreenVertex", fragment: "holidaysFragment",
            pixelFormat: pixelFormat)
        sparkPipeline = try makeRenderPipeline(
            device: device, library: library,
            vertex: "holidaysSparkVertex", fragment: "holidaysSparkFragment",
            pixelFormat: pixelFormat, additiveBlending: true)
    }

    func draw(
        in view: MTKView,
        commandBuffer: MTLCommandBuffer,
        uniforms: VizUniforms,
        snapshot: AudioSnapshot
    ) {
        // Simulate before touching the drawable: `currentRenderPassDescriptor`
        // blocks until Core Animation hands one over.
        fire.advance(uniforms: uniforms, snapshot: snapshot)

        guard let pass = view.currentRenderPassDescriptor,
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        else { return }
        var u = uniforms
        encoder.setRenderPipelineState(hearthPipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<VizUniforms>.stride, index: 0)
        // The bands go to the string lights; the fire itself reads `state`.
        snapshot.bands.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1)
        }
        fire.state.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 3)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // At zero the quads would all be degenerate, so don't draw them.
        if u[parameter: Opt.sparks] > 0.01 {
            encoder.setRenderPipelineState(sparkPipeline)
            encoder.setVertexBytes(&u, length: MemoryLayout<VizUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<VizUniforms>.stride, index: 0)
            fire.state.withUnsafeBytes {
                encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 3)
            }
            encoder.drawPrimitives(
                type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                instanceCount: HearthFire.sparkCount)
        }
        encoder.endEncoding()
    }
}

/// Everything about the fire that needs memory between frames, advanced once
/// per frame and handed to the shader as one small float array.
///
/// A plain value that takes its clock from `VizUniforms.dt`, so the tests can
/// run it without a GPU.
struct HearthFire {
    /// Strips across the fire, left to right.
    static let laneCount = 16
    /// Samples of fuel history kept per strip, and how far apart they are:
    /// 48 at 60 Hz is 0.8 s, a little longer than the tallest flame takes to
    /// climb at normal speed (`hearthFlame` floors the climb rate so that it
    /// still about covers the flame at the slowest). Sampled on a fixed tick
    /// rather than once per frame, or the music would climb twice as fast on a
    /// 120 Hz display.
    static let historySteps = 48
    static let tick: Float = 1.0 / 60
    /// Showers in flight at once, for kicks and for hi-hats separately — in one
    /// shared ring a busy hi-hat would keep evicting the kick's sparks while
    /// they were still rising.
    static let burstsPerKind = 4
    /// The slowest a shower may burn, whatever the Speed slider says. Below
    /// this a steady kick drum laps its ring while the first shower is still
    /// bright, and every spark in it blinks out at once.
    static let slowestShower: Float = 0.5
    /// Sparks per kind. Mirrored by the `kHearthSparks…` constants in
    /// Shaders.metal, which split the instance index up the same way.
    static let ambientSparks = 48
    static let sparksPerKick = 36
    static let sparksPerCrackle = 10
    static let sparkCount = ambientSparks + burstsPerKind * (sparksPerKick + sparksPerCrackle)

    /// The clock wraps here. The flame noise repeats every 256 cells and every
    /// scroll rate in the shader is a multiple of 0.25, so 1024 is a whole
    /// number of repeats for all of them and the wrap is invisible. Without it
    /// a fire left burning all evening would run the noise out of float
    /// precision and turn to static — and a Yule log is exactly the thing that
    /// gets left burning all evening.
    static let clockPeriod: Float = 1024

    /// Offsets into `state`, in floats. Mirrored by the `kHearth…` constants in
    /// Shaders.metal — the two must stay in sync.
    enum Slot {
        /// `historySteps` rows of `laneCount` strips, newest row first.
        static let fuel = 0
        /// Eight showers of (age, seed, strength, origin x): four kicks, then
        /// four crackles.
        static let bursts = HearthFire.historySteps * HearthFire.laneCount
        static let clock = bursts + 2 * HearthFire.burstsPerKind * 4
        /// How far the clock has run past the newest history row, in ticks.
        static let phase = clock + 1
        /// A smoothed kick, 0…1.
        static let flare = clock + 2
        /// How much light the whole fire is giving off, 0…~1.3.
        static let glow = clock + 3
        /// How hot the coals are, 0…1; slow, so they stay lit between phrases.
        static let embers = clock + 4
        /// Where the fire's weight sits, −1 (left) … 1 (right).
        static let lean = clock + 5
        static let count = clock + 6
    }

    private(set) var state = [Float](repeating: 0, count: Slot.count)
    private var lanes = [Float](repeating: 0, count: laneCount)
    /// Each strip's own slow average, so a hit is measured against what that
    /// strip has been doing rather than against silence.
    private var averages = [Float](repeating: 0, count: laneCount)
    private var sinceTick: Float = 0
    private var nextKick = 0
    private var nextCrackle = 0
    private var showers: Float = 0

    init() {
        // No shower has happened yet; age 0 would draw one on the first frame.
        for burst in 0..<(2 * Self.burstsPerKind) {
            state[Slot.bursts + burst * 4] = Self.burstLifetime
        }
    }

    /// Past this age every spark in a shower has burnt out.
    static let burstLifetime: Float = 10

    /// Which slice of the spectrum strip `lane` burns: 0 is the bass, 15 the
    /// top. The bass sits in the middle and each register up alternates sides,
    /// so the fire keeps a fire's silhouette without being symmetrical.
    static func register(ofLane lane: Int) -> Int {
        let middle = laneCount / 2
        return lane >= middle ? (lane - middle) * 2 : (middle - 1 - lane) * 2 + 1
    }

    mutating func advance(uniforms u: VizUniforms, snapshot: AudioSnapshot) {
        let dt = min(max(u.dt, 0), 0.1)
        let calm = u.reduceMotion > 0.5

        // Integrated rather than `time * speed`, so moving the Speed slider
        // changes how fast the fire burns without jumping it to another frame.
        state[Slot.clock] = (state[Slot.clock] + dt * max(u.speed, 0))
            .truncatingRemainder(dividingBy: Self.clockPeriod)

        advanceFuel(uniforms: u, snapshot: snapshot, dt: dt, calm: calm)
        advanceShowers(uniforms: u, dt: dt, calm: calm)

        // Slow followers. The host has already damped `beat`, `level` and
        // friends when Reduce Motion is on.
        follow(Slot.flare, u.beat, dt: dt, rise: 0.02, fall: 0.22)
        let burning = lanes.reduce(0, +) / Float(Self.laneCount)
        follow(Slot.glow, 0.75 * burning + 0.45 * u.level + 0.25 * u.beat, dt: dt, rise: 0.05, fall: 0.25)
        follow(Slot.embers, min(1, u.level * 0.8 + u.subBass * 0.5), dt: dt, rise: 0.6, fall: 3.0)

        var weight: Float = 0.001
        var moment: Float = 0
        for lane in 0..<Self.laneCount {
            let x = (Float(lane) + 0.5) / Float(Self.laneCount) * 2 - 1
            weight += lanes[lane]
            moment += lanes[lane] * x
        }
        follow(Slot.lean, moment / weight, dt: dt, rise: 0.2, fall: 0.2)
    }

    private mutating func advanceFuel(
        uniforms u: VizUniforms, snapshot: AudioSnapshot, dt: Float, calm: Bool
    ) {
        // The per-band data has no damped copy in the uniforms, so Reduce
        // Motion slows the envelope here: the flames still follow the music,
        // as a swell rather than a jump.
        let attack = 1 - exp(-dt / (calm ? 0.45 : 0.025))
        let release = 1 - exp(-dt / (calm ? 0.90 : 0.20))
        let drift = 1 - exp(-dt / 1.6)
        let bandsPerLane = AudioSnapshot.bandCount / Self.laneCount

        for lane in 0..<Self.laneCount {
            let register = Self.register(ofLane: lane)
            var sum: Float = 0
            var peak: Float = 0
            for band in (register * bandsPerLane)..<((register + 1) * bandsPerLane) {
                sum += snapshot.bands[band]
                peak = max(peak, snapshot.bands[band])
            }
            // Music is pink: tilt the top of the spectrum up or the outer
            // flames never leave the logs.
            let pitch = Float(register) / Float(Self.laneCount - 1)
            let energy = (0.4 * sum / Float(bandsPerLane) + 0.6 * peak) * (1 + 0.45 * pitch) * u.sensitivity
            averages[lane] += (energy - averages[lane]) * drift
            // A dense mix sits near the top of every band. Weighting the change
            // over the level is what keeps the flames dancing through it.
            let kick = u.beat * max(0, 1 - pitch * 2.2) * 0.45
            let target = min(1.35, 0.55 * energy + 1.7 * max(0, energy - averages[lane]) + kick)
            lanes[lane] += (target - lanes[lane]) * (target > lanes[lane] ? attack : release)
        }

        sinceTick += dt
        let ticks = Int(sinceTick / Self.tick)
        sinceTick -= Float(ticks) * Self.tick
        if ticks > 0 {
            // Rows move toward the old end; a slow frame fills the gap it left
            // with copies of the newest row.
            let rows = min(ticks, Self.historySteps)
            let shift = rows * Self.laneCount
            for index in stride(from: Slot.bursts - 1, through: shift, by: -1) {
                state[index] = state[index - shift]
            }
            for row in 0..<rows {
                for lane in 0..<Self.laneCount {
                    state[Slot.fuel + row * Self.laneCount + lane] = lanes[lane]
                }
            }
        }
        state[Slot.phase] = sinceTick / Self.tick
    }

    private mutating func advanceShowers(uniforms u: VizUniforms, dt: Float, calm: Bool) {
        let pace = max(u.speed, Self.slowestShower)
        for burst in 0..<(2 * Self.burstsPerKind) {
            let slot = Slot.bursts + burst * 4
            state[slot] = min(state[slot] + dt * pace, Self.burstLifetime)
        }
        // A shower is a flash by construction and there is nothing in it to
        // damp, so Reduce Motion leaves only the embers that drift up anyway.
        guard !calm else { return }
        if u.beatHit > 0.5 {
            ignite(nextKick, strength: min(1.2, 0.5 + 0.7 * u.bass * u.sensitivity), spread: 0.30)
            nextKick = (nextKick + 1) % Self.burstsPerKind
        }
        if u.trebleHit > 0.5 {
            ignite(
                Self.burstsPerKind + nextCrackle,
                strength: min(1, 0.4 + 0.8 * u.treble * u.sensitivity), spread: 0.62)
            nextCrackle = (nextCrackle + 1) % Self.burstsPerKind
        }
    }

    private mutating func ignite(_ burst: Int, strength: Float, spread: Float) {
        // Wrapped so the seed stays an exact integer; the golden-ratio step
        // scatters consecutive showers along the logs without a generator.
        showers = (showers + 1).truncatingRemainder(dividingBy: 4096)
        let slot = Slot.bursts + burst * 4
        state[slot] = 0
        state[slot + 1] = showers
        state[slot + 2] = strength
        state[slot + 3] = ((showers * 0.618_034).truncatingRemainder(dividingBy: 1) * 2 - 1) * spread
    }

    /// One-pole follower with separate time constants up and down.
    private mutating func follow(_ slot: Int, _ target: Float, dt: Float, rise: Float, fall: Float) {
        let value = state[slot]
        state[slot] = value + (target - value) * (1 - exp(-dt / (target > value ? rise : fall)))
    }
}
