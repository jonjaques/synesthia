// Only local builds ask Shazam, so this isn't in an app that ships at all.
// docs/adr/0005-player-integration-in-local-builds.md says why.
#if PLAYER_INTEGRATION

import Foundation
import Observation
import QuartzCore
import SwiftUI
import os

/// When to ask Shazam, and what becomes of its answers.
///
/// It is told everything, the time as well, and does nothing but decide. All times are host time, in seconds.
///
/// A name belongs to one song, as `SongListener` counts them, and to a time in which nobody else knows better. When
/// either ends, everything starts over: the name goes, and an answer that is still under way is for a question that
/// nobody asks any more. Every question has a number, so that an answer can come too late.
nonisolated struct NameSearch: Sendable {
    /// Where the sound comes from, and who else could say what it is.
    struct Surroundings: Sendable {
        var source: AudioSourceKind
        /// System audio, and nothing else in it than Music and Spotify.
        var hearsOnlyPlayers = false
        /// Any Player on this Mac, whatever the Source.
        var playerIsPlaying = false

        /// Whether nobody but Shazam could know what is playing.
        fileprivate var isForShazam: Bool {
            switch source {
            case .inputDevice: !playerIsPlaying
            case .systemAudio: !playerIsPlaying && !hearsOnlyPlayers
            case .audioFile, .demo: false
            }
        }
    }

    /// Everything that has a say in whether to ask.
    struct Situation: Sendable {
        /// `PlayerIntegration.isOn`. Without it a local build behaves like one that ships.
        var playerIntegration = true
        /// The switch in Settings.
        var isSwitchedOn = true
        var surroundings: Surroundings
        /// Nobody can see the badge.
        var isResting = false
        var heard: SongListener.Heard
    }

    struct Question: Sendable, Equatable {
        /// The song that it is about.
        var song: Int
        fileprivate var number: Int
    }

    enum Answer: Sendable, Equatable {
        case song(SongName)
        /// Shazam doesn't know this sound.
        case unknown
        /// Shazam didn't get to say, for want of a network or of its permission.
        case nothing
    }

    /// How often to ask about a song that Shazam doesn't recognize. An intro or somebody talking over it is
    /// different half a minute later.
    static let tries = 3
    static let betweenTries = 30.0
    /// How long an answer is good for. The next song can follow without a silence. Nothing but the first three tries
    /// ever comes sooner after a question than this.
    static let pause = 180.0
    /// From so many seconds of silence on, there is nothing to ask about.
    private static let silence = 1.0

    /// What the song is called, as far as anybody knows.
    private(set) var name: SongName?

    /// Nil while Shazam isn't the one to ask.
    private var song: Int?
    private var heard = SongListener.Heard()
    /// Since when there has been something to ask about without a break. A question is only about sound from after
    /// that. What was heard before the switch was turned on doesn't go out, and neither does the end of what a Player
    /// has just been playing.
    private var clearSince: Double?
    /// Since when nobody has been able to see the badge.
    private var restingSince: Double?
    /// The number of the last question. It goes on when everything else starts over.
    private var questions = 0
    /// The last question whose answer doesn't matter any more, and neither does that of any before it. Shazam has
    /// answered it, or it was about another song.
    private var settled = 0
    /// Questions since the last name.
    private var asked = 0
    /// How many times in a row Shazam has said that it doesn't know the sound.
    private var misses = 0
    private var lastQuestion = -Double.infinity
    private var lastName = -Double.infinity
    /// When the Beat Clock last found another beat.
    private var lastBeat = -Double.infinity

    /// Tells it how things are, about once a second.
    mutating func see(_ now: Situation, at time: Double) {
        let isForShazam = now.playerIntegration && now.isSwitchedOn && now.surroundings.isForShazam
        let song = isForShazam ? now.heard.song : nil
        // The radio has gone on for longer than an answer is good for, and nobody could ask.
        let hasRestedForLong = restingSince.map { time - $0 >= Self.pause } ?? false
        if song != self.song || hasRestedForLong {
            let questions = questions
            self = NameSearch()
            (self.questions, settled, self.song) = (questions, questions, song)
        }
        if now.heard.grids != heard.grids { lastBeat = time }
        heard = now.heard
        restingSince = now.isResting ? restingSince ?? time : nil
        let isClear = song != nil && !now.isResting && heard.silence < Self.silence
        clearSince = isClear ? clearSince ?? time : nil
    }

    /// Something to ask, if it is time. Whoever calls this has to ask it. `seconds` is how much sound goes into one.
    mutating func question(about seconds: Double, at time: Double) -> Question? {
        guard let song, let clearSince, time - clearSince >= seconds, heard.length >= seconds,
            isDue(about: seconds, at: time)
        else { return nil }
        asked += 1
        questions += 1
        lastQuestion = time
        return Question(song: song, number: questions)
    }

    private func isDue(about seconds: Double, at time: Double) -> Bool {
        switch asked {
        case 0: time - lastName >= Self.pause
        case ..<Self.tries: time - lastQuestion >= Self.betweenTries
        // On the radio or a record the next song comes without a silence that is long enough to count as the end of this
        // one. But the Beat Clock finds another beat then. If Shazam has said three times that it doesn't know this one,
        // that is worth one question, once all the sound in it is from after that. Errors aren't worth any.
        default:
            misses >= Self.tries && lastBeat >= lastQuestion && time - lastBeat >= seconds
                && time - lastQuestion >= Self.pause
        }
    }

    /// Answers can come in another order than the questions. The one to the latest question counts, because that is
    /// about what is playing now.
    mutating func take(_ answer: Answer, to question: Question, at time: Double) {
        guard question.number > settled else { return }
        switch answer {
        case .song(let name):
            self.name = name
            (asked, misses, lastName) = (0, 0, time)
        case .unknown:
            misses += 1
            // It was another song by then.
            if misses >= Self.tries { name = nil }
        case .nothing:
            misses = 0
            // An earlier question can still be answered.
            return
        }
        settled = question.number
    }
}

