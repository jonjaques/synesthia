import AppKit
import Observation
import Security

/// What the probes found, as numbers, codes and names of keys. Never sound, and
/// never what was playing.
nonisolated struct Findings: Codable, Sendable {
    var mac = Mac()
    var clock: [SongFound] = []
    var events: [EventsFound] = []
    var tap: [HeardByName] = []
    var notifications: [Arrival] = []
    var jumps: [Jump] = []
    var ear: [EarFound] = []
    var outputs: [OutputDevice] = OutputDevice.all()

    struct Mac: Codable, Sendable {
        var model = sysctl("hw.model")
        var chip = sysctl("machdep.cpu.brand_string")
        var macOS = ProcessInfo.processInfo.operatingSystemVersionString

        private static func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var value = [UInt8](repeating: 0, count: size)
            sysctlbyname(name, &value, &size, nil, 0)
            return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    // Each Player keeps its own, because the two are tried one after the other.

    /// The last 40 of each, so that the one can't push out the other.
    mutating func keep(_ arrival: Arrival) {
        notifications.append(arrival)
        let its = notifications.filter { $0.player == arrival.player }
        if its.count > 40 { notifications.removeAll { $0.id == its[0].id } }
    }

    /// Not of a Player that didn't play this time.
    mutating func keep(_ heard: HeardByName) {
        let hasPlayed = tap.contains { $0.player == heard.player && $0.playing > 0 }
        guard heard.playing > 0 || (heard.unheard > 0 && !hasPlayed) else { return }
        tap.removeAll { $0.player == heard.player }
        tap.append(heard)
    }

    /// The covers of all Tracks that were tried, and the rest only of the last.
    mutating func keep(_ found: EventsFound) {
        var found = found
        for old in events where old.id == found.id { found.covers.formUnion(old.covers) }
        events.removeAll { $0.id == found.id }
        events.append(found)
    }

    func json() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return (try? encoder.encode(self)) ?? Data()
    }
}

/// Keeps the findings in the app's container. Both copies of the app have the same
/// one, so what the first found is still there in the second.
@Observable
final class Notebook {
    static let file = URL.documentsDirectory.appending(path: "probes.json")

    var findings: Findings {
        didSet { try? findings.json().write(to: Self.file, options: .atomic) }
    }

    init() {
        let saved = try? JSONDecoder().decode(Findings.self, from: Data(contentsOf: Self.file))
        findings = saved ?? Findings()
        findings.mac = Findings.Mac()
        findings.outputs = OutputDevice.all()
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(
            String(decoding: findings.json(), as: UTF8.self), forType: .string)
    }

    func showFile() {
        NSWorkspace.shared.activateFileViewerSelecting([Self.file])
    }
}

/// Which of its two entitlements for Apple Events this copy was signed with.
nonisolated enum Variant {
    static let hasAutomation = entitlement("com.apple.security.automation.apple-events") as? Bool == true
    static let isSandboxed = entitlement("com.apple.security.app-sandbox") as? Bool == true
    static var name: String {
        guard isSandboxed else { return "no sandbox, so nothing it finds counts" }
        return hasAutomation ? "scripting-targets and apple-events" : "scripting-targets alone"
    }

    private static func entitlement(_ key: String) -> Any? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
    }
}

/// The two Players, and one that the app makes up to try itself out.
nonisolated struct Player: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let bundleID: String
    var notifications: [String]

    static let music = Player(
        id: "music", name: "Music", bundleID: "com.apple.Music",
        notifications: ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"])
    static let spotify = Player(
        id: "spotify", name: "Spotify", bundleID: "com.spotify.client",
        notifications: ["com.spotify.client.PlaybackStateChanged"])
    /// This app itself, which answers Apple Events as a Player would. `probes.sh
    /// check` posts its notification.
    static let madeUp = Player(
        id: "made-up", name: "Made-up Player", bundleID: "com.jonjaques.Synesthia.probes",
        notifications: ["com.jonjaques.Synesthia.probes.playerInfo"])
    static let both = [music, spotify]

    var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
    var status: String {
        isRunning
            ? "\(name) is running." : isInstalled ? "\(name) isn't running." : "\(name) isn't installed."
    }
}

extension DispatchQueue {
    /// Runs `body` on the queue and waits for it without holding up the caller's
    /// thread.
    nonisolated func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            async { continuation.resume(returning: body()) }
        }
    }
}

extension Double {
    /// To a tenth of a millisecond, for times in seconds that go into the file.
    nonisolated var tidy: Double { (self * 10_000).rounded() / 10_000 }
    nonisolated var inMilliseconds: String { String(format: "%.1f ms", self * 1000) }
}

extension [Double] {
    nonisolated var median: Double? {
        isEmpty ? nil : sorted()[count / 2]
    }
}
