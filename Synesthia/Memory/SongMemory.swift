#if PLAYER_INTEGRATION

import Foundation
import Observation
import QuartzCore

/// Remembers songs from Music and Spotify, for whoever has turned that on, and knows them when they come on again.
///
/// While a Track plays, `TrackRecorder` keeps its sound. If all of it was played, `SongLearner` makes a Song Map and a
/// signature of it, the sound goes, and `SongStore` has one song more. Meanwhile, the last six seconds are looked up every
/// six, and once `SongRecognizer` is certain, the listener gets the map and the place. `PlayersWord` is what the Players
/// say about all that.
///
/// It listens only while system audio is open and hears nothing but the Players, and while somebody can see the canvas.
/// Whenever that ends, the sound goes and an analysis stops, and so does everything else in here. It never asks for a
/// permission.
@Observable
final class SongMemory {
    /// In seconds. How much sound a lookup is about, and how far they are apart.
    private nonisolated static let lookup = 6.0
    /// In seconds. What is shorter is a jingle or an advertisement, and by the time it was known it would be over.
    private static let shortest = 30.0
    /// After so many seconds an analysis is given up. It takes a few, and there is only room for one long recording.
    private static let patience = 60.0

    /// How things are around it.
    struct Surroundings: Sendable {
        /// System audio is the Source, and it is open.
        var hearsSystemAudio = false
        /// The same, and there is nothing in it but the Players, and nobody has just chosen something else.
        var hearsOnlyPlayers = false
        /// Where the music was when a connected Player was last asked, if it was playing.
        var place: SongPlace?

        init() {}

        /// The user may have chosen something else a moment ago, and the sound has yet to follow. So `chosen` is the Source
        /// of their choice and `heard` the one that the listener still hears, and in the same way `tap` is what the tap was
        /// made for that is open now.
        init(
            chosen: AudioSourceKind, heard: AudioSourceKind, isLive: Bool, scope: SystemAudioScope,
            tap: TapRequest?, place: SongPlace? = nil
        ) {
            guard chosen == .systemAudio, heard == .systemAudio, isLive else { return }
            hearsSystemAudio = true
            hearsOnlyPlayers = scope == .players && tap == SystemAudioScope.players.request
            self.place = place
        }
    }

