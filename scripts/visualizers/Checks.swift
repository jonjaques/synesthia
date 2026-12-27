import Dispatch
import Foundation
import Metal

/// Ten seconds of a song in which every visualizer has to prove itself. Five more come before them, in which
/// it draws and nobody looks.
struct Passage {
    let song: String
    let start: Double
    var name: String { "\(song) at \(String(format: "%g", start)) s" }

    static let length = 10.0
    static let warmUp = 5.0
    /// The second and the fourth begin with a Drop.
    static let all = [
        Passage(song: "house", start: 14), Passage(song: "house", start: 37.9),
        Passage(song: "drum-and-bass", start: 13), Passage(song: "drum-and-bass", start: 32.8),
        Passage(song: "waltz", start: 20),
    ]
}

/// The meters look at the same frame side by side, or a passage would take twice as long.
nonisolated private final class Meters: @unchecked Sendable {
    private(set) var flashes = FlashMeter()
    private(set) var beat = BeatMeter()
    private(set) var brightness: [Float] = []
    let detector: MacDetector

    init(width: Int, height: Int) { detector = MacDetector(width: width, height: height) }

    func add(_ bytes: [UInt8], width: Int, height: Int, beat now: Double, sinceDrop: Double) {
        DispatchQueue.concurrentPerform(iterations: 4) { meter in
            switch meter {
            case 0: flashes.add(bytes, width: width, height: height)
            case 1: beat.add(bytes, width: width, height: height, beat: now, sinceDrop: Float(sinceDrop))
            case 2: brightness.append(BeatMeter.brightness(bytes, width: width, height: height))
            default: detector.add(bytes)
            }
        }
    }
}

nonisolated extension BeatMeter {
    /// The average of all cells, from 0 to 1.
    static func brightness(_ bytes: [UInt8], width: Int, height: Int) -> Float {
        let cells = cells(bytes, width: width, height: height)
        return cells.reduce(0, +) / Float(cells.count)
    }

    /// How much the busiest twentieth of the picture changes between two series of frames, on average. A
    /// twentieth, because a ring at the edge that follows the treble is enough.
    static func change(from one: ArraySlice<[Float]>, to other: ArraySlice<[Float]>) -> Double {
        let cells = one.first?.count ?? 0
        let changes = (0..<cells).map { cell in
            zip(one, other).reduce(0) { $0 + abs($1.0[cell] - $1.1[cell]) } / Float(one.count)
        }
        return Double(changes.sorted().suffix(cells / 20).reduce(0, +) / Float(cells / 20))
    }
}

/// The counts of `FlashMeter`. What helps against one doesn't against another, so reports say which it was.
enum FlashCount: String, CaseIterable {
    case inStep = "in step"
    case inPatches = "in patches"
    case redInStep = "red in step"
    case redInPatches = "red in patches"
}

/// What the meters say about one passage.
struct Impression {
    let share: Double
    /// The best share by a tempo that the song doesn't have.
    let wrongShare: Double
    /// Seconds after a beat.
    let lag: Double
    /// The share of the worst 10° of the view, by each count.
    let flashing: [FlashCount: Double]
    /// Of 100, by macOS's detector.
    let detected: Double
    let brightness: Double

    var isOnBeat: Bool { share >= Examiner.beatShare }
    var isInTime: Bool { abs(lag) <= Examiner.lateness }
    var isFlashing: Bool { worst.share > Examiner.flashing || detected > Examiner.detected }

    /// The count that is furthest up.
    var worst: (share: Double, count: FlashCount) {
        let count = FlashCount.allCases.max { flashing[$0]! < flashing[$1]! }!
        return (flashing[count]!, count)
    }
}

/// Puts one visualizer through the list in docs/plans/09-synesthia-2/visualizers.md, "When one is done". Every
/// number it finds goes to `found`.
final class Examiner {
    nonisolated static let beatShare = 0.4
    nonisolated static let lateness = 0.05
    nonisolated static let flashing = 0.25
    nonisolated static let detected = 10.0

