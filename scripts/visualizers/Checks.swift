import Dispatch
import Foundation
import Metal

/// Ten seconds of a song in which every visualizer has to prove itself. Five more come before them, in which
/// it draws and nobody looks.
struct Passage {
    let song: String
    let start: Double
    /// Seconds the app has been running when the song begins. Another one for each, because a picture that drifts
    /// away from where it started can flash after a minute and not before.
    let after: Double
    var name: String { "\(song) at \(String(format: "%g", start)) s" }

    static let length = 10.0
    static let warmUp = 5.0
    /// The second and the fourth begin with a Drop.
    static let all = [
        Passage(song: "house", start: 14, after: 0), Passage(song: "house", start: 37.9, after: 100),
        Passage(song: "drum-and-bass", start: 13, after: 300),
        Passage(song: "drum-and-bass", start: 32.8, after: 1000),
        Passage(song: "waltz", start: 20, after: 3000),
    ]
    /// The last six seconds of a Build and the Drop after it, for whoever knows that it is coming, and for whoever goes
    /// by the Hits, because a roll of the snare has as many of those as there can be.
    static let builds = [
        Passage(song: "house", start: 32, after: 100),
        Passage(song: "drum-and-bass", start: 26.8, after: 1000),
        Passage(song: "waltz", start: 51, after: 3000),
    ]
}