    /// The switch in Settings, "Remember Songs". Turning it off forgets them all.
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: Self.key)
            settleOffer()
            if isOn { whenTurnedOn() } else { forget() }
            follow()
        }
    }
    /// Whether the badge offers to turn it on. It does so after the first Track that was played whole, until somebody has
    /// answered or the app is quit. After that it offers it again only if nobody has seen it.
    private(set) var isAsking = false
    /// How many songs it remembers.
    private(set) var count = 0
    /// Whether there is such a thing at all. `PlayerIntegration.isOn`.
    let isAvailable: Bool
    var isLearning: Bool { learning != nil }
    /// Whether it looks twice a second. Tests ask, because the app around them must not.
    var isLooking: Bool { looking != nil }
    /// Whether it waits for the answer to a lookup, or for the catalog. Tests wait along.
    var isWaiting: Bool { lookingUp != nil || rebuilding != nil }

    /// Set by whoever knows. Until then it hears nothing.
    @ObservationIgnored var surroundings: () -> Surroundings = { .init() }
    /// Yes also means that system audio hears nothing but the Players from now on.
    @ObservationIgnored var whenTurnedOn: () -> Void = {}
    /// Has a connected Player's position kept up to date for as long as its task runs.
    @ObservationIgnored var followPosition: () async -> Void = {}

    let recorder: TrackRecorder
    let store: SongStore
    private let listener: SongListener
    private let learner: SongLearner
    private let defaults: UserDefaults
    private let now: () -> Double
    private static let key = "remembersSongs"
    private static let offeredKey = "hasOfferedRememberSongs"

    @ObservationIgnored private var word = PlayersWord()
    @ObservationIgnored private var recognizer = SongRecognizer()
    /// Whether all that it takes is there.
    @ObservationIgnored private(set) var isListening = false
    /// Since when the music has been playing without a jump, a pause or another Track, in host time, and which song that is
    /// for the listener.
    @ObservationIgnored private var since = 0.0
    @ObservationIgnored private var song = 0
    @ObservationIgnored private var lastLookup = -Double.infinity
    /// Cancelled as soon as the music goes on somewhere else. Its answer is about what was before that.
    @ObservationIgnored private var lookingUp: Task<Void, Never>?
    /// The song whose map the listener has.
    @ObservationIgnored private var current: UUID?
    @ObservationIgnored private var learning: (recording: Recording, since: Double, task: Task<Void, Never>)?
    @ObservationIgnored private var rebuilding: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    /// Whether system audio was open when the Track began.
    @ObservationIgnored private var heardTheStart = false
    @ObservationIgnored private var timeline = TrackOnTimeline()

    init(
        listener: SongListener, recorder: TrackRecorder, store: SongStore,
        learner: SongLearner = SongLearner(),
        defaults: UserDefaults, playerIntegration: Bool = PlayerIntegration.isOn,
        now: @escaping () -> Double = CACurrentMediaTime
    ) {
        (self.listener, self.recorder, self.store, self.learner) = (listener, recorder, store, learner)
        (self.defaults, self.now) = (defaults, now)
        isAvailable = playerIntegration
        isOn = defaults.bool(forKey: Self.key)
    }

    // MARK: - On and off

    /// Whether it may remember anything.
    var remembers: Bool { isAvailable && isOn }

    /// From now on it looks by itself while the switch is on.
    func start() {
        hasStarted = true
        follow()
        guard isAvailable else { return }
        Task {
            // There is nothing, unless the app was stopped in the middle of forgetting.
            if !isOn { await Self.forget(store) } else { count = await Self.count(store) }
        }
    }

    private func follow() {
        looking?.cancel()
        looking = nil
        guard hasStarted, remembers else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled, let self {
                look()
                try? await Task.sleep(for: .seconds(0.5), tolerance: .seconds(0.1))
            }
        }
    }

    /// The answer to the offer in the badge.
    func answer(_ yes: Bool) {
        settleOffer()
        if yes { isOn = true }
    }

    private func settleOffer() {
        isAsking = false
        defaults.set(true, forKey: Self.offeredKey)
    }

    /// The offer is on the screen, which it isn't while the badge is faded out. Whoever lets it be has been asked once, and
    /// that was it.
    func offerIsSeen() {
        if isAsking { defaults.set(true, forKey: Self.offeredKey) }
    }

    /// When this returns, there is no file, no sound in memory and nothing that is being analyzed, and nothing that is on
    /// its way can bring any of it back.
    func forget() {
        rest()
        store.forget()
        count = 0
    }

    /// Lets go of everything but the files.
    private func rest() {
        isListening = false
        timeline = TrackOnTimeline()
        recorder.drop()
        stopLearning()
        startOver(at: now())
        rebuilding?.cancel()
        rebuilding = nil
        store.rest()
        following?.cancel()
        following = nil
    }

    @concurrent private nonisolated static func forget(_ store: SongStore) async { store.forget() }
    @concurrent private nonisolated static func count(_ store: SongStore) async -> Int { store.recount() }

    // MARK: - What goes on

    /// A Player has said something.
    func hear(_ report: PlayerReport, from player: MediaPlayer) {
        guard isAvailable else { return }
        // If this is a pause, the map is put aside in a moment.
        noteTimeline(at: report.time)
        let around = listen(at: report.time)
        take(word.hear(report, from: player.id, asked: around.place), amid: around, at: report.time)
    }

    /// Looks how things are, twice a second, and whenever something has changed that it can't wait for.
    func look() {
        let time = now()
        let around = listen(at: time)
        guard isListening else { return }
        if let place = around.place {
            take(word.hear(position: place.position, at: place.time), amid: around, at: time)
        }
        if let learning, time - learning.since > Self.patience { stopLearning() }
        keepCatalog()
        lookUp(at: time)
        noteTimeline(at: time)
    }

    /// Whether it may listen, as of now.
    @discardableResult
    private func listen(at time: Double) -> Surroundings {
        let around = surroundings()
        let may = remembers && around.hearsOnlyPlayers && !listener.isResting
        guard may != isListening else { return around }
        guard may else {
            rest()
            return around
        }
        isListening = true
        startOver(at: time)
        following = Task { [followPosition] in await followPosition() }
        return around
    }

    private func take(_ news: PlayersWord.News, amid around: Surroundings, at time: Double) {
        if let ended = news.ended, isFit(ended) {
            if let recording = recorder.finish(at: time) { learn(recording, at: time) }
            offer(amid: around)
        }
        if news.isElsewhere { startOver(at: time) }
        if news.isElsewhere || word.play == nil { recorder.drop() }
        if let began = news.began {
            heardTheStart = around.hearsSystemAudio
            if isListening, isFit(began), let length = began.length {
                recorder.begin(at: time, length: length)
            }
        }
    }

    private func isFit(_ play: PlayersWord.Play) -> Bool {
        play.length.map { (Self.shortest...TrackRecorder.longest).contains($0) } ?? false
    }

    /// Nothing has been recorded for this. That the Track was played whole is what the Player says.
    private func offer(amid around: Surroundings) {
        guard !isOn, !defaults.bool(forKey: Self.offeredKey), heardTheStart, around.hearsSystemAudio,
            !listener.isResting
        else { return }
        isAsking = true
    }

    /// The music goes on somewhere else, or it is other music. What was known about the place is worth nothing now.
    private func startOver(at time: Double) {
        (since, song, lastLookup) = (time, listener.state.song, -.infinity)
        recognizer.startOver()
        lookingUp?.cancel()
        lookingUp = nil
        if current != nil {
            current = nil
            listener.putMapAside()
        }
    }

    // MARK: - The timeline

    /// The map of the Track that a Player has on and where in it the music is that is heard, for as long as somebody knows.
    /// `track` is what the badge shows, `asked` what the Player said about its position when it was last asked, and `way`
    /// how long the sound takes to the ear.
    func songOnTimeline(
        at time: Double, track: NowPlayingTrack?, asked: PlayerPosition?, way: Double
    ) -> (map: SongMap, position: Double)? {
        guard isListening else { return nil }
        let word = track.map { track in
            TrackOnTimeline.Word(
                names: track.names, isPlaying: track.isPlaying,
                position: track.isPlaying ? word.position(at: time) : asked?.seconds,
                time: asked?.readAt ?? time)
        }
        return timeline.look(at: time, known: known(at: time), word: word, way: way)
    }

    /// The song that the canvas goes by, if it does. A map that has broken its promise goes from the timeline as well. Its
    /// Drops aren't in this song, and until it is recognized again, or learned anew, it would go on showing them.
    private func known(at time: Double) -> KnownSong? {
        guard current != nil else { return nil }
        if listener.song?.standing == .refuted { timeline = TrackOnTimeline() }
        return listener.state(at: time).known
    }

    /// Whoever pauses the music with the pods faded wants to find the timeline there, although nobody has asked for it.
    private func noteTimeline(at time: Double) {
        guard isListening, let known = known(at: time), let names = word.names else { return }
        _ = timeline.look(at: time, known: known, word: .init(names: names, isPlaying: true, time: time))
    }

    /// Which song the canvas goes by, for a jump that the app makes itself.
    struct Bearings: Sendable {
        fileprivate let song: UUID
        fileprivate let map: SongMap
        /// How far the sound is ahead of what the Player says, in seconds. It is mostly behind, by what the way to the
        /// speakers takes.
        fileprivate let ahead: Double
    }

    /// Nil unless the canvas goes by a map that is trusted. Ask before the jump: while it is under way, `look` can
    /// already have seen it and put the map aside.
    var bearings: Bearings? {
        let time = now()
        guard let current, let known = listener.song, known.standing == .trusted else { return nil }
        let ahead = word.position(at: time).map { known.position(at: time) - $0 } ?? 0
        // More than that, and one of the two is wrong.
        return Bearings(song: current, map: known.map, ahead: abs(ahead) <= PlayersWord.tolerance ? ahead : 0)
    }

    /// The app itself has sent the Player to another place in the same Track. So nobody has to find out anew which song
    /// it is, and the canvas goes on from there at once. The next lookups and Readings still have to agree.
    func playerHasJumped(_ player: MediaPlayer, to answer: PlayerPosition, with bearings: Bearings?) {
        guard isListening else { return }
        let place = SongPlace(position: answer.seconds, time: answer.readAt)
        timeline.go(to: place)
        guard answer.isPlaying else { return word.hasMoved(player.id, to: place) }
        // Or the map would be put aside.
        if bearings != nil { current = nil }
        take(word.hear(position: place.position, at: place.time), amid: surroundings(), at: place.time)
        // It may have been too short a way for that to be news. The last few seconds of sound are from elsewhere all the
        // same.
        startOver(at: place.time)
        guard let bearings else { return }
        recorder.drop()
        listener.know(
            bearings.map, at: SongPlace(position: place.position + bearings.ahead, time: place.time))
        current = bearings.song
    }

    // MARK: - Learning

    private func learn(_ recording: Recording, at time: Double) {
        // The one before is still not done. There is no room for two.
        stopLearning()
        let task = Task { [learner, store, ticket = store.ticket] in
            await Self.learn(recording, with: learner, into: store, ticket: ticket)
            guard !Task.isCancelled else { return }
            learning = nil
            keepCatalog()
        }
        learning = (recording, time, task)
    }

    private func stopLearning() {
        learning?.task.cancel()
        // Whatever still has it in its hands has nothing.
        learning?.recording.erase()
        learning = nil
    }

    @concurrent private nonisolated static func learn(
        _ recording: Recording, with learner: SongLearner, into store: SongStore, ticket: SongStore.Ticket
    ) async {
        defer { recording.erase() }
        // Now and then a song that is remembered isn't recognized while it plays.
        if let song = await find(recording, in: store) { return store.touch(song) }
        guard let song = await learner.learn(recording), !Task.isCancelled else { return }
        store.add(song, with: ticket)
    }

    /// Whether it is one of the remembered ones. Two of three places in it have to say so.
    private nonisolated static func find(_ recording: Recording, in store: SongStore) async -> UUID? {
        var found: [UUID] = []
        for place in [0.25, 0.5, 0.75] {
            guard let window = recording.window(from: place * recording.length, lookup) else { continue }
            let song = (try? await store.look(for: window))?.lazy.map(\.song).first {
                SongRecognizer.isTheLength(store.length(of: $0), of: recording.length)
            }
            guard let song else { continue }
            if found.contains(song) { return song }
            found.append(song)
        }
        return nil
    }

    /// Sees to it that every song that is here can be found.
    private func keepCatalog() {
        guard isListening, rebuilding == nil, !store.isUpToDate else { return }
        rebuilding = Task { [store] in
            await store.rebuild()
            guard !Task.isCancelled else { return }
            rebuilding = nil
            count = store.count
        }
    }

    // MARK: - Recognizing

    private func lookUp(at time: Double) {
        let heard = listener.heard(at: time)
        // It was silent for so long that the listener has begun another song.
        if heard.song != song { startOver(at: time) }
        // Twice a second somebody comes by, so it would be half a second late every time if it was strict.
        let enough = Self.lookup - 0.25
        guard lookingUp == nil, store.count > 0, word.playing < 2, heard.silence < 1,
            heard.length >= Self.lookup, time - since >= Self.lookup, time - lastLookup >= enough
        else { return }
        lastLookup = time
        lookingUp = Task { [listener, store, since] in
            let found = await Self.lookUp(listener, in: store, since: since)
            guard !Task.isCancelled else { return }
            if let found, let place = take(found.sightings, at: found.time), let map = found.maps[place.song]
            {
                know(map, at: place)
            }
            lookingUp = nil
        }
    }

    /// What a lookup has found, with the maps of those songs, and when its sound ended.
    private struct Found: Sendable {
        var sightings: [Sighting]
        var maps: [UUID: SongMap] = [:]
        var time: Double
    }

    /// Off the main thread, because it works out a signature and reads maps. Nil if there isn't enough sound since the
    /// music went somewhere else.
    @concurrent private nonisolated static func lookUp(
        _ listener: SongListener, in store: SongStore, since: Double
    ) async -> Found? {
        let sound = listener.latest(lookup).sound
        guard sound.start >= since - 0.05, sound.end - sound.start >= lookup - 0.05 else { return nil }
        // An error is as good as not knowing it.
        var found = Found(sightings: (try? await store.look(for: sound)) ?? [], time: sound.end)
        for (index, sighting) in found.sightings.enumerated() {
            guard let map = store.map(of: sighting.song) else { continue }
            found.maps[sighting.song] = map
            let place = SongPlace(position: sighting.position, time: sound.end)
            found.sightings[index].hasTheBeat = listener.hold(map, at: place, since: since) == .fits
        }
        return found
    }

    /// `time` is when the sound of the lookup ended.
    private func take(_ sightings: [Sighting], at time: Double) -> Sighting? {
        // The listener has let go of the map by itself.
        let known = listener.song
        if known == nil { current = nil }
        let now = SongRecognizer.Situation(
            position: word.position(at: time), length: word.length,
            current: current.flatMap { song in known.map { (song, $0.position(at: time)) } })
        return recognizer.take(sightings, amid: now) { store.length(of: $0) }
    }

    /// This is the song, and that is where the music is.
    private func know(_ map: SongMap, at place: Sighting) {
        if current == place.song, let known = listener.song, known.standing == .refuted,
            abs(known.position(at: place.time) - place.position) < 0.2
        {
            // It is the right place, and still one of the Drops didn't come. So it is the map that is wrong. It goes, and
            // the song is learned anew the next time.
            store.remove(place.song)
            count = store.count
            timeline = TrackOnTimeline()
            return startOver(at: now())
        }
        listener.know(map, at: SongPlace(position: place.position, time: place.time))
        if current != place.song { store.touch(place.song) }
        current = place.song
        // Another version of it can still be learned.
        guard SongRecognizer.isTheLength(map.length, of: word.length) else { return }
        recorder.drop()
        // Somebody has gone somewhere else in the Track, and the Player hasn't said so.
        if surroundings().place == nil { word.correct(place.position, at: place.time) }
    }
}

#endif
