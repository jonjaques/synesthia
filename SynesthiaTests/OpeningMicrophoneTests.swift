import CoreAudio
import Foundation
import Testing

@testable import Synesthia

/// From the click on a microphone until it listens a lot can happen: the old Source has to fall silent, macOS asks about the
/// permission, and a headset takes seconds to wake up. Whatever somebody does with the devices meanwhile, it ends with the
/// one listening that they mean, or with a sentence that says why none does (`device-picked-while-opening` and
/// `mic-dies-silently` in the review of 2.0).
struct OpeningMicrophoneTests {
    /// How far it has come.
    nonisolated enum Moment: CustomTestStringConvertible {
        case oldSourceFallsSilent, macOSAsks, deviceOpens
        /// The device is there, and the main actor has had so many turns since.
        case opened(turns: Int)
        case listens

        static let all: [Moment] =
            [.oldSourceFallsSilent, .macOSAsks, .deviceOpens] + (0...12).map { .opened(turns: $0) }
            + [.listens]

        var testDescription: String {
            if case .opened(let turns) = self { "opened, \(turns) turns ago" } else { "\(self)" }
        }
    }

    /// What somebody does then.
    nonisolated enum Deed: CaseIterable {
        case chooseAnother, chooseTheDefault, unplugIt, unplugItAndChooseAnother, chooseAnotherAndUnplugThat
        /// The headset goes over to another profile, and its engine says that this is the end.
        case itsEngineStops
        /// Of the button in the pod, or ⌘L.
        case press
    }

    private static let (old, new) = (AudioDeviceID(7), AudioDeviceID(9))

    private static func devices(_ ids: AudioDeviceID...) -> SoundDevices {
        SoundDevices(inputs: ids.map { AudioInputDevice(id: $0, name: "Microphone \($0)") })
    }

    /// The Demo Track plays, and somebody has just gone over to the microphone 7.
    private final class Opening {
        let stage: AppStage
        private let permission = Door()
        private let (openings, pauses) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        private let store = OwnStore()

        init(at moment: Moment) async {
            stage = AppStage(
                store, devices: devices(old, new), microphones: MadeUpMicrophones(openings: openings),
                permission: permission, pauses: pauses)
            stage.openWindow()
            await eventually { [stage] in stage.isOn(.demo) && stage.app.inputDevices.count == 2 }
            stage.app.selectedInputDeviceID = old
            stage.app.chooseSource(.inputDevice)
            if case .oldSourceFallsSilent = moment { return }
            letTheOldSourceGo()
            await eventually { [permission] in permission.count == 1 }
            if case .macOSAsks = moment { return }
            permission.open()
            await eventually { [stage] in stage.microphones.begun == 1 }
            if case .deviceOpens = moment { return }
            letTheDevicesOpen()
            if case .opened(let turns) = moment {
                await eventually { [stage] in stage.microphones.ears.count == 1 }
                for _ in 0..<turns { await Task.yield() }
                return
            }
            await eventually { [stage] in stage.isOn(.inputDevice) }
        }

        private func letTheOldSourceGo() { for _ in 0..<8 { pauses.signal() } }
        private func letTheDevicesOpen() { for _ in 0..<20 { openings.signal() } }

        /// Everything goes on from here without anybody holding it up.
        func goOn() async {
            letTheOldSourceGo()
            permission.open()
            letTheDevicesOpen()
            await stage.app.sourceChange?.value
        }
    }

