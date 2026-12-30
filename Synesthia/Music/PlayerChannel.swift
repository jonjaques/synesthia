#if MUSIC_APP_SOURCE

import AppKit
import Synchronization

/// What the system said about an Apple Event that didn't work.
nonisolated struct AppleEventError: Error, Equatable {
    let code: Int

    static let timeout = AppleEventError(code: Int(errAETimeout))
    /// Whoever asked doesn't want to know any more.
    static let cancelled = AppleEventError(code: Int(errAEWaitCanceled))

    /// The Player has gone quiet or quit, so the answer isn't known. Any other error is an
    /// answer of its own, such as that there is no such thing.
    var isSilence: Bool {
        [Int(errAETimeout), Int(procNotFound), Int(connectionInvalid)].contains(code)
    }
}

/// Sends Apple Events. The app has one of these, and the tests have a made-up Player
/// that refuses, hangs, quits and comes back.
///
/// Both calls block, for as long as somebody takes to answer macOS's question if they
/// may ask it. Only `PlayerChannel` makes them.
nonisolated protocol PlayerLine: Sendable {
    /// Sends an event and waits for the answer, or for `timeout`. `mayAsk` lets macOS
    /// put up its dialog. Without it, an event that needs one fails with -1744.
    func send(
        _ event: NSAppleEventDescriptor, timeout: Duration, mayAsk: Bool
    ) throws(AppleEventError) -> NSAppleEventDescriptor

    /// Whether Synesthia may control a Player, as an error code and 0 for yes. Only
    /// says something about a Player that is running.
    func permission(for player: MediaPlayer, mayAsk: Bool) -> Int
}

nonisolated struct AppleEventLine: PlayerLine {
    func send(
        _ event: NSAppleEventDescriptor, timeout: Duration, mayAsk: Bool
    ) throws(AppleEventError) -> NSAppleEventDescriptor {
        guard let message = event.aeDesc else { throw AppleEventError(code: Int(errAEDescNotFound)) }
        var mode = AESendMode(kAEWaitReply)
        if !mayAsk { mode |= AESendMode(kAEDoNotPromptForUserConsent) }
        // In ticks, of which a second has 60. 0 would mean no limit.
        let ticks = max(1, Int(timeout / .seconds(1) * 60))

        var reply = AppleEvent()
        let status = AESendMessage(message, &reply, mode, ticks)
        guard status == noErr else { throw AppleEventError(code: Int(status)) }
        // Takes over the data, and disposes of it.
        let answer = NSAppleEventDescriptor(aeDescNoCopy: &reply)
        // The event arrived, and the Player had something against it.
        if let error = answer.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, error != 0 {
            throw AppleEventError(code: Int(error))
        }
        return answer.paramDescriptor(forKeyword: keyDirectObject) ?? .null()
    }

    func permission(for player: MediaPlayer, mayAsk: Bool) -> Int {
        let target = NSAppleEventDescriptor(bundleIdentifier: player.bundleID)
        guard let address = target.aeDesc else { return Int(errAEDescNotFound) }
        // Not the wildcard for every event. With access groups, not every event is
        // allowed, and this is the first one that gets sent.
        return Int(
            AEDeterminePermissionToAutomateTarget(
                address, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), mayAsk))
    }
}

