import Foundation

/// A whole run: a process for each visualizer, one after another, and a report of what they found.
///
/// A process, because the memory of one would count what the one before left behind. One after another, and
/// in turns with runs from other checkouts, because while others use the GPU a frame takes longer and the flash
/// detector in macOS says anything.
struct Run {
    private let command: Command
    private let folder: URL
    /// This program and its shaders, as they are now. Somebody may compile others before the last visualizer
    /// has had its turn, and the report has to be about one version of the code.
    private let tool: URL
    private let comparison: URL?
    private static let runs = Repository.output.appending(path: "runs")

    init(_ command: Command) throws {
        self.command = command
        comparison = try command.comparison.map { try Self.find($0, for: command) }
        let stamp = Date.now.formatted(
            .verbatim(
                "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                timeZone: .current, calendar: .init(identifier: .gregorian)))
        // Two that start in the same second get a folder each.
        let names = [stamp] + (2...99).map { "\(stamp)-\($0)" }
        try FileManager.default.createDirectory(at: Self.runs, withIntermediateDirectories: true)
        guard
            let free = names.lazy.map({ Self.runs.appending(path: $0) }).first(where: {
                mkdir($0.path, 0o755) == 0
            })
        else { throw Complaint("Can't make a folder in \(Self.runs.path).") }
        folder = free
        tool = folder.appending(path: "tool")
        try FileManager.default.createDirectory(at: tool, withIntermediateDirectories: true)
        for name in ["visualizers", "app.metallib", "controls.metallib"] {
            try FileManager.default.copyItem(
                at: Repository.tool.appending(path: name), to: tool.appending(path: name))
        }
    }

    /// The pictures that a run has of one visualizer, by the sheet they are on.
    private static func pictures(of id: String, on sheet: Kind, in run: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: run.appending(path: id).path)) ?? []
        return Set(names.filter { $0.hasPrefix("\(sheet)-") && $0.hasSuffix(".png") })
    }

    /// The run to compare with. All that can be wrong with it is wrong before the first picture is drawn, and not
    /// after some minutes.
    private static func find(_ name: String, for command: Command) throws -> URL {
        let kinds = command.kinds.intersection([.sheet, .options])
        guard !kinds.isEmpty else {
            throw Complaint("--compare looks at the pictures of `sheet` and `options`, so do one of the two.")
        }
        /// For each picture sheet of each visualizer that this run draws, whether it is there.
        func has(_ folder: URL) -> [Bool] {
            command.visualizers.flatMap { descriptor in
                kinds.map { !pictures(of: descriptor.id, on: $0, in: folder).isEmpty }
            }
        }
        if name == "previous" {
            let all = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
            let last = all.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { runs.appending(path: $0) }
                .first { has($0).allSatisfy(\.self) }
            guard let last else {
                throw Complaint("There is no earlier run with pictures of everything asked for here.")
            }
            return last
        }
        let folder = name.hasPrefix("/") ? URL(filePath: name) : runs.appending(path: name)
        guard has(folder).contains(true) else {
            throw Complaint("There are no pictures to compare with in \(folder.path).")
        }
        return folder
    }

