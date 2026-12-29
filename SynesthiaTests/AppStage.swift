import AVFAudio
import CoreAudio
import Foundation
import Synchronization

@testable import Synesthia

/// What an app has stored, from one launch to the next, and a folder with files for it to play. Both go with the test.
final class OwnStore {
    let defaults: UserDefaults
    let folder = URL.temporaryDirectory.appending(path: "OwnStore.\(UUID().uuidString)")

    /// Somebody who has answered the welcome sheet a while ago, unless `stored` says something else.
    init(_ kind: AudioSourceKind = .demo, _ stored: [String: Any] = [:]) {
        let usual: [String: Any] = ["sourceKind": kind.rawValue, "hasSeenWelcome": true]
        defaults = OwnDefaults(usual.merging(stored, uniquingKeysWith: { $1 }))
    }

    isolated deinit { try? FileManager.default.removeItem(at: folder) }

    /// 40 seconds of a file without any music in it. With `map` it has a Song Map next to it, as the Demo Track does.
    func file(_ name: String = "Song.caf", map: SongMap? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320_000)!
        buffer.frameLength = 320_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let place = url.deletingPathExtension().appendingPathExtension(SongMapper.suffix)
        try map?.propertyList().write(to: place)
        return url
    }

    /// For 40 seconds with a beat every half second, and a second Section after 20 of them.
    static func map(drops: [Double]) -> SongMap {
        let beats = Array(stride(from: 0.0, to: 40, by: 0.5))
        return SongMap(
            length: 40, beats: beats, bars: Array(stride(from: 0.0, to: 40, by: 2)), sections: [0, 20],
            drops: drops, builds: drops.map { $0 - 4 }, playing: Data(count: 800),
            loudness: [Float](repeating: 0, count: beats.count))!
    }

    /// A recording that was broken off before there was any sound in it.
    func emptyFile() throws -> URL {
        let url = try file("Empty.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        _ = try AVAudioFile(forWriting: url, settings: format.settings)
        return url
    }

    /// One that only calls itself a song.
    func brokenFile(_ name: String = "Broken.mp3") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data("not a song".utf8).write(to: url)
        return url
    }
}

/// The taps of an app on a Mac without any.
nonisolated final class MadeUpTaps: Sendable {
    final class Tap: OpenTap {
        let request: TapRequest
        let feed: TapFeed
        private let intake: SoundIntake
        private let closed = Mutex(false)

        init(_ request: TapRequest, _ intake: SoundIntake) {
            (self.request, self.intake) = (request, intake)
            feed = TapFeed(intake: intake)
        }
        var isClosed: Bool { closed.withLock { $0 } }
        func rest(_ rests: Bool) {}
        func close() { closed.withLock { $0 = true } }
    }

    private let all = Mutex<[Tap]>([])
    var opened: [Tap] { all.withLock { $0 } }
    /// What somebody listens to at the moment.
    var listening: [TapRequest] { opened.filter { !$0.isClosed }.map(\.request) }

    func open(_ request: TapRequest, _ intake: SoundIntake) -> any OpenTap {
        let tap = Tap(request, intake)
        all.withLock { $0.append(tap) }
        return tap
    }
}

/// Somebody waits here until it is opened. From then on nobody does.
final class Door {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var isOpen: Bool
    var count: Int { waiting.count }

    init(isOpen: Bool = false) { self.isOpen = isOpen }

    func pass() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for one in waiting { one.resume() }
        waiting = []
    }

    func close() { isOpen = false }
}

/// An app on a Mac where nothing is real, with everything that has come of what somebody did with it: what was opened, how
/// often they were asked for a file, and what VoiceOver has said.
final class AppStage {
    let app: AppState
    let hardware: MadeUpHardware
    /// Where macOS says that a drive has come.
    let workspace = NotificationCenter()
    let taps = MadeUpTaps()
    let microphones: MadeUpMicrophones
    /// Where the Demo Track plays, and where a file does.
    let (demo, file): (MadeUpSpeakers, MadeUpSpeakers)
    private let notes: Notes

