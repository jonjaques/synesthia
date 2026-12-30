import Foundation

/// One picture of the contact sheet: a moment, and what is different about it. To get another one onto every
/// sheet, add a row to `Shot.sheet`.
struct Shot {
    let name: String
    /// Nil is silence.
    var song: String? = "house"
    var time = Shot.verse
    var timeline = Timeline.Kind.clock
    var width = 1920
    var height = 1200
    /// Loudness Normalization, which a comparison without a third of the sound can't have.
    var isNormalized = true
    var without: Third?
    var reduceMotion = false
    /// What a user changed.
    var tune: (inout VisualizerTuning) -> Void = { _ in }

    /// A little after a beat, so that a pulse is seen on its way down.
    static let verse = 20.18
    static let sheet = [
        Shot(name: "silence", song: nil, time: 12),
        Shot(name: "verse"),
        Shot(name: "Build", time: 36.58),
        Shot(name: "Drop", time: 38.0),
        Shot(name: "break", time: 62.36),
        Shot(name: "drum and bass", song: "drum-and-bass", time: 15.0),
        Shot(name: "waltz", song: "waltz", time: 25.4),
        Shot(name: "verse, Reduce Motion", reduceMotion: true),
        Shot(name: "verse, no clock", timeline: .hits),
        Shot(name: "Drop, no clock", time: 38.0, timeline: .hits),
        Shot(name: "verse, small window, 480 × 480", width: 480, height: 480),
        Shot(name: "verse, wide window, 32 × 9", width: 2560, height: 720),
        // These four are for comparing with one another, and not with the verse above.
        Shot(name: "verse, not normalized", isNormalized: false),
        Shot(name: "… without bass", isNormalized: false, without: .bass),
        Shot(name: "… without middle", isNormalized: false, without: .middle),
        Shot(name: "… without treble", isNormalized: false, without: .treble),
        // Three moments from above, for a song that has a Song Map. Half a beat before the Drop, only a map knows that it
        // is coming.
        Shot(name: "Build, with a map", time: 36.58, timeline: .map),
        Shot(name: "just before the Drop, with a map", time: 37.66, timeline: .map),
        Shot(name: "Drop, with a map", time: 38.0, timeline: .map),
        Shot(name: "break, with a map", time: 62.36, timeline: .map),
    ]

    /// Everything that a user can set, at every end it has: Sensitivity, Speed and each Option.
    static func ends(
        of descriptor: VisualizerDescriptor
    ) -> [(name: String, tune: (inout VisualizerTuning) -> Void)] {
        func ends(of range: ClosedRange<Double>) -> [(String, Double)] {
            [range.lowerBound, range.upperBound].map { ("\($0)", $0) }
        }
        let shared = [
            ("Sensitivity", \VisualizerTuning.sensitivity, VisualizerTuning.sensitivities),
            ("Speed", \VisualizerTuning.speed, VisualizerTuning.speeds),
        ].flatMap { name, path, range in
            ends(of: range).map { end, value in
                ("\(name) \(end)", { (tuning: inout VisualizerTuning) in tuning[keyPath: path] = value })
            }
        }
        let own = descriptor.options.flatMap { option in
            let values: [(String, Double)] =
                switch option.kind {
                case .slider: ends(of: option.range)
                case .toggle: [("off", 0), ("on", 1)]
                case .choice(let names): names.enumerated().map { ($1, Double($0)) }
                }
            return values.filter { $0.1 != option.defaultValue }.map { name, value in
                (
                    "\(option.name) \(name)",
                    { (tuning: inout VisualizerTuning) in tuning.options[option.id] = value }
                )
            }
        }
        return shared + own
    }

