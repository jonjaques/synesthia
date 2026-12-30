import AppKit
import SwiftUI

/// One notification of a Player, without what it was playing.
nonisolated struct Arrival: Codable, Sendable, Identifiable {
    var id = UUID()
    var player: String
    var notification: String
    /// In seconds since 1970, to a hundredth of a millisecond or so.
    var at = Date.now.timeIntervalSince1970
    var state: String
    /// The names of all it carried.
    var keys: [String]
    /// The numbers under those that sound like a length or a place, as they came.
    var numbers: [String: Double]
    /// Whether it was about another Track than the one before.
    var isNewTrack = false
    /// Seconds since the last one of this Player.
    var sinceLast: Double?
    /// Where the Player was when this came. That is what it answered when it was asked right away,
    /// less the time until then if it was playing. Only where Apple Events are allowed already.
    var position: Double?
    /// Milliseconds until there was an answer.
    var asking: Double?
    /// Seconds between what happened and this.
    var late: Double?

    var length: Double? { numbers.first { ["Total Time", "Duration"].contains($0.key) }?.value }
    var place: Double? { numbers.first { $0.key.hasSuffix("Position") }?.value }

    /// Made on whichever thread the notification came, so that what it says about the song
    /// goes no further than here.
    init(_ info: [AnyHashable: Any], name: String, player: Player) {
        self.player = player.name
        notification = name
        state = info["Player State"] as? String ?? "?"
        keys = info.keys.compactMap { $0 as? String }.sorted()
        numbers = [:]
        for (key, value) in info {
            guard let key = key as? String, let number = value as? NSNumber,
                ["Time", "Duration", "Position"].contains(where: key.hasSuffix)
            else { continue }
            numbers[key] = number.doubleValue
        }
    }

    /// A number that is another one for another Track, and another one the next time the app runs.
    static func track(in info: [AnyHashable: Any]) -> Int? {
        ["Track ID", "PersistentID", "Name"].lazy.compactMap { info[$0] }.first.map { "\($0)".hashValue }
    }

    /// How late it came, by where the Player was then and at the notification before. A Track starts
    /// at 0, one that goes on does so where it paused, and one that pauses does so as long after the
    /// last notification as it has moved on since.
    func late(after last: Arrival?) -> Double? {
        guard let position else { return nil }
        let late: Double
        switch (last?.state, state) {
        case (_, "Playing") where isNewTrack: late = position
        case ("Paused", "Playing"):
            guard let before = last?.position else { return nil }
            late = position - before
        case ("Playing", "Paused") where !isNewTrack:
            guard let last, let before = last.position else { return nil }
            late = before + at - last.at - position
        default: return nil
        }
        // Beyond that somebody has moved the position, or an episode went on where it was left.
        return abs(late) < 10 ? late : nil
    }
}

/// Whether a Player says something after its position was moved.
nonisolated struct Jump: Codable, Sendable, Identifiable {
    var id = UUID()
    var player: String
    /// Somebody dragged it, because the app wasn't allowed to. Then nobody knows when.
    var byHand: Bool
    /// Seconds that the app waited.
    var waited: Double
    var came: Bool
    /// Seconds from the app's jump to the notification.
    var after: Double?

    var summary: String {
        "\(player), \(byHand ? "moved by hand" : "jumped by the app"): "
            + (came ? "a notification" : "no notification in \(Int(waited)) s")
            + (after.map { ", \($0.inMilliseconds) later" } ?? "")
    }
}

@Observable
final class NotificationsProbe {
    private var relays: [Relay] = []
    /// By Player: the last one, the last one whose position is known, which Track it was about, and
    /// when they came since the last jump.
    private var last: [String: Arrival] = [:]
    private var lastAnswered: [String: Arrival] = [:]
    private var tracks: [String: Int] = [:]
    private var times: [String: [ContinuousClock.Instant]] = [:]
    /// They are looked into one after another, because each is compared with the one before.
    private var line: Task<Void, Never>?
    private(set) var isWaitingForJump = false
    private(set) var instruction: String?
    private let queue = DispatchQueue(label: "probes.notifications")
    var onArrival: ((Arrival) -> Void)?

