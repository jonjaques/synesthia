import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for Rain as a whole: whether what happens in the street gets as far as the glass, whether the Options do, and
/// whether two evenings are different ones.
@MainActor @Suite(.takesTurns)
struct RainEveningTests {
    /// Everything that a frame of Rain gets, at 120 beats a minute.
    private struct Song {
        var moment = SongMoment()
        var snapshot = AudioSnapshot()
        var tuning = VisualizerTuning.defaults(for: RainVisualizer.descriptor)
        var isCalm = false
        /// Without them nobody has counted a Hit.
        var hasPulses = true
        private var composer = FrameComposer()
        private var time: Float = 0

        init() {
            (moment.hasGrid, moment.confidence, moment.strength) = (true, 1, 1)
            (moment.pulseStrength, moment.energy) = (1, 0.7)
            snapshot.bands = snapshot.bands.map { _ in 0.5 }
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (0.5, 0.5, 0.5, 0.5)
        }

        mutating func next(
            _ dt: Double = 1.0 / 60, resolution: SIMD2<Float> = SIMD2(1920, 1200)
        ) -> VizUniforms {
            let before = moment.beats.rounded(.down)
            moment.beats += dt / moment.period
            let beat = moment.beats.rounded(.down)
            moment.beatInBar = Int(beat) % moment.beatsPerBar
            moment.sincePulse += dt
            if moment.sinceDrop < SongMoment.farAway { moment.sinceDrop += dt / moment.period }
            if beat > before, hasPulses {
                moment.pulses += 1
                moment.sincePulse = moment.beatPhase * moment.period
            }
            composer.advance(
                snapshot: snapshot, moment: moment, time: time, dt: Float(dt), reduceMotion: isCalm,
                music: nil)
            time += Float(dt)
            return composer.uniforms(
                tuning: tuning, descriptor: RainVisualizer.descriptor, resolution: resolution, sinceBuild: 10)
        }
    }