    /// Every slider at a quarter, half and three quarters of the way from where it starts to each of its ends.
    static func between(
        of descriptor: VisualizerDescriptor
    ) -> [(name: String, tune: (inout VisualizerTuning) -> Void)] {
        var found: [(name: String, tune: (inout VisualizerTuning) -> Void)] = []
        func add(
            _ name: String, _ range: ClosedRange<Double>, _ usual: Double,
            _ set: @escaping (inout VisualizerTuning, Double) -> Void
        ) {
            for end in [range.lowerBound, range.upperBound] where end != usual {
                for part in [0.25, 0.5, 0.75] {
                    let value = usual + part * (end - usual)
                    found.append(("\(name) \(String(format: "%.2f", value))", { set(&$0, value) }))
                }
            }
        }
        let start = VisualizerTuning()
        add("Sensitivity", VisualizerTuning.sensitivities, start.sensitivity) { $0.sensitivity = $1 }
        add("Speed", VisualizerTuning.speeds, start.speed) { $0.speed = $1 }
        for option in descriptor.options {
            guard case .slider = option.kind else { continue }
            add(option.name, option.range, option.defaultValue) { $0.options[option.id] = $1 }
        }
        return found
    }

    /// All of those, and every Palette, each by itself.
    static func options(of descriptor: VisualizerDescriptor) -> [Shot] {
        let palettes = descriptor.palettes(hasCovers: true).filter { $0 != descriptor.palette }.map { index in
            Shot(name: "Palette \(Palettes.names[index])", width: 1280, height: 800) {
                $0.paletteIndex = index
            }
        }
        return ends(of: descriptor).map { Shot(name: $0.name, width: 1280, height: 800, tune: $0.tune) }
            + palettes
    }

    /// The Palette in which everything is as bright as it can be.
    static let lightest = Palettes.names.firstIndex(of: "Mono")!

    /// For the Palette Cover: petrol, sand, rust and plum.
    static let cover = CoverColors(
        [0.10, 0.58, 0.62], [0.93, 0.80, 0.55], [0.90, 0.36, 0.20], [0.55, 0.28, 0.60])

    /// The name as part of a file's. A minus is a word there, or -1 and 1 would get the same file.
    var fileName: String {
        String(
            name.replacing(" -", with: " minus ").lowercased()
                .map { $0.isASCII && $0.isLetter || $0.isNumber || $0 == "." ? $0 : "-" }
        )
        .split(separator: "-").joined(separator: "-")
    }

    func take(
        of descriptor: VisualizerDescriptor, studio: Studio, songs: (String) throws -> TestSong,
        after warmUp: Double
    ) throws -> Picture {
        let stage = try Stage(descriptor, width, height, studio: studio)
        stage.reduceMotion = reduceMotion
        stage.cover = Self.cover
        tune(&stage.tuning)
        let song = try song.map(songs)
        try stage.play(
            song?.hearing(without: without, normalized: isNormalized) ?? .silence,
            song?.timeline(timeline) ?? .silence, from: max(time - warmUp, 0), to: time)
        return Picture(try stage.picture(), width: width, height: height)
    }
}

/// The picture that the app shows of a visualizer where one is picked.
enum Thumbnail {
    static let width = 640
    static let height = 400
    /// Seconds into the house. Where nothing is said, it is the usual one.
    static let moments = [
        "aurora": 28.05,
        "bars": 15.05,
        "cymatics": 20.05,
        "event-horizon": 15.05,
        "ferrofluid": 22.05,
        "fireworks": 40.2,
        "holidays": 15.05,
        "kaleido": 39.1,
        "lissajous": 14.6,
        "marbling": 56.0,
        "medusa": 12,
        "mycelium": 16.4,
        "nebula": 22.05,
        "pulsar": 15.5,
        "rain": 20.2,
        "silk": 42,
        "tunnel": 15.0,
    ]
    static let usual = 38.4

    static func url(for id: String) -> URL {
        Repository.root.appending(path: "Synesthia/Resources/Thumbnails/\(id).jpg")
    }

    /// Drawn at twice the size, as on a Retina display.
    static func take(
        of descriptor: VisualizerDescriptor, studio: Studio, songs: (String) throws -> TestSong
    ) throws {
        let shot = Shot(
            name: "thumbnail", time: moments[descriptor.id] ?? usual, width: 2 * width, height: 2 * height)
        let picture = try shot.take(of: descriptor, studio: studio, songs: songs, after: 12)
        try picture.scaled(to: width, height).write(to: url(for: descriptor.id), quality: 0.85)
    }
}