    private final class Notes {
        var said: [Announcement] = []
        var questions = 0
        var answers: [URL?] = []
    }

    private nonisolated struct Silence: SoundReader {
        func read(_ window: SoundWindow) async throws -> Reading { Reading() }
    }

    /// Everything that was said, from the first to the last.
    var said: [Announcement] { notes.said }
    /// How often somebody was asked for a file.
    var questions: Int { notes.questions }

    /// With `devices` Core Audio answers. `pauses` lets the speakers fall silent, once each, and `permission` lets macOS
    /// answer whether the app may use a microphone. Where `breaksTaps`, Core Audio sets up none, and with `slowness`
    /// everything about the speakers, the taps and the permission takes a moment. The app says that it looks for a file
    /// after `looksQuietly`.
    init(
        _ store: OwnStore, devices: SoundDevices? = SoundDevices(), files: [URL?] = [],
        lastFile: (UserDefaults) -> LastFile = { LastFile.patient($0) },
        looksQuietly: Duration = .seconds(3_600),
        microphones: MadeUpMicrophones = MadeUpMicrophones(), permission: Door = Door(isOpen: true),
        allowsMicrophones: Bool = true, breaksTaps: Bool = false, pauses: DispatchSemaphore? = nil,
        slowness: Slowness? = nil
    ) {
        (hardware, self.microphones) = (MadeUpHardware(devices), microphones)
        let notes = Notes()
        notes.answers = files
        self.notes = notes
        var speakers: [MadeUpSpeakers] = []
        app = AppState.madeUp(
            store.defaults, hardware: hardware, workspace: workspace, announce: { notes.said.append($0) },
            looksQuietly: looksQuietly,
            pickFile: {
                notes.questions += 1
                return notes.answers.isEmpty ? nil : notes.answers.removeFirst()
            },
            lastFile: lastFile, microphones: microphones,
            allowsMicrophones: {
                await permission.pass()
                await slowness?.rest()
                return allowsMicrophones
            },
            openTap: { [taps] in
                slowness?.hold()
                if breaksTaps { throw AudioSourceError.tapFailed(-50) }
                return taps.open($0, $1)
            },
            songClock: {
                // Nobody asks Music Understanding here.
                SongClock(source: $0, listener: SongListener(reader: Silence()))
            },
            fileSource: {
                let own = MadeUpSpeakers(pauses: pauses, slowness: slowness)
                speakers.append(own)
                // The app's own songs are in the app, and this one's are in its folder. The first is the one for files.
                let place = speakers.count == 1 ? store.folder.path : Bundle.main.bundlePath
                return FileSource(
                    intake: own.intake($0),
                    mapper: SongMapper(analyst: FileSourceTests.Knowledge(), app: place),
                    limit: .seconds(3_600), makeEngine: own.makeEngine)
            })
        // In the order in which the app makes them.
        (file, demo) = (speakers[0], speakers[1])
    }

    /// What somebody chooses the next time they are asked for a file.
    func willChoose(_ file: URL?) { notes.answers.append(file) }

    /// Whether somebody hears `kind`, which is what the button says as well.
    func isOn(_ kind: AudioSourceKind) -> Bool {
        app.sourceKind == kind && app.isLive && app.source(for: kind).isRunning
    }

    /// How often anything has been opened: taps, microphones and engines.
    var openings: [Int] { [taps.opened.count, microphones.begun, demo.made, file.made] }

    /// What the window of SwiftUI does when it opens, whether it is the first one, another one, or one that comes back by
    /// the Dock. `AppState.onAppear` itself leaves the Mac alone around the tests.
    @discardableResult
    func openWindow() -> CanvasChrome {
        let chrome = CanvasChrome()
        app.canvasIsInFront(chrome)
        app.launch()
        return chrome
    }

    func closeWindow(_ chrome: CanvasChrome) { app.canvasIsGone(chrome) }

    /// Gives everything a chance to happen that shouldn't. What does happen takes less.
    func settle() async {
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(2)) }
    }
}

/// As for `AppState`.
extension AppStage: nonisolated CustomReflectable {
    nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}
