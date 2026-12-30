import AppKit
import Testing

@testable import Synesthia

/// Whether Synesthia can talk to every Player it says it can.
///
/// **Don't wrap this file or the other tests of Player Control in
/// `#if MUSIC_APP_SOURCE`.** They would compile to nothing and pass if the test target ever
/// lost the condition, because it has conditions of its own. Outside an `#if` they run
/// whatever it defines, and stop compiling if the app loses the condition.
/// `theTestsAreBuiltWithTheAppsCondition` fails when the test target has lost it.
struct PlayerDialectTests {
    private nonisolated static let scriptable = MediaPlayer.all.filter(\.isScriptable)

    /// Spelled out once more, because a code with a typo in it is still a code.
    private static let expected: [MediaPlayer.ID: [PlayerCommand: String]] = [
        "music": [
            .playPause: "hook PlPs", .nextTrack: "hook Next", .previousTrack: "hook Prev",
            .state: "get pPlS", .position: "get pPos", .jump: "set pPos to 61.25",
            .title: "get pnam of pTrk", .artist: "get pArt of pTrk", .album: "get pAlb of pTrk",
            .identity: "get pPIS of pTrk", .cover: "get pRaw of cArt 1 of pTrk",
        ],
        "spotify": [
            .playPause: "spfy PlPs", .nextTrack: "spfy Next", .previousTrack: "spfy Prev",
            .state: "get pPlS", .position: "get pPos", .jump: "set pPos to 61.25",
            .title: "get pnam of pTrk", .artist: "get pArt of pTrk", .album: "get pAlb of pTrk",
            .identity: "get ID   of pTrk", .cover: "get aUrl of pTrk",
        ],
    ]