    private let studio: Studio
    private let descriptor: VisualizerDescriptor
    private let found: (Check) -> Void
    private var songs: [String: TestSong] = [:]

    init(_ descriptor: VisualizerDescriptor, studio: Studio, found: @escaping (Check) -> Void) {
        (self.descriptor, self.studio, self.found) = (descriptor, studio, found)
    }

    func song(_ name: String) throws -> TestSong {
        if let song = songs[name] { return song }
        let song = try TestSong(name)
        songs[name] = song
        return song
    }

    /// The fingerprints of the songs that were played.
    var heard: [String: String] { songs.mapValues(\.fingerprint) }

    private func stage(_ width: Int, _ height: Int) throws -> Stage {
        try Stage(descriptor, width, height, studio: studio)
    }

    // MARK: - 1 and 2: on the beat, without flashing

    func watchPassages() throws {
        let seen = try Passage.all.map { ($0.name, try watch($0, 1920, 1200)) }
        found(Check(1, "Beat share", worstOf: seen.map { ($0, $1.share) }, .share, .atLeast(Self.beatShare)))
        // Close to the share itself, it says that the picture flickers and doesn't follow anything.
        let flicker = seen.max { $0.1.wrongShare < $1.1.wrongShare }!
        found(
            Check(1, "… by a tempo it doesn't have", flicker.1.wrongShare, .share, .none, from: flicker.0))
        let late = seen.map { ($0, abs($1.lag) * 1000) }
        found(
            Check(1, "Off the beat by", worstOf: late, .milliseconds, .atMost(Self.lateness * 1000)))
        report(seen, at: "1920 × 1200")
        let brightness = seen.map { ($0, $1.brightness) }
        found(Check(6, "Brightness in the passages", worstOf: brightness, .percent, .between(0.01, 0.95)))
    }

    func watchSmallWindow() throws {
        report(try Passage.all.map { ($0.name, try watch($0, 480, 480)) }, at: "480 × 480")
    }

    private func report(_ seen: [(String, Impression)], at size: String) {
        let flashing = seen.map { ("\($0), \($1.worst.count.rawValue)", $1.worst.share) }
        found(Check(2, "Flashing at \(size)", worstOf: flashing, .percent, .atMost(Self.flashing)))
        let detected = seen.map { ($0, $1.detected) }
        found(
            Check(2, "macOS's detector at \(size)", worstOf: detected, .ofHundred, .atMost(Self.detected)))
    }

    func watch(_ passage: Passage, _ width: Int, _ height: Int) throws -> Impression {
        let song = try song(passage.song)
        /// Draws the passage and hands every frame of it to `look`.
        func draw(_ look: ([UInt8], Double) -> Void) throws {
            let stage = try stage(width, height)
            try stage.play(
                song.hearing(), from: passage.start - Passage.warmUp, to: passage.start + Passage.length
            ) { time in
                if time > passage.start - 0.001 { look(try stage.picture(), time) }
            }
        }
        let meters = Meters(width: width, height: height)
        try draw { bytes, time in
            meters.add(
                bytes, width: width, height: height, beat: song.beat(at: time),
                sinceDrop: song.sinceDrop(at: time))
        }
        // macOS's detector sometimes says no on a busy Mac and yes the next time. Two out of three count.
        var detected = [Double(meters.detector.strongest)]
        while detected[0] > Self.detected, detected.count < 3 {
            let detector = MacDetector(width: width, height: height)
            try draw { bytes, _ in detector.add(bytes) }
            detected.append(Double(detector.strongest))
        }
        let (inStep, patches) = (meters.flashes.inStep(), meters.flashes.inPatches())
        let flashing: [FlashCount: Double] = [
            .inStep: Double(inStep.light), .inPatches: Double(patches.light),
            .redInStep: Double(inStep.red), .redInPatches: Double(patches.red),
        ]
        let share = meters.beat.share()
        return Impression(
            share: share.beat, wrongShare: share.wrong, lag: meters.beat.lag(period: song.period),
            flashing: flashing, detected: detected.sorted()[detected.count / 2],
            brightness: Double(meters.brightness.reduce(0, +)) / Double(meters.brightness.count))
    }

