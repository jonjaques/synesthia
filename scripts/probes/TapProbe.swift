import SwiftUI

/// Whether taps that name the Players by their bundle IDs hear one of them.
nonisolated struct HeardByName: Codable, Sendable, Identifiable {
    var id: String { player }
    var player: String
    /// Seconds in which the tap for everything had sound while this Player had the speakers and
    /// the other one was quiet.
    var playing = 0.0
    /// Seconds in which it had the speakers, and the tap for everything had never heard anything.
    /// So macOS doesn't allow it, or did so only after the tap was made.
    var unheard = 0.0
    /// The tap that names only this Player, and the one that names both.
    var alone = Hearing()
    var together = Hearing()
    /// Whether it quit and started again while the taps were open.
    var hasQuit = false
    var hasRestarted = false
    /// Which of Apple's or Spotify's processes had the speakers meanwhile. If the Player's
    /// own ID isn't among them, its sound comes from a helper.
    var processes: Set<String> = []

    struct Hearing: Codable, Sendable {
        /// Seconds out of `playing`, and how many of them came after the Player's restart.
        var heard = 0.0
        var heardAfterRestart = 0.0
        /// Why there was no such tap.
        var refusal: String?
    }

    /// What the taps heard in the last moment, and who had the speakers.
    struct Moment {
        var seconds: Double
        /// The names of the taps with sound.
        var sounding: Set<String>
        /// Whether the tap for everything has heard anything since it is open.
        var isAllowed: Bool
        /// By bundle ID.
        var speakers: [String]
    }

    mutating func listen(to moment: Moment, of player: Player, isRunning: Bool) {
        if isRunning {
            if hasQuit { hasRestarted = true }
        } else if playing > 0 {
            hasQuit = true
        }
        // Only what belongs to a Player goes into the file, not what else runs on this Mac.
        let family = player == .spotify ? "com.spotify." : "com.apple."
        // Siri's speech service has them all day on some Macs and says nothing.
        let ours = moment.speakers.filter { $0.hasPrefix(family) && $0 != "com.apple.CoreSpeech" }
        guard isRunning, !ours.isEmpty else { return }
        if !moment.isAllowed, ours.contains(where: { $0.hasPrefix(player.bundleID) }) {
            unheard += moment.seconds
        }
        // With both at once, nobody could say whom the other two taps hear.
        let others = Player.both.map(\.name).filter { $0 != player.name }
        guard moment.sounding.contains(Tap.everything), moment.sounding.isDisjoint(with: others) else {
            return
        }
        // Apple's own processes also play what isn't Music. That is for somebody to judge, by
        // the list on the screen.
        processes.formUnion(ours)
        playing += moment.seconds
        for (tap, hearing) in [(player.name, \Self.alone), (Tap.both, \.together)]
        where moment.sounding.contains(tap) {
            self[keyPath: hearing].heard += moment.seconds
            if hasRestarted { self[keyPath: hearing].heardAfterRestart += moment.seconds }
        }
    }

    var verdict: String {
        guard playing >= 2 else {
            return unheard < 4
                ? "Hasn't played by itself yet."
                : """
                It has the speakers, but even the tap for everything hears nothing. Either macOS doesn't allow \
                it: \(Tap.permission). Or it has only just been allowed. Then press Stop and Start.
                """
        }
        var text = [("The tap with its name", alone), ("The tap that names both", together)].map {
            tap, hearing in
            if let refusal = hearing.refusal { return "\(tap) couldn't be made. \(refusal)" }
            guard hearing.heard >= 1 else { return "\(tap) hears nothing of it." }
            let share = Int(100 * hearing.heard / playing)
            let after =
                !hasRestarted
                ? ""
                : hearing.heardAfterRestart >= 1
                    ? ", also after it started again" : ", but not since it started again"
            return "\(tap) heard it for \(share)% of the time that it played\(after)."
        }
        if alone.heard < 1, alone.refusal == nil { text.append("Its sound may come from a helper.") }
        if !hasRestarted {
            text.append(
                hasQuit ? "It has quit. Start it again and play." : "Now quit it, start it again and play.")
        }
        return text.joined(separator: " ")
    }
}

extension Tap {
    /// What the Tap probe calls the two that don't go by the name of a Player.
    nonisolated static let everything = "everything"
    nonisolated static let both = "both"
}

@Observable
final class TapProbe {
    private(set) var isOpening = false
    private(set) var failure: String?
    /// By the names of the taps, which are those of the Players, "both" and "everything".
    private(set) var levels: [String: Float] = [:]
    private(set) var processes: [AudioProcess] = []
    private(set) var found: [HeardByName] = []
    private var taps: [String: Tap] = [:]
    private var watch: Task<Void, Never>?
    private let queue = DispatchQueue(label: "probes.tap")