/// Finds out what is playing when no Player says so, for whoever has turned that on.
///
/// Shazam gets a question twelve seconds into a song, and two more if no name comes back. Once there is one, it is
/// asked again every three minutes. If it has said three times that it doesn't know the song, it gets one more question
/// whenever the Beat Clock finds another beat, no closer together than those (`NameSearch`). While the switch is off,
/// nothing is asked. Nothing about the song is written anywhere, and that goes for the log too.
@Observable
final class SongNames {
    /// The switch in Settings, "Ask Shazam for Names".
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: Self.key)
            (isUnanswered, latest) = (false, nil)
            look()
            follow()
        }
    }
    /// What is playing. It goes when the song ends.
    private(set) var name: SongName?
    /// Whether the last question never got to Shazam or was turned down. Settings says so. There is no banner, because
    /// a missing name isn't worth one.
    private(set) var isUnanswered = false
    /// Whether to show the switch at all. `PlayerIntegration.isOn`.
    let isOffered: Bool
    /// Whether a fingerprint may go out.
    var asks: Bool { isOffered && isOn }
    /// Whether it looks once a second. Tests ask, because the app around them must not.
    var isLooking: Bool { looking != nil }

    /// Set by whoever knows. Until then nothing is asked.
    @ObservationIgnored var surroundings: () -> NameSearch.Surroundings = { .init(source: .demo) }

    @ObservationIgnored private var search = NameSearch()
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// The last one asked. What becomes of an earlier one that takes longer is no news.
    @ObservationIgnored private var latest: NameSearch.Question?
    @ObservationIgnored private var loggedProblem: String?
    /// As much as the catalog takes. More would be refused, and there is never more than `SongListener` holds.
    @ObservationIgnored private lazy var seconds = min(
        catalog.longest, Double(SongSound.capacity) / SongSound.rate)

    private let listener: SongListener
    private let catalog: any SongCatalog
    private let defaults: UserDefaults
    private let now: () -> Double
    private let log = Logger(subsystem: "com.jonjaques.Synesthia", category: "song-names")
    private static let key = "asksShazam"

    init(
        listener: SongListener, catalog: any SongCatalog = ShazamCatalog(), defaults: UserDefaults,
        playerIntegration: Bool = PlayerIntegration.isOn, now: @escaping () -> Double = CACurrentMediaTime
    ) {
        self.listener = listener
        self.catalog = catalog
        self.defaults = defaults
        self.now = now
        isOffered = playerIntegration
        isOn = defaults.bool(forKey: Self.key)
    }

    /// From now on it looks once a second while the switch is on.
    func start() {
        hasStarted = true
        follow()
    }

    private func follow() {
        looking?.cancel()
        looking = nil
        guard hasStarted, asks else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled, let self {
                look()
                try? await Task.sleep(for: .seconds(1), tolerance: .seconds(0.2))
            }
        }
    }

    /// Looks whether the name still holds, and whether it is time to ask.
    func look() {
        let time = see()
        guard asks, let question = search.question(about: seconds, at: time) else { return }
        latest = question
        Task {
            var answer = NameSearch.Answer.nothing
            do {
                let said = try await Self.ask(question, about: seconds, of: listener, catalog: catalog)
                guard let said else { return }
                answer = said
            } catch {
                note(error)
            }
            if question == latest { isUnanswered = answer == .nothing }
            // The song may have ended a moment ago, and the answer mustn't get past that.
            let time = see()
            search.take(answer, to: question, at: time)
            publish()
        }
    }

    private func see() -> Double {
        let time = now()
        search.see(
            NameSearch.Situation(
                playerIntegration: isOffered, isSwitchedOn: isOn, surroundings: surroundings(),
                isResting: listener.isResting, heard: listener.heard(at: time)),
            at: time)
        publish()
        return time
    }

    private func publish() {
        if name != search.name { name = search.name }
    }

    /// Off the main thread, because it takes the sound out of the listener and works out its signature. Nil if the song
    /// has ended since, and then nobody was asked.
    @concurrent private nonisolated static func ask(
        _ question: NameSearch.Question, about seconds: Double, of listener: SongListener,
        catalog: any SongCatalog
    ) async throws -> NameSearch.Answer? {
        let (sound, song) = listener.latest(seconds)
        guard song == question.song else { return nil }
        guard let name = try await catalog.name(of: sound) else { return .unknown }
        return .song(name)
    }

    /// Once, until something else is wrong. Only where the error comes from and its number, which is enough to tell a
    /// missing network from an App ID without ShazamKit.
    private func note(_ error: any Error) {
        var (numbers, next) = ([] as [String], error as NSError?)
        while let error = next, numbers.count < 5 {
            numbers.append("\(error.domain) \(error.code)")
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        let problem = numbers.joined(separator: ", ")
        guard problem != loggedProblem else { return }
        loggedProblem = problem
        log.error("no answer from Shazam: \(problem, privacy: .public)")
    }

    /// What the welcome sheet adds while the switch is on. Right above it, it says that nothing is uploaded.
    static let privacyNote: LocalizedStringKey =
        "There is one exception. While Ask Shazam for Names is on in Settings, a fingerprint of a few seconds of the sound goes to Apple. It can't be turned back into sound."
}

