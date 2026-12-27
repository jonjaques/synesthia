import Foundation

/// How a number is written.
nonisolated enum Unit: String, Codable {
    case share, milliseconds, percent, ratio, count, megabytes, ofHundred

    /// With enough digits that a number which misses its limit never looks as if it met it.
    func text(_ value: Double, apartFrom bounds: [Double] = []) -> String {
        var digits =
            switch self {
            case .share, .ratio, .milliseconds: 2
            case .percent: 1
            case .count, .megabytes, .ofHundred: 0
            }
        let scale = self == .percent ? 100.0 : 1
        func number(_ value: Double) -> String { String(format: "%.\(digits)f", value * scale) }
        while digits < 6, bounds.contains(where: { $0 != value && number($0) == number(value) }) {
            digits += 1
        }
        return number(value) + suffix
    }

    /// A limit, as short as it can be written.
    func bound(_ value: Double) -> String {
        String(format: "%.3g", (self == .percent ? 100 * value : value)) + suffix
    }

    private var suffix: String {
        switch self {
        case .milliseconds: " ms"
        case .percent: "%"
        case .ratio: "×"
        case .megabytes: " MB"
        case .ofHundred: " of 100"
        case .share, .count: ""
        }
    }
}

/// What a number has to be.
nonisolated enum Limit: Codable {
    case atLeast(Double)
    case atMost(Double)
    case between(Double, Double)
    /// Only for whoever wants to know.
    case none

    /// How far on the wrong side of the limit a number is. Zero or less is right.
    func excess(_ value: Double) -> Double {
        switch self {
        case _ where value.isNaN: .infinity
        case .atLeast(let least): least - value
        case .atMost(let most): value - most
        case .between(let least, let most): max(least - value, value - most)
        case .none: 0
        }
    }

    var bounds: [Double] {
        switch self {
        case .atLeast(let bound), .atMost(let bound): [bound]
        case .between(let least, let most): [least, most]
        case .none: []
        }
    }

    func text(_ unit: Unit) -> String {
        switch self {
        case .atLeast(let bound): "at least \(unit.bound(bound))"
        case .atMost(let bound): "at most \(unit.bound(bound))"
        case .between(let least, let most): "\(unit.bound(least)) to \(unit.bound(most))"
        case .none: "no limit"
        }
    }
}

/// One number next to its limit. `point` is its place in the list "When one is done" in
/// docs/plans/09-synesthia-2/visualizers.md.
nonisolated struct Check: Codable {
    let point: Int
    let what: String
    let number: Double
    let unit: Unit
    let limit: Limit
    let passed: Bool
    /// Where that number comes from, if there were several to choose from.
    let from: String?
    /// All of them.
    let all: [String: Double]

    init(
        _ point: Int, _ what: String, _ number: Double, _ unit: Unit, _ limit: Limit, from: String? = nil,
        all: [String: Double] = [:]
    ) {
        (self.point, self.what, self.number, self.unit, self.limit) = (point, what, number, unit, limit)
        (self.from, self.all) = (from, all)
        passed = limit.excess(number) <= 0
    }

    /// The one that is furthest off, out of the same number measured in several places.
    init(_ point: Int, _ what: String, worstOf all: [(String, Double)], _ unit: Unit, _ limit: Limit) {
        // Without a limit none is further off than another, and the first would pass for the worst.
        precondition(!limit.bounds.isEmpty, "\(what) has no limit. Say `lowestOf` or `highestOf`.")
        let worst = all.max { limit.excess($0.1) < limit.excess($1.1) }!
        self.init(point, what, worst, of: all, unit, limit)
    }

    /// The lowest, of a number that has no limit.
    init(_ point: Int, _ what: String, lowestOf all: [(String, Double)], _ unit: Unit) {
        self.init(point, what, all.min { $0.1 < $1.1 }!, of: all, unit, .none)
    }

    /// The highest, of a number that has no limit.
    init(_ point: Int, _ what: String, highestOf all: [(String, Double)], _ unit: Unit) {
        self.init(point, what, all.max { $0.1 < $1.1 }!, of: all, unit, .none)
    }

    private init(
        _ point: Int, _ what: String, _ one: (String, Double), of all: [(String, Double)], _ unit: Unit,
        _ limit: Limit
    ) {
        self.init(
            point, what, one.1, unit, limit, from: all.count > 1 ? one.0 : nil,
            all: Dictionary(all) { $1 })
    }

    var shown: String { unit.text(number, apartFrom: limit.bounds) }
    var verdict: String {
        if case .none = limit { return "–" }
        return passed ? "ok" : "MISSED"
    }
}

/// How reports are written and read. A picture that is black everywhere has numbers that are inf or nan, and
/// JSON has no words for those.
nonisolated enum JSON {
    static func write(_ value: some Encodable, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try encoder.encode(value).write(to: file, options: .atomic)
    }

    static func read<Value: Decodable>(from file: URL) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try decoder.decode(Value.self, from: Data(contentsOf: file))
    }
}

/// Everything that was found out about one visualizer.
nonisolated struct Findings: Codable {
    let id: String
    let name: String
    var checks: [Check] = []
    /// How long each kind of work took.
    var seconds: [String: Double] = [:]
    /// The fingerprint of each song it was drawn to.
    var heard: [String: String] = [:]
    /// The end of its log, if it couldn't be built or drawn to the end. The checks are those from before that.
    var broke: String?
    var missed: [Check] { checks.filter { !$0.passed } }
}

