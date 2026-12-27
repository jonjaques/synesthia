import AppKit

/// Everything that can be tried without a person, a Player or a permission, without a sound
/// and without anything to see. `probes.sh check` starts the app this way and reads the
/// JSON that it prints.
///
/// It stays away from the tap, from Apple Events to other apps and from everything else
/// that macOS would ask about.
enum Check {
    private struct Report: Encodable {
        var variant = Variant.name
        var isSandboxed = Variant.isSandboxed
        /// What macOS says about each Player, by its code.
        var permissions: [String: Int] = [:]
        /// How many processes Core Audio lists, and the bundle IDs of Players among them.
        var audioProcesses = 0
        var playersInCoreAudio: [String] = []
        /// From drawing a frame until it is on the screen, in milliseconds. Nothing while the
        /// display is off, because then no frame gets there.
        var glass: Double?
        /// How late the made-up notifications came, in milliseconds.
        var late: [Double] = []
        /// Of a Player that says something after a jump, and of one that doesn't.
        var noticedJump = false
        var noticedSilence = false
        var findings = Findings()
    }

    /// The songs that songs.py writes, and their tempos.
    private static let songs = ["house": 128.0, "drum-and-bass": 178, "waltz": 140]

    static func start() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task {
            var report = Report()
            await run(&report)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            FileHandle.standardOutput.write((try? encoder.encode(report)) ?? Data())
            exit(0)
        }
        NSApplication.shared.run()
    }

    private static func run(_ report: inout Report) async {
        let notifications = NotificationsProbe()
        var arrivals: [Arrival] = []
        notifications.onArrival = { arrivals.append($0) }
        notifications.start(Player.both + [.madeUp])

        for player in Player.both {
            report.permissions[player.name] = await DispatchQueue.global().run {
                PlayerEvents(player: player).permission()
            }
        }
        report.findings.events = [await DispatchQueue.global().run { Player.madeUp.tryEvents() }]

        let processes = AudioProcess.all()
        report.audioProcesses = processes.count
        report.playersInCoreAudio = processes.map(\.bundleID).filter { id in
            Player.both.contains { id.hasPrefix($0.bundleID) }
        }

        // A picture only gets a time when it is in a window. This one is a dot behind all others
        // that nobody can see.
        let ear = EarProbe()
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 4, height: 4), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.contentView?.layer = ear.layer
        window.contentView?.wantsLayer = true
        window.orderBack(nil)
        ear.start(isSilent: true)
        // Takes five seconds, and the picture needs one.
        async let talkative = jump(of: [MadeUpPlayer.saysAfterJump])
        async let silent = jump(of: [])
        let jumps = await (talkative, silent)
        report.noticedJump = jumps.0.map { $0.came && !$0.byHand } ?? false
        report.noticedSilence = jumps.1.map { !$0.came && !$0.byHand } ?? false
        report.glass = ear.glass.map { $0 * 1000 }
        ear.stop()
        window.close()

        for (name, tempo) in songs.sorted(by: { $0.key < $1.key }) {
            guard let sound = Sound(testSong: name) else { continue }
            let found = await ClockProbe.study(sound, source: name, tempo: tempo, missing: 0) { _ in }
            if let found { report.findings.clock.append(found) }
        }
        report.findings.notifications = Array(arrivals.suffix(3))
        report.late = arrivals.filter { $0.player == Player.madeUp.name }.compactMap { arrival in
            arrival.place.map { ((arrival.at - $0) * 1000).tidy }
        }
    }

    /// The made-up Player with other notifications, because those of `probes.sh` come all the time.
    private static func jump(of notifications: [String]) async -> Jump? {
        var player = Player.madeUp
        player.notifications = notifications
        let probe = NotificationsProbe()
        // One that nobody posts, so that it has something to listen to.
        player.notifications.append("com.jonjaques.Synesthia.probes.nothing")
        probe.start([player])
        defer { probe.stop() }
        return await probe.watchJump(of: player)
    }
}