/// The switch in Settings. `scripts/check-build.sh` looks for its label to tell whether this file is in an app, so
/// reword both.
struct SongNamesSection: View {
    @Bindable var names: SongNames

    var body: some View {
        Section("Other Music") {
            Toggle(isOn: $names.isOn) {
                Text("Ask Shazam for Names")
                Text(
                    "Finds out what is playing in a browser, on the radio or on a record. For that, a fingerprint of a few seconds of the sound goes to Apple, but not while Music or Spotify says that it is playing. The fingerprint can't be turned back into sound, and Synesthia keeps nothing."
                )
                if names.isOn, names.isUnanswered { Text("Shazam didn't answer the last time.") }
            }
            .toggleStyle(.switch)
        }
    }
}

/// The badge of a song that Shazam has named. A click on it opens the song in Apple Music.
struct SongPageButton<Label: View>: View {
    let info: NowPlayingInfo
    @ViewBuilder let label: Label

    var body: some View {
        if let page = info.page {
            Button {
                openExternal(page)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .help("Show in Apple Music")
            .accessibilityLabel(info.artist.isEmpty ? "\(info.title)" : "\(info.title) by \(info.artist)")
            .accessibilityHint("Opens the song in Apple Music")
        } else {
            label
        }
    }
}

#endif
