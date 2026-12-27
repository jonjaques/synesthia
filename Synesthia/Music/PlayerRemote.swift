// Apple Events are compiled out of the Mac App Store configuration entirely. Only
// builds that define MUSIC_APP_SOURCE (Debug and Direct) contain the code that sends
// them, and only those are signed with an entitlement for it. `scripts/check-build.sh`
// looks into the built app for both.
//
// Nothing else in the app depends on this file existing: `NowPlayingObserver`
// already knows the title, artist and album of whatever is playing without sending a
// single event. What this adds is what a broadcast cannot carry, which is the buttons,
// the position and the cover. See docs/macos-integration.md for the three layers.
#if MUSIC_APP_SOURCE

import AppKit
import Observation
import os

/// How things stand between Synesthia and one Player.
enum PlayerConnection {
    /// Nobody has said yes or no. The badge offers to connect it.
    case open
    /// macOS is asking, or the Player hasn't answered the first question yet.
    case asking
    case connected
    /// The user said no to macOS or turned the Player off in Settings. The badge
    /// doesn't bring it up again. The menus and Settings still have it.
    case declined
}

/// Where the covers of a Player come from that hands out a link instead of a picture.
nonisolated struct LinkedCovers: Sendable {
    /// For the button that allows it, so that nobody finds out later.
    let note: LocalizedStringResource
    /// For somebody who is connected and never clicked a button that said so.
    let howToAllow: LocalizedStringResource
    let fetch: @Sendable (String) async -> Data?

    /// Spotify's. `isOn` is `PlayerIntegration.isOn`, and without it they stay where they
    /// are. In a build that ships there is nothing that could load them either.
    static func spotify(isOn: Bool) -> LinkedCovers? {
        #if PLAYER_INTEGRATION
        isOn ? SpotifyCovers().covers : nil
        #else
        nil
        #endif
    }
}

/// Controls Music and Spotify over Apple Events, once the user has connected them.
///
/// **Only `connect(_:)` can bring up macOS's question**, and only a click calls it.
/// Everything else is sent in a way that fails instead of asking.
///
/// **Nothing here waits for a Player on the main thread.** Each has a `PlayerChannel`,
/// and what comes back is an answer or an error, within the time in `Limits`.
@Observable
final class PlayerRemote {
    /// How long the app waits for a Player before it goes on without.
    struct Limits {
        var command: Duration = .seconds(3)
        var read: Duration = .seconds(2)
        /// Music fetches a cover itself when the song is being streamed.
        var cover: Duration = .seconds(8)
        /// When the badge stops saying that it is connecting. macOS's dialog can stay
        /// up for longer, and its answer counts whenever it comes.
        var question: Duration = .seconds(60)
        /// The waits before each try at a cover, which can come later than the song.
        var coverTries: [Duration] = [.zero, .seconds(0.7), .seconds(1.6)]
        var positionEvery: Duration = .seconds(1)
    }

    /// What the user has said about each Player: yes, no, or nothing yet.
    private var answers: [MediaPlayer.ID: Bool] = [:]
    /// The Players for which the badge says that it is connecting.
    private var asking: Set<MediaPlayer.ID> = []
    /// The Players whose covers may be loaded from the web, because the user clicked a
    /// button that said where they come from.
    private var allowedCovers: Set<MediaPlayer.ID> = []
    /// The Players that are running, as far as anybody has noticed.
    private(set) var running: Set<MediaPlayer.ID> = []

    /// Where the Player in the badge is in its song. Only while somebody has asked to
    /// `followPosition()`, and nil when it doesn't say.
    private(set) var position: PlayerPosition?

    /// The cover, and the track it belongs to.
    private var artwork: NSImage?
    private var artworkKey: String?