    @Test(arguments: Moment.all, Deed.allCases)
    func theRightOneListensOrSomebodySaysWhy(moment: Moment, deed: Deed) async throws {
        let opening = await Opening(at: moment)
        let stage = opening.stage
        let app = stage.app
        // As long as the old Source is still there, and as soon as the new one listens. In between it says Listen, and a
        // press means just that.
        let saysStop = app.isLive
        switch deed {
        case .chooseAnother: app.selectedInputDeviceID = Self.new
        case .chooseTheDefault: app.selectedInputDeviceID = nil
        case .unplugIt:
            stage.hardware.change(to: Self.devices(Self.new))
            await eventually { app.inputDevices.count == 1 }
        case .unplugItAndChooseAnother:
            stage.hardware.change(to: Self.devices(Self.new))
            await eventually { app.inputDevices.count == 1 }
            app.selectedInputDeviceID = Self.new
        case .chooseAnotherAndUnplugThat:
            app.selectedInputDeviceID = Self.new
            stage.hardware.change(to: Self.devices(Self.old))
            await eventually { app.inputDevices.count == 1 }
        case .itsEngineStops:
            // Before there is one it has nothing to say, and will as soon as it is there.
            stage.microphones.changeAtOnce(Self.old)
            for ear in stage.microphones.ears { ear.change.send() }
        case .press: app.toggleSource()
        }
        await opening.goOn()

        let stopped = "Stopped listening to audio input. Press ⌘L to start again."
        switch deed {
        case .chooseAnother, .chooseTheDefault:
            let wanted = deed == .chooseAnother ? Self.new : nil
            await eventually { stage.isOn(.inputDevice) && stage.microphones.listening == [wanted] }
            #expect(app.selectedInputDeviceID == wanted && app.statusMessage == nil && stage.said.isEmpty)
        case .unplugIt, .chooseAnotherAndUnplugThat, .itsEngineStops:
            await eventually {
                !app.isLive && app.statusMessage != nil && stage.microphones.listening.isEmpty
            }
            #expect(app.statusMessage == stopped && stage.said == [.matters(stopped)])
            #expect(app.selectedInputDeviceID == (deed == .itsEngineStops ? Self.old : nil))
        case .unplugItAndChooseAnother:
            // It said that the first one is gone, and has nothing to start for somebody who only chooses another.
            await eventually { !app.isLive && stage.microphones.listening.isEmpty }
            #expect(app.statusMessage == stopped && app.selectedInputDeviceID == Self.new)
        case .press:
            await eventually { app.isLive != saysStop }
            await eventually { stage.microphones.listening == (saysStop ? [] : [Self.old]) }
            #expect(app.statusMessage == nil && stage.said.isEmpty)
        }
        // And that is how it stays.
        let (isLive, listening) = (app.isLive, stage.microphones.listening)
        await stage.settle()
        #expect(app.isLive == isLive && stage.microphones.listening == listening)
        #expect(app.isLive == app.source(for: .inputDevice).isRunning && app.sourceKind == .inputDevice)
        #expect(!app.source(for: .demo).isRunning)

        // One press is enough to go on, with the one that is chosen by then.
        guard !app.isLive, deed != .itsEngineStops else { return }
        app.toggleSource()
        await eventually { stage.isOn(.inputDevice) }
        #expect(stage.microphones.listening == [app.selectedInputDeviceID] && app.statusMessage == nil)
    }

    /// A headset that turns into another device in the moment in which it is asked for its microphone. It said nothing, and
    /// the button was back at Listen as if nobody had pressed it.
    @Test func oneThatGoesAwayAtOnceSaysSo() async {
        let stage = AppStage(
            OwnStore(.inputDevice), devices: Self.devices(1, Self.old),
            microphones: MadeUpMicrophones(changesAtOnce: true))
        let app = stage.app
        stage.openWindow()
        await eventually { app.inputDevices.count == 2 }
        // With ⌘L, and then by choosing the Source.
        for count in 1...2 {
            if count == 1 {
                app.toggleSource()
            } else {
                app.chooseSource(.demo)
                await eventually { stage.isOn(.demo) }
                app.chooseSource(.inputDevice)
            }
            await eventually { stage.said.count == count && app.statusMessage != nil }
            await stage.settle()
            #expect(app.statusMessage?.hasPrefix("Stopped listening") == true && !app.isLive)
            #expect(stage.microphones.ears.count == count && stage.microphones.listening.isEmpty)
        }
    }

    /// A Source has come up, and the app hears of it one turn later. Until then the button says Play or Listen, and a press
    /// in that very moment would stop what somebody wants to hear.
    @Test(arguments: [AudioSourceKind.inputDevice, .systemAudio])
    func aPressGoesByWhatTheButtonSays(kind: AudioSourceKind) async throws {
        let stage = AppStage(OwnStore(kind))
        let (app, source) = (stage.app, stage.app.source(for: kind))
        try await source.start()
        #expect(source.isRunning && !app.isLive)
        app.toggleSource()
        #expect(app.isLive)
        await stage.settle()
        #expect(stage.isOn(kind))
        app.toggleSource()
        await eventually { !app.isLive }
        #expect(!source.isRunning)
    }

