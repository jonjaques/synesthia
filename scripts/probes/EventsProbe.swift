import SwiftUI

/// What one Player answered one of the two copies of this app.
nonisolated struct EventsFound: Codable, Sendable, Identifiable {
    var id: String { "\(player), \(variant)" }
    var player: String
    var variant: String
    /// What macOS says it allows, before the first event and after.
    var before: Int
    var after: Int
    var steps: [Step] = []

    struct Step: Codable, Sendable, Identifiable {
        var id: String { name }
        var name: String
        var code: Int
        var milliseconds: Double
        var found: String
    }

    /// Where covers come from, such as "https://i.scdn.co", or what there was instead of an
    /// address. Of all Tracks that were tried, because an episode or a local file can differ.
    var covers: Set<String> = []
}

extension Player {
    /// State, position, a jump and the cover. The first event brings up macOS's question if
    /// nobody has answered it yet.
    nonisolated func tryEvents() -> EventsFound {
        let events = PlayerEvents(player: self)
        var found = EventsFound(player: name, variant: Variant.name, before: events.permission(), after: 0)
        func note(
            _ name: String, _ answer: PlayerEvents.Answer, _ read: (NSAppleEventDescriptor?) -> String
        ) {
            found.steps.append(
                .init(
                    name: name, code: answer.code, milliseconds: answer.milliseconds.rounded(),
                    found: answer.code == 0 ? read(answer.value) : ""))
        }

        note("state", events.get(PlayerEvents.property("pPlS"))) {
            switch fourCharacters($0?.enumCodeValue ?? 0) {
            case "kPSP": "playing"
            case "kPSp": "paused"
            case "kPSS": "stopped"
            case let other: other
            }
        }
        found.after = events.permission()
        guard found.steps[0].code == 0 else { return found }

        func position() -> PlayerEvents.Answer { events.get(PlayerEvents.property("pPos")) }
        let began = position()
        let start = began.value?.doubleValue ?? 0
        note("position", began) { _ in String(format: "%.3f s", start) }

        let jump = events.set(PlayerEvents.property("pPos"), to: NSAppleEventDescriptor(double: start + 20))
        note("jump 20 s on", jump) { _ in "done" }
        // An answer right after a command can still be the old one.
        for wait in [0.0, 0.5] {
            Thread.sleep(forTimeInterval: wait)
            note("position \(wait == 0 ? "right after" : "half a second later")", position()) {
                String(format: "%+.3f s", ($0?.doubleValue ?? 0) - start)
            }
        }
        note(
            "jump back", events.set(PlayerEvents.property("pPos"), to: NSAppleEventDescriptor(double: start))
        ) {
            _ in "done"
        }

        let track = PlayerEvents.property("pTrk")
        note("length", events.get(PlayerEvents.property("pDur", of: track))) {
            let length = $0?.doubleValue ?? 0
            return String(format: "%.0f, so in %@", length, length > 5000 ? "milliseconds" : "seconds")
        }
        if self != .spotify {
            let cover = PlayerEvents.property("pRaw", of: PlayerEvents.first("cArt", of: track))
            note("cover", events.get(cover)) {
                let data = $0?.data ?? Data()
                let kind =
                    data.starts(with: [0xFF, 0xD8]) ? "JPEG" : data.starts(with: [0x89, 0x50]) ? "PNG" : "?"
                return "\(data.count) bytes, \(kind)"
            }
        }
        if self != .music {
            let answer = events.get(PlayerEvents.property("aUrl", of: track))
            let url = URL(string: answer.value?.stringValue ?? "")
            let host =
                url.flatMap { url in url.host().map { "\(url.scheme ?? "?")://\($0)" } } ?? "no address"
            note("cover's address", answer) { _ in host }
            found.covers = [answer.code == 0 ? host : "error \(answer.code)"]
        }
        return found
    }
}

@Observable
final class EventsProbe {
    private(set) var busy: Set<Player> = []
    /// What macOS allows right now, by Player.
    private(set) var permissions: [Player: Int] = [:]
    private var queues: [Player: DispatchQueue] = [:]

    private func queue(for player: Player) -> DispatchQueue {
        if let queue = queues[player] { return queue }
        let queue = DispatchQueue(label: "probes.events.\(player.id)")
        queues[player] = queue
        return queue
    }

    func look() async {
        for player in Player.both where !busy.contains(player) {
            permissions[player] = await queue(for: player).run { PlayerEvents(player: player).permission() }
        }
    }

    func run(_ player: Player, in notebook: Notebook) async {
        guard busy.insert(player).inserted else { return }
        let found = await queue(for: player).run { player.tryEvents() }
        notebook.findings.keep(found)
        busy.remove(player)
        await look()
    }

    static func meaning(_ code: Int) -> String {
        switch code {
        case 0: "0, allowed"
        // The sandbox says the same about an app that this one isn't signed for.
        case -600: "-600, not running"
        case -1743: "-1743, refused"
        case -1744: "-1744, nobody has been asked yet"
        case -1712: "-1712, no answer in time"
        case -1728: "-1728, no such thing"
        default: String(code)
        }
    }
}

struct EventsPage: View {
    @Environment(Notebook.self) private var notebook
    let probe: EventsProbe

    var body: some View {
        Page(
            title: "Apple Events",
            question: "Can a sandboxed app read and move the Players with access groups alone?",
            steps: [
                "Start with the copy signed with scripting-targets alone. This one has \(Variant.name).",
                "Play a song in the Player, at least a minute from its end.",
                "Press its button. If macOS asks, allow it. The song then jumps 20 seconds on and back. If macOS refuses without asking, that is the result for this copy.",
                "Quit this copy, open the other one with: make probes ARGS=events, and do the same.",
                "Once Spotify answers, try it on a podcast episode and on a file of your own too, because their covers may come from somewhere else.",
            ]
        ) {
            ForEach(Player.both) { player in
                LabeledContent {
                    if probe.busy.contains(player) { ProgressView().controlSize(.small) }
                    Button("Try \(player.name)") { Task { await probe.run(player, in: notebook) } }
                        .disabled(!player.isRunning || probe.busy.contains(player))
                } label: {
                    Text(player.status)
                    if let code = probe.permissions[player] {
                        Text("macOS says \(EventsProbe.meaning(code)).")
                    }
                }
            }
            LabeledContent("Try the code on this app itself, which asks nobody.") {
                Button("Try It") { Task { await probe.run(.madeUp, in: notebook) } }
            }
        } found: {
            if notebook.findings.events.isEmpty { Text("Nothing yet.") }
            ForEach(notebook.findings.events) { found in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(found.player), \(found.variant)").bold()
                    Text(
                        "Before the first event macOS said \(EventsProbe.meaning(found.before)). After it, \(EventsProbe.meaning(found.after))."
                    )
                    if !found.covers.isEmpty {
                        Text("Covers so far: \(found.covers.sorted().joined(separator: ", "))")
                    }
                    ForEach(found.steps) { step in
                        LabeledContent(step.name) {
                            Text(
                                "\(step.code == 0 ? step.found : EventsProbe.meaning(step.code)) in \(step.milliseconds, specifier: "%.0f") ms"
                            )
                            .foregroundStyle(step.code == 0 ? Color.secondary : .red)
                        }
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await probe.look()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