    /// The Players that `connect` is waiting for. Unlike `asking` it has no limit.
    @ObservationIgnored private var questions: Set<MediaPlayer.ID> = []
    @ObservationIgnored private var patience: [MediaPlayer.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var checked: Set<MediaPlayer.ID> = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    @ObservationIgnored private var positionTask: Task<Void, Never>?
    @ObservationIgnored private var followers = 0
    @ObservationIgnored private var workspaceObservers: [any NSObjectProtocol] = []

    private let observer: NowPlayingObserver
    private let channels: [MediaPlayer.ID: PlayerChannel]
    private let linkedCovers: LinkedCovers?
    private let defaults: UserDefaults
    private let limits: Limits
    private let isRunning: (MediaPlayer) -> Bool
    private let now: @Sendable () -> Double
    private let log = Logger(subsystem: "com.jonjaques.Synesthia", category: "player-control")

    /// 1.4 had one switch for every Player.
    private static let oldSwitchKey = "playerControlEnabled"
    private static func answerKey(_ id: MediaPlayer.ID) -> String { "playerControl.\(id)" }
    private static func coversKey(_ id: MediaPlayer.ID) -> String { "playerCovers.\(id)" }

    /// `linkedCovers` is nil unless the app may fetch covers from the web, which only
    /// local builds do. `now` is what positions are timed by.
    init(
        observer: NowPlayingObserver, line: any PlayerLine = AppleEventLine(),
        linkedCovers: LinkedCovers?, defaults: UserDefaults, limits: Limits = Limits(),
        isRunning: @escaping (MediaPlayer) -> Bool = { $0.isRunning },
        now: @escaping @Sendable () -> Double = CACurrentMediaTime
    ) {
        self.observer = observer
        self.linkedCovers = linkedCovers
        self.defaults = defaults
        self.limits = limits
        self.isRunning = isRunning
        self.now = now
        var channels: [MediaPlayer.ID: PlayerChannel] = [:]
        for player in MediaPlayer.all where player.isScriptable {
            guard let dialect = PlayerDialect.of(player) else { continue }
            channels[player.id] = PlayerChannel(player: player, dialect: dialect, line: line, now: now)
        }
        self.channels = channels
        for id in channels.keys where defaults.object(forKey: Self.answerKey(id)) != nil {
            // Not the object itself, which is a string when it comes from the command line.
            answers[id] = defaults.bool(forKey: Self.answerKey(id))
        }
        for id in channels.keys where defaults.bool(forKey: Self.coversKey(id)) { allowedCovers.insert(id) }
    }

    /// Starts to notice Players that come and go.
    func start() {
        guard workspaceObservers.isEmpty else { return }
        let names = [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
        ]
        workspaceObservers = names.map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.look() }
            }
        }
        look()
    }

    /// Checks which Players are running. An app of any kind has started or quit.
    func look() {
        for channel in channels.values {
            let player = channel.player
            if isRunning(player) {
                if !running.contains(player.id) { running.insert(player.id) }
                checkOldSwitch(channel)
            } else if running.remove(player.id) != nil {
                stopAsking(player)
                if observer.current?.player == player { position = nil }
            }
        }
    }

    // MARK: - Connecting

    func connection(to player: MediaPlayer) -> PlayerConnection {
        if asking.contains(player.id) { return .asking }
        return switch answers[player.id] {
        case true: .connected
        case false: .declined
        case nil: .open
        }
    }

    /// Whether the badge shows the Player's covers, or would once it is connected.
    func hasCovers(_ player: MediaPlayer) -> Bool {
        switch channels[player.id]?.dialect.cover {
        case .picture: true
        case .link:
            linkedCovers != nil && (answers[player.id] != true || allowedCovers.contains(player.id))
        case nil: false
        }
    }

    /// What connecting this Player allows besides controlling it. For one that is connected
    /// without its covers, how to get them.
    func note(for player: MediaPlayer) -> LocalizedStringResource? {
        guard case .link = channels[player.id]?.dialect.cover, let linkedCovers else { return nil }
        return hasCovers(player) ? linkedCovers.note : linkedCovers.howToAllow
    }

    /// Connects a Player. The first time, macOS asks the user.
    func connect(_ player: MediaPlayer) async -> Result<Void, PlayerRemoteError> {
        guard let channel = channels[player.id], answers[player.id] != true else { return .success(()) }
        look()
        // Asking about one that isn't running gets no dialog and no answer.
        guard running.contains(player.id) else { return .failure(.notRunning(player)) }

        asking.insert(player.id)
        // For every click, and not for every question. The badge can have given up on one
        // that is still on the screen, and then somebody clicks again.
        patience[player.id]?.cancel()
        patience[player.id] = Task {
            try? await Task.sleep(for: limits.question)
            if !Task.isCancelled { asking.remove(player.id) }
        }
        guard questions.insert(player.id).inserted else { return .success(()) }
        let (permission, answer) = await channel.hail(mayAsk: true, within: limits.command) {
            exchange throws(AppleEventError) in try exchange.report()
        }
        questions.remove(player.id)
        stopAsking(player)

        var problem: PlayerRemoteError?
        if case .failure(let error) = answer { problem = PlayerRemoteError(code: error.code, player: player) }
        log.notice(
            "connecting \(player.name, privacy: .public): macOS says \(permission), the Player \(problem == nil ? "answered" : "did not", privacy: .public)"
        )
        switch problem {
        case .notAnswering where permission == noErr, .notRunning where permission == noErr, nil:
            // The user said yes. That counts although the Player hangs or has quit since.
            remember(true, about: player)
            // It also counts for the covers, because the button says where they come from.
            // Somebody who was connected in 1.4 never clicked one that did.
            if case .link = channel.dialect.cover, linkedCovers != nil {
                allowedCovers.insert(player.id)
                defaults.set(true, forKey: Self.coversKey(player.id))
            }
            take(try? answer.get(), from: player)
        case .notPermitted where permission == noErr:
            // Then it wasn't the user who said no. With access groups, a Player can turn
            // down an event by itself.
            problem = .failed(player, code: -1743)
        case let error?:
            settle(error)
        }
        return problem.map { .failure($0) } ?? .success(())
    }

    private func stopAsking(_ player: MediaPlayer) {
        asking.remove(player.id)
        patience.removeValue(forKey: player.id)?.cancel()
    }

    /// Lets go of a Player. macOS keeps its permission, so connecting it again doesn't ask.
    func disconnect(_ player: MediaPlayer) {
        remember(false, about: player)
    }

    /// Asks the connected Players that are running what they are playing.
    ///
    /// A Player only broadcasts when something changes, so starting Synesthia while music
    /// plays would show no badge until the next song.
    func askConnectedPlayers() {
        for channel in channels.values
        where answers[channel.player.id] == true && isRunning(channel.player) {
            Task { await askWhatIsPlaying(channel) }
        }
    }

    private func askWhatIsPlaying(_ channel: PlayerChannel) async {
        let answer = await channel.ask(within: limits.read) { exchange throws(AppleEventError) in
            try exchange.report()
        }
        guard answers[channel.player.id] == true else { return }
        switch answer {
        case .success(let update): take(update, from: channel.player)
        case .failure(let error): settle(PlayerRemoteError(code: error.code, player: channel.player))
        }
    }

    /// 1.4 had one switch, and macOS a permission for each Player. So whoever had it on is
    /// connected to the Players that macOS already allows, without being asked. macOS only
    /// knows about one that is running, so each is checked when it is first seen, which may
    /// be long after the update.
    private func checkOldSwitch(_ channel: PlayerChannel) {
        let player = channel.player
        guard defaults.bool(forKey: Self.oldSwitchKey), answers[player.id] == nil,
            !questions.contains(player.id), checked.insert(player.id).inserted
        else { return }
        Task {
            let (permission, answer) = await channel.hail(mayAsk: false, within: limits.read) {
                exchange throws(AppleEventError) in try exchange.report()
            }
            // Somebody was quicker.
            guard answers[player.id] == nil, !questions.contains(player.id) else { return }
            guard permission != noErr else {
                remember(true, about: player)
                take(try? answer.get(), from: player)
                return
            }
            switch PlayerRemoteError(code: permission, player: player) {
            case .notPermitted: remember(false, about: player)
            // Nobody ever answered for this one, so the badge asks.
            case .needsConsent: break
            // It was only starting, or gone again. Next time then.
            default: checked.remove(player.id)
            }
        }
    }

    private func remember(_ answer: Bool?, about player: MediaPlayer) {
        answers[player.id] = answer
        defaults.set(answer, forKey: Self.answerKey(player.id))
        guard answer != true else { return }
        allowedCovers.remove(player.id)
        defaults.removeObject(forKey: Self.coversKey(player.id))
        guard observer.current?.player == player else { return }
        artworkTask?.cancel()
        artwork = nil
        position = nil
    }

    /// What an error says about the connection. It ends with a no, or when macOS has
    /// forgotten the permission, and then the badge offers it again. A Player that has quit
    /// or hangs is as connected as before.
    private func settle(_ error: PlayerRemoteError) {
        switch error {
        case .notPermitted(let player): remember(false, about: player)
        case .needsConsent(let player): remember(nil, about: player)
        case .notRunning, .notAnswering, .failed: break
        }
    }

    /// The Player's answer goes where its broadcasts go. If that is nothing new, or no
    /// answer came, there is still no cover yet.
    private func take(_ update: PlayerUpdate?, from player: MediaPlayer) {
        observer.take(answer: update, from: player)
        if let current = observer.current, current.player == player { trackChanged() }
    }

    // MARK: - Buttons

    func playPause(_ player: MediaPlayer) async -> Result<Void, PlayerRemoteError> {
        await tell(player, .playPause)
    }

    func nextTrack(_ player: MediaPlayer) async -> Result<Void, PlayerRemoteError> {
        await tell(player, .nextTrack)
    }

    func previousTrack(_ player: MediaPlayer) async -> Result<Void, PlayerRemoteError> {
        await tell(player, .previousTrack)
    }

    /// Takes the Player in the badge to another place in its song, and says where it is now. That is nil if another
    /// Track or another Player has come on before the answer: the place was in the last one, and nobody knows what has
    /// become of it.
    func jump(to seconds: Double) async -> Result<PlayerPosition?, PlayerRemoteError> {
        guard let before = observer.current else { return .success(nil) }
        return await tell(before.player, .jump, value: seconds).map {
            guard let current = observer.current, current.player == before.player,
                current.track.names == before.track.names
            else {
                readPositions()
                return nil
            }
            let place = PlayerPosition(seconds: seconds, isPlaying: current.track.isPlaying, readAt: now())
            // Now and not with the next read, or a timeline would show the old place for up
            // to a second.
            if followers > 0 { position = place }
            return place
        }
    }

    private func tell(
        _ player: MediaPlayer, _ command: PlayerCommand, value: Double = 0
    ) async -> Result<Void, PlayerRemoteError> {
        guard let channel = channels[player.id], answers[player.id] == true else {
            return .failure(.needsConsent(player))
        }
        let result = await channel.ask(within: limits.command) { exchange throws(AppleEventError) in
            _ = try exchange.ask(command, value: value)
        }
        return result.mapError {
            let error = PlayerRemoteError(code: $0.code, player: player)
            settle(error)
            return error
        }
    }

    // MARK: - Position

    /// Keeps `position` true to about a second for as long as the calling task runs, and
    /// costs the Player two events a second. A view would call it from `.task`. Other code,
    /// such as `SongMemory`, does it from a `Task` that it cancels. Between reads,
    /// `PlayerPosition.seconds(at:)` knows.
    func followPosition() async {
        followers += 1
        if followers == 1 { readPositions() }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        followers -= 1
        if followers == 0 {
            positionTask?.cancel()
            position = nil
        }
    }

    /// At once, and then again and again, as long as somebody follows.
    func readPositions() {
        guard followers > 0 else { return }
        positionTask?.cancel()
        positionTask = Task { [weak self, limits] in
            while !Task.isCancelled {
                await self?.readPosition()
                try? await Task.sleep(for: limits.positionEvery)
            }
        }
    }

    private func readPosition() async {
        guard let player = observer.current?.player, let channel = channels[player.id],
            answers[player.id] == true, running.contains(player.id)
        else {
            position = nil
            return
        }
        let answer = await channel.ask(within: limits.read) { exchange throws(AppleEventError) in
            try exchange.position()
        }
        // Another track is on, or nobody wants to know any more.
        guard !Task.isCancelled, answers[player.id] == true else { return }
        switch answer {
        case .success(let place):
            position = place
            if let place {
                log.debug(
                    "\(player.name, privacy: .public) is at \(place.seconds, format: .fixed(precision: 2)) s")
            }
        case .failure(let error):
            position = nil
            settle(PlayerRemoteError(code: error.code, player: player))
        }
    }

    // MARK: - Covers

    /// The cover of a track, if there is one and it isn't the one before's.
    func artwork(for track: NowPlayingTrack) -> NSImage? {
        artworkKey == track.artworkKey ? artwork : nil
    }

    /// The badge shows another track, or the same one paused or resumed.
    func trackChanged() {
        guard let (player, track) = observer.current else { return }
        // One that says something is running, whether or not macOS has said so yet.
        look()
        readPositions()

        let key = track.artworkKey
        if artworkKey != key { position = nil }
        if artworkKey == key, artwork != nil { return }
        artworkTask?.cancel()
        artwork = nil
        artworkKey = key
        guard let channel = channels[player.id], answers[player.id] == true else { return }
        artworkTask = Task {
            for wait in limits.coverTries {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                let data = await cover(from: channel)
                guard !Task.isCancelled else { return }
                if let image = data.flatMap(NSImage.init(data:)) {
                    artwork = image
                    return
                }
            }
        }
    }

    /// One try. A failure says nothing about the connection. A cover takes more than
    /// controlling the Player does, and a song can simply have none.
    private func cover(from channel: PlayerChannel) async -> Data? {
        switch channel.dialect.cover {
        case .picture:
            return try? await channel.ask(forCover: true, within: limits.cover) { $0.picture() }.get()
        case .link:
            guard let linkedCovers, allowedCovers.contains(channel.player.id) else { return nil }
            let link = await channel.ask(forCover: true, within: limits.read) {
                exchange throws(AppleEventError) in try exchange.link()
            }
            guard case .success(let link?) = link, !Task.isCancelled else { return nil }
            return await linkedCovers.fetch(link)
        }
    }
}

#endif
