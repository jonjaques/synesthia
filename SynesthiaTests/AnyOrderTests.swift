import CoreAudio
import Foundation
import Synchronization
import Testing

@testable import Synesthia

/// Whatever somebody does and whatever happens to the Mac meanwhile, in any order and without waiting for any of it: in the
/// end the app says what is going on, only the Source that it names is heard, and one press is enough to start or stop it.
///
/// Every evening is another one, and always the same, because its number is all that it is made from. When one goes wrong,
/// the message has everything that happened in it. The devices take a moment for everything, and how long the rest takes is
/// up to the Mac, so the same evening can still go another way tomorrow. After a change to how the Sources come and go,
/// raise `evenings` to a few hundred for one run.
@Suite(.serialized)
struct AnyOrderTests {
    private nonisolated static let evenings = 1...12
    private static let deeds = 40
    /// What the speakers, a tap, a microphone and the permission take at most, in milliseconds.
    private static let slowness = 6.0

    private enum Deed: CaseIterable {
        case chooseSource, press, play, startOver
        case openFile, openNoFile, openBrokenFile
        case chooseDevice, plugOrUnplug, microphoneGoesAway
        case changeOutput, outputGoesAway, outputComesBack
        case jump, step, chooseScope
        case openWindow, closeWindow, coverWindow, comeBackToTheApp, readTheWelcomeSheet
    }

    @Test(arguments: evenings)
    func theAppSaysWhatIsGoingOn(evening: Int) async throws {
        let evening = try await Evening(evening)
        for _ in 0..<Self.deeds { await evening.goOn() }
        await evening.stage.app.sourceChange?.value
        await evening.expectSense("at the end")

        // Everything is plugged in again. One press does what the button says, and another one takes it back.
        evening.repair()
        for _ in 0..<2 {
            let wasLive = evening.app.isLive
            evening.do(.press)
            await eventually { evening.app.isLive != wasLive }
            await evening.expectSense("after a press")
        }
    }

    /// Somebody, their Mac, and what they want of it. Nobody has to guess that: a press means what the button says.
    private final class Evening {
        private static let microphones: [AudioDeviceID] = [1, 7, 9]

        let stage: AppStage
        var app: AppState { stage.app }
        private let store = OwnStore()
        private let files: [URL]
        private let broken: URL
        private var dice: Dice
        private var history: [String] = []
        private var windows: [CanvasChrome] = []
        private var pluggedIn = Set(microphones)
        private var output: OutputDevice? = .madeUp("Desk", way: 0)
        /// Whether they want to hear something, and what had been said when they said so.
        private var wants = (sound: true, said: 0)
        private nonisolated let isOver = Atomic(false)

        init(_ number: Int) async throws {
            dice = Dice(UInt64(number))
            files = [try store.file("One.caf"), try store.file("Two.caf", map: OwnStore.map(drops: [20]))]
            broken = try store.brokenFile()
            let slowness = Slowness(UInt64(number), most: AnyOrderTests.slowness)
            stage = AppStage(
                store, files: [files[0]], microphones: MadeUpMicrophones(slowness: slowness),
                slowness: slowness)
            tellTheApp()
            windows = [stage.openWindow()]
            await app.openFile()
            // They play on a thread of their own, as real ones do.
            let speakers = [stage.demo, stage.file]
            Thread { [weak self] in
                while self.map({ !$0.isOver.load(ordering: .relaxed) }) == true {
                    for one in speakers { _ = one.play() }
                    Thread.sleep(forTimeInterval: 0.002)
                }
            }.start()
        }

        private func tellTheApp() {
            let inputs = pluggedIn.sorted().map { AudioInputDevice(id: $0, name: "Microphone \($0)") }
            stage.hardware.change(to: SoundDevices(output: output, inputs: inputs))
        }

        private func one<T>(of all: some Collection<T>) -> T { all.randomElement(using: &dice)! }

        // MARK: - What happens

        /// One thing after another, sometimes at once and sometimes with a moment in between.
        func goOn() async {
            let deed = one(of: Deed.allCases)
            switch deed {
            case .openFile, .openNoFile, .openBrokenFile:
                // Nobody does anything else while the panel is up.
                let file = deed == .openFile ? one(of: files) : deed == .openNoFile ? nil : broken
                note("\(deed)")
                stage.willChoose(file)
                if await app.openFile() == .opened { wants = (true, stage.said.count) }
            default: self.do(deed)
            }
            switch dice.roll() {
            case ..<0.4: break
            case ..<0.85: for _ in 0..<one(of: 1...20) { await Task.yield() }
            default: try? await Task.sleep(for: .milliseconds(1))
            }
        }