    /// The one that names both is what "Only Music and Spotify" is to use. The other two say which
    /// of them it hears.
    nonisolated static let targets: [(name: String, target: Tap.Target)] =
        [(Tap.everything, .everything), (Tap.both, .apps(Player.both.map(\.bundleID)))]
        + Player.both.map { ($0.name, .apps([$0.bundleID])) }

    var isRunning: Bool { watch != nil }

    func look() { processes = AudioProcess.all().filter(\.isPlaying) }

    func start() {
        guard watch == nil else { return }
        failure = nil
        isOpening = true
        found = Player.both.map { HeardByName(player: $0.name) }
        watch = Task {
            let (opened, refused) = await queue.run {
                var opened: [String: Tap] = [:]
                var refused: [String: String] = [:]
                for (name, target) in Self.targets {
                    do throws(Tap.Failure) { opened[name] = try Tap(target) } catch {
                        refused[name] = error.reason
                    }
                }
                return (opened, refused)
            }
            isOpening = false
            // Without the first there is nothing to hold the others against.
            guard !Task.isCancelled, let everything = opened[Tap.everything] else {
                queue.async { for tap in opened.values { tap.close() } }
                if !Task.isCancelled { (failure, watch) = (refused[Tap.everything], nil) }
                return
            }
            taps = opened
            for index in found.indices {
                found[index].alone.refusal = refused[found[index].player]
                found[index].together.refusal = refused[Tap.both]
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                look()
                for (name, tap) in taps { levels[name] = tap.recorder.takePeak() }
                let moment = HeardByName.Moment(
                    seconds: 0.25, sounding: Set(levels.filter { $0.value > 0 }.keys),
                    isAllowed: everything.recorder.silence != nil, speakers: processes.map(\.bundleID))
                for (index, player) in Player.both.enumerated() {
                    found[index].listen(to: moment, of: player, isRunning: player.isRunning)
                }
            }
        }
    }

    /// Takes the taps down. One left behind has been reported to upset the sound of the Mac.
    func stop(in notebook: Notebook) {
        watch?.cancel()
        watch = nil
        levels = [:]
        for (_, tap) in taps { queue.async { tap.close() } }
        taps = [:]
        // For when the app quits right after. Not while macOS is still asking, because the queue
        // waits for the answer.
        if !isOpening { queue.sync {} }
        for heard in found { notebook.findings.keep(heard) }
    }
}

struct TapPage: View {
    @Environment(Notebook.self) private var notebook
    let probe: TapProbe

    var body: some View {
        Page(
            title: "Tap",
            question: "Does a tap that names Music and Spotify by bundle ID hear them, also after they quit?",
            steps: [
                "Press Start. macOS asks once whether the app may hear the Mac's sound. If it asked here for the first time, press Stop and Start again.",
                "Play a song in Music until its line below says so. Quit Music, start it again and play once more.",
                "Pause Music and do the same with Spotify.",
                "Press Stop.",
            ]
        ) {
            HStack {
                Button(probe.isRunning ? "Stop" : "Start") {
                    if probe.isRunning { probe.stop(in: notebook) } else { probe.start() }
                }
                .buttonStyle(.borderedProminent).disabled(probe.isOpening)
                if probe.isOpening { Text("macOS may be asking whether it is allowed.") }
                if let failure = probe.failure { Text(failure).foregroundStyle(.red) }
            }
            if probe.isRunning {
                ForEach(TapProbe.targets, id: \.name) { name, _ in
                    LabeledContent(
                        name == Tap.everything
                            ? "A tap for everything"
                            : name == Tap.both ? "A tap that names both" : "A tap that names \(name)"
                    ) {
                        Meter(level: probe.levels[name] ?? 0)
                    }
                }
            }
            LabeledContent("Has the speakers right now") {
                Text(
                    probe.processes.isEmpty
                        ? "nobody"
                        : probe.processes.map { $0.bundleID.isEmpty ? "pid \($0.pid)" : $0.bundleID }
                            .joined(separator: "\n"))
            }
        } found: {
            let found = probe.isRunning ? probe.found : notebook.findings.tap
            if found.isEmpty {
                Text("Nothing yet. \(Player.both.map(\.status).joined(separator: " "))")
            }
            ForEach(found) { found in
                VStack(alignment: .leading, spacing: 4) {
                    Text(found.player).bold()
                    Text(found.verdict)
                    if !found.processes.isEmpty {
                        Text("Had the speakers: \(found.processes.sorted().joined(separator: ", "))")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                probe.look()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