    /// The one that listens is fine, and the one that somebody goes over to isn't. The message says to press ⌘L, so
    /// choosing another one after that only chooses.
    @Test func goingOverToOneThatGoesAwaySaysSo() async {
        let stage = AppStage(OwnStore(.inputDevice), devices: Self.devices(1, Self.old))
        let app = stage.app
        stage.openWindow()
        await eventually { app.inputDevices.count == 2 }
        stage.microphones.changeAtOnce(Self.old)
        app.toggleSource()
        await eventually { stage.isOn(.inputDevice) }
        app.selectedInputDeviceID = Self.old
        await eventually { app.statusMessage != nil && !app.isLive }
        #expect(app.statusMessage?.hasPrefix("Stopped listening") == true)
        await eventually { stage.microphones.listening.isEmpty }
        app.selectedInputDeviceID = nil
        await stage.settle()
        #expect(!app.isLive && stage.microphones.listening.isEmpty)
    }

    /// "Choose another input device" is what the message says, and whoever does that hears it. If the broken one is
    /// unplugged first, nothing begins by itself: nobody has asked for the default one. And whoever has pressed Stop since
    /// only chooses.
    @Test(arguments: [false, true], [false, true])
    func choosingAnotherHelpsWhenOneCantBeOpened(isUnplugged: Bool, isStopped: Bool) async {
        let stage = AppStage(OwnStore(.inputDevice), devices: Self.devices(Self.old, Self.new))
        let app = stage.app
        stage.openWindow()
        await eventually { app.inputDevices.count == 2 }
        stage.microphones.fail(Self.old)
        app.toggleSource()
        await eventually { stage.isOn(.inputDevice) }
        app.selectedInputDeviceID = Self.old
        await eventually { app.statusMessage?.contains("Choose another input device") == true }
        #expect(!app.isLive && stage.microphones.listening.isEmpty)
        if isStopped {
            app.selectedInputDeviceID = nil
            await eventually { stage.isOn(.inputDevice) }
            app.toggleSource()
            await eventually { !app.isLive }
            app.selectedInputDeviceID = Self.old
        }
        if isUnplugged {
            stage.hardware.change(to: Self.devices(Self.new))
            await eventually { app.inputDevices.count == 1 }
            await stage.settle()
            #expect(app.selectedInputDeviceID == nil && !app.isLive && stage.said.count == 1)
            #expect(stage.microphones.listening.isEmpty)
        }
        app.selectedInputDeviceID = Self.new
        if !isStopped { await eventually { stage.isOn(.inputDevice) } }
        await stage.settle()
        #expect(app.isLive == !isStopped && stage.said.count == 1)
        #expect(stage.microphones.listening == (isStopped ? [] : [Self.new]))
        #expect(isStopped || app.statusMessage == nil)
    }

    /// The first one can't be opened, which takes it a while to say. Somebody has chosen another by then, which can.
    @Test(arguments: [true, false])
    func whatIsWrongWithTheFirstSaysNothingAboutTheSecond(choosesAnother: Bool) async {
        let openings = DispatchSemaphore(value: 0)
        let stage = AppStage(
            OwnStore(.inputDevice), devices: Self.devices(Self.old, Self.new),
            microphones: MadeUpMicrophones(openings: openings))
        let app = stage.app
        stage.openWindow()
        await eventually { app.inputDevices.count == 2 }
        stage.microphones.fail(Self.old)
        app.selectedInputDeviceID = Self.old
        app.toggleSource()
        await eventually { stage.microphones.begun == 1 }
        if choosesAnother { app.selectedInputDeviceID = Self.new }
        for _ in 0..<4 { openings.signal() }
        if choosesAnother {
            await eventually { stage.isOn(.inputDevice) }
            #expect(stage.microphones.listening == [Self.new] && stage.said.isEmpty)
        } else {
            await eventually { app.statusMessage != nil }
            #expect(!app.isLive && stage.said.count == 1)
        }
    }
}