        func `do`(_ deed: Deed) {
            var detail = ""
            switch deed {
            case .chooseSource:
                let kind = one(of: AudioSourceKind.allCases)
                detail = kind.rawValue
                if kind != app.sourceKind { wants = (true, stage.said.count) }
                app.chooseSource(kind)
            case .press, .play:
                wants = (!app.isLive, stage.said.count)
                if deed == .press { app.toggleSource() } else { app.togglePlay() }
            case .startOver:
                if app.canStartOver { wants = (true, stage.said.count) }
                app.previousTrack()
            case .openFile, .openNoFile, .openBrokenFile: break
            case .chooseDevice:
                let device = one(of: app.inputDevices.map { Optional($0.id) } + [nil])
                detail = "\(device ?? 0)"
                app.selectedInputDeviceID = device
            case .plugOrUnplug:
                let device = one(of: Self.microphones)
                detail = "\(device)"
                pluggedIn.formSymmetricDifference([device])
                tellTheApp()
            case .microphoneGoesAway: stage.microphones.ears.last?.change.send()
            case .changeOutput:
                let rate = one(of: [44_100.0, 48_000, 96_000])
                output = .madeUp("Output \(one(of: 1...3))", way: 0, rate: rate)
                for one in [stage.demo, stage.file] { one.change(rate: rate) }
                tellTheApp()
            case .outputGoesAway:
                output = nil
                for one in [stage.demo, stage.file] { one.vanish() }
                tellTheApp()
            case .outputComesBack: repair()
            case .jump:
                guard app.songOnTimeline(at: 0) != nil else { break }
                app.jump(to: Double(one(of: 0...39)))
            case .step: _ = app.go(one(of: [.next, .previous, .nextDrop, .forward, .back]))
            case .chooseScope: app.systemAudioScope = one(of: SystemAudioScope.allCases)
            case .openWindow: windows.append(stage.openWindow())
            case .closeWindow: if !windows.isEmpty { stage.closeWindow(windows.removeLast()) }
            case .coverWindow:
                guard let window = windows.last else { break }
                app.setCanvas(ObjectIdentifier(window), isVisible: dice.roll() < 0.5)
            case .comeBackToTheApp: app.handleAppActivation()
            case .readTheWelcomeSheet:
                _ = app.showWelcome()
                app.completeWelcome()
            }
            note("\(deed) \(detail)")
        }

        func repair() {
            for one in [stage.demo, stage.file] { one.comeBack() }
            output = output ?? .madeUp("Desk", way: 0)
            tellTheApp()
        }

        private func note(_ words: String) { history.append(words.trimmingCharacters(in: .whitespaces)) }

        // MARK: - What has come of it

        /// Everything about it that makes no sense.
        private var nonsense: [String] {
            var found: [String] = []
            func check(_ isRight: Bool, _ words: String) { if !isRight { found.append(words) } }
            let kind = app.sourceKind
            let isRunning = app.source(for: kind).isRunning
            check(app.isLive == isRunning, "the button says something else than the Source")
            for other in AudioSourceKind.allCases where other != kind {
                check(!app.source(for: other).isRunning, "\(other) still runs")
            }
            check(
                stage.microphones.listening
                    == (kind == .inputDevice && isRunning ? [app.selectedInputDeviceID] : []),
                "listens to \(stage.microphones.listening), chosen is \(app.selectedInputDeviceID as Any)")
            check(
                stage.taps.listening
                    == (kind == .systemAudio && isRunning ? [app.systemAudioScope.request] : []),
                "taps \(stage.taps.listening)")
            check(app.songClock.source == kind, "the clock is about \(app.songClock.source)")
            let plugged = Set(app.inputDevices.map(\.id))
            check(
                plugged == pluggedIn && app.selectedInputDeviceID.map(plugged.contains) != false,
                "a microphone is chosen that isn't there")
            // That a file is broken is no reason for silence.
            let reasons = stage.said.dropFirst(wants.said).filter {
                !$0.words.contains(broken.lastPathComponent)
            }
            check(app.isLive == wants.sound || wants.sound && !reasons.isEmpty, "wanted \(wants)")
            return found
        }

        func expectSense(_ moment: String, sourceLocation: SourceLocation = #_sourceLocation) async {
            // It takes a moment for everything to come through, and never longer than this.
            let limit = ContinuousClock.now + .seconds(60)
            var quiet = 0
            while quiet < 3, ContinuousClock.now < limit {
                quiet = nonsense.isEmpty ? quiet + 1 : 0
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(
                nonsense.isEmpty, "\(moment), after \(history.joined(separator: ", "))",
                sourceLocation: sourceLocation)
        }

        deinit { isOver.store(true, ordering: .relaxed) }
    }
}
