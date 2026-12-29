import AVFAudio
import Synchronization

/// Plays a file through the Mac's output, round and round, and hands every piece of its sound on with its time and its
/// place in the file. A `FileSource` tells it what to play.
///
/// The graph is `player → mainMixerNode → ListeningUnit → output`, so what is handed on is what the speakers get.
///
/// **Everything that touches the engine happens on one queue.** Starting an engine asks Core Audio for the output. That
/// takes seconds if headphones have to be woken up, and forever if Core Audio has stopped answering. Asking the player
/// where it is takes the engine's lock, and so waits for that too.
///
/// **An engine can die.** When the Mac gets another output, AVAudioEngine stops and says so in a notification, and now
/// and then it goes on running without a sound and says nothing. In both cases there is a new engine that goes on where
/// the old one was. If five of them in a row make no sound, the source has stopped.
nonisolated final class FileDeck: @unchecked Sendable {
    /// What there is to play: a file, from a place in it on.
    struct Tape: Sendable {
        let file: AVAudioFile
        /// In seconds.
        var start: Double

        var length: Double { Double(file.length) / file.processingFormat.sampleRate }
    }

    /// One engine with its graph.
    private struct Rig {
        let engine: AVAudioEngine
        let player: AVAudioPlayerNode
        let feed: TapFeed
        /// The rate at which the player hands over its sound, whatever the file has.
        let rate: Double
        let observer: any NSObjectProtocol
    }

    /// After so many seconds without a sound from an engine that has given some, it is dead. A new one gets longer,
    /// because an AirPlay speaker takes a while.
    private static let (pause, start) = (1.0, 5.0)
    /// How many new engines in a row may come to nothing.
    private static let attempts = 5

    private let intake: SoundIntake
    /// How long anybody waits for Core Audio.
    private let limit: Duration
    private let makeEngine: @Sendable () -> AVAudioEngine
    private let queue = DispatchQueue(label: "synesthia.file-deck", qos: .userInitiated)
    private let playhead = Playhead()

    // Only on the queue.
    private var rig: Rig?
    private var tape: Tape?
    private var map: SongMap?
    /// Whether it is meant to play. In between two engines it is, although nobody hears anything.
    private var isWanted = false
    private var isPlaying = false
    /// Whether the player still holds scheduled sound. It does when it is paused, and scheduling the file again would
    /// put another pass on top of the rest of that one.
    private var isQueued = false
    /// Another number whenever the player's queue is cleared, for passes that end after that.
    private var generation = 0
    /// The number of the `look` that is going on, so that there is never a second one.
    private var watch = 0
    /// How many engines in a row haven't started, or have started and never made a sound.
    private var failures = 0
    private var onDeath: @Sendable () -> Void = {}

    /// The tests bring an engine that needs no speakers and makes no sound.
    init(intake: SoundIntake, limit: Duration, makeEngine: @escaping @Sendable () -> AVAudioEngine) {
        self.intake = intake
        self.limit = limit
        self.makeEngine = makeEngine
    }

    /// Whether the sound says where in the file it is, which it does soon after every start.
    var isPlaced: Bool { playhead.isKnown }

    /// Where in the file the music is at the host time `time`, in seconds. It counts on when the file begins again. One
    /// that is silent stays where it stopped, or where `put` has put it.
    func position(at time: Double) -> Double { playhead.position(at: time) }

    /// Calls `body`, on any thread, when it can't go on and nobody has asked it to stop.
    func onDeath(_ body: @escaping @Sendable () -> Void) { queue.async { self.onDeath = body } }

    // MARK: - What it is told

    /// Stops whatever is playing. `tape` is what `play` is about from now on.
    func put(_ tape: Tape) {
        // Whoever asks for the position right after this mustn't get that of the last tape.
        let turn = playhead.put(at: tape.start)
        queue.async { [self] in
            clearQueue()
            isWanted = false
            if self.tape?.file !== tape.file { map = nil }
            self.tape = tape
            playhead.stay(at: tape.start, since: turn)
        }
    }

    /// The file that was put last has this map.
    func know(_ map: SongMap) {
        queue.async { [self] in
            self.map = map
            if isPlaying { intake.know(map) }
        }
    }

    /// Comes back when it plays, or throws if it can't.
    func play() async throws {
        try await queue.run(within: limit) { [self] in
            (isWanted, failures) = (true, 0)
            do { try begin() } catch {
                isWanted = false
                throw AudioSourceError.output(error)
            }
        } late: { [self] in
            // It got there in the end, but nobody is waiting for the sound any more.
            rest()
        }
    }

    /// Goes silent and keeps the place. The engine runs on.
    func pause() async { try? await queue.run(within: limit) { [self] in hush() } }

    /// Goes silent and hands on nothing, not even the silence that a running engine makes.
    func stop() async { try? await queue.run(within: limit) { [self] in rest() } }

    /// The Mac plays to something else. The engine says so too, but not always.
    func outputChanged() {
        queue.async { [self] in
            guard isWanted else {
                // It has the format of a device that may be gone.
                return dropRig()
            }
            // By then it has either found the new one or fallen silent.
            queue.asyncAfter(deadline: .now() + Self.pause + 0.2) { [weak self] in self?.checkForLife() }
        }
    }

    /// Lets go of everything. An engine that still has something in its queue would read that to the end first, on the
    /// thread that lets go of it. That takes 17 seconds for a day of sound.
    func close() { queue.async { [self] in dropRig() } }

    // MARK: - Playing

    private func begin() throws {
        guard let tape else { throw AudioSourceError.noFileLoaded }
        do {
            let rig = try rig ?? makeRig()
            self.rig = rig
            if !isQueued { try connect(tape, in: rig) }
            // Another file, another go at this one, or the same place after a while. Either way its beats aren't where
            // they were.
            if !isPlaying {
                intake.startOver()
                if let map { intake.know(map) }
            }
            if !rig.engine.isRunning {
                rig.engine.prepare()
                try rig.engine.start()
                rig.feed.startDelivering()
            }
            if !isQueued {
                schedule(tape, in: rig)
                isQueued = true
            }
            try rig.player.playAudio()
        } catch {
            // Whatever is wrong with it, the next one doesn't have it.
            dropRig()
            throw error
        }
        guard !isPlaying else { return }
        isPlaying = true
        playhead.lose()
        watch += 1
        look(watch)
    }

    private func hush() {
        isWanted = false
        isPlaying = false
        rig?.player.pause()
        playhead.lose()
    }

    private func rest() {
        hush()
        if let rig, rig.engine.isRunning { rig.engine.pause() }
    }

    private func clearQueue() {
        rig?.player.stop()
        generation += 1
        (isQueued, isPlaying) = (false, false)
        playhead.lose()
    }

    private func makeRig() throws -> Rig {
        let engine = makeEngine()
        let player = AVAudioPlayerNode()
        let feed = TapFeed(intake: intake, playhead: playhead)
        let ear = ListeningUnit.node(for: feed)
        engine.attach(player)
        engine.attach(ear)
        let format = engine.outputNode.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioSourceError.noOutput }
        try engine.connectNode(engine.mainMixerNode, to: ear, format: format)
        try engine.connectNode(ear, to: engine.outputNode, format: format)
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, queue, id = ObjectIdentifier(engine)] _ in
            // Not here: the engine waits for whoever it calls, and must not be let go of in the meantime.
            queue.async { [weak self] in self?.engineChanged(id) }
        }
        return Rig(
            engine: engine, player: player, feed: feed, rate: format.sampleRate, observer: observer)
    }

    /// The player converts every file to one rate, that of the output. If it is connected again at another one, its own
    /// time is wrong from then on, by more the longer it has played, and with it every position.
    private func connect(_ tape: Tape, in rig: Rig) throws {
        let own = tape.file.processingFormat
        let format =
            own.channelLayout.map { AVAudioFormat(standardFormatWithSampleRate: rig.rate, channelLayout: $0) }
            ?? AVAudioFormat(standardFormatWithSampleRate: rig.rate, channels: own.channelCount)
        rig.engine.disconnectNodeOutput(rig.player)
        try rig.engine.connectNode(rig.player, to: rig.engine.mainMixerNode, format: format)
    }

    /// Puts the rest of the file into the queue and a whole pass behind it. When one of them is done, another is added.
    /// So there is always one to go on with, and the loop has no hole in it. It ends when the queue is cleared.
    private func schedule(_ tape: Tape, in rig: Rig) {
        let file = tape.file
        let start = AVAudioFramePosition(tape.start * file.processingFormat.sampleRate)
        // One segment can't have more than 2^32 frames, and a day of sound in one file has.
        let most = Int(AVAudioFrameCount.max)
        for first in stride(from: start, to: file.length, by: most) {
            let count = min(file.length - first, Int64(most))
            let isLast = first + count == file.length
            rig.player.scheduleSegment(
                file, startingFrame: first, frameCount: AVAudioFrameCount(count), at: nil,
                completionHandler: isLast ? passEnded(generation) : nil)
        }
        rig.player.scheduleFile(file, at: nil, completionHandler: passEnded(generation))
    }

    private func passEnded(_ generation: Int) -> @Sendable () -> Void {
        { [weak self, queue] in
            queue.async { [weak self] in
                guard let self, self.generation == generation, let rig = self.rig, let tape = self.tape
                else { return }
                rig.player.scheduleFile(
                    tape.file, at: nil, completionHandler: self.passEnded(generation))
            }
        }
    }

    // MARK: - Where it is, and whether it lives

    /// Looks where in the file the player is until it knows, which takes a few cycles, and then once a second whether
    /// that is still so and whether there is any sound at all.
    private func look(_ number: Int) {
        guard isPlaying, number == watch, let rig, let tape else { return }
        // Before the first cycle there are times without anything in them, and the player throws an exception at those
        // that Swift can't catch. After that it counts on from where it was paused, and over all the passes.
        if let node = rig.player.lastRenderTime, node.isSampleTimeValid, let time = intake.hostTime(node),
            let played = rig.player.playerTime(forNodeTime: node), played.isSampleTimeValid
        {
            playhead.sight(tape.start + Double(played.sampleTime) / played.sampleRate, at: time)
        }
        checkForLife()
        queue.asyncAfter(deadline: .now() + (playhead.isKnown ? 1 : 0.02)) { [weak self] in
            self?.look(number)
        }
    }

    private func checkForLife() {
        guard isPlaying, let feed = rig?.feed else { return }
        let silence = intake.now() - feed.lastArrival
        if silence > (feed.hasDelivered ? Self.pause : Self.start) { replaceRig() }
    }

    private func engineChanged(_ engine: ObjectIdentifier) {
        guard let rig, ObjectIdentifier(rig.engine) == engine else { return }
        guard isWanted else { return dropRig() }
        // It says so for changes that it lives through as well. If it only seems to, `checkForLife` finds out.
        if !rig.engine.isRunning { replaceRig() }
    }

    /// Goes on where the old engine was, with a new one.
    private func replaceRig() {
        failures = rig?.feed.hasDelivered == true ? 0 : failures + 1
        dropRig()
        guard failures < Self.attempts else {
            isWanted = false
            return onDeath()
        }
        do { try begin() } catch {
            // The new output may not be quite there yet.
            queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, isWanted, rig == nil else { return }
                replaceRig()
            }
        }
    }

    /// Keeps the place, so that the next engine can go on from there.
    private func dropRig() {
        guard let old = rig else { return }
        clearQueue()
        rig = nil
        if let tape { self.tape?.start = playhead.wrap(at: tape.length) }
        NotificationCenter.default.removeObserver(old.observer)
        old.engine.stop()
    }
}