/// The meters look at the same frame side by side, or a passage would take twice as long.
nonisolated private final class Meters: @unchecked Sendable {
    private(set) var flashes = FlashMeter()
    private(set) var beat = BeatMeter()
    private(set) var brightness: [Float] = []
    let detector: MacDetector?

    init(width: Int, height: Int, detects: Bool) {
        detector = detects ? MacDetector(width: width, height: height) : nil
    }

    func add(_ bytes: [UInt8], width: Int, height: Int, beat now: Double, sinceDrop: Double) {
        DispatchQueue.concurrentPerform(iterations: 4) { meter in
            switch meter {
            case 0: flashes.add(bytes, width: width, height: height)
            case 1: beat.add(bytes, width: width, height: height, beat: now, sinceDrop: Float(sinceDrop))
            case 2: brightness.append(BeatMeter.brightness(bytes, width: width, height: height))
            default: detector?.add(bytes)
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
    /// Of 100, by macOS's detector. 0 in a draft, which doesn't ask it.
    let detected: Double
    /// Whether something else used the GPU all the time, so that it couldn't say anything. It is 100 then.
    let isDisturbed: Bool
    let brightness: Double
    /// Where it flashes most, for the picture of it.
    let flashes: FlashMeter.Worst

    var isOnBeat: Bool { share >= Examiner.beatShare }
    var isInTime: Bool { abs(lag) <= Examiner.lateness }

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
    /// How far a Build of four bars gets on a first play, at 125 beats a minute.
    static let shortBuild = 0.28

    private typealias Change = (name: String, tune: (inout VisualizerTuning) -> Void)

    private let studio: Studio
    private let descriptor: VisualizerDescriptor
    private let detects: Bool
    private let found: (Check) -> Void
    private var songs: [String: TestSong] = [:]
    /// The worst second of what was watched, for `flashes.jpg`: of every passage, or of all of them together where
    /// something is set differently.
    private(set) var flashes: [(name: String, worst: FlashMeter.Worst)] = []

    init(
        _ descriptor: VisualizerDescriptor, studio: Studio, detects: Bool = true,
        found: @escaping (Check) -> Void
    ) {
        (self.descriptor, self.studio, self.detects, self.found) = (descriptor, studio, detects, found)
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
        func look(_ kind: Timeline.Kind) throws -> [(String, Impression)] {
            try watch(passages(kind), 1920, 1200, kind)
        }
        let (seen, strongest) = (try look(.clock), try look(.strongest))
        let (byHits, withMap) = (try look(.hits), try look(.strongestWithMap))
        found(Check(1, "Beat share", worstOf: seen.map { ($0, $1.share) }, .share, .atLeast(Self.beatShare)))
        // Close to the share itself, it says that the picture flickers and doesn't follow anything.
        let wrong = seen.map { ($0, $1.wrongShare) }
        found(Check(1, "… by a tempo it doesn't have", highestOf: wrong, .share))
        let late = seen.map { ($0, abs($1.lag) * 1000) }
        found(
            Check(1, "Off the beat by", worstOf: late, .milliseconds, .atMost(Self.lateness * 1000)))
        // Nobody can promise more here: the Hits are where the bass is, and that isn't always on the beat.
        found(Check(1, "Beat share by Hits", lowestOf: byHits.map { ($0, $1.share) }, .share))
        report(strongest, at: "1920 × 1200")
        report(byHits, at: "1920 × 1200, by Hits")
        report(withMap, at: "1920 × 1200, with a map")
        picture(strongest + byHits + withMap, at: "1920 × 1200")
        let brightness = (seen + strongest + byHits + withMap).map { ($0, $1.brightness) }
        found(Check(6, "Brightness in the passages", worstOf: brightness, .percent, .between(0.01, 0.95)))
    }

    func watchSmallWindow() throws {
        func look(_ kind: Timeline.Kind) throws -> [(String, Impression)] {
            try watch(passages(kind), 480, 480, kind)
        }
        let (strongest, byHits, withMap, withoutBuild, shortBuild) = (
            try look(.strongest), try look(.hits), try look(.strongestWithMap),
            try look(.strongestWithoutBuild), try look(.strongestWithShortBuild(Self.shortBuild))
        )
        report(strongest, at: "480 × 480")
        report(byHits, at: "480 × 480, by Hits")
        report(withMap, at: "480 × 480, with a map")
        report(withoutBuild, at: "480 × 480, without a Build")
        report(shortBuild, at: "480 × 480, with a short Build")
        picture(strongest + byHits + withMap + withoutBuild + shortBuild, at: "480 × 480")
    }

    /// Where flashing is looked for. With a map only in the Builds, because that is where it makes a difference.
    private func passages(_ kind: Timeline.Kind) -> [Passage] {
        switch kind {
        case .clock: Passage.all
        case .strongest, .hits: Passage.all + Passage.builds
        case .map, .strongestWithMap, .strongestWithoutBuild, .strongestWithShortBuild: Passage.builds
        }
    }

    /// `change` is what a user has set, if anything: its name for the report, and what it does.
    private func watch(
        _ passages: [Passage], _ width: Int, _ height: Int, _ kind: Timeline.Kind, with change: Change? = nil
    ) throws -> [(String, Impression)] {
        let how =
            switch kind {
            case .clock: ""
            case .strongest: ", strongest"
            case .hits: ", by Hits"
            case .map: ", with a map"
            case .strongestWithMap: ", strongest with a map"
            case .strongestWithoutBuild: ", strongest without a Build"
            case .strongestWithShortBuild: ", strongest with a short Build"
            }
        return try passages.map { passage in
            (
                passage.name + (change.map { ", \($0.name)" } ?? "") + how,
                try watch(passage, width, height, kind, change?.tune ?? { _ in })
            )
        }
    }

    private func picture(_ seen: [(String, Impression)], at size: String) {
        flashes += seen.map { name, impression in
            ("\(name) + \(String(format: "%.1f", impression.flashes.start)) s, \(size)", impression.flashes)
        }
    }

    private func report(_ seen: [(String, Impression)], at size: String) {
        let flashing = seen.map { ("\($0), \($1.worst.count.rawValue)", $1.worst.share) }
        found(Check(2, "Flashing at \(size)", worstOf: flashing, .percent, .atMost(Self.flashing)))
        guard detects else { return }
        let detected = seen.map { ($0, $1.detected) }
        found(
            Check(2, "macOS's detector at \(size)", worstOf: detected, .ofHundred, .atMost(Self.detected)))
    }

    /// One with more light in it than the visualizer's own can flash where that doesn't, by Hits a picture can flash
    /// that doesn't with the clock, and a Drop can be the brightest moment of all.
    func watchPalettes() throws {
        let others = descriptor.palettes(hasCovers: true).filter { $0 != descriptor.palette }
        try watchSmallWindow(
            others.map { palette in ("in \(Palettes.names[palette])", { $0.paletteIndex = palette }) },
            "other Palettes",
            [
                ("", .strongest, passages(.strongest)), (", by Hits", .hits, passages(.hits)),
                (", with a map", .strongestWithMap, passages(.strongestWithMap)),
                (", without a Build", .strongestWithoutBuild, passages(.strongestWithoutBuild)),
                (", with a short Build", .strongestWithShortBuild(Self.shortBuild), Passage.builds),
            ])
    }

    /// A slider that makes the lights larger or brighter can make them flash. There are so many ends that they take
    /// longer than everything else. In the first six visualizers, four failures showed only with a map and three only by
    /// the Hits in a Build.
    ///
    /// In the lightest Palette the same light makes a larger difference. Nine ends that had passed didn't there, and
    /// their numbers were no higher than those of others that did. So every end is looked at again, in the Builds, where
    /// they had failed. On a first play as well: Ink passed all the rest and had 42% there with more Flow.
    func watchSliders() throws {
        try watchSmallWindow(
            Shot.ends(of: descriptor), "every slider",
            [
                ("", .strongest, Passage.all), (", by Hits", .hits, passages(.hits)),
                (", with a map", .strongestWithMap, passages(.strongestWithMap)),
                (", without a Build", .strongestWithoutBuild, passages(.strongestWithoutBuild)),
                (", with a short Build", .strongestWithShortBuild(Self.shortBuild), Passage.builds),
            ])
        let lightest = Palettes.names[Shot.lightest]
        try watchSmallWindow(
            Shot.ends(of: descriptor).map { end in
                (
                    "\(end.name) in \(lightest)",
                    { tuning in
                        tuning.paletteIndex = Shot.lightest
                        end.tune(&tuning)
                    }
                )
            }, "sliders in \(lightest)",
            [
                ("", .strongest, Passage.builds), (", by Hits", .hits, Passage.builds),
                (", with a map", .strongestWithMap, Passage.builds),
                (", without a Build", .strongestWithoutBuild, Passage.builds),
                (", with a short Build", .strongestWithShortBuild(Self.shortBuild), Passage.builds),
            ])
    }

    /// Both ends of a slider can pass when what is between them doesn't. A Drop finds the picture in another place with
    /// every Speed, and with some of the light gone another part of it is what changes most. Bars at a Sensitivity of 0.4
    /// and Spectrum Tunnel at a Speed of 0.4 were flashes to macOS, and neither was one at 0.2 or at 1.
    func watchBetween() throws {
        try watchSmallWindow(
            Shot.between(of: descriptor), "between the ends",
            [
                ("", .strongest, Passage.builds), (", by Hits", .hits, Passage.builds),
                (", with a map", .strongestWithMap, Passage.builds),
            ])
    }

    /// The three songs from beginning to end, and all of it again on the same stage. The passages are ten seconds
    /// each and always begin in the same place, and a visualizer that goes somewhere is somewhere else after some
    /// minutes. Rain and Event Horizon passed everything above and flashed here, both by the Hits in a wide window.
    func watchEvening() throws {
        for (width, height, kind, how) in [
            (480, 480, Timeline.Kind.strongest, ""), (2560, 720, .hits, ", by Hits"),
        ] {
            let stage = try stage(width, height)
            stage.cover = Shot.cover
            var seen: [(name: String, share: Double, worst: FlashMeter.Worst)] = []
            var after = 0.0
            for round in ["", ", again"] {
                for name in ["house", "drum-and-bass", "waltz"] {
                    let song = try song(name)
                    let end = (song.beats.last! + song.period).rounded(.down)
                    // Each looks at ten seconds and at the first one of the next ten, or whatever flashes between
                    // two of them would count half in each.
                    var meters: [(start: Double, flashes: FlashMeter)] = []
                    func finish() {
                        let (start, flashes) = meters.removeFirst()
                        let (inStep, patches) = (flashes.inStep(), flashes.inPatches())
                        let share = max(inStep.light, inStep.red, patches.light, patches.red)
                        seen.append(
                            (song.name + " at \(Int(start)) s\(round)\(how)", Double(share), patches.worst))
                    }
                    try stage.play(song.hearing(), song.timeline(kind), from: 0, to: end, after: after) {
                        time in
                        if time >= Double(meters.last.map { $0.start + 10 } ?? 0) - 0.001 {
                            meters.append((time.rounded(), FlashMeter()))
                        }
                        if meters.count > 1, time > meters[0].start + 11 { finish() }
                        let bytes = try stage.picture()
                        for index in meters.indices {
                            meters[index].flashes.add(bytes, width: width, height: height)
                        }
                    }
                    while !meters.isEmpty { finish() }
                    after += end
                }
            }
            let size = "\(width) × \(height)"
            found(
                Check(
                    2, "Flashing all evening at \(size)\(how)", worstOf: seen.map { ($0.name, $0.share) },
                    .percent, .atMost(Self.flashing)))
            let worst = seen.max { $0.share < $1.share }!
            flashes.append(
                ("\(worst.name) + \(String(format: "%.1f", worst.worst.start)) s, \(size)", worst.worst))
        }
    }

    /// Looks for flashing with each of these changes.
    private func watchSmallWindow(
        _ changes: [Change], _ what: String,
        _ kinds: [(name: String, kind: Timeline.Kind, passages: [Passage])]
    ) throws {
        let seen = try kinds.map { name, kind, passages in
            let impressions = try changes.map { try watch(passages, 480, 480, kind, with: $0) }
            report(impressions.flatMap(\.self), at: "480 × 480, \(what)\(name)")
            return impressions
        }
        for change in changes.indices {
            let worst = seen.flatMap { $0[change] }.max { $0.1.worst.share < $1.1.worst.share }!
            picture([worst], at: "480 × 480")
        }
    }

    func watch(
        _ passage: Passage, _ width: Int, _ height: Int, _ kind: Timeline.Kind,
        _ tune: (inout VisualizerTuning) -> Void = { _ in }
    ) throws -> Impression {
        let song = try song(passage.song)
        /// Draws the passage and hands every frame of it to `look`.
        func draw(_ look: ([UInt8], Double) -> Void) throws {
            let stage = try stage(width, height)
            stage.cover = Shot.cover
            tune(&stage.tuning)
            try stage.play(
                song.hearing(), song.timeline(kind), from: passage.start - Passage.warmUp,
                to: passage.start + Passage.length, after: passage.after
            ) { time in
                if time > passage.start - 0.001 { look(try stage.picture(), time) }
            }
        }
        let meters = Meters(width: width, height: height, detects: detects)
        try draw { bytes, time in
            meters.add(
                bytes, width: width, height: height, beat: song.beat(at: time),
                sinceDrop: song.sinceDrop(at: time))
        }
        // If something else used the GPU, what macOS's detector has said means nothing. The next answer may be wrong as
        // well, so from then on it has to say the same twice in a row. If it never does, it hasn't passed.
        var answer = detects ? meters.detector?.answer : 0
        var isDisturbed = answer == nil
        for _ in 0..<4 where isDisturbed {
            let detector = MacDetector(width: width, height: height)
            try draw { bytes, _ in detector.add(bytes) }
            if let answer, let next = detector.answer { isDisturbed = abs(next - answer) >= 0.1 }
            answer = detector.answer
        }
        if isDisturbed {
            Voice.say(
                "  Something else used the GPU, so macOS's detector can't say anything about \(passage.name)."
            )
        }
        let (inStep, patches) = (meters.flashes.inStep(), meters.flashes.inPatches())
        let flashing: [FlashCount: Double] = [
            .inStep: Double(inStep.light), .inPatches: Double(patches.light),
            .redInStep: Double(inStep.red), .redInPatches: Double(patches.red),
        ]
        let share = meters.beat.share()
        return Impression(
            share: share.beat, wrongShare: share.wrong, lag: meters.beat.lag(period: song.period),
            flashing: flashing, detected: isDisturbed ? 100 : Double(answer ?? 0), isDisturbed: isDisturbed,
            brightness: Double(meters.brightness.reduce(0, +)) / Double(meters.brightness.count),
            flashes: patches.worst)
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
                let timeline = try song.timeline(.clock)
                try stage.play(
                    song.hearing(normalized: false), timeline, from: start - Passage.warmUp, to: start)
                var frames: [[Float]] = []
                try stage.play(
                    song.hearing(without: third, normalized: false), timeline, from: start, to: end
                ) { _ in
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
            let song = try song("house")
            try stage.play(song.hearing(), song.timeline(.clock), from: 38.2, to: 38.2 + 100.0 / 60) { _ in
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
                song.hearing(), song.timeline(.clock), from: first, to: passage.start + Passage.length,
                rate: rate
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
        try stage.play(.silence, .silence, from: 0, to: 16) { time in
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
        let song = try song("house")
        // Eight rounds are ten minutes, and the ninth is the one after them.
        let brightness = try (0..<9).map { round in
            var frames: [Float] = []
            var count = 0
            try stage.play(song.hearing(), song.timeline(.clock), from: 0, to: 75, lap: round) { _ in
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
        let song = try song("house")
        /// How bright it is a second after it came in, if it has been drawing since `start`.
        func brightness(at time: Double, since start: Double) throws -> Double {
            let stage = try stage(640, 400)
            try stage.play(song.hearing(), song.timeline(.clock), from: start, to: time + 1)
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
        found(Check(9, "Options", Double(descriptor.options.count), .count, .atMost(8)))
        // One that is there whatever is playing, so not the cover's.
        let starts = descriptor.palettes(hasCovers: false).contains(descriptor.palette) ? 1.0 : 0
        found(Check(9, "Default Palette, \(Palettes.names[descriptor.palette])", starts, .count, .atLeast(1)))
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