    func start(_ players: [Player] = Player.both) {
        guard relays.isEmpty else { return }
        for player in players {
            for name in player.notifications {
                let relay = Relay { [weak self] info in
                    let arrival = Arrival(info ?? [:], name: name, player: player)
                    let track = Arrival.track(in: info ?? [:])
                    let now = ContinuousClock.now
                    Task { @MainActor in self?.take(arrival, about: track, from: player, at: now) }
                }
                // Without `deliverImmediately` they wait until this app is in front.
                DistributedNotificationCenter.default().addObserver(
                    relay, selector: #selector(Relay.receive(_:)), name: Notification.Name(name),
                    object: nil, suspensionBehavior: .deliverImmediately)
                relays.append(relay)
            }
        }
    }

    func stop() {
        for relay in relays { DistributedNotificationCenter.default().removeObserver(relay) }
        relays = []
        (last, lastAnswered, tracks, times) = ([:], [:], [:], [:])
    }

    private func take(
        _ arrival: Arrival, about track: Int?, from player: Player, at time: ContinuousClock.Instant
    ) {
        let name = player.name
        // Music says everything twice, once under the name of iTunes.
        if let last = last[name], last.notification != arrival.notification, last.state == arrival.state,
            arrival.at - last.at < 0.5
        {
            return
        }
        var arrival = arrival
        arrival.sinceLast = last[name].map { (arrival.at - $0.at).tidy }
        if let track {
            arrival.isNewTrack = tracks[name].map { $0 != track } ?? false
            tracks[name] = track
        }
        times[name, default: []].append(time)
        last[name] = arrival
        line = Task { [line, arrival] in
            await line?.value
            await ask(player, about: arrival, from: time)
        }
    }

    private func ask(_ player: Player, about arrival: Arrival, from time: ContinuousClock.Instant) async {
        let answer = await queue.run { () -> (position: Double, since: Duration, asking: Duration)? in
            let events = PlayerEvents(player: player)
            guard events.permission() == 0 else { return nil }
            let asked = ContinuousClock.now
            let position = events.get(PlayerEvents.property("pPos")).value?.doubleValue
            let answered = ContinuousClock.now
            // The Player looked somewhere between question and answer.
            return position.map { ($0, time.duration(to: asked + (answered - asked) / 2), answered - time) }
        }
        var arrival = arrival
        if let answer {
            let since = arrival.state == "Playing" ? answer.since / .seconds(1) : 0
            arrival.position = (answer.position - since).tidy
            arrival.asking = (answer.asking / .milliseconds(1)).rounded()
            arrival.late = arrival.late(after: lastAnswered[player.name])?.tidy
            lastAnswered[player.name] = arrival
        }
        onArrival?(arrival)
    }

    /// Jumps by itself where Apple Events are allowed, and otherwise waits for somebody to do it.
    /// Nothing comes back if nobody was listening until the end.
    func watchJump(of player: Player) async -> Jump? {
        guard !isWaitingForJump else { return nil }
        isWaitingForJump = true
        defer { (isWaitingForJump, instruction) = (false, nil) }
        // What comes next can't be compared with what came before.
        (last[player.name], lastAnswered[player.name], times[player.name]) = (nil, nil, [])
        let sent = await queue.run { () -> ContinuousClock.Instant? in
            let events = PlayerEvents(player: player)
            guard events.permission() == 0,
                let position = events.get(PlayerEvents.property("pPos")).value?.doubleValue
            else { return nil }
            // Before it is sent, because the notification can be faster than the answer.
            let now = ContinuousClock.now
            let there = NSAppleEventDescriptor(double: position + 20)
            return events.set(PlayerEvents.property("pPos"), to: there).code == 0 ? now : nil
        }
        let start = sent ?? .now
        let waited = sent == nil ? 10.0 : 5.0
        instruction =
            sent == nil
            ? "Now drag the position in \(player.name), and touch nothing else for ten seconds."
            : "Jumped 20 s on. Waiting for a notification."
        try? await Task.sleep(for: .seconds(waited))
        guard !relays.isEmpty else { return nil }
        let first = times[player.name]?.first { $0 >= start }
        return Jump(
            player: player.name, byHand: sent == nil, waited: waited, came: first != nil,
            after: sent.flatMap { sent in first.map { (sent.duration(to: $0) / .seconds(1)).tidy } })
    }
}

/// `nonisolated`, because these arrive from outside the main actor.
private final class Relay: NSObject {
    private let handler: @Sendable ([AnyHashable: Any]?) -> Void

