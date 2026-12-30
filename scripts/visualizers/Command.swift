import Foundation

/// A kind of work, in the order it is done in.
enum Kind: String, CaseIterable {
    case cost, sheet, options, beat, small, palettes, sliders, between, evening, bands, rates, silence, long,
        start, entry

    var explanation: String {
        switch self {
        case .cost: "4  GPU time at 2880 × 1800 and 5120 × 2880, and memory"
        case .sheet: "   the contact sheet, and each of its pictures without loss"
        case .options: "   a second sheet, with every Option at both ends and every Palette"
        case .beat:
            "1, 2, 6  beat, flashing and brightness at 1920 × 1200, in five passages and three Builds, "
                + "with a clock and without, and in the Builds with a map"
        case .small:
            "2  flashing in all of those, at 480 × 480, and in the Drops with no Build or a short one before them"
        case .palettes: "2  flashing in all of those at that size, in every other Palette"
        case .sliders:
            "2  flashing in nearly all of those at that size, with every slider at either end, and in the "
                + "Builds in Mono as well"
        case .between: "2  flashing in the Builds with every slider at three places on the way to either end"
        case .evening:
            "2  flashing in all three songs from beginning to end, twice, without a break: at 480 × 480, and by "
                + "the Hits in a window of 2560 × 720"
        case .bands: "3  what changes without the bass, the middle or the treble"
        case .rates: "5  the same at 30 and at 120 frames a second"
        case .silence: "6  whether it moves when there is nothing to hear"
        case .long: "7  whether it still looks the same after ten minutes"
        case .start: "8  whether it looks right a second after it came in"
        case .entry: "9  its Options, tagline, thumbnail and row in VizUniformsTests"
        }
    }

    /// What its point asks for as well and nothing here looks at. Every report says so, or "all ok" would
    /// promise too much.
    var gaps: [String] {
        switch self {
        case .beat:
            ["whether it follows the beat in a song with a map", "flashing with a map outside of the Builds"]
        case .small: ["flashing with a map outside of the Builds"]
        case .palettes:
            [
                "flashing with a map outside of the Builds",
                "flashing in the other Palettes in a large window",
            ]
        case .sliders:
            [
                "flashing with a map outside of the Builds",
                "flashing with a slider moved in a large window",
                "flashing with several sliders moved",
                "flashing with a slider moved in other Palettes than its own and Mono",
                "flashing with a slider moved in the Builds, with a clock and no map, in other Palettes than Mono",
            ]
        case .between:
            [
                "flashing with a slider moved in a large window",
                "flashing with a slider in between its ends outside of the Builds, in another Palette than its own, or "
                    + "in a Drop with no Build or a short one before it",
            ]
        case .evening: ["what macOS's detector says about a whole evening"]
        case .entry: ["whether the CPU half has tests, if there is one"]
        default: []
        }
    }
}

/// What was asked for.
struct Command {
    private(set) var visualizers: [VisualizerDescriptor] = []
    private(set) var kinds = Set(Kind.allCases)
    private(set) var comparison: String?
    private(set) var takesThumbnails = false
    private(set) var isStrict = false
    /// Without what other work on the Mac disturbs, so it needn't wait for any.
    private(set) var isDraft = false
    private(set) var checksItself = false
    private(set) var wantsHelp = false

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(of flag: String) throws -> String {
            guard let value = rest.popFirst(), !value.hasPrefix("--") else {
                throw Complaint("\(flag) wants something after it. --help explains.")
            }
            return value
        }
        while let argument = rest.popFirst() {
            switch argument {
            case "--help", "-h": wantsHelp = true
            case "--self-test": checksItself = true
            case "--strict": isStrict = true
            case "--draft": isDraft = true
            case "--thumbnails": takesThumbnails = true
            case "--compare": comparison = try value(of: argument)
            case "--only":
                kinds = try Set(
                    value(of: argument).split(separator: ",").map { name in
                        guard let kind = Kind(rawValue: String(name)) else {
                            let known = Kind.allCases.map(\.rawValue).joined(separator: ", ")
                            throw Complaint("There is no kind of work called \(name). There is \(known).")
                        }
                        return kind
                    })
            case _ where argument.hasPrefix("-"):
                throw Complaint("\(argument) means nothing here. --help explains.")
            default:
                guard let descriptor = VisualizerRegistry.shared.descriptor(id: argument) else {
                    let known = VisualizerRegistry.shared.all.map(\.id).joined(separator: ", ")
                    throw Complaint("There is no visualizer called \(argument). There is \(known).")
                }
                visualizers.append(descriptor)
            }
        }
        if isDraft { kinds.remove(.cost) }
        guard !kinds.isEmpty else {
            throw Complaint("A draft leaves out what it costs, and that is all there was.")
        }
        if visualizers.isEmpty { visualizers = VisualizerRegistry.shared.all }
    }

    static var help: String {
        """
        make visualizers ARGS="[<visualizer> …] [--only <kind>,…] [--compare <run>]
                               [--thumbnails] [--strict] [--draft]"
        make visualizers ARGS=--self-test
        make visualizers ARGS=--list

        Draws visualizers from the app's own sources and measures them, one after another. Without a
        name it takes all of them: \(VisualizerRegistry.shared.all.map(\.id).joined(separator: ", ")).

        --only        does only this, out of the kinds below
        --compare     holds the pictures against those of an earlier run: a folder's name in
                      build/visualizers/runs, the full path of one in another checkout, or "previous"
                      for the last one that has these pictures. They may differ by \(Difference.allowed) of 255.
        --thumbnails  also writes Synesthia/Resources/Thumbnails/<visualizer>.jpg
        --strict      fails if any number misses its limit, or if any picture is off or has none to be
                      compared with. A visualizer that breaks fails the run without it too.
        --draft       leaves out GPU time and macOS's detector, which are wrong while anything else uses the
                      GPU. So it doesn't wait for other runs, and is the one to work with. The last run is a
                      whole one.
                      It disturbs a whole run on the same Mac, so start none while one is measuring.
        --self-test   checks the checks, with strobes that have to fail and pulses that have to pass
        --list        prints what the app says about each of them, as JSON. Draw.swift, which does that, also
                      hands out frames, for the pictures of the site

        The kinds, with their points in "When one is done" (docs/visualizers.md):

        \(Kind.allCases.map { "  \($0.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0))\($0.explanation)" }.joined(separator: "\n"))

        Everything goes to a folder of its own in build/visualizers/runs, and build/visualizers/latest
        is the last one. report.md has every number next to its limit. flashes.jpg has the second of every
        passage in which it flashes most, and where: yellow is close to too often, and red is too often.
        The pictures of a run take 55 MB for each visualizer, so throw old ones away. A run measures
        what was compiled when it began, so you can go on editing. Only one visualizer at a time is
        measured on this Mac, so two runs take turns, and each takes about twice as long. Drafts don't wait.

        A frame is about the sound of the moment at which it is drawn, as if the display and the speakers
        took no time. In the app it is about what will be heard when it is seen.
        """
    }
}