    /// A Drop that the street knows of clears the glass, and every beat brings drops.
    @Test func theGlassHearsTheMusic() {
        var (song, evening) = (Song(), RainEvening(0))
        var beats = 0
        for _ in 0..<(60 * 8) {
            let u = song.next()
            let old = Set(evening.pane.drops.map(\.seed))
            _ = evening.advance(u, bass: 0.5)
            guard u.beatHit > 0.5 else { continue }
            beats += 1
            #expect(evening.pane.drops.contains { $0.age == 0 && $0.size > 0.011 && !old.contains($0.seed) })
        }
        #expect(beats > 14)
        let before = evening.pane.drops.count
        song.moment.sinceDrop = 0
        var fronts: [Float] = []
        for _ in 0..<36 {
            let frame = evening.advance(song.next(), bass: 0.5)
            // The mist goes with the same gust as the water.
            if let front = evening.pane.gust?.front, frame.gust.z == front { fronts.append(front) }
        }
        #expect(
            fronts.count > 20 && zip(fronts, fronts.dropFirst()).allSatisfy { $0 < $1 }, "\(fronts.count)")
        #expect(evening.pane.drops.count * 5 < before, "\(evening.pane.drops.count) of \(before)")
    }

    /// The Options get as far as the water and the mist.
    @Test func theOptionsAreHeard() {
        func evening(_ option: String, _ value: Double) -> (evening: RainEvening, mist: Float) {
            var (song, evening) = (Song(), RainEvening(0))
            song.moment.energy = 0.2
            song.tuning.options[option] = value
            var mist: Float = 0
            for _ in 0..<(30 * 14) { mist = evening.advance(song.next(1.0 / 30), bass: 0.5).mist }
            return (evening, mist)
        }
        #expect(evening("mist", 0).mist == 0 && evening("mist", 2).mist > 0.6)
        let water = [0, 2].map { evening("rain", $0).evening.pane.drops.count }
        #expect(water[0] > 0 && water[1] > 2 * water[0], "\(water)")
        let lean = [-1, 1].map { wind in
            evening("wind", wind).evening.pane.strips().reduce(Float(0)) { $0 + $1.last!.x - $1.first!.x }
        }
        #expect(lean[0] < -0.2 && lean[1] > 0.2, "\(lean)")
    }

    /// With Reduce Motion everything out there and on the glass goes at about half of its pace, and never stands.
    @Test func calmIsHalfAsFast() {
        func pace(_ isCalm: Bool) -> (water: Float, clock: Float) {
            var (song, evening) = (Song(), RainEvening(0))
            song.isCalm = isCalm
            var (water, clock) = (Float(0), Float(0))
            for _ in 0..<(60 * 20) {
                let before = evening.pane.runners
                clock = evening.advance(song.next(), bass: 0.5).clock
                for runner in evening.pane.runners {
                    guard let old = before.first(where: { $0.track == runner.track }) else { continue }
                    water += old.at.y - runner.at.y
                }
            }
            return (water, clock)
        }
        let (usual, calm) = (pace(false), pace(true))
        #expect((0.35...0.75).contains(calm.water / usual.water), "\(calm.water) and \(usual.water)")
        #expect(abs(calm.clock / usual.clock - 0.5) < 0.05, "\(calm.clock) and \(usual.clock)")
    }

    /// Reduce Motion slows the bass in the uniforms down as well, until a kick is hardly there. Where nobody listens for
    /// a Drop, it is still heard to come back, and the street comes into focus.
    @Test func calmHearsTheBassComeBack() {
        var (song, evening) = (Song(), RainEvening(0))
        (song.isCalm, song.moment.hasGrid, song.moment.confidence) = (true, false, 0)
        var sharpest: [Float] = [1, 1]
        for step in 0..<(60 * 34) {
            let isQuiet = (16..<28).contains(step / 60)
            let kick = 0.6 * exp(-6 * Float(step % 30) / 60)
            (song.moment.energy, song.snapshot.bass) = isQuiet ? (0.3, 0.05) : (0.8, kick)
            let blur = evening.advance(song.next(), bass: song.snapshot.bass).blur
            sharpest[step / 60 < 28 ? 0 : 1] = min(sharpest[step / 60 < 28 ? 0 : 1], blur)
        }
        #expect(sharpest[0] > 0.8 && sharpest[1] < 0.1, "\(sharpest)")
    }

    /// Whoever opens Rain again sees another street, or the same from another chair, with other drops on the window.
    @Test func noTwoEveningsAreAlike() {
        var pictures = Set<SIMD2<Float>>()
        var beads = Set<Float>()
        var places = Set<SIMD2<Float>>()
        let pictureCount = RainEvening.streets.count * RainNight.places.count * RainNight.hours
        for number in 0..<pictureCount {
            var (song, evening) = (Song(), RainEvening(number))
            let frame = evening.advance(song.next(), bass: 0.5)
            let hour = frame.hour.x + 2 * frame.hour.y + 3 * frame.hour.z
            pictures.insert(SIMD2(Float(evening.street), 10 * frame.look.x + hour))
            beads.insert(frame.gusts)
            places.insert(evening.pane.drops[0].at)
        }
        #expect(pictures.count == pictureCount)
        #expect(beads.count > pictureCount - 6 && places.count == pictureCount, "\(beads.count)")
        // The first one is always the same, and so is any other with the same number.
        for number in [0, 12_345] {
            let two = (0..<2).map { _ in
                var (song, evening) = (Song(), RainEvening(number))
                let frame = evening.advance(song.next(), bass: 0.5)
                return (frame, evening.pane.shapes(shake: 0), evening.night.cars)
            }
            #expect(two[0] == two[1])
        }
    }

    // MARK: - Pictures

    private static let (width, height) = (320, 200)

    /// How bright each pixel is after `seconds`, 0 to 1. `play` changes the song before each frame, by its time.
    private func picture(
        seconds: Double, _ song: Song = Song(), _ play: (inout Song, _ time: Double) -> Void = { _, _ in }
    ) throws -> [Float] {
        let context = try #require(MetalRenderContext.shared)
        let visualizer = try RainVisualizer.descriptor.make(context.device, context.library, .bgra8Unorm)
            .prepare(device: context.device, width: Self.width, height: Self.height)
        let size = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        (size.usage, size.storageMode) = (.renderTarget, .shared)
        let canvas = try #require(context.device.makeTexture(descriptor: size))
        let music = try MusicTextures(device: context.device)
        var song = song
        for step in 0..<Int((seconds * 30).rounded()) {
            play(&song, Double(step) / 30)
            let u = song.next(1.0 / 30, resolution: SIMD2(Float(Self.width), Float(Self.height)))
            let commands = try #require(context.queue.makeCommandBuffer())
            visualizer.draw(
                VisualizerFrame(
                    target: FrameTarget(canvas), commandBuffer: commands, uniforms: u,
                    snapshot: song.snapshot,
                    music: music))
            commands.commit()
            commands.waitUntilCompleted()
            try #require(commands.status == .completed)
        }
        var bytes = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        canvas.getBytes(
            &bytes, bytesPerRow: Self.width * 4, from: MTLRegionMake2D(0, 0, Self.width, Self.height),
            mipmapLevel: 0)
        return stride(from: 0, to: bytes.count, by: 4).map { at in
            (0.11 * Float(bytes[at]) + 0.59 * Float(bytes[at + 1]) + 0.30 * Float(bytes[at + 2])) / 255
        }
    }

    private static func mean(_ picture: [Float]) -> Float { picture.reduce(0, +) / Float(picture.count) }

    /// A beat lights the street up, and a Build has it go dark.
    @Test func theStreetIsLitByTheBeat() throws {
        var quiet = Song()
        quiet.hasPulses = false
        // Just before the fifth beat, and a tenth of a second after it.
        let (before, after) = (try picture(seconds: 1.97), try picture(seconds: 2.1))
        let without = (try picture(seconds: 1.97, quiet), try picture(seconds: 2.1, quiet))
        let (more, still) = (
            Self.mean(after) / Self.mean(before), Self.mean(without.1) / Self.mean(without.0)
        )
        #expect(more > 1.12 && abs(still - 1) < 0.05, "\(more) and \(still)")
        var building = quiet
        building.moment.build = 0.9
        building.tuning.options["mist"] = 0
        quiet.tuning.options["mist"] = 0
        let dark = Self.mean(try picture(seconds: 2, building)) / Self.mean(try picture(seconds: 2, quiet))
        #expect(dark < 0.85, "\(dark)")
    }

    /// Every Option has two ends that look different.
    @Test func theOptionsAreSeen() throws {
        for option in RainVisualizer.descriptor.options {
            let ends = try [option.range.lowerBound, option.range.upperBound].map { value in
                var song = Song()
                song.moment.energy = 0.2
                song.tuning.options[option.id] = value
                return try picture(seconds: 1, song)
            }
            let apart = zip(ends[0], ends[1]).count { abs($0 - $1) > 0.04 }
            #expect(apart > Self.width * Self.height / 20, "\(option.id): \(apart) pixels")
        }
    }
}