    init(handler: @escaping @Sendable ([AnyHashable: Any]?) -> Void) {
        self.handler = handler
    }

    @objc nonisolated func receive(_ notification: Notification) { handler(notification.userInfo) }
}

struct NotificationsPage: View {
    @Environment(Notebook.self) private var notebook
    let probe: NotificationsProbe

    var body: some View {
        Page(
            title: "Notifications",
            question: "Do the Players say how long a Track is and where in it they are, and how late?",
            steps: [
                "Best after Apple Events, because then the Player can be asked for its real position each time. The app only listens while this page is open.",
                "Play, pause and go on in Music, three times each. Go to the next Track, and let one run into the next by itself.",
                "Press \"Watch a Jump\" while it plays, at least a minute from its end.",
                "Do the same with Spotify.",
            ]
        ) {
            ForEach(Player.both) { player in
                LabeledContent(player.status) {
                    Button("Watch a Jump") {
                        Task {
                            guard let jump = await probe.watchJump(of: player) else { return }
                            notebook.findings.jumps.append(jump)
                        }
                    }
                    .disabled(!player.isRunning || probe.isWaitingForJump)
                }
            }
            if let instruction = probe.instruction { Text(instruction) }
        } found: {
            let all = notebook.findings.notifications
            if all.isEmpty {
                Text(
                    "Nothing has arrived. A Player only says something when it starts, pauses or goes to another Track."
                )
            } else {
                ForEach(Player.both.map(\.name), id: \.self) { name in
                    let its = all.filter { $0.player == name }
                    if !its.isEmpty { Text(Self.summary(of: its, from: name)) }
                }
            }
            ForEach(notebook.findings.jumps) { jump in
                LabeledContent(jump.summary) {
                    Button("Remove", systemImage: "trash") {
                        notebook.findings.jumps.removeAll { $0.id == jump.id }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            if !all.isEmpty {
                Button("Forget the Notifications") { notebook.findings.notifications = [] }
            }
            ForEach(all.reversed()) { arrival in
                LabeledContent {
                    VStack(alignment: .trailing) {
                        Text(
                            arrival.numbers.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
                                .joined(separator: ", "))
                        if let position = arrival.position {
                            Text(
                                "the Player was at \(position, specifier: "%.2f") s, by an answer after \(arrival.asking ?? 0, specifier: "%.0f") ms"
                            )
                        }
                        if let late = arrival.late { Text("\(late.inMilliseconds) late") }
                    }
                } label: {
                    Text("\(arrival.player), \(arrival.state)\(arrival.isNewTrack ? ", another Track" : "")")
                    if let since = arrival.sinceLast { Text("\(since, specifier: "%.2f") s after the last") }
                }
            }
        }
        .onAppear {
            probe.onArrival = { notebook.findings.keep($0) }
            probe.start()
        }
        .onDisappear { probe.stop() }
    }

    static func summary(of arrivals: [Arrival], from player: String) -> String {
        let playing = arrivals.filter { $0.state == "Playing" }
        let lengths = playing.filter { $0.length != nil }.count
        let places = playing.filter { $0.place != nil }.count
        var text =
            "\(player): \(arrivals.count) in all, \(playing.count) of them while playing. "
            + "\(lengths) of those had a length and \(places) a place."
        // How far the place is from where the Player was.
        let off = playing.compactMap { arrival in
            arrival.place.flatMap { place in arrival.position.map { abs($0 - place) } }
        }
        if let median = off.median {
            text += String(format: " The place was %.2f s off in the median.", median)
        }
        guard arrivals.contains(where: { $0.position != nil }) else {
            return text + " How late they came is unknown, because this copy may not ask \(player)."
        }
        let kinds: [(name: String, late: [Double])] = [
            ("another Track", arrivals.filter(\.isNewTrack).compactMap(\.late)),
            ("a pause", arrivals.filter { $0.state == "Paused" }.compactMap(\.late)),
            ("going on", playing.filter { !$0.isNewTrack }.compactMap(\.late)),
        ]
        let late = kinds.compactMap { kind in
            kind.late.median.map { "\(kind.name) \($0.inMilliseconds) (of \(kind.late.count))" }
        }
        if !late.isEmpty { text += " How late it said so, in the median: \(late.joined(separator: ", "))." }
        return text
    }
}