    // MARK: - 3: all three thirds of the spectrum

    func filterBands() throws {
        var changes: [Third: [(String, Double)]] = [:]
        for passage in Passage.all {
            let song = try song(passage.song)
            /// The passage without one third of the sound. The seconds before it have all of it.
            func frames(without third: Third?) throws -> [[Float]] {
                let stage = try stage(640, 400)
                let (start, end) = (passage.start, passage.start + Passage.length)
                try stage.play(song.hearing(normalized: false), from: start - Passage.warmUp, to: start)
                var frames: [[Float]] = []
                try stage.play(song.hearing(without: third, normalized: false), from: start, to: end) { _ in
                    frames.append(BeatMeter.cells(try stage.picture(), width: 640, height: 400))
                }
                return frames
            }
            let whole = try frames(without: nil)
            for third in Third.allCases {
                let change = BeatMeter.change(from: whole[...], to: try frames(without: third)[...])
                changes[third, default: []].append((passage.name, change))
            }
        }
        for third in Third.allCases {
            found(
                Check(3, "Change without \(third)", worstOf: changes[third]!, .percent, .atLeast(0.03)))
        }
    }

    // MARK: - 4: what it costs

    /// Comes first in a process, or the memory of something else is in the number.
    func measureCost() throws {
        var memory: Double?
        /// The median of a second, from just after the first Drop on. The first 40 frames warm up.
        func median(_ width: Int, _ height: Int) throws -> Double {
            let stage = try stage(width, height)
            var costs: [Double] = []
            try stage.play(try song("house").hearing(), from: 38.2, to: 38.2 + 100.0 / 60) { _ in
                costs.append(stage.cost)
            }
            memory = memory ?? Double(studio.device.currentAllocatedSize) / 1e6
            return costs.suffix(60).sorted()[30]
        }
        // Whatever else the Mac is doing can only make a frame take longer, and so does a GPU that has yet to
        // clock up. So the best of several, and the large one in between.
        var usual = [try median(2880, 1800)]
        found(Check(4, "GPU memory at 2880 × 1800", memory!, .megabytes, .atMost(250)))
        let large = try (0..<3).map { _ in try median(5120, 2880) }
        usual += try (0..<4).map { _ in try median(2880, 1800) }
        found(Check(4, "GPU time at 2880 × 1800", usual.min()!, .milliseconds, .atMost(3)))
        found(Check(4, "GPU time at 5120 × 2880", large.min()!, .milliseconds, .none))
    }

    // MARK: - 5: at any frame rate

    func changeFrameRate() throws {
        /// Beat share and brightness, over the moments that every rate draws.
        func measure(_ passage: Passage, rate: Double) throws -> (share: Double, brightness: Double) {
            let song = try song(passage.song)
            let stage = try stage(640, 400)
            var beat = BeatMeter()
            var brightness: [Float] = []
            let first = passage.start - Passage.warmUp
            try stage.play(
                song.hearing(), from: first, to: passage.start + Passage.length, rate: rate
            ) { time in
                let place = (time - first) * 30
                guard abs(place - place.rounded()) < 0.01, time > passage.start - 0.001 else { return }
                let bytes = try stage.picture()
                beat.add(
                    bytes, width: 640, height: 400, beat: song.beat(at: time),
                    sinceDrop: Float(song.sinceDrop(at: time)))
                brightness.append(BeatMeter.brightness(bytes, width: 640, height: 400))
            }
            return (beat.share().beat, Double(brightness.reduce(0, +)) / Double(brightness.count))
        }
        let passages = Passage.all.filter { $0.song == "house" }
        let usual = try passages.map { try measure($0, rate: 60) }
        for rate in [30.0, 120] {
            let other = try passages.map { try measure($0, rate: rate) }
            let names = passages.map(\.name)
            let shares = zip(names, zip(other, usual).map { $0.share / $1.share }).map { $0 }
            let brightness = zip(names, zip(other, usual).map { $0.brightness / $1.brightness }).map { $0 }
            found(Check(5, "Beat share at \(Int(rate)) fps", worstOf: shares, .ratio, .between(0.9, 1.1)))
            found(Check(5, "Brightness at \(Int(rate)) fps", worstOf: brightness, .ratio, .between(0.9, 1.1)))
        }
    }