    func perform() throws -> Report {
        defer { try? FileManager.default.removeItem(at: tool) }
        var report = Report(
            mac: "\(Self.system("hw.model")), \(Self.system("machdep.cpu.brand_string"))",
            macOS: ProcessInfo.processInfo.operatingSystemVersionString
                .replacingOccurrences(of: "Version ", with: ""),
            commit: Self.commit(), began: .now)
        let leftOut = Kind.allCases.filter { !command.kinds.contains($0) }.map(\.rawValue)
        if !leftOut.isEmpty {
            let why = command.isDraft ? "`--only` or `--draft`" : "`--only`"
            report.notChecked.append("\(leftOut.joined(separator: ", ")), left out by \(why)")
        }
        if command.isDraft { report.notChecked.append("what macOS's detector says, left out by `--draft`") }
        for gap in Kind.allCases.filter(command.kinds.contains).flatMap(\.gaps)
        where !report.notChecked.contains(gap) {
            report.notChecked.append(gap)
        }
        if command.isDraft, MachineLock.isTaken() {
            Voice.say(
                "Another run is measuring on this Mac. This draft falsifies its GPU time and macOS's detector."
            )
        }
        var isToldToWait = false
        for descriptor in command.visualizers {
            if !command.isDraft, !isToldToWait, MachineLock.isTaken() {
                Voice.say(MachineLock.taken)
                isToldToWait = true
            }
            Voice.say("\n\(descriptor.name)")
            let found = try examine(descriptor)
            if let end = found.broke { Voice.say("  BROKE\n\(end)") }
            report.visualizers.append(found)
        }
        if let comparison { try compare(with: comparison, in: &report) }
        report.seconds = Date.now.timeIntervalSince(report.began)
        try report.write(to: folder)
        // Renamed into place, because another run may be doing the same.
        let link = Repository.output.appending(path: "latest-\(getpid())")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "runs/\(folder.lastPathComponent)")
        rename(link.path, Repository.output.appending(path: "latest").path)
        summarize(report)
        return report
    }

    /// One that breaks takes neither what it had found so far nor the other visualizers with it.
    private func examine(_ descriptor: VisualizerDescriptor) throws -> Findings {
        let place = folder.appending(path: descriptor.id)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let child = Process()
        child.executableURL = tool.appending(path: "visualizers")
        child.arguments =
            [
                "--child", descriptor.id, place.path,
                Kind.allCases.filter(command.kinds.contains).map(\.rawValue).joined(separator: ","),
            ] + (command.takesThumbnails ? ["--thumbnails"] : []) + (command.isDraft ? ["--draft"] : [])
        // Nothing is ever written to it. See `Child.endWithParent`.
        let lifeline = Pipe()
        child.standardInput = lifeline
        try child.run()
        withExtendedLifetime(lifeline) { child.waitUntilExit() }
        var findings = Findings(id: descriptor.id, name: descriptor.name)
        let file = place.appending(path: Child.findings)
        if FileManager.default.fileExists(atPath: file.path) { findings = try JSON.read(from: file) }
        if child.terminationStatus != 0 {
            let log = (try? String(contentsOf: place.appending(path: Child.log), encoding: .utf8)) ?? ""
            let end = log.split(separator: "\n").suffix(10).joined(separator: "\n").suffix(2000)
            let isCrash = child.terminationReason == .uncaughtSignal
            findings.broke = isCrash ? "It crashed with signal \(child.terminationStatus).\n\(end)" : "\(end)"
        }
        return findings
    }

    private func compare(with other: URL, in report: inout Report) throws {
        report.comparedWith = other.lastPathComponent
        func heard(_ findings: [Findings]) -> [String: String] {
            findings.reduce(into: [:]) { $0.merge($1.heard) { $1 } }
        }
        let theirs = heard(Report.read(from: other)?.visualizers ?? [])
        report.heardOtherwise = heard(report.visualizers)
            .filter { theirs[$0.key] != nil && theirs[$0.key] != $0.value }.keys.sorted()
        for descriptor in command.visualizers {
            // Those of either run, or one that is gone would go unnoticed.
            let names = [Kind.sheet, .options].filter(command.kinds.contains).flatMap { sheet in
                Self.pictures(of: descriptor.id, on: sheet, in: folder)
                    .union(Self.pictures(of: descriptor.id, on: sheet, in: other)).sorted()
            }
            for name in names.map({ "\(descriptor.id)/\($0)" }) {
                guard let mine = Picture(contentsOf: folder.appending(path: name)),
                    let theirs = Picture(contentsOf: other.appending(path: name))
                else {
                    report.incomparable.append(name)
                    continue
                }
                let difference = mine.difference(from: theirs)
                report.differences.append(
                    Difference(
                        picture: name, largest: difference?.largest, pixels: difference?.pixels ?? 0))
            }
        }
    }

    private func summarize(_ report: Report) {
        Voice.say("")
        for found in report.visualizers where found.broke != nil || !found.checks.isEmpty {
            let missed = found.missed.map { "\($0.what) \($0.shown)" }.joined(separator: ", ")
            let verdict =
                (found.broke == nil ? [] : ["BROKE before it was done"])
                + (missed.isEmpty ? [] : ["misses \(missed)"])
            Voice.say("\(found.name): \(verdict.isEmpty ? "all ok" : verdict.joined(separator: ", "))")
        }
        if let name = report.comparedWith {
            let off = report.differences.filter { !$0.passed }
            let largest = report.differences.compactMap(\.largest).max() ?? 0
            Voice.say(
                "Compared with \(name): \(report.differences.count) pictures, the largest difference is "
                    + "\(largest) of 255"
                    + (off.isEmpty ? "" : ". OFF: " + off.map(\.picture).joined(separator: ", "))
                    + (report.incomparable.isEmpty
                        ? "" : ". \(report.incomparable.count) pictures are only in ONE of the two")
                    + (report.isSameAsOther ? ", ok" : ""))
        }
        if !report.heardOtherwise.isEmpty { Voice.say(Report.otherSound(report.heardOtherwise)) }
        for left in report.notChecked { Voice.say("Not checked: \(left)") }
        Voice.say("\(Int(report.seconds)) s. \(folder.appending(path: "report.md").path)")
    }

    private static func system(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        var value = [UInt8](repeating: 0, count: size)
        sysctlbyname(name, &value, &size, nil, 0)
        return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// The commit, and whether what is drawn here differs from it.
    private static func commit() -> String {
        func git(_ arguments: String...) -> String {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(filePath: "/usr/bin/git")
            process.arguments = ["-C", Repository.root.path] + arguments
            process.standardOutput = output
            guard (try? process.run()) != nil else { return "" }
            let said = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Whatever build.sh compiles, and the songs.
        let changes = git(
            "status", "--porcelain", "--", "Synesthia", "SynesthiaTests/Songs",
            "SynesthiaTests/SongPlay.swift", "scripts/visualizers")
        return git("rev-parse", "--short", "HEAD") + (changes.isEmpty ? "" : " with changes")
    }
}

/// The process that examines one visualizer.
struct Child {
    private let descriptor: VisualizerDescriptor
    private let folder: URL
    private let kinds: [Kind]
    private let takesThumbnail: Bool
    private let isDraft: Bool

    init(_ arguments: [String]) throws {
        guard arguments.count >= 4, let descriptor = VisualizerRegistry.shared.descriptor(id: arguments[1])
        else {
            throw Complaint("Only a run starts these.")
        }
        self.descriptor = descriptor
        folder = URL(filePath: arguments[2])
        kinds = arguments[3].split(separator: ",").compactMap { Kind(rawValue: String($0)) }
        takesThumbnail = arguments.contains("--thumbnails")
        isDraft = arguments.contains("--draft")
    }

    static let log = "log.txt"
    static let findings = "findings.json"

    /// Stops this process when the one that started it is gone. Foundation gives a child a process group of its
    /// own, so Ctrl-C doesn't reach it, and it would go on for up to a minute with the lock of the whole Mac.
    /// The parent holds the other end of the standard input, which macOS closes however the parent ends.
    nonisolated private static func endWithParent() {
        Thread.detachNewThread {
            var byte: UInt8 = 0
            while read(STDIN_FILENO, &byte, 1) > 0 {}
            _exit(2)
        }
    }

    func run() throws {
        Self.endWithParent()
        Voice.quietOthers(to: folder.appending(path: Self.log))
        if !isDraft { try MachineLock.take() }
        var findings = Findings(id: descriptor.id, name: descriptor.name)
        let studio = try Studio()
        let examiner = Examiner(descriptor, studio: studio, detects: !isDraft) { check in
            findings.checks.append(check)
            let verdict = check.verdict.padding(toLength: 8, withPad: " ", startingAt: 0)
            let what = check.what.padding(toLength: 56, withPad: " ", startingAt: 0)
            let number = check.shown.padding(toLength: 11, withPad: " ", startingAt: 0)
            let place = check.from.map { ", worst in \($0)" } ?? ""
            Voice.say("  \(verdict)\(what)\(number)\(check.limit.text(check.unit))\(place)")
        }
        /// After every kind of work, so that what was found is there if the next one breaks.
        func keep() throws {
            findings.checks.sort { $0.point < $1.point }
            findings.heard = examiner.heard
            try JSON.write(findings, to: folder.appending(path: Self.findings))
        }
        for kind in kinds {
            let began = Date.now
            switch kind {
            case .cost: try examiner.measureCost()
            case .sheet:
                let name = "\(descriptor.name) (\(descriptor.id))"
                try draw(Shot.sheet, as: "sheet", title: name, columns: 4, studio, examiner)
            case .options:
                try draw(
                    Shot.options(of: descriptor), as: "options",
                    title: "\(descriptor.name), one thing changed in each", columns: 5, studio, examiner)
            case .beat: try examiner.watchPassages()
            case .small: try examiner.watchSmallWindow()
            case .palettes: try examiner.watchPalettes()
            case .sliders: try examiner.watchSliders()
            case .between: try examiner.watchBetween()
            case .evening: try examiner.watchEvening()
            case .bands: try examiner.filterBands()
            case .rates: try examiner.changeFrameRate()
            case .silence: try examiner.listenToNothing()
            case .long: try examiner.playForLong()
            case .start: try examiner.comeIn()
            case .entry:
                if takesThumbnail { try takeThumbnail(studio, examiner) }
                try examiner.readEntry()
            }
            findings.seconds[kind.rawValue] = Date.now.timeIntervalSince(began)
            try keep()
        }
        if takesThumbnail, !kinds.contains(.entry) { try takeThumbnail(studio, examiner) }
        if !examiner.flashes.isEmpty {
            let sheet = folder.appending(path: "flashes.jpg")
            try Picture.sheet(
                "\(descriptor.name), the worst second of every passage. Red flashes too often.",
                examiner.flashes.map { ($0.name, Picture.flashes($0.worst)) }, columns: 5
            ).write(to: sheet, quality: 0.9)
            Voice.say("  \(sheet.path)")
        }
        try keep()
    }

    private func takeThumbnail(_ studio: Studio, _ examiner: Examiner) throws {
        try Thumbnail.take(of: descriptor, studio: studio, songs: examiner.song)
        Voice.say("  \(Thumbnail.url(for: descriptor.id).path)")
    }

    private func draw(
        _ shots: [Shot], as name: String, title: String, columns: Int, _ studio: Studio, _ examiner: Examiner
    ) throws {
        let names = shots.map(\.fileName)
        if let twice = names.first(where: { name in names.count { $0 == name } > 1 }) {
            throw Complaint(
                "Two pictures would be called \(name)-\(twice).png. Shot.fileName has to tell them apart.")
        }
        let pictures = try shots.map {
            try $0.take(of: descriptor, studio: studio, songs: examiner.song, after: name == "sheet" ? 10 : 5)
        }
        let files = names.map { folder.appending(path: "\(name)-\($0).png") }
        nonisolated(unsafe) var failed: (any Error)?
        DispatchQueue.concurrentPerform(iterations: pictures.count) { index in
            do { try pictures[index].write(to: files[index]) } catch { failed = error }
        }
        if let failed { throw failed }
        let sheet = folder.appending(path: "\(name).jpg")
        try Picture.sheet(title, zip(shots, pictures).map { ($0.name, $1) }, columns: columns)
            .write(to: sheet, quality: 0.9)
        Voice.say("  \(sheet.path)")
    }
}

/// Whichever process is measuring on this Mac has this, whatever checkout it belongs to. It goes with the
/// process, however that ends.
nonisolated enum MachineLock {
    static let taken = "Another run is measuring on this Mac. This one waits for its turn."

    /// Waits until it is free, and keeps it for good.
    static func take() throws {
        guard flock(try open(), LOCK_EX) == 0 else { throw Complaint("Can't lock \(path).") }
    }

    static func isTaken() -> Bool {
        guard let file = try? open() else { return false }
        defer { close(file) }
        return flock(file, LOCK_EX | LOCK_NB) != 0
    }

    private static func open() throws -> Int32 {
        let file = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Complaint("Can't open \(path).") }
        return file
    }

    /// Asked of the system and not of `TMPDIR`, which a shell can point elsewhere.
    private static let path: String = {
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        confstr(_CS_DARWIN_USER_TEMP_DIR, &folder, folder.count)
        return String(decoding: folder.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            + "synesthia-visualizers.lock"
    }()
}
