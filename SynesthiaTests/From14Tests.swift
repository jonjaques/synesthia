import Foundation
import Testing

@testable import Synesthia

/// The first launch of 2.0 with the preferences of 1.4: it starts with the visualizer, the Options and the Source of 1.4.
///
/// The values are what 1.4 wrote, taken from its source: `sourceKind`, `visualizerID` only after a pick by hand, and
/// for every visualizer that somebody has touched all four fields of its tuning. 1.4 had these five.
struct From14Tests {
    /// As `JSONEncoder` had it in 1.4: the palette 0 with every slider that somebody has moved, and by Reset.
    private static let tunings = """
        {"nebula":{"sensitivity":1.6,"speed":0.75,"paletteIndex":0,"options":{"trails":1.4}},\
        "tunnel":{"sensitivity":1,"speed":1.5,"paletteIndex":0,"options":{"twist":2.5}},\
        "bars":{"sensitivity":1,"speed":1,"paletteIndex":3,"options":{"columns":52,"deskPanel":0}},\
        "holidays":{"sensitivity":0.8,"speed":1,"paletteIndex":1,\
        "options":{"flameColor":2,"decorations":0}},\
        "aurora":{"sensitivity":1,"speed":1,"paletteIndex":0,\
        "options":{"layers":8,"height":0.28,"stars":1}}}
        """

    private func store(_ stored: [String: Any] = [:]) -> OwnStore {
        let usual: [String: Any] = [
            "hasHeardSystemAudio": true, "loudnessNormalization": false, "playerControlEnabled": true,
            "automaticSwitchBeats": 64, "automaticSwitchSeconds": 45.0,
            "VisualizerTunings": Data(Self.tunings.utf8),
        ]
        return OwnStore(.systemAudio, usual.merging(stored, uniquingKeysWith: { $1 }))
    }

    /// Twice, because the second launch isn't the first any more and must come to the same.
    @Test func whatSomebodyHadIsStillThere() async {
        let store = store(["visualizerID": "aurora"])
        for _ in 0..<2 {
            let stage = AppStage(store)
            let app = stage.app
            #expect(app.visualizerID == "aurora" && !app.director.isOn && app.director.hidden.isEmpty)
            #expect(!app.showsWelcome && !app.loudnessNormalizationEnabled && app.hasHeardSystemAudio)
            let nebula = app.settings.tuning(for: NebulaVisualizer.descriptor)
            #expect(nebula.sensitivity == 1.6 && nebula.speed == 0.75 && nebula.options == ["trails": 1.4])
            let bars = app.settings.tuning(for: BarsVisualizer.descriptor)
            #expect(bars.paletteIndex == 3 && bars.options == ["columns": 52, "deskPanel": 0])
            let tunnel = app.settings.tuning(for: TunnelVisualizer.descriptor)
            #expect(tunnel.sensitivity == 1 && tunnel.speed == 1.5 && tunnel.options == ["twist": 2.5])
            let holidays = app.settings.tuning(for: HolidaysVisualizer.descriptor)
            #expect(holidays.sensitivity == 0.8 && holidays.paletteIndex == 1)
            #expect(holidays.options == ["flameColor": 2, "decorations": 0])
            // Reset had written this one down.
            #expect(app.settings.isDefault(AuroraVisualizer.descriptor))
            #expect(app.sourceKind == .systemAudio && app.systemAudioScope == .everything)
            stage.openWindow()
            await eventually { stage.isOn(.systemAudio) }
            #expect(stage.taps.listening == [.allButThisApp])
        }
    }

    /// `musicApp` was a Source of its own for a while, and listened to the same.
    @Test(
        arguments: [
            ("demo", .demo), ("systemAudio", .systemAudio), ("musicApp", .systemAudio),
            ("inputDevice", .inputDevice), ("audioFile", .audioFile),
        ] as [(String, AudioSourceKind)])
    func everySourceComesBack(stored: String, kind: AudioSourceKind) async throws {
        let store = store(["sourceKind": stored])
        if kind == .audioFile {
            // As 1.4 made it.
            store.defaults.set(
                try store.file().bookmarkData(options: .withSecurityScope), forKey: "audioFileBookmark")
        }
        let stage = AppStage(store)
        #expect(stage.app.sourceKind == kind)
        stage.openWindow()
        switch kind {
        case .demo, .systemAudio: await eventually { stage.isOn(kind) }
        case .audioFile: await eventually { stage.app.fileURL?.lastPathComponent == "Song.caf" }
        case .inputDevice: await stage.settle()
        }
        // As in 1.4 a file and a microphone wait for somebody to start them.
        #expect(stage.app.isLive == (kind == .demo || kind == .systemAudio) && stage.app.statusMessage == nil)
    }