/// Where in its file a `FileDeck` is, for whoever hands its sound on.
///
/// It goes by host time, which comes with every piece of sound and which the player gives with its own. What the
/// speakers count is another clock and off by a tenth of a millisecond in every second, so the deck looks again once in
/// each.
nonisolated final class Playhead: Sendable {
    private struct Bearing {
        /// How far the file is ahead of host time, in seconds.
        var ahead: Double
        var time: Double
    }
    private struct State {
        var last: Bearing?
        var ahead: Double?
        var reached = 0.0
        /// Where it last went on from. Whoever asks about a moment before that, because it takes until now to be heard,
        /// hears nothing yet. It hasn't gone back.
        var began = 0.0
        /// How often it has been put somewhere.
        var turn = 0
    }
    private let state = Mutex(State())

    var isKnown: Bool { state.withLock { $0.ahead != nil } }
    /// The end of the last piece of the file that was handed on.
    var reached: Double { state.withLock { $0.reached } }

    /// Nobody knows any more, but the place that it has got to stays.
    func lose() {
        state.withLock { $0 = State(reached: $0.reached, began: $0.reached, turn: $0.turn) }
    }

    /// Another file, or another place in it. Returns which time that is.
    func put(at position: Double) -> Int {
        state.withLock {
            $0 = State(reached: position, began: position, turn: $0.turn + 1)
            return $0.turn
        }
    }

    /// The player is silent now. Until then it may have said something about the old place. If it has been put somewhere
    /// else since that time, this is an old place as well.
    func stay(at position: Double, since turn: Int) {
        state.withLock {
            if $0.turn == turn { $0 = State(reached: position, began: position, turn: turn) }
        }
    }

    /// The next engine begins in the first round, wherever the last one was. Returns the place it has got to, as if it had
    /// never gone round.
    func wrap(at length: Double) -> Double {
        state.withLock {
            // Both of them, or `position` waits for the new engine to go as many rounds as the old one had.
            $0.reached.formTruncatingRemainder(dividingBy: length)
            $0.began.formTruncatingRemainder(dividingBy: length)
            return $0.reached
        }
    }

    /// The file was at `position` at the host time `time`. It takes two that agree, with time between them, because in
    /// the first cycle after a start the times can be from before it.
    func sight(_ position: Double, at time: Double) {
        let bearing = Bearing(ahead: position - time, time: time)
        state.withLock { state in
            if let last = state.last, last.time < time, abs(last.ahead - bearing.ahead) < 0.002 {
                state.ahead = bearing.ahead
            }
            state.last = bearing
        }
    }

    /// The same as `FileDeck.position`.
    func position(at time: Double) -> Double {
        state.withLock { state in state.ahead.map { max($0 + time, state.began) } ?? state.reached }
    }

    /// The position of the sound of the host time `time`, in seconds from the start of the file. It counts on when the
    /// file begins again. `length` is how much of it there is.
    func position(at time: Double, for length: Double) -> Double? {
        state.withLock { state in
            guard let position = state.ahead.map({ $0 + time }) else { return nil }
            state.reached = max(position + length, 0)
            return position
        }
    }
}