/// The way to one Player, and the only one.
///
/// An Apple Event blocks its thread until the Player answers, so each Player has queues
/// of its own. The main thread never waits, and one that hangs doesn't hold up the other.
/// What the main actor asks for has a limit, and then it gets `timeout` and goes on. If
/// the event is still waiting in the queue by then it isn't sent any more, or a Player that
/// comes back to life would play, pause and skip through everything that was clicked in the
/// meantime. The same goes for what nobody waits for because its task was cancelled.
nonisolated final class PlayerChannel: Sendable {
    let player: MediaPlayer
    let dialect: PlayerDialect
    private let line: any PlayerLine
    private let now: @Sendable () -> Double
    private let queue: DispatchQueue
    /// A cover can take seconds when the song is being streamed, because Music has to load
    /// it first. In the other queue "Next" would wait for that, and then not be sent.
    private let coverQueue: DispatchQueue

    /// `now` is the host time.
    init(
        player: MediaPlayer, dialect: PlayerDialect, line: any PlayerLine,
        now: @escaping @Sendable () -> Double
    ) {
        self.player = player
        self.dialect = dialect
        self.line = line
        self.now = now
        queue = DispatchQueue(label: "com.jonjaques.Synesthia.player.\(player.id)", qos: .userInitiated)
        coverQueue = DispatchQueue(label: "com.jonjaques.Synesthia.cover.\(player.id)", qos: .userInitiated)
    }

    /// Runs `work` on one of the Player's queues and says how it went, after `limit` at
    /// most, or as soon as the calling task is cancelled.
    func ask<Answer: Sendable>(
        forCover: Bool = false, within limit: Duration,
        _ work: @escaping @Sendable (Exchange) throws(AppleEventError) -> Answer
    ) async -> Result<Answer, AppleEventError> {
        let reply = Reply<Answer>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                reply.expect(continuation)
                // `onCancel` may have come before there was anybody to tell.
                if Task.isCancelled { reply.send(.failure(.cancelled)) }

                let exchange = Exchange(channel: self, mayAsk: false, deadline: .now + limit)
                (forCover ? coverQueue : queue).async {
                    // With most of its time gone it isn't sent either. The Player would act on
                    // it after the user has been told that it doesn't answer.
                    guard reply.isAwaited, exchange.deadline - .now > limit / 2 else { return }
                    reply.send(Result { () throws(AppleEventError) in try work(exchange) })
                }
                DispatchQueue.global(qos: .userInitiated)
                    .asyncAfter(deadline: .now() + limit / .seconds(1)) { reply.send(.failure(.timeout)) }
            }
        } onCancel: {
            reply.send(.failure(.cancelled))
        }
    }

    /// Asks macOS whether Synesthia may control the Player. With `mayAsk` that can put
    /// up a dialog, and there is no limit, because nobody has to answer it. The first
    /// thing said to the Player after that is `work`, which has `limit` for it.
    func hail<Answer: Sendable>(
        mayAsk: Bool, within limit: Duration,
        _ work: @escaping @Sendable (Exchange) throws(AppleEventError) -> Answer
    ) async -> (permission: Int, answer: Result<Answer, AppleEventError>) {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let permission = line.permission(for: player, mayAsk: mayAsk)
                // Nobody there to talk to, or not allowed to. When it may ask, the event
                // has the last word: it is what brought up the question before 2.0.
                guard permission == noErr || (mayAsk && permission != procNotFound) else {
                    continuation.resume(
                        returning: (permission, .failure(AppleEventError(code: permission))))
                    return
                }
                let exchange = Exchange(channel: self, mayAsk: mayAsk, deadline: .now + limit)
                let answer = Result { () throws(AppleEventError) in try work(exchange) }
                continuation.resume(returning: (permission, answer))
            }
        }
    }

    /// What `work` gets: a Player that listens, until time is up. It stays on the queue
    /// that `work` runs on.
    struct Exchange {
        fileprivate let channel: PlayerChannel
        fileprivate let mayAsk: Bool
        fileprivate let deadline: ContinuousClock.Instant

        var player: MediaPlayer { channel.player }
        var dialect: PlayerDialect { channel.dialect }
        var time: Double { channel.now() }

        @discardableResult
        func ask(
            _ command: PlayerCommand, value: Double = 0
        ) throws(AppleEventError)
            -> NSAppleEventDescriptor
        {
            try send(dialect.event(command, to: player, value: value))
        }

        func send(_ event: NSAppleEventDescriptor) throws(AppleEventError) -> NSAppleEventDescriptor {
            let left = deadline - .now
            guard left > .zero else { throw .timeout }
            return try channel.line.send(event, timeout: left, mayAsk: mayAsk)
        }
    }

    /// Passes on whichever answer is first: the Player's, the clock's, or that nobody is
    /// waiting any more.
    private final class Reply<Answer: Sendable>: Sendable {
        private let continuation = Mutex<CheckedContinuation<Result<Answer, AppleEventError>, Never>?>(nil)

        func expect(_ continuation: CheckedContinuation<Result<Answer, AppleEventError>, Never>) {
            self.continuation.withLock { $0 = continuation }
        }

        var isAwaited: Bool { continuation.withLock { $0 != nil } }

        func send(_ answer: Result<Answer, AppleEventError>) {
            let waiting = continuation.withLock { $0.take() }
            waiting?.resume(returning: answer)
        }
    }
}