    // MARK: - The palette (`reset-in-1.4-counts-as-a-choice`)

    /// Two that nobody has seen in 1.4 the way they are now: one has colors of its own, one starts with another palette.
    private static func descriptor(_ id: String, palette: Int) -> VisualizerDescriptor {
        VisualizerDescriptor(
            id: id, name: id, tagline: "", palette: palette, ownColors: Palettes.neon, energy: 0...1,
            isBright: false, options: []
        ) { _, _, _ in throw VisualizerError.allocationFailed("not built here") }
    }

    /// A palette 0 says nothing about what somebody likes. Any other one does, and from the first launch of 2.0 on that
    /// one does too.
    @Test func onlyThePaletteThatNobodyChoseGoes() throws {
        let store = store()
        let (own, ember, picked) = (
            Self.descriptor("own", palette: Palettes.own), Self.descriptor("ember", palette: 2),
            Self.descriptor("picked", palette: Palettes.own)
        )
        let registry = VisualizerRegistry([own, ember, picked])
        let stored = [own.id: 0, ember.id: 0, picked.id: 4, "gone": 0].map { id, palette in
            #""\#(id)":{"sensitivity":1.5,"speed":2,"paletteIndex":\#(palette),"options":{}}"#
        }
        store.defaults.set(
            Data("{\(stored.joined(separator: ","))}".utf8), forKey: "VisualizerTunings")

        func launch() -> VisualizerSettings {
            let isFirst = DirectorSettings.isFirstLaunch(with: store.defaults)
            defer { _ = DirectorSettings(defaults: store.defaults) }
            return VisualizerSettings(defaults: store.defaults, registry: registry, isFirstLaunch: isFirst)
        }
        let first = launch()
        for (descriptor, palette) in [(own, Palettes.own), (ember, 2), (picked, 4)] {
            let tuning = first.tuning(for: descriptor)
            #expect(tuning.paletteIndex == palette && tuning.sensitivity == 1.5 && tuning.speed == 2)
        }
        // The next launch finds the same, whatever happened in this one.
        #expect(launch().tuning(for: own).paletteIndex == Palettes.own)
        first.paletteBinding(own).wrappedValue = 0
        for _ in 0..<2 { #expect(launch().tuning(for: own).paletteIndex == 0) }
    }

    /// Before 1.1 all of them had the same settings. Whoever has touched nothing since still has only those.
    @Test func theOldestSettingsAreTakenOverTheSameWay() {
        for (palette, isChosen) in [(0, false), (2, true)] {
            let store = OwnStore(
                .demo, ["VisualizerSettings": ["sensitivity": 1.8, "speed": 0.5, "paletteIndex": palette]])
            let own = Self.descriptor("own", palette: Palettes.own)
            let registry = VisualizerRegistry([own])
            for isFirst in [true, false] {
                let tuning = VisualizerSettings(
                    defaults: store.defaults, registry: registry, isFirstLaunch: isFirst
                ).tuning(for: own)
                #expect(tuning.paletteIndex == (isChosen ? 2 : Palettes.own) && tuning.sensitivity == 1.8)
            }
        }
    }

    /// Somebody who begins with 2.0 and picks the first palette on their first evening keeps it.
    @Test func aNewUserKeepsWhatTheyPick() {
        let store = OwnStore(.demo, ["hasSeenWelcome": false])
        let app = AppStage(store).app
        app.settings.paletteBinding(NebulaVisualizer.descriptor).wrappedValue = 0
        let next = AppStage(store).app
        #expect(next.settings.tuning(for: NebulaVisualizer.descriptor).paletteIndex == 0)
    }

    // MARK: - Who is on (`hidden-opens-at-launch`)

    /// Whoever took no part in the Automatic Switch is hidden in 2.0. The one that was picked by hand comes on all the same,
    /// because 1.4 let anybody pick one that takes no part.
    @Test(
        arguments: [
            (nil, [], "nebula"), (nil, ["nebula"], "tunnel"), (nil, ["nebula", "tunnel"], "aurora"),
            ("bars", ["nebula"], "bars"), ("bars", ["bars", "nebula"], "bars"),
            ("nebula", ["nebula"], "nebula"),
            // Picked in a version that had it.
            ("gone", ["nebula"], "tunnel"),
        ] as [(String?, [String], String)])
    func whoeverWasPickedIsOn(picked: String?, excluded: [String], opens: String) {
        var stored: [String: Any] = ["automaticSwitch": true, "automaticSwitchExcluded": excluded]
        if let picked { stored["visualizerID"] = picked }
        let store = store(stored)
        for _ in 0..<2 {
            let app = AppStage(store).app
            #expect(app.visualizerID == opens && app.director.isOn && app.director.hidden == Set(excluded))
        }
    }
}