    /// The guard for #23. A Player with `isScriptable` and no row in `PlayerDialect`, or a
    /// command without an entry above, fails here and not for somebody who presses Next.
    @Test(arguments: scriptable, PlayerCommand.allCases)
    func everyScriptablePlayerUnderstandsEveryCommand(player: MediaPlayer, command: PlayerCommand) throws {
        let dialect = try #require(
            PlayerDialect.of(player), "\(player.name) is scriptable and has no row in PlayerDialect")
        let event = dialect.event(command, to: player, value: 61.25)
        #expect(MadeUpPlayers.player(of: event) == player.id)
        #expect(Self.spelledOut(event) == Self.expected[player.id]?[command])
    }

    /// So that a test that somebody does put in an `#if` can't vanish without a word.
    @Test func theTestsAreBuiltWithTheAppsCondition() {
        #if !MUSIC_APP_SOURCE
        Issue.record(
            "set the same SWIFT_ACTIVE_COMPILATION_CONDITIONS for SynesthiaTests as for the app")
        #endif
    }

    @Test func thereIsSomethingToTest() {
        #expect(Self.scriptable.map(\.id) == ["music", "spotify"])
    }

    /// Music hands over the picture and has a second way to do it. Spotify has a link and
    /// nothing else, so there is no cover without going to its server.
    @Test func onlyMusicHandsOverItsCovers() {
        #expect(PlayerDialect.of(.music)?.cover == .picture(["pRaw", "pPCT"]))
        #expect(PlayerDialect.of(.spotify)?.cover == .link("aUrl"))
    }

    /// Looks the codes up in the dictionary of the Music app on this Mac. Spotify's can't be
    /// checked like this, because it isn't on every Mac.
    @Test func musicsOwnDictionaryHasTheCodes() throws {
        let path = "/System/Applications/Music.app/Contents/Resources/com.apple.Music.sdef"
        let dictionary = try String(contentsOfFile: path, encoding: .utf8)
        for (name, code) in [
            ("playpause", "hookPlPs"), ("next track", "hookNext"), ("previous track", "hookPrev"),
            ("current track", "pTrk"), ("player state", "pPlS"), ("player position", "pPos"),
            ("name", "pnam"), ("artist", "pArt"), ("album", "pAlb"), ("persistent ID", "pPIS"),
            ("artwork", "cArt"), ("raw data", "pRaw"), ("data", "pPCT"),
            ("playing", "kPSP"), ("paused", "kPSp"), ("stopped", "kPSS"), ("fast forwarding", "kPSF"),
            ("rewinding", "kPSR"),
        ] {
            #expect(dictionary.contains("name=\"\(name)\" code=\"\(code)\""), "\(name)")
        }
        // The access groups that local builds ask for, and what each of them opens.
        for group in ["com.apple.Music.playback", "com.apple.Music.library.read"] {
            #expect(dictionary.contains("<access-group identifier=\"\(group)\""), "\(group)")
        }
    }

    // MARK: - Reading answers

    /// Music's scripting and its broadcast spell the same id differently. These two are one
    /// song, and the second is in `NowPlayingTests` as it was captured.
    @Test func anIDReadsLikeTheOneInTheBroadcast() throws {
        let music = try #require(PlayerDialect.of(.music))
        #expect(music.identity(NSAppleEventDescriptor(string: "3D8BE099537BFE4F")) == "4434885207211638351")
        // Half of all ids are negative in the broadcast.
        #expect(music.identity(NSAppleEventDescriptor(string: "FFFFFFFFFFFFFFFE")) == "-2")
        let spotify = try #require(PlayerDialect.of(.spotify))
        #expect(spotify.identity(NSAppleEventDescriptor(string: "spotify:track:1")) == "spotify:track:1")
    }

    @Test func statesAreReadFromTheirCodes() {
        func state(_ code: ScriptingCode) -> PlayerState? {
            PlayerDialect.state(NSAppleEventDescriptor(enumCode: code.value))
        }
        #expect(state("kPSP") == .playing)
        #expect(state("kPSp") == .paused)
        #expect(state("kPSS") == .stopped)
        #expect(state("kPSF") == .playing)
        #expect(state("what") == nil)
    }

    /// `missing value` is what a Player says when nothing is on. It must not become a song
    /// called "msng", or second 0.
    @Test func missingValuesAreNothing() {
        let missing = NSAppleEventDescriptor(typeCode: ScriptingCode("msng").value)
        #expect(PlayerDialect.text(missing) == nil)
        #expect(PlayerDialect.number(missing) == nil)
        #expect(PlayerDialect.number(NSAppleEventDescriptor(int32: 12)) == 12)
        #expect(PlayerDialect.number(NSAppleEventDescriptor(double: 12.5)) == 12.5)
    }

    // MARK: -

    /// An event as somebody would read it out of a dictionary.
    private static func spelledOut(_ event: NSAppleEventDescriptor) -> String {
        let suite = MadeUpPlayers.spelled(event.eventClass)
        let id = MadeUpPlayers.spelled(event.eventID)
        guard suite == "core" else { return "\(suite) \(id)" }
        let object = event.paramDescriptor(forKeyword: keyDirectObject)!
        guard id == "setd" else { return "get " + spelledOut(object: object) }
        let value = event.paramDescriptor(forKeyword: AEKeyword(keyAEData))!
        return "set \(spelledOut(object: object)) to \(value.doubleValue)"
    }

    private static func spelledOut(object: NSAppleEventDescriptor) -> String {
        guard object.descriptorType == typeObjectSpecifier else { return "?" }
        let key = object.forKeyword(AEKeyword(keyAEKeyData))!
        let type = object.forKeyword(AEKeyword(keyAEDesiredClass))!.typeCodeValue
        let container = object.forKeyword(AEKeyword(keyAEContainer))!
        let name =
            MadeUpPlayers.spelled(type) == "prop"
            ? MadeUpPlayers.spelled(key.typeCodeValue) : "\(MadeUpPlayers.spelled(type)) \(key.int32Value)"
        // Nothing around it but the app.
        return container.descriptorType == typeNull ? name : "\(name) of \(spelledOut(object: container))"
    }
}