/// How far a picture is from the one with the same name in an earlier run.
nonisolated struct Difference: Codable {
    let picture: String
    /// The largest one in any pixel and channel, of 255. Nil if the two don't have the same size.
    let largest: Int?
    /// How many pixels are further off than `allowed`.
    let pixels: Int
    static let allowed = 2
    var passed: Bool { largest.map { $0 <= Self.allowed } ?? false }
}

/// One run of `make visualizers`.
nonisolated struct Report: Codable {
    var mac: String
    var macOS: String
    var commit: String
    var began: Date
    var seconds = 0.0
    /// Kinds of work that were left out, and what the others don't look at.
    var notChecked: [String] = []
    var visualizers: [Findings] = []
    var comparedWith: String?
    var differences: [Difference] = []
    /// Pictures that only one of the two runs has.
    var incomparable: [String] = []
    /// Songs that sounded different in the other run, so that the pictures have to be different too.
    var heardOtherwise: [String] = []

    var broken: [Findings] { visualizers.filter { $0.broke != nil } }
    /// Whether the other run has the same pictures. True without another run.
    var isSameAsOther: Bool {
        differences.allSatisfy(\.passed) && incomparable.isEmpty && heardOtherwise.isEmpty
    }
    var passed: Bool { broken.isEmpty && visualizers.allSatisfy(\.missed.isEmpty) && isSameAsOther }

    static func otherSound(_ songs: [String]) -> String {
        "The two runs didn't hear the same: \(songs.joined(separator: ", ")). So this comparison says nothing."
    }

    /// Nil if it was written before something was added to it.
    static func read(from folder: URL) -> Report? {
        try? JSON.read(from: folder.appending(path: "report.json"))
    }

    func write(to folder: URL) throws {
        try JSON.write(self, to: folder.appending(path: "report.json"))
        try markdown.write(to: folder.appending(path: "report.md"), atomically: true, encoding: .utf8)
    }

    var markdown: String {
        var lines = [
            "# Visualizers", "",
            "\(mac), macOS \(macOS), commit \(commit). "
                + "\(began.formatted(.iso8601.year().month().day())), \(Int(seconds)) s.", "",
        ]
        for found in broken {
            lines += [
                "**\(found.name) broke before it was done.** The end of its log:", "", "```",
                found.broke ?? "", "```", "",
            ]
        }
        let all = visualizers.flatMap(\.checks).filter { $0.verdict != "–" }
        if !all.isEmpty {
            let misses = visualizers.filter { !$0.missed.isEmpty }.map { found in
                "- **\(found.name)**: "
                    + found.missed.map { "\($0.what) \($0.shown)" }.joined(separator: ", ")
            }
            lines +=
                misses.isEmpty
                ? ["All \(all.count) checks\(broken.isEmpty ? "" : " that were made") are ok.", ""]
                : ["\(all.count(where: \.passed)) of \(all.count) checks are ok. Misses:", ""] + misses + [""]
        }
        if let comparedWith {
            let off = differences.filter { !$0.passed }
            let largest = differences.compactMap(\.largest).max() ?? 0
            lines += [
                "Compared with `\(comparedWith)`: \(differences.count) pictures, the largest difference is "
                    + "\(largest) of 255, and \(off.count) are off by more than \(Difference.allowed).", "",
            ]
            if !heardOtherwise.isEmpty { lines += ["**\(Self.otherSound(heardOtherwise))**", ""] }
            if !incomparable.isEmpty {
                lines += [
                    "Only one of the two runs has: " + incomparable.map { "`\($0)`" }.joined(separator: ", ")
                        + ".", "",
                ]
            }
            lines += off.map {
                "- `\($0.picture)`: "
                    + ($0.largest.map { "\($0) of 255" } ?? "another size") + ", \($0.pixels) pixels"
            }
            if !off.isEmpty { lines += [""] }
        }
        if !notChecked.isEmpty {
            lines += ["Not checked: " + notChecked.joined(separator: "; ") + ".", ""]
        }
        lines += [
            "The points are those of the list \"When one is done\" in "
                + "`docs/plans/09-synesthia-2/visualizers.md`. Each number is the worst of all places it was "
                + "measured in. To pass the flash checks is a good sign and no proof of conforming to WCAG.",
            "",
            "| Visualizer | Point | Check | Number | Limit | Verdict | Where | All |",
            "| --- | --: | --- | --: | --- | --- | --- | --- |",
        ]
        for found in visualizers {
            if found.broke != nil {
                lines.append("| \(found.name) | | Gets to its end | no | | **BROKE** | | |")
            }
            for check in found.checks {
                let each = check.all.sorted { $0.key < $1.key }
                    .map { "\($0.key): \(check.unit.text($0.value))" }
                let verdict = check.passed ? check.verdict : "**\(check.verdict)**"
                lines.append(
                    "| \(found.name) | \(check.point) | \(check.what) | \(check.shown) "
                        + "| \(check.limit.text(check.unit)) | \(verdict) | \(check.from ?? "") "
                        + "| \(each.count > 1 ? each.joined(separator: "; ") : "") |")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