    // MARK: - 6: in silence

    func listenToNothing() throws {
        let stage = try stage(640, 400)
        var frames: [[Float]] = []
        // It gets a few seconds to come to rest.
        try stage.play(.silence, from: 0, to: 16) { time in
            guard time >= 5 else { return }
            frames.append(BeatMeter.cells(try stage.picture(), width: 640, height: 400))
        }
        let change = BeatMeter.change(from: frames.dropLast(60), to: frames.dropFirst(60))
        found(Check(6, "Change within a second of silence", change, .percent, .atLeast(0.01)))
        let brightness = frames.joined().reduce(0, +) / Float(frames.count * frames[0].count)
        found(Check(6, "Brightness in silence", Double(brightness), .percent, .between(0.01, 0.95)))
    }

    // MARK: - 7: for ten minutes

    func playForLong() throws {
        let stage = try stage(640, 400)
        let hearing = try song("house").hearing()
        // Eight rounds are ten minutes, and the ninth is the one after them.
        let brightness = try (0..<9).map { round in
            var frames: [Float] = []
            var count = 0
            try stage.play(hearing, from: 0, to: 75, clock: Double(round) * 75) { _ in
                count += 1
                guard round == 1 || round == 8, count.isMultiple(of: 6) else { return }
                frames.append(BeatMeter.brightness(try stage.picture(), width: 640, height: 400))
            }
            return Double(frames.reduce(0, +)) / Double(max(frames.count, 1))
        }
        found(
            Check(
                7, "Brightness after ten minutes", brightness[8] / brightness[1], .ratio, .between(0.9, 1.1)))
    }

    // MARK: - 8: from the start

    func comeIn() throws {
        let hearing = try song("house").hearing()
        /// How bright it is a second after it came in, if it has been drawing since `start`.
        func brightness(at time: Double, since start: Double) throws -> Double {
            let stage = try stage(640, 400)
            try stage.play(hearing, from: start, to: time + 1)
            return Double(BeatMeter.brightness(try stage.picture(), width: 640, height: 400))
        }
        let ratios = try [25, 37.9, 60].map { time in
            (
                "house at \(String(format: "%g", time)) s",
                try brightness(at: time, since: time - 5) / brightness(at: time, since: time - 19)
            )
        }
        found(
            Check(
                8, "Brightness a second after coming in", worstOf: ratios, .ratio,
                .between(2.0 / 3, 4.0 / 3)))
    }

    // MARK: - 9: what goes with it

    func readEntry() throws {
        // Nebula had ten before there was a limit, and people have set them.
        let most = descriptor.id == "nebula" ? 10.0 : 8
        found(Check(9, "Options", Double(descriptor.options.count), .count, .atMost(most)))
        let tagline = descriptor.tagline.isEmpty ? 0.0 : 1
        found(Check(9, "Tagline", tagline, .count, .atLeast(1)))
        let tests = try String(
            contentsOf: Repository.root.appending(path: "SynesthiaTests/VizUniformsTests.swift"),
            encoding: .utf8)
        let rows = tests.contains("\"\(descriptor.id)\": [") ? 1.0 : 0
        found(Check(9, "Row in VizUniformsTests", rows, .count, .atLeast(1)))
        let picture = Picture(contentsOf: Thumbnail.url(for: descriptor.id))
        let isThere = picture.map { $0.width == Thumbnail.width && $0.height == Thumbnail.height } ?? false
        found(Check(9, "Thumbnail of 640 × 400", isThere ? 1 : 0, .count, .atLeast(1)))
    }
}
