import AppKit
import Foundation
import Testing

@testable import Synesthia

/// Whatever comes up without anybody going there is said to somebody who uses VoiceOver: every error, every banner and the
/// card for a missing permission (`nothing-is-announced`), and in the gallery which picture the keys are about
/// (`gallery-cursor-is-silent`). These read what the app hands to macOS.
struct SaidAloudTests {
    /// Everything that can go wrong, from what a user does until the words are there.
    enum Trouble: CaseIterable {
        case unreadableFile, emptyFile, fileIsGone, fileCantPlay
        case speakersGoAway, speakersAreGoneAtAStart, speakersAreGoneAtAStartOver
        case microphoneGoesAway, microphoneBreaks, microphoneRefused
        case tapBreaks, tapHearsNothing, coreAudioDoesntAnswer
        case playerRefuses, playerIsGone

        var source: AudioSourceKind {
            switch self {
            case .unreadableFile, .emptyFile, .fileIsGone, .fileCantPlay: .audioFile
            case .microphoneGoesAway, .microphoneBreaks, .microphoneRefused: .inputDevice
            case .tapBreaks, .tapHearsNothing, .playerRefuses, .playerIsGone: .systemAudio
            case .speakersGoAway, .speakersAreGoneAtAStart, .speakersAreGoneAtAStartOver: .demo
            case .coreAudioDoesntAnswer: .demo
            }
        }
    }

    @Test(arguments: Trouble.allCases)
    func whateverComesUpIsSaidOnce(trouble: Trouble) async throws {
        let store = OwnStore(trouble.source)
        let file: URL? =
            switch trouble {
            case .unreadableFile: try store.brokenFile("Song.caf")
            case .emptyFile: try store.emptyFile()
            case .fileCantPlay: try store.file()
            default: nil
            }
        if trouble == .fileIsGone {
            let gone = try store.file()
            LastFile(defaults: store.defaults).keep(gone)
            try FileManager.default.removeItem(at: gone)
        }
        let stage = AppStage(
            store, devices: trouble == .coreAudioDoesntAnswer ? nil : SoundDevices(), files: [file],
            allowsMicrophones: trouble != .microphoneRefused, breaksTaps: trouble == .tapBreaks)
        let app = stage.app
        var permission: PrivacyPermission?

        switch trouble {
        case .unreadableFile, .emptyFile: await app.openFile()
        case .fileIsGone: stage.openWindow()
        case .fileCantPlay:
            stage.file.vanish()
            await app.openFile()
        case .speakersGoAway:
            app.togglePlay()
            await eventually { stage.isOn(.demo) }
            app.source(for: .demo).onStopped?()
        case .speakersAreGoneAtAStart:
            stage.demo.vanish()
            app.togglePlay()
        case .speakersAreGoneAtAStartOver:
            app.togglePlay()
            await eventually { stage.isOn(.demo) }
            app.togglePlay()
            await eventually { !app.isLive }
            stage.demo.vanish()
            app.previousTrack()
        case .microphoneGoesAway:
            app.toggleSource()
            await eventually { stage.isOn(.inputDevice) }
            try #require(stage.microphones.ears.first).change.send()
        case .microphoneBreaks:
            stage.microphones.fail(nil)
            app.toggleSource()
        case .microphoneRefused:
            permission = .microphone
            app.toggleSource()
        case .tapBreaks: app.toggleSource()
        case .tapHearsNothing:
            permission = .systemAudio
            app.toggleSource()
            await eventually { stage.isOn(.systemAudio) }
            let tap = try #require(app.source(for: .systemAudio) as? SystemAudioTap)
            for _ in 0..<2 {
                tap.onHearing?(
                    .silence(
                        .init(
                            request: .allButThisApp, appsPlaying: ["com.apple.Music"], playerIsPlaying: true))
                )
            }
        case .coreAudioDoesntAnswer: app.followHardware(patience: .milliseconds(20))
        case .playerRefuses, .playerIsGone:
            let players = MadeUpPlayers()
            players.change(.music) {
                $0.permission = -1743
                $0.isRunning = trouble == .playerRefuses
            }
            app.remote = PlayerRemote(
                observer: app.nowPlayingObserver, line: players, linkedCovers: nil, defaults: store.defaults,
                limits: PlayerRemoteTests.limits, isRunning: { players.isRunning($0) })
            app.connect(.music)
        }

        await eventually { !stage.said.isEmpty }
        await stage.settle()
        if let permission {
            #expect(app.blockedPermission == permission && app.statusMessage == nil)
            // The words of the pod, and where to go. The rest of the card is there to be read.
            let words =
                permission == .microphone
                ? "No microphone access. Allow Microphone Access in System Settings."
                : "Can't hear your Mac. Allow System Audio Recording in System Settings."
            #expect(stage.said == [.matters(words)])
        } else {
            let message = try #require(app.statusMessage)
            #expect(stage.said == [.matters(message)])
            // What went wrong, and what to do about it (`errors-without-a-next-step`).
            #expect(message.split(separator: ". ").count >= 2 && message.hasSuffix("."), "\(message)")
        }
    }

    /// Nobody has to put a banner away, so whoever can't see it hears of it when it comes, or never.
    @Test func aBannerGoesByItself() async throws {
        let store = OwnStore()
        let broken = try store.brokenFile()
        var said: [Announcement] = []
        let app = AppState.madeUp(
            store.defaults, announce: { said.append($0) }, bannerStays: .milliseconds(20),
            pickFile: { broken })
        await app.openFile()
        await eventually { app.statusMessage == nil }
        #expect(said.count == 1)
    }

    /// The one place that puts a banner up is the one that says it.
    @Test func nobodyPutsUpABannerInSilence() throws {
        let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/AppState.swift")
        let lines = try String(contentsOf: app, encoding: .utf8).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let puts = lines.filter { $0.contains("statusMessage = ") && !$0.contains("statusMessage = nil") }
        #expect(puts == ["statusMessage = message"])
        // That one, the card, and the welcome sheet, which lies over the banner.
        #expect(lines.filter { $0.contains("announce(.matters(") }.count == 3)
    }

    // MARK: - The gallery

    private typealias Key = ChromeStage.Key

    /// VoiceOver's own cursor stays where it is while the arrow keys move the gallery's, and F, H and Return are about that
    /// one.
    @Test func theGallerySaysWhereTheKeysAre() async throws {
        let store = OwnStore(.demo, ["director": true])
        let stage = AppStage(store)
        let chrome = ChromeStage(stage.app)
        chrome.chrome.panel = .gallery
        await eventually { chrome.hasFocus }
        let names = VisualizerRegistry.shared.all.map(\.name)
        #expect(stage.said.isEmpty)
        for key in [Key.right, "f", "f", "h", "h", Key.enter, Key.left, Key.up, Key.right] {
            try await chrome.press(key)
        }
        #expect(
            stage.said
                == [
                    names[1], "\(names[1]), Favorite", names[1], "\(names[1]), Hidden", names[1],
                    "\(names[1]), On",
                    // The first row has nothing above it, so nothing has moved and nothing is said.
                    names[0], "\(names[1]), On",
                ].map { .passing($0) })
        // And the last one closes it, which VoiceOver hears of by itself.
        try await chrome.press(Key.enter)
        #expect(chrome.chrome.panel == nil && stage.said.count == 8)
    }
}