// MARK: - What is playing

nonisolated extension PlayerChannel.Exchange {
    func state() throws(AppleEventError) -> PlayerState? { PlayerDialect.state(try ask(.state)) }

    /// What the Player is playing right now, as its broadcast would have said it. Nil
    /// for an answer that is worth nothing: Spotify sometimes has no title for the song
    /// that is on, and that mustn't replace a good badge.
    ///
    /// Half an answer mustn't either, so it fails when the Player goes quiet on the way. A
    /// field that the Player refuses is empty, which happens when nothing is on. The state
    /// takes no more than the permission, so there every error counts.
    func report() throws(AppleEventError) -> PlayerUpdate? {
        guard let state = try state() else { return nil }
        if state == .stopped { return .stopped }
        guard let title = try text(.title), !title.isEmpty else { return nil }
        return .track(
            NowPlayingTrack(
                title: title, artist: try text(.artist) ?? "", album: try text(.album) ?? "",
                identity: try field(.identity).flatMap(dialect.identity) ?? "",
                isPlaying: state == .playing))
    }

    /// Where in the song it is, with the moment for which that is true. Nil when nothing
    /// is on.
    func position() throws(AppleEventError) -> PlayerPosition? {
        guard let state = try state(), state != .stopped else { return nil }
        // The Player answers somewhere between the two.
        let before = time
        guard let seconds = PlayerDialect.number(try ask(.position)) else { return nil }
        return PlayerPosition(
            seconds: seconds, isPlaying: state == .playing, readAt: (before + time) / 2)
    }

    /// The picture itself, from a Player that hands it over.
    func picture() -> Data? {
        for event in dialect.coverEvents(to: player) {
            // A song without a cover is an error, and `missing value` a type.
            guard let answer = try? send(event), answer.descriptorType != typeType,
                !answer.data.isEmpty
            else { continue }
            return answer.data
        }
        return nil
    }

    /// The address of the picture, from one that has it on the web.
    func link() throws(AppleEventError) -> String? { PlayerDialect.text(try ask(.cover)) }

    private func text(_ command: PlayerCommand) throws(AppleEventError) -> String? {
        try field(command).flatMap { PlayerDialect.text($0) }
    }

    /// Something about the track, or nil when the Player has none of it to give.
    private func field(_ command: PlayerCommand) throws(AppleEventError) -> NSAppleEventDescriptor? {
        do {
            return try ask(command)
        } catch {
            if error.isSilence { throw error }
            return nil
        }
    }
}

/// Where in a song a Player was, and when.
nonisolated struct PlayerPosition: Equatable, Sendable {
    let seconds: Double
    let isPlaying: Bool
    /// In host time, as `CACurrentMediaTime()` counts it. Core Audio's and Metal's times
    /// are on the same clock.
    let readAt: Double

    /// Where it is at another moment, unless somebody has touched it since.
    func seconds(at time: Double) -> Double {
        isPlaying ? seconds + time - readAt : seconds
    }
}

#endif
