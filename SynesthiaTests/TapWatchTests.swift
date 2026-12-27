import Testing

@testable import Synesthia

/// What is made of a tap that hears nothing. macOS never says that the permission is
/// missing, so getting this wrong means a card over the canvas that asks for something
/// the user has long since given, or an empty canvas and no word about why.
@MainActor
struct TapWatchTests {
    private typealias Surroundings = TapWatch.Surroundings

    /// Two seconds from one look to the next, as in `SystemAudioTap.keepWatch`, with a
    /// tap that hears nothing at any of them. Returns what it came to and after how many
    /// seconds.
    private func listen(
        for seconds: Int, with watch: inout TapWatch, amid surroundings: Surroundings,
        from start: ContinuousClock.Instant = .now
    ) -> [(second: Int, step: TapWatch.Step)] {
        stride(from: 0, to: seconds, by: 2).compactMap { second in
            let now = start + .seconds(second)
            watch.note(playerIsPlaying: surroundings.playerIsPlaying, at: now)
            guard watch.isUndecided else { return nil }
            let step = watch.hearsNothing(amid: surroundings, at: now)
            if step == .replaceTap { watch.startOnNewTap() }
            return step == .wait ? nil : (second, step)
        }
    }

    private let everything = SystemAudioScope.everything.request
    private let players = SystemAudioScope.players.request
    private let browser = "com.google.Chrome"
    private let spotify = MediaPlayer.spotify.bundleID

    // MARK: - Only Music and Spotify

    /// A browser, a call and a game can go on for as long as they like. This tap leaves
    /// them out, so its silence says nothing. A Player that says it is playing makes no
    /// difference as long as it doesn't have the speakers: it may be playing on a phone.
    @Test(arguments: [false, true], [false, true])
    func othersPlayingNeverMeansAMissingPermissionToATapForThePlayers(
        othersArePlaying: Bool, playerIsPlaying: Bool
    ) {
        let surroundings = Surroundings(
            request: players, appsPlaying: othersArePlaying ? [browser, ""] : [],
            playerIsPlaying: playerIsPlaying)
        var watch = TapWatch()
        #expect(listen(for: 3600, with: &watch, amid: surroundings).isEmpty)
        for hasEverHeard in [false, true] {
            #expect(!surroundings.silenceMeansNoPermission(hasEverHeard: hasEverHeard))
        }
    }

    /// Once one of the two has the speakers and says that it is playing, silence does mean
    /// that, whether another app plays as well or not.
    @Test(arguments: [false, true])
    func aPlayerThatIsNotHeardMeansAMissingPermission(othersArePlaying: Bool) {
        let surroundings = Surroundings(
            request: players, appsPlaying: othersArePlaying ? [browser, spotify] : [spotify],
            playerIsPlaying: true)
        var watch = TapWatch()
        let steps = listen(for: 60, with: &watch, amid: surroundings).map(\.step)
        #expect(steps == [.replaceTap, .report(.silence(surroundings))])
        for hasEverHeard in [false, true] {
            #expect(surroundings.silenceMeansNoPermission(hasEverHeard: hasEverHeard))
        }
    }

    /// A paused Player can keep the speakers for a while.
    @Test func aPlayerThatDoesNotSayItIsPlayingIsNotMissed() {
        let surroundings = Surroundings(request: players, appsPlaying: [spotify], playerIsPlaying: false)
        var watch = TapWatch()
        #expect(listen(for: 3600, with: &watch, amid: surroundings).isEmpty)
        #expect(!surroundings.silenceMeansNoPermission(hasEverHeard: false))
    }

    /// A Player says that it is playing before its sound gets here. After an hour of
    /// silence that must not cost the beginning of the song, which is what a new tap
    /// would do.
    @Test func aPlayerThatHasJustStartedGetsAMoment() {
        let start = ContinuousClock.now
        var watch = TapWatch()
        var surroundings = Surroundings(request: players, appsPlaying: [spotify], playerIsPlaying: false)
        #expect(listen(for: 3600, with: &watch, amid: surroundings, from: start).isEmpty)
        surroundings.playerIsPlaying = true
        let first = listen(for: 60, with: &watch, amid: surroundings, from: start + .seconds(3600)).first
        #expect(first?.step == .replaceTap)
        #expect((first?.second ?? 0) >= 4)
    }

    // MARK: - Everything

    /// Any app will do here. But once something has been heard the permission was there,
    /// and an app that holds the speakers and plays silence is likelier than its loss.
    @Test func aTapForEverythingGoesByWhoeverHasTheSpeakers() {
        var surroundings = Surroundings(request: everything, appsPlaying: [browser], playerIsPlaying: false)
        var watch = TapWatch()
        let steps = listen(for: 60, with: &watch, amid: surroundings).map(\.step)
        #expect(steps == [.replaceTap, .report(.silence(surroundings))])
        #expect(surroundings.silenceMeansNoPermission(hasEverHeard: false))
        #expect(!surroundings.silenceMeansNoPermission(hasEverHeard: true))
        surroundings.playerIsPlaying = true
        #expect(surroundings.silenceMeansNoPermission(hasEverHeard: true))
    }

    @Test(arguments: [[], ["com.apple.CoreSpeech"]])
    func aQuietMacMeansNothing(appsPlaying: [String]) {
        let surroundings = Surroundings(
            request: everything, appsPlaying: appsPlaying, playerIsPlaying: false)
        var watch = TapWatch()
        #expect(listen(for: 3600, with: &watch, amid: surroundings).isEmpty)
        #expect(!surroundings.silenceMeansNoPermission(hasEverHeard: false))
    }

    // MARK: - Saying it once

    @Test func soundIsReportedOnceAndAgainAfterSilence() {
        let surroundings = Surroundings(request: everything, appsPlaying: [browser], playerIsPlaying: false)
        var watch = TapWatch()
        #expect(watch.hearsSound() == .report(.sound))
        #expect(watch.hearsSound() == .wait)
        #expect(listen(for: 60, with: &watch, amid: surroundings).count == 2)
        #expect(watch.hearsSound() == .report(.sound))
    }

    /// An app that plays silence can do so for days. The tap isn't replaced over and
    /// over for it, only when something has happened.
    @Test func aSilentTapIsOnlyReplacedAgainAfterASecondLook() {
        let surroundings = Surroundings(request: everything, appsPlaying: [browser], playerIsPlaying: false)
        var watch = TapWatch()
        #expect(listen(for: 3600, with: &watch, amid: surroundings).count == 2)
        #expect(listen(for: 3600, with: &watch, amid: surroundings).isEmpty)
        watch.lookAgain()
        #expect(listen(for: 60, with: &watch, amid: surroundings).first?.step == .replaceTap)
    }
}
